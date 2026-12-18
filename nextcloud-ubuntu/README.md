# NextCloud on Ubuntu 22.04 jammy (QNAP armv7, 32 KB pages)

Ubuntu 22.04 (jammy)-based NextCloud + MariaDB images for QNAP NAS devices
with ARMv7 CPUs and 32 KB kernel pages (TS-231P3 / AL314 class). This is the
**recommended base**, replacing the Alpine 3.17 build in `../nextcloud/`
(works but EOL/frozen) and the abandoned Debian trixie attempt on the
`debian_trixie` branch.

## Why ubuntu:22.04 — and why NOT Debian trixie

The original crash (`error 139`, SIGSEGV with no logs) was ELF segment
alignment: QNAP's 32 KB-page kernel can only load binaries whose PT_LOAD
segments are congruent mod 32 KB (`(p_offset - p_vaddr) % 32768 == 0`, the
same check glibc makes at runtime — it prints
`ELF load command address/offset not page-aligned` when it fails).

Exhaustive registry scans (every ELF in every package of the full apt
dependency closures, not a curated subset):

| Base | Measurement | Verdict |
|------|-------------|---------|
| Alpine <= 3.17 | 64 KB-aligned | works, but EOL/frozen |
| Alpine >= 3.18 | 4 KB-aligned | **error 139** |
| Debian bookworm / Ubuntu 24.04 | 4 KB-aligned | **error 139** |
| Debian trixie | base image itself: 6 broken ELFs (`find`, `xargs`, `libacl`, `libbsd`, `libdb-5.3`, `libgmp`); closures: 23/196 packages broken (`libacl1`→sed/php-fpm, `libargon2-1`→php, `libaio1t64`→mariadbd, `libreadline8t64`→client, `libgmp10`, gd chain) | **rejected** — no rescue in trixie-updates/security |
| **Ubuntu 22.04 jammy** | base image: 732 ELFs, **0 broken**; closures: **218/218 packages clean** (MariaDB 10.6, PHP 8.3 via ondrej PPA, nginx, curl); ondrej PPA signing key bundled in the repo (`ondrej-php.gpg`) so no keyserver/gnupg dependency at build time | **works — measured** |

**Runtime constraint beyond ELF alignment:** gosu (the previous privilege-drop
tool) is written in Go, and the Go runtime itself panics on this 32 KB-page
kernel (`panic: unaligned 64-bit atomic operation` during `syscall.Setgroups` —
second manifestation of the same kernel incompatibility that causes error 139).
The images therefore use **setpriv** from util-linux instead: a C binary,
`Essential` in the jammy base (no extra install), with equivalent semantics
(`--reuid` / `--regid` / `--init-groups`). Neither image ships any Go binary.

