# prpgnd-ru

PRPGND in Russia, by **Infinitum Corporation®**. This repo holds only what is specific to the
Russia copy: server setup, TLS and checks. The site itself stays in
[InfinitumCorp/prpgnd](https://github.com/InfinitumCorp/prpgnd), pinned by commit in `site.env`.
No secrets are in this repo.

The site keeps no data today. If it gets a database, Russian clients' data goes in Postgres on this
server, not in the shared Supabase project.

## What runs where

| | |
|---|---|
| Server | `prpgnd-russia`, Yandex Cloud, Ubuntu 24.04, 2 vCPU / 4 GB / 20 GB SSD, `infinitum-product-sg` |
| Public name | `https://ru-prpgnd.infinitumcorporation.ai` (Cloudflare DNS only, not proxied) |
| Serving | `prpgnd.service` (systemd, user `prpgnd`, Node 24) on `127.0.0.1:3000` behind nginx; nginx serves `public/` itself. One release per source commit, 3 kept |
| TLS | Let's Encrypt (webroot, no email), renewed by `certbot.timer`, nginx reloaded by a deploy hook |
| Build | `npm ci && npm run build` with Nitro's `node_server` preset (output `.output`) on the PC; the server needs no GitHub or npm |

## Deploy or upgrade

```bash
# bump SOURCE_SHA in site.env to a newer InfinitumCorp/prpgnd main commit, then:
bash scripts/deploy.sh
bash scripts/check.sh
```

`deploy.sh` downloads the pinned commit, builds it if needed, uploads only the files a browser needs
and runs `scripts/setup.sh` on the server over SSH. It retries, because SSH from outside Russia is
flaky at times. `setup.sh` is safe to re-run. Until `ru-prpgnd.infinitumcorporation.ai` resolves to the server it serves plain
HTTP; the next run after the DNS record exists gets the certificate and switches to HTTPS.

## First time

1. Create the server (see `infra/yandex-cloud.md` in InfinitumCorp/infinitum-revenue for the standard
   shape), reserve a static IP, add its disk to the `daily-data-servers` snapshot schedule.
2. Add `prpgnd-russia` to `~/.ssh/config` on the PC (user `yc-user`, key `yandex_infinitum`).
3. `bash scripts/deploy.sh`.
4. Add a DNS-only `A` record `ru-prpgnd.infinitumcorporation.ai` → the static IP, then run `bash scripts/deploy.sh` again for HTTPS.
5. Run the `check` workflow by hand (Actions → check → Run workflow) to test from outside.

## Checks

`scripts/check.sh`: home page 200 with the right title, HTTP → HTTPS 301, HSTS, `nosniff`, dotfiles
hidden. CI runs `shellcheck` and validates `site.env` on every push; the live check is manual only.
