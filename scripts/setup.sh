#!/bin/bash
# A product site on its own Yandex Cloud server in Russia (Ubuntu 24.04): nginx + Let's Encrypt, and for
# server-rendered apps (BUILD=nitro-node) a Node service behind nginx.
# Run from the PC with scripts/deploy.sh, which builds the site, uploads it to
# /tmp/$NAME-$SOURCE_SHA.tgz and pipes site.env + this script to the server. Re-runnable.
# Nothing here is secret; the server needs no GitHub or npm access.
set -euo pipefail
: "${NAME:?}" "${HOST:?}" "${SOURCE_SHA:?}" "${BUILD:?}"
log() { echo "[$NAME] $*"; }
ROOT=/var/www/$NAME
PKG=/tmp/$NAME-$SOURCE_SHA.tgz
NODE_VERSION=v24.11.0
APP_PORT=${APP_PORT:-3000}
if [ "$BUILD" = nitro-node ]; then MODE=node; MARK=server/index.mjs; WEBROOT=$ROOT/current/public
else MODE=static; MARK=index.html; WEBROOT=$ROOT/current; fi

sudo DEBIAN_FRONTEND=noninteractive apt-get -qq update >/dev/null
sudo DEBIAN_FRONTEND=noninteractive apt-get -qq install -y nginx certbot xz-utils >/dev/null
sudo install -d -m 0755 "$ROOT/releases" /var/www/acme

if [ "$MODE" = node ] && [ "$(/usr/local/bin/node -v 2>/dev/null || true)" != "$NODE_VERSION" ]; then
  # Official Node build, checksum-verified.
  TMP=$(mktemp -d)
  f="node-$NODE_VERSION-linux-x64.tar.xz"
  curl -fsSL -o "$TMP/$f" "https://nodejs.org/dist/$NODE_VERSION/$f"
  curl -fsSL -o "$TMP/SHASUMS256.txt" "https://nodejs.org/dist/$NODE_VERSION/SHASUMS256.txt"
  (cd "$TMP" && grep " $f\$" SHASUMS256.txt | sha256sum -c - >/dev/null)
  sudo tar -xJf "$TMP/$f" -C /usr/local --strip-components=1 --no-same-owner
  rm -rf "$TMP"
  log "node $(/usr/local/bin/node -v)"
fi

# Release: one directory per source commit, "current" points at the live one, 3 kept.
REL=$ROOT/releases/$SOURCE_SHA
if ! sudo test -f "$REL/$MARK"; then
  sudo test -f "$PKG" || { echo "[$NAME] $PKG is missing: run scripts/deploy.sh from the PC" >&2; exit 1; }
  sudo rm -rf "$REL.tmp" && sudo mkdir -p "$REL.tmp"
  sudo tar -xzf "$PKG" -C "$REL.tmp" --no-same-owner
  sudo test -f "$REL.tmp/$MARK" || { echo "[$NAME] package has no $MARK" >&2; exit 1; }
  sudo chown -R root:root "$REL.tmp" && sudo chmod -R a+rX,go-w "$REL.tmp"
  sudo mv "$REL.tmp" "$REL"
fi
sudo ln -sfn "$REL" "$ROOT/current"
sudo rm -f "$PKG"
# shellcheck disable=SC2012
ls -1dt "$ROOT"/releases/*/ | tail -n +4 | xargs -r sudo rm -rf
log "release $SOURCE_SHA"

if [ "$MODE" = node ]; then
  # The app runs as its own user, reads only its release, listens on loopback.
  id "$NAME" >/dev/null 2>&1 || sudo useradd --system --no-create-home --shell /usr/sbin/nologin "$NAME"
  sudo tee "/etc/systemd/system/$NAME.service" >/dev/null <<EOF
[Unit]
Description=$NAME (Russia)
After=network-online.target
Wants=network-online.target

[Service]
User=$NAME
Group=$NAME
WorkingDirectory=$ROOT/current
Environment=NODE_ENV=production
Environment=HOST=127.0.0.1
Environment=PORT=$APP_PORT
ExecStart=/usr/local/bin/node server/index.mjs
Restart=always
RestartSec=2
NoNewPrivileges=true
ProtectSystem=strict
ProtectHome=true
PrivateTmp=true

[Install]
WantedBy=multi-user.target
EOF
  sudo systemctl daemon-reload
  sudo systemctl enable "$NAME" >/dev/null 2>&1
  sudo systemctl restart "$NAME"
  for _ in $(seq 1 30); do curl -fsS -o /dev/null "http://127.0.0.1:$APP_PORT/" 2>/dev/null && break; sleep 1; done
  log "app: $(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$APP_PORT/")"
  # Files nginx can serve itself; everything else goes to the app.
  FALLBACK="@app"
  APP_LOC="    location @app {
        proxy_pass http://127.0.0.1:$APP_PORT;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-For \$remote_addr;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }"
else
  FALLBACK="\$uri.html \$uri/ =404"
  APP_LOC="    error_page 404 /404.html;"
fi

# This server's public IP (Yandex serves GCE-compatible metadata), to check DNS before asking for a cert.
MYIP=${SERVER_IP:-$(curl -fsS -m 5 -H 'Metadata-Flavor: Google' \
  http://169.254.169.254/computeMetadata/v1/instance/network-interfaces/0/access-configs/0/external-ip || true)}
CERT=/etc/letsencrypt/live/$HOST/fullchain.pem

site_block() { # $1 = listen/TLS lines, $2 = extra lines (HSTS or the ACME location)
  cat <<EOF
server {
$1
    server_name $HOST;
    server_tokens off;
    root $WEBROOT;
    index index.html;
    charset utf-8;
    gzip on;
    gzip_types text/css application/javascript application/json image/svg+xml text/plain;
    add_header X-Content-Type-Options nosniff always;
    add_header Referrer-Policy strict-origin-when-cross-origin always;
    add_header X-Frame-Options DENY always;
${2:-}
    location ~ /\. { deny all; }
    location /assets/ { expires 30d; add_header Cache-Control "public, immutable"; try_files \$uri =404; }
    location / { try_files \$uri $FALLBACK; }
$APP_LOC
}
EOF
}

write_http() { # before a cert: serve on 80; after: ACME + redirect
  if sudo test -f "$CERT"; then
    sudo tee /etc/nginx/sites-available/default >/dev/null <<EOF
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    server_name _;
    server_tokens off;
    location /.well-known/acme-challenge/ { root /var/www/acme; }
    location / { return 301 https://\$host\$request_uri; }
}
EOF
  else
    site_block "    listen 80 default_server;
    listen [::]:80 default_server;" "    location ^~ /.well-known/acme-challenge/ { root /var/www/acme; }" \
      | sudo tee /etc/nginx/sites-available/default >/dev/null
  fi
}
write_http
sudo nginx -t -q && sudo systemctl reload nginx
log "local http: $(curl -s -o /dev/null -w '%{http_code}' -H "Host: $HOST" http://127.0.0.1/)"

resolves() {
  for _ in 1 2 3 4 5; do
    [ -n "$MYIP" ] && [ "$(getent ahostsv4 "$HOST" | awk '{print $1; exit}')" = "$MYIP" ] && return 0
    sleep 3
  done
  return 1
}
if ! resolves; then
  log "DNS for $HOST does not point at ${MYIP:-this server} yet; serving HTTP only"
  exit 0
fi
if ! sudo test -f "$CERT"; then
  sudo certbot certonly --webroot -w /var/www/acme -d "$HOST" --non-interactive --agree-tos \
    --register-unsafely-without-email --quiet
fi
site_block "    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    ssl_certificate     $CERT;
    ssl_certificate_key /etc/letsencrypt/live/$HOST/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;" '    add_header Strict-Transport-Security "max-age=31536000" always;' | sudo tee "/etc/nginx/sites-available/$NAME" >/dev/null
sudo ln -sf "/etc/nginx/sites-available/$NAME" "/etc/nginx/sites-enabled/$NAME"
write_http
sudo nginx -t -q && sudo systemctl reload nginx
printf '#!/bin/sh\nsystemctl reload nginx\n' | sudo tee /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh >/dev/null
sudo chmod +x /etc/letsencrypt/renewal-hooks/deploy/reload-nginx.sh
log "https: $(curl -s -o /dev/null -w '%{http_code}' --resolve "$HOST:443:127.0.0.1" "https://$HOST/")"