Why trixie failed despite `TRIXIE_OK`: the earlier check only measured a
curated subset (bash/ld/libc). Trixie mixes toolchains — packages rebuilt for
trixie (`+deb13uN`) are 64 KB-aligned, but carried-over older binaries are
4 KB-aligned, and the base image itself ships several of them. Jammy, by
contrast, is a frozen release with one uniform toolchain — every measured ELF
is 64 KB-aligned. This matches the community compatibility table
(laroy-sh/qnap-32k-containers, verified on QTS 5.2.9 / kernel 4.2.8:
ubuntu:22.04 works; bookworm+/trixie/Ubuntu 24.04 segfault; QNAP "will not
fix" the 32 KB pages).

What jammy gives us:

- **MariaDB 10.6** (1:10.6.7-2ubuntu1) and **nginx 1.18** as prebuilt armhf
  packages; **PHP 8.3** via the ondrej/php PPA (jammy's native PHP 8.1 is too
  old for NextCloud 35). All prebuilt → image builds in minutes, no QEMU
  compilation, no base/app split needed.
- Security updates: standard support until **April 2027**; Ubuntu Pro ESM
  until **April 2032** (free for <= 5 personal machines). Honest caveat: this
  buys time — it is not the multi-year LTS horizon trixie would have offered.

## Images

| Image | Contents |
|-------|----------|
| `etzion/nextcloud-ubuntu-armv7` | NextCloud 35.0.3 + PHP 8.3-FPM + nginx, tags `latest` / `35.0.3` / `35` |
| `etzion/mariadb-ubuntu-armv7` | MariaDB 10.6, tag `latest` |

There is **no existing jammy-based MariaDB armv7 image on Docker Hub** (the
official `library/mariadb` has no arm/v7 manifest), hence the custom build.

## Security rebuild mechanism (same scheme as the Alpine variant)

- `.github/workflows/build-ubuntu.yml` — builds and pushes both images on
  every push to `ubuntu_jammy`, on `workflow_dispatch`, and on a **weekly cron
  (`37 4 * * 1`)**. Each scheduled build runs with `--pull` and
  `--build-arg CACHEBUST=$(date +%s)`, forcing the `apt-get install` layer to
  re-resolve — so security updates for nginx/PHP/MariaDB land in the image
  automatically, with no version pins to maintain.
- `.github/workflows/check-updates-ubuntu.yml` — weekly NextCloud version
  bump (same-major only) committed to `Dockerfile`, which triggers the build.
- The entrypoint also runs `occ upgrade` on container start when the image
  ships newer NextCloud code than the installed instance.

Note: GitHub only fires `schedule` from the default branch — the weekly crons
activate once this branch is merged to `main`.

## Quick start on the QNAP

```bash
DC=/share/CACHEDEV1_DATA/.qpkg/container-station/bin/system-docker
mkdir -p /share/CACHEDEV1_DATA/nextcloud_data /share/CACHEDEV1_DATA/nextcloud-mariadb \
         /share/CACHEDEV1_DATA/nextcloud_config
$DC pull etzion/mariadb-ubuntu-armv7:latest
$DC pull etzion/nextcloud-ubuntu-armv7:latest
# then use docker-compose.yml in this directory (8080:80, TZ=Asia/Jerusalem)
```

Runtime specifics:

- **Port 8080**, not 80 — QNAP's built-in Web Server owns port 80.
- `TZ=Asia/Jerusalem` — `Israel` is not a valid tzdata ID.
- The MariaDB container keeps root on `unix_socket` auth **in addition to**
  any `MARIADB_ROOT_PASSWORD`, so the healthcheck (`mariadb-admin ping`)
  works passwordless.
- **Persist the config volume** (`/share/CACHEDEV1_DATA/nextcloud_config` →
  `/var/www/nextcloud/config`). `config.php` holds the DB credentials plus the
  instance passwordsalt/secret; losing it on a container recreate is not
  automatically recoverable. NextCloud's installer has no "already installed"
  guard, so the entrypoint detects a database that is already installed while
  `config.php` is missing and **fails loudly instead of reinstalling** (a
  reinstall would fail at admin creation and corrupt the config with fresh
  salts). Recovery then means restoring `config.php` into the volume, or
  wiping both the MariaDB and the data volume for a fresh install.
- Updating NextCloud: pull the newer image, recreate the container with the
  same data **and config** volumes — the entrypoint detects the version diff
  and runs `occ upgrade` automatically.

## Layout

```
nextcloud-ubuntu/
  Dockerfile           ubuntu:22.04 + ondrej PPA php8.3 + nginx + NextCloud (privdrop via setpriv)
  entrypoint.sh        dash; php-fpm8.3 + nginx; unattended install / occ upgrade
  nginx.conf           :80 site, fastcgi to 127.0.0.1:9000
  docker-compose.yml   NextCloud + MariaDB deploy reference
  build-and-push.sh    REG=etzion ./build-and-push.sh [NC_VERSION]
mariadb-ubuntu/
  Dockerfile           ubuntu:22.04 + mariadb-server-10.6
  entrypoint.sh        init, db/user bootstrap, multi-auth root, exec mariadbd
  build-and-push.sh    REG=etzion ./build-and-push.sh
```

## Manual build

```bash
cd nextcloud-ubuntu
REG=etzion ./build-and-push.sh          # or: CACHEBUST=$(date +%s) REG=etzion ...
cd ../mariadb-ubuntu
REG=etzion ./build-and-push.sh
```

Both use the `qnap-armv7` docker-container buildx builder with QEMU.