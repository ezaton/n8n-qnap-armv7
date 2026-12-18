# QNAP deployment details for the Alpine NextCloud image

Everything here is specific to running the image from this repo on a QNAP with
Container Station (TS-231P3 / AL314 / armv7).

## The two docker daemons

| Daemon | Socket | Bridge | Notes |
|--------|--------|--------|-------|
| `system-docker` (Container Station) | `/var/run/system-docker.sock` | `docker0` 10.0.5.0/24 | the one to use |
| user-docker | `/var/run/docker.sock` | `lxcbr0` 10.0.3.0/24, TLS 2376 | not needed here |

Use this client for `system-docker`:

```bash
DC=/share/CACHEDEV1_DATA/.qpkg/container-station/bin/system-docker
```

## Default: SQLite (no extra container)

```bash
DC=/share/CACHEDEV1_DATA/.qpkg/container-station/bin/system-docker
$DC pull etzion/nextcloud-armv7:latest
$DC run -d --name nc \
  -p 8080:80 \
  -v /share/CACHEDEV1_DATA/nextcloud_data:/var/www/nextcloud/data \
  -e NEXTCLOUD_ADMIN_USER=admin \
  -e NEXTCLOUD_ADMIN_PASSWORD=changeme \
  -e NEXTCLOUD_TRUSTED_DOMAINS=nc.home.local \
  etzion/nextcloud-armv7:latest
```

## With MariaDB (multi-user)

> **Note:** the image now ships the `mysqli`/`pdo_mysql` extensions and
> `entrypoint.sh` supports `DB_TYPE=mysql`. A ready-to-use compose example
> (NextCloud + MariaDB with healthcheck) lives in `docker-compose.yml`.
> The plain `docker run` alternative is below.

