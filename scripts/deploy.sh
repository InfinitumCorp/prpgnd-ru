#!/bin/bash
# Build the site at the pinned commit on this PC, upload it to the Russia server and run setup.sh there.
# Usage: bash scripts/deploy.sh            (SSH host and everything else come from site.env)
#        DRY_RUN=1 bash scripts/deploy.sh  (build and package only, keep the .tgz here)
# The server never needs GitHub or npm, which are often unreachable from inside Russia.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=/dev/null
. ./site.env
: "${NAME:?}" "${SOURCE_REPO:?}" "${SOURCE_SHA:?}" "${SSH_HOST:?}" "${BUILD:?}"
SSH_OPTS=(-o ConnectTimeout=30 -o ConnectionAttempts=5 -o ServerAliveInterval=15 -o ServerAliveCountMax=8)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

retry() { local n; for n in 1 2 3 4 5; do "$@" && return 0; echo "retry $n: $*" >&2; sleep 5; done; return 1; }

echo "[$NAME] fetching $SOURCE_REPO@$SOURCE_SHA"
mkdir -p "$TMP/src"
retry curl -fsSL --retry 3 -o "$TMP/src.tgz" "https://codeload.github.com/$SOURCE_REPO/tar.gz/$SOURCE_SHA"
tar -xzf "$TMP/src.tgz" --strip-components=1 -C "$TMP/src"
case "$BUILD" in
  none) OUT=$TMP/src ;;
  vite) (cd "$TMP/src" && npm ci --no-audit --no-fund >/dev/null && npx vite build >/dev/null); OUT=$TMP/src/${DIST:-dist} ;;
  nitro-node)
    # Server-rendered (TanStack Start/Nitro) app: build Nitro's standalone Node server instead of the
    # Cloudflare Worker. Only this temporary copy changes; the source repo keeps its Worker build.
    sed -i 's/preset: "cloudflare_module"/preset: "node_server"/' "$TMP/src/vite.config.ts"
    grep -q 'preset: "node_server"' "$TMP/src/vite.config.ts" || { echo "[$NAME] could not switch the Nitro preset" >&2; exit 1; }
    (cd "$TMP/src" && npm ci --no-audit --no-fund >/dev/null && npm run build >/dev/null)
    OUT=$TMP/src/.output ;;
  *) echo "unknown BUILD=$BUILD" >&2; exit 1 ;;
esac
if [ "$BUILD" = nitro-node ]; then
  test -f "$OUT/server/index.mjs" || { echo "[$NAME] no server/index.mjs in $OUT" >&2; exit 1; }
  # Nitro bundles its own server/node_modules; ship the whole output.
  tar -czf "$TMP/site.tgz" -C "$OUT" --exclude='wrangler.json' server public
else
test -f "$OUT/index.html" || { echo "[$NAME] no index.html in $OUT" >&2; exit 1; }
# Ship only what the browser needs: no repo metadata, tooling or hosting config.
tar -czf "$TMP/site.tgz" -C "$OUT" \
  --exclude='.git*' --exclude='.github' --exclude='.grok' --exclude='node_modules' \
  --exclude='package.json' --exclude='package-lock.json' --exclude='*.md' --exclude='scripts' \
  --exclude='vercel.json' --exclude='wrangler.jsonc' --exclude='.vercelignore' --exclude='.assetsignore' \
  --exclude='whop.app.json' --exclude='vite.config.*' --exclude='_headers' .
fi
echo "[$NAME] package $(du -h "$TMP/site.tgz" | cut -f1), $(tar -tzf "$TMP/site.tgz" | grep -vc '/$') files"
if [ "${DRY_RUN:-}" = 1 ]; then
  cp "$TMP/site.tgz" "${DRY_RUN_OUT:-./$NAME-$SOURCE_SHA.tgz}"
  echo "[$NAME] DRY_RUN=1: package kept, nothing uploaded"; exit 0
fi

retry ssh "${SSH_OPTS[@]}" "$SSH_HOST" "cat > /tmp/$NAME-$SOURCE_SHA.tgz" < "$TMP/site.tgz"
retry sh -c 'cat site.env scripts/setup.sh | ssh "$@" bash -s' _ "${SSH_OPTS[@]}" "$SSH_HOST"
echo "[$NAME] deployed $SOURCE_SHA to $SSH_HOST"
