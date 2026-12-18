# qnap-nextcloud

A NextCloud Docker image that actually **runs on QNAP NAS** with the Annapurna
Labs AL314 (armv7) SoC — i.e. the **TS-231P3** and similar (TS-431P3, etc.).

The stock `nextcloud` image on Docker Hub is Debian/glibc based and will **not**
start on these NAS: its `libc.so.6` is 4 KB aligned and the kernel refuses to
load it:

```
sh: error while loading shared libraries: libc.so.6:
    ELF load command address/offset not page-aligned
```

This repo builds NextCloud on **Alpine/musl**, which the 32 KB-page kernel loads
fine. The image is cross-compiled for **`linux/arm/v7`** on a normal x86_64
machine with Docker **buildx** and then pulled onto the QNAP.

---

## Why Alpine (and not "patch glibc")

The QNAP kernel was compiled with a **32 KB page size**. The Linux ELF loader
requires each `PT_LOAD` segment's `p_vaddr`/`p_offset` to be aligned to the page
size. Debian/glibc armhf libraries are aligned to 4 KB, so the loader rejects
them. Alpine/musl libraries are built so they load on this kernel, so an Alpine
base sidesteps the whole problem without having to rebuild glibc.

This is the same approach used by the community
[`jauciu/n8n-qnap-armv7`](https://github.com/jauciu/n8n-qnap-armv7) images
(32 KB–compatible armv7 builds).

**Verified on the TS-231P3:**

```
$ system-docker run --rm alpine:3.16 sh -c 'echo ALPINE_WORKS_OK'
ALPINE_WORKS_OK
$ system-docker run --rm debian:bookworm-slim sh -c 'ls /'
sh: error while loading shared libraries: libc.so.6:
    ELF load command address/offset not page-aligned
```

### ⚠️ Alpine version ceiling: 3.17

Not every Alpine release works on the NAS. A version bisect on the tested
QNAP (`alpine:3.16` … `alpine:3.25.1`) found:

| Alpine version | Result on QNAP |
|---|---|
| 3.16, 3.17 | ✅ runs |
| **3.18 and newer** | ❌ **error 139 (SIGSEGV), no logs** |

So both Dockerfiles here are **pinned to Alpine 3.17**
(`php:8.3-fpm-alpine3.17` / `alpine:3.17`). Do not bump to `alpine:latest`
or unpinned `php:*-alpine` tags without re-testing on the NAS:

```bash
# Re-run the bisect after any base bump:
for v in 3.16 3.17 3.18 3.19 3.20 3.21; do
  system-docker run --rm alpine:$v sh -c "echo OK_$v" >/dev/null 2>&1 \
    && echo "PASS $v" || echo "FAIL $v"
done
```

#### Root cause (confirmed): ELF segment alignment vs 32 KB kernel pages

QNAP builds the kernel for its 32-bit ARM models (AL314 / Cortex-A15,
kernel 4.2.8) with a **32 KB page size** (to support >16 TB volumes on a
32-bit system). ELF binaries declare `PT_LOAD` segment alignment, and the
kernel maps segments at kernel-page granularity — so binaries aligned only
to 4 KB crash at load. With musl this is a silent SIGSEGV (139, empty
logs); with glibc it is the explicit `ELF load command ... not page-aligned`
error.

Measured directly from the Docker Hub armv7 layers (`busybox` program
headers):

| Image | `PT_LOAD` alignment | On a 32 KB kernel |
|---|---|---|
| `alpine:3.17` | `0x10000` (64 KB) | ✅ runs |
| `alpine:3.18` … `3.21+` | `0x1000` (4 KB) | ❌ SIGSEGV |

Alpine's build toolchain switched to 4 KB-aligned armv7 binaries in 3.18,
so the *entire* userland (even `/bin/sh`) is affected. This is a known,
open issue — [alpinelinux/docker-alpine#342](https://github.com/alpinelinux/docker-alpine/issues/342)
— and matches the community compatibility table: Alpine ≤ 3.17, Debian
bullseye, Ubuntu 22.04 and static binaries work; Alpine ≥ 3.18, Debian
bookworm, Ubuntu 24.04 all exit 139.

The real constraint is therefore **"binaries must be aligned ≥ 32 KB"**,
not the Alpine version per se. Anything we build ourselves can satisfy it
with `LDFLAGS=-Wl,-z,max-page-size=32768` (the same trick used for n8n's
native modules); prebuilt apk packages from ≥ 3.18 cannot, without
rebuilding them.

Trade-off: Alpine 3.17 is EOL upstream, so base-level security updates stop
there. The app itself (NextCloud) is still updated via the version
build-arg, and php-fpm is bound to `127.0.0.1` (not externally reachable).
If QNAP ever fixes the kernel page size in a future QTS, the ceiling
disappears — re-run the bisect above.

### Choosing a future base OS (not EOL, security updates for years)

The 3.17 pin works but is EOL. Any replacement base must ship binaries
aligned ≥ 32 KB (root cause above). Measured from the actual armhf image
layers and `.deb` packages (PT_LOAD alignment of bash / glibc / loader):

| Base | Alignment | Verdict | Security support |
|---|---|---|---|
| Alpine ≤ 3.17 | 64 KB | ✅ runs | ❌ EOL |
| Alpine ≥ 3.18 | 4 KB (loader broken) | ❌ error 139 | supported |
| Debian bookworm (12) | 4 KB | ❌ breaks | until 06/2028 |
| Ubuntu 24.04 | 4 KB | ❌ breaks | until 2029 |
| Debian bullseye (11) | 64 KB | ✅ runs | ❌ EOL 03/2026 |
| Debian trixie (13) | mixed | ❌ **rejected** — full scan found 6 broken ELFs in the base image itself (find, xargs, libacl, libbsd, libdb, libgmp) and 23/196 broken packages in the NextCloud/MariaDB closures (libacl1, libargon2-1, libaio1t64, libreadline8t64, libgmp10, …); no rescue in trixie-updates/security | full until 08/2028, LTS until 06/2030 |
| **Ubuntu 22.04 (jammy)** | **64 KB, uniform** | ✅ **selected** — exhaustive scan: 732 base-image ELFs + 218/218 closure packages (MariaDB 10.6, PHP 8.3 ondrej PPA, nginx, gosu) all clean; matches community table (verified on real NAS) | standard until 04/2027; ESM until 04/2032 via Ubuntu Pro (free for ≤ 5 personal machines) |

Correction note: an earlier measurement declared trixie a candidate, but it
only covered a curated subset (bash / glibc / loader). An exhaustive scan of
every ELF in every package of the full apt dependency closures showed trixie
mixes toolchains — packages rebuilt for trixie (`+deb13uN`) are 64 KB-aligned,
but carried-over older binaries are 4 KB-aligned. Trixie is therefore rejected
despite its attractive support horizon.

The selected base lives on the `ubuntu_jammy` branch (`nextcloud-ubuntu/` and
`mariadb-ubuntu/`): MariaDB 10.6, nginx 1.18 and PHP 8.3 via the ondrej PPA,
all prebuilt armhf packages, all measured 64 KB-aligned.

---

## What you need to install (on the machine that BUILDS the image)

Build happens on an x86_64 PC with Docker. You need:

* **Docker Engine** (provides the `docker` daemon + CLI)
* **docker-buildx** (cross-arch builds)
* **docker-compose-plugin** (optional; only if you use `docker compose`)
* **qemu-user-static** (only if you use the plain `docker` build driver)

### Ubuntu / Debian — as sudo

```bash
sudo apt-get update
sudo apt-get install -y docker-ce docker-ce-cli containerd.io \
                        docker-buildx docker-compose-plugin
```

Then add your user to the `docker` group and restart the daemon:

```bash
sudo usermod -aG docker "$USER"
sudo systemctl restart docker
newgrp docker          # or log out / back in
```

Verify:

```bash
docker version
docker buildx version
docker buildx create --name b1 --driver docker-container --use
docker buildx inspect --bootstrap   # should print a builder with arm support
```

### Cross-arch (arm/v7) — do you need qemu?

`buildx` has two relevant drivers:

| Driver | Cross-arch arm/v7 | qemu needed? |
|--------|-------------------|--------------|
| `docker-container` (recommended) | ✅ works out of the box | **No** — the buildkit container ships its own qemu-user static binaries |
| `docker` (default) | works, but slower | **Yes** — `sudo apt-get install -y qemu-user-static` |

**Recommendation:** use the `docker-container` driver (see
`build-and-push.sh`); it needs no qemu install.

### macOS / Windows

Docker Desktop ships buildx with built-in qemu, so:

```bash
# no apt needed — just install Docker Desktop, then:
docker buildx create --name b1 --driver docker-container --use
```

---

## Build + push

The image is split into two layers so version bumps are cheap:

| Image | Contents | Changes when | Build time (QEMU) |
| --- | --- | --- | --- |
| `nextcloud-base-armv7` (`base/Dockerfile`) | Alpine 3.17 + PHP 8.3 + compiled extensions + nginx + fpm config | PHP/Alpine base changes | ~30 min |
| `nextcloud-armv7` (`Dockerfile`) | `FROM base` + NextCloud tarball + entrypoint | every NextCloud release | minutes |

Set your Docker Hub (or other registry) user, then:

```bash
chmod +x build-and-push.sh
REG=etzion ./build-and-push.sh 35.0.3        # base skipped by default
```

Force a base rebuild (only when you intentionally touch the PHP/Alpine base):

```bash
FORCE_BASE=1 REG=etzion ./build-and-push.sh 35.0.3
```

CI uses a registry build cache (`nextcloud-base-armv7:buildcache`) so the base
layer is reused across runs — the 30-minute extension compilation happens once,
not on every push.

### Staying up to date automatically

* `check-updates.yml` runs weekly (and on manual dispatch). It asks the GitHub
  API for the latest `nextcloud/server` release; a same-major bump (e.g.
  35.0.3 → 35.0.4) is committed automatically, which triggers the armv7 build
  of the thin app layer only. Major bumps (35 → 36) are only reported, never
  auto-applied.
* The Alpine base is **never** auto-bumped — Alpine ≥ 3.18 segfaults on the
  tested QNAP kernel (see the ceiling section above).
* On the NAS: pull the new tag and recreate the container; your data volume
  survives. NextCloud runs `occ upgrade` automatically when the code version
  is newer than the database version (handled in `entrypoint.sh`).

You can also build via compose:

```bash
docker compose build --platform linux/arm/v7
docker compose push
```
## CI (GitHub Actions)

Pushing to Docker Hub needs a Docker Hub username + PAT. Add two
**repository secrets** to the fork (Settings -> Secrets and variables ->
Actions):

| Secret | Value |
| --- | --- |
| `DOCKER_HUB_USERNAME` | your Docker Hub username |
| `DOCKER_HUB_TOKEN` | a Docker Hub PAT with write scope (`dckr_pat_...`) |

The `build-armv7` workflow (`build-armv7.yml`) runs on every push to `main`
and on manual dispatch. It builds `linux/arm/v7` under QEMU and pushes:

* `docker.io/<DOCKER_HUB_USERNAME>/nextcloud-armv7:latest` and `:35.0.3`
* `docker.io/<DOCKER_HUB_USERNAME>/n8n-armv7:latest`
* `docker.io/<DOCKER_HUB_USERNAME>/mariadb-armv7:latest`

Then pull on the QNAP:

```bash
/share/CACHEDEV1_DATA/.qpkg/container-station/bin/system-docker pull \
      docker.io/<DOCKER_HUB_USERNAME>/nextcloud-armv7:latest
```

---

## Run on the QNAP

The QNAP's Container Station gives you two daemons. The one used by
Container Station is `system-docker` (bridge `docker0`, 10.0.5.0/24). Its
client is:

```
/share/CACHEDEV1_DATA/.qpkg/container-station/bin/system-docker
```

Pull and run (using SQLite as the default DB — no extra container needed):

```bash
DC=/share/CACHEDEV1_DATA/.qpkg/container-station/bin/system-docker
$DC pull etzion/nextcloud-armv7:latest
$DC run -d --name nc \
  -p 8080:80 \
  -v /share/CACHEDEV1_DATA/nextcloud_data:/var/www/nextcloud/data \
  -e NEXTCLOUD_ADMIN_USER=admin \
  -e NEXTCLOUD_ADMIN_PASSWORD=changeme \
  -e NEXTCLOUD_TRUSTED_DOMAINS=192.168.0.12:8080,nc.home.local \
  etzion/nextcloud-armv7:latest
```

Open `http://192.168.0.12:8080` and finish setup in the browser (or skip the
admin-env vars above and use the setup wizard).

See **[`qnap-deploy.md`](./qnap-deploy.md)** for the MariaDB backend, HTTPS,
cron/worker tuning, and troubleshooting.

---

## Layout

| File | Purpose |
|------|---------|
| `Dockerfile` | Alpine/musl NextCloud (PHP 8.3 fpm + nginx), armv7 |
| `nginx.conf` | nginx vhost talking to php-fpm @ 127.0.0.1:9000 |
| `entrypoint.sh` | perms + optional unattended install, starts php-fpm + nginx |
| `build-and-push.sh` | buildx build+push for `linux/arm/v7` |
| `docker-compose.yml` | build/pull reference (build helper) |
| `qnap-deploy.md` | QNAP deployment details & troubleshooting |

---

## Notes / caveats

* This is a **from-scratch Alpine build**, not the official Debian image. A few
  enterprise apps or PHP extensions may behave differently under musl than
  glibc. Core NextCloud (files, web, mobile sync) works; report any musl
  issue and we'll patch the Dockerfile.
* Default DB is **SQLite** (single-user friendly). For multi-user deployments,
  use MariaDB — see `qnap-deploy.md`.
* `max_execution_time`/`upload_max_filesize` are set to large values; tune to
  your NAS's RAM.