> ⚠️ The official `library/mariadb` image has **no `linux/arm/v7` manifest**
> and no `-alpine` variants — on these NAS it fails to pull or crashes with
> **error 139 and no logs**. Use `etzion/mariadb-armv7` (MariaDB 11.4 from
> Alpine's armv7 packages; see `../mariadb/`).

Add a MariaDB container and link them:

```bash
DC=/share/CACHEDEV1_DATA/.qpkg/container-station/bin/system-docker

$DC run -d --name nc-mariadb \
  -e MARIADB_ROOT_PASSWORD=rootpw \
  -e MARIADB_DATABASE=nextcloud \
  -e MARIADB_USER=nextcloud \
  -e MARIADB_PASSWORD=nextcloudpw \
  -v /share/CACHEDEV1_DATA/nextcloud-mariadb:/var/lib/mysql \
  etzion/mariadb-armv7:latest

$DC run -d --name nc \
  -p 8080:80 \
  -v /share/CACHEDEV1_DATA/nextcloud_data:/var/www/nextcloud/data \
  -e NEXTCLOUD_ADMIN_USER=admin \
  -e NEXTCLOUD_ADMIN_PASSWORD=changeme \
  -e NEXTCLOUD_TRUSTED_DOMAINS=nc.home.local \
  -e DB_TYPE=mysql \
  -e MYSQL_HOST=maria \
  -e MYSQL_DATABASE=nextcloud \
  -e MYSQL_USER=nextcloud \
  -e MYSQL_PASSWORD=nextcloudpw \
  --link nc-mariadb:maria \
  etzion/nextcloud-armv7:latest
```

> `--link nc-mariadb:maria` gives the `maria` hostname alias inside the
> NextCloud container; the entrypoint waits for MariaDB to accept connections
> before running `occ maintenance:install`. If linking misbehaves on your
> QNAP, use the container's `lxcbr0` address from `$DC inspect nc-mariadb`
> as `MYSQL_HOST` instead.

## HTTPS (reverse proxy / QNAP web server)

Put nginx in front (QNAP's Web Server, or an `nginx-proxy` container) and add:

```bash
-e NEXTCLOUD_TRUSTED_DOMAINS=nc.yourdomain.com \
-e OVERWRITEPROTOCOL=https
```

Then point your proxy at `http://192.168.0.12:8080`.

## cron / background jobs

Set NextCloud to use webcron or AJAX by default, or switch to the cron daemon:

```bash
$DC exec nc su-exec www-data php occ systemconfig:set background_job_mode cron
# (optional) keep the php-fpm process alive so the cron runs:
#   add a tiny healthcheck that hits /status.php periodically
```

## Troubleshooting

* **Error 139 with no logs on startup (SIGSEGV)** — **confirmed root cause
  on the tested NAS: ELF segment alignment vs the 32 KB kernel page size.**
  QNAP's 32-bit ARM kernel uses 32 KB pages; Alpine ≥ 3.18 ships armv7
  binaries aligned to only 4 KB, so they crash at load (Alpine ≤ 3.17 is
  64 KB-aligned and runs — bisect + ELF-header inspection verified; see
  README "Root cause" and alpinelinux/docker-alpine#342). The images are
  pinned to Alpine 3.17 (`php:8.3-fpm-alpine3.17`, `alpine:3.17`) for this
  reason. If you see 139 anyway, check in order:
  1. **You pulled an image built from an unpinned/newer base.** Re-pull
     `etzion/nextcloud-armv7:latest` (built from the pinned Dockerfile).
     Quick sanity check that the kernel itself is fine:
     ```bash
     $DC run --rm alpine:3.17 sh -c 'echo OK_317'   # must print OK_317
     $DC run --rm alpine:latest sh -c 'echo OK'     # expected: error 139
     ```
  2. **Wrong-architecture image.** Verify the pulled image is really 32-bit
     ARM:
     ```bash
     $DC image inspect etzion/nextcloud-armv7 --format '{{.Architecture}}'   # must print: arm
     ```
     If it prints `amd64`, rebuild with `--platform linux/arm/v7`.
  3. **Official MariaDB image.** `mariadb:latest` has no `linux/arm/v7`
     manifest and the `-alpine` variants are gone — on ARMv7 NAS it fails to
     pull or dies instantly with 139/no logs. Use `etzion/mariadb-armv7`.
  4. **Check what the kernel actually saw:**
     ```bash
     dmesg | grep -iE 'segfault|traps' | tail
     $DC inspect <container> --format '{{.State.ExitCode}} {{.State.Error}}'
     ```
* **Image won't start / "not page-aligned"** — you built the wrong arch or used
  a Debian base. Rebuild with `--platform linux/arm/v7` (see
  `build-and-push.sh`). Confirm with:
  ```bash
  $DC exec nc php -v            # should print a musl PHP, not a crash
  ```
* **Can't reach the setup wizard** — check logs:
  ```bash
  $DC logs nc
  ```
* **php-fpm not starting** — confirm the pool config and that `www-data` owns
  `/var/www/nextcloud`. Restart:
  ```bash
  $DC restart nc
  ```
* **Permission errors writing data** — the entrypoint `chown`s the data dir on
  startup; if a volume is owned by another user, fix the host dir ownership to
  match the container `www-data` (uid 33 here).
* **Slow on armv7** — the TS-231P3 is a modest CPU; keep the data volume on
  fast storage and don't over-size `memory_limit`.

## Updating

Rebuild with a newer NextCloud version and re-run. Stop, remove, and recreate
the container with the same `-v` data volume (your data survives; the image
change only replaces the app layers).

```bash
$DC pull etzion/nextcloud-armv7:latest
$DC stop nc && $DC rm nc
$DC run -d --name nc ... <same flags as before> ...
```

---

## Ubuntu 22.04 jammy variant (recommended going forward)

The `ubuntu_jammy` branch ships the same stack on `ubuntu:22.04` (jammy),
which was measured exhaustively clean for 32 KB-page kernels (732 base ELFs +
218/218 closure packages, 0 broken). Debian trixie was measured and rejected
(its base image itself ships broken ELFs — `find`, `xargs`, `libacl`, ...).
Images:

- `etzion/nextcloud-ubuntu-armv7` — NextCloud 35.0.3 + PHP 8.3-FPM + nginx
- `etzion/mariadb-ubuntu-armv7` — MariaDB 10.6

Deploy exactly like the Alpine variant above, with two fixes that apply to
any compose/run on these NAS:

- publish on **8080:80** (QNAP Web Server owns port 80);
- use `TZ=Asia/Jerusalem` (`Israel` is not a valid tzdata ID).

```bash
DC=/share/CACHEDEV1_DATA/.qpkg/container-station/bin/system-docker
$DC pull etzion/mariadb-ubuntu-armv7:latest
$DC pull etzion/nextcloud-ubuntu-armv7:latest
# then: docker-compose up -d using nextcloud-ubuntu/docker-compose.yml
```

Sanity check + phase diagnostics (the entrypoint prints a `[nc-entrypoint]`
marker per phase, so a failed start shows where it stopped):

```bash
$DC run --rm etzion/nextcloud-ubuntu-armv7:latest 2>&1 | head -20
```

Notes:

- The MariaDB container keeps root on `unix_socket` auth **in addition to**
  any `MARIADB_ROOT_PASSWORD`, so the healthcheck (`mariadb-admin ping`)
  works passwordless.
- Updating NextCloud: pull the newer image and recreate the container with the
  same data volume — the entrypoint detects the version diff and runs
  `occ upgrade` automatically on start.
- Security updates for nginx/PHP/MariaDB arrive via the weekly CI rebuild
  (`.github/workflows/build-ubuntu.yml`); just pull and recreate. Jammy
  standard security updates run until 04/2027 (Ubuntu Pro ESM to 2032).
