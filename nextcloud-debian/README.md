# NextCloud on Debian trixie (QNAP armv7, 32 KB pages)

Debian 13 (trixie)-based NextCloud + MariaDB images for QNAP NAS devices with
ARMv7 CPUs and 32 KB kernel pages (TS-231P3 / AL314 class). This is the
**recommended base going forward**, replacing the Alpine 3.17 build in
`../nextcloud/` (which works but is EOL and frozen).

## Why trixie

The original crash (`error 139`, SIGSEGV with no logs) was ELF segment
alignment: QNAP's 32 KB-page kernel can only load binaries whose PT_LOAD
segments are aligned to >= 32 KB. Measured from registry layers:

| Base | PT_LOAD p_align | Verdict |
|------|-----------------|---------|
| Alpine <= 3.17 | 0x10000 (64 KB) | works |
| Alpine >= 3.18 | 0x1000 (4 KB) | **error 139** |
| Debian bookworm / Ubuntu 24.04 | 0x1000 | **error 139** |
| **Debian trixie** | 0x10000 (64 KB) | **works** |

Verified live on the NAS: `$DC run --rm debian:trixie bash -c 'echo TRIXIE_OK'`
→ `TRIXIE_OK`.

trixie also gives us a supported, security-updated stack for years:

- Debian 13 full support until **2028-08-09**, LTS until **2030-06-30**.
- **PHP 8.4** (NextCloud 35 requires PHP >= 8.3), **nginx 1.26**,
  **MariaDB 11.8** — all as prebuilt armhf `.deb` packages.

Because everything is a prebuilt armhf package, **no base/app image split is
needed** (unlike the Alpine variant, where PHP extensions had to be compiled
under QEMU for ~35 minutes). A single trixie image builds in minutes.

## Images

| Image | Contents |
|-------|----------|
| `etzion/nextcloud-debian-armv7` | NextCloud 35.0.3 + PHP 8.4-FPM + nginx, tags `latest` / `35.0.3` / `35` |
| `etzion/mariadb-debian-armv7` | MariaDB 11.8, tag `latest` |

There is **no existing trixie-based MariaDB armv7 image on Docker Hub** (the
official `library/mariadb` has no arm/v7 manifest), hence the custom build.

## Security rebuild mechanism (same scheme as the Alpine variant)

- `.github/workflows/build-trixie.yml` — builds and pushes both images on
  every push to `debian_trixie`, on `workflow_dispatch`, and on a **weekly
  cron (`37 4 * * 1`)**. Each scheduled build runs with `--pull` and
  `--build-arg CACHEBUST=$(date +%s)`, which forces the `apt-get upgrade`
  layer to re-resolve — so security updates for nginx/PHP/MariaDB land in the
  image automatically, even though the `debian:trixie` tag itself rarely
  changes.
- `.github/workflows/check-updates-trixie.yml` — weekly cron (`51 5 * * 1`)
  checks the latest NextCloud release; same-major version bumps are committed
  into `nextcloud-debian/Dockerfile`, which triggers a rebuild. Major bumps
  only emit a warning (manual review required).

> ⚠️ GitHub only fires `schedule` triggers from the repository's **default
> branch** — the weekly crons activate once `debian_trixie` is merged to
> `main`. Until then, use `workflow_dispatch` or pushes to the branch.

## Runtime specifics (Debian vs Alpine differences)

- Privilege drop uses **`gosu`** (the Debian analog of Alpine's `su-exec`).
- PHP CLI is `php8.4` (not `php`); php-fpm is `php-fpm8.4`.
- The packaged php-fpm default pool listens on a Unix socket, so we ship our
  own pool config (`/etc/php/8.4/fpm/php-fpm-nc.conf`) listening on
  `127.0.0.1:9000` to match nginx.
- `upload_max_filesize` / `post_max_size` / `max_execution_time` are **PHP
  settings** — they live in `/etc/php/8.4/{fpm,cli}/php.ini`, not in
  `nginx.conf` (the old Alpine nginx.conf had them inside the server block,
  where nginx ignored them).
- The entrypoint keeps phase logging + an EXIT trap (so a failure prints the
  last phase reached), the unattended `occ maintenance:install` (sqlite or
  mysql), `trusted_domains` handling, and the version-diff `occ upgrade`
  block — a container started from a newer image upgrades the database
  automatically on first start.
- MariaDB entrypoint: modern binary names (`mariadbd`, `mariadb-install-db`,
  `mariadb-admin`, `mariadb`); the `mysql` system user is created on demand
  (the trixie base image does not ship it); root keeps `unix_socket` auth
  alongside the optional password (multi-auth), so the compose healthcheck
  `mariadb-admin ping` works passwordless.

## Quick start (on the NAS)

```bash
DC=/share/CACHEDEV1_DATA/.qpkg/container-station/bin/system-docker
$DC pull etzion/mariadb-debian-armv7:latest
$DC pull etzion/nextcloud-debian-armv7:latest
```

Then use [`docker-compose.yml`](docker-compose.yml) (NextCloud on
**8080:80** because QNAP Web Server owns port 80, `TZ=Asia/Jerusalem` —
`Israel` is not a valid tzdata ID). Sanity check without compose:

```bash
$DC run --rm etzion/nextcloud-debian-armv7:latest /entrypoint.sh 2>&1 | head
# expect phase markers like "[nc-entrypoint] ... starting ..."
```

## Layout

```
nextcloud-debian/
  Dockerfile          single-stage trixie image (PHP 8.4 + nginx + NextCloud)
  entrypoint.sh       install/upgrade/start logic (gosu + php8.4)
  nginx.conf          :80 site, fastcgi to 127.0.0.1:9000
  docker-compose.yml  NextCloud + MariaDB reference stack
  build-and-push.sh   manual build/push (REG=etzion ./build-and-push.sh)

mariadb-debian/
  Dockerfile          trixie MariaDB 11.8 image
  entrypoint.sh       datadir init + database/user bootstrap
  build-and-push.sh   manual build/push
```

## Manual build

```bash
# NextCloud (builds in minutes; no QEMU compilation of PHP extensions)
REG=etzion ./nextcloud-debian/build-and-push.sh 35.0.3

# MariaDB
REG=etzion ./mariadb-debian/build-and-push.sh mariadb-debian-armv7 latest
```

Both scripts use the `qnap-armv7` buildx builder (docker-container + QEMU)
and pass `CACHEBUST=$(date +%s)` so periodic rebuilds always re-resolve apt.