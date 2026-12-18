# syntax=docker/dockerfile:1
# =============================================================================
# NextCloud on Ubuntu 22.04 "jammy" (armv7 / armhf) — the measured-safe base.
# -----------------------------------------------------------------------------
# WHY ubuntu:22.04 (not Alpine 3.17, not Debian trixie):
#   * QNAP kernels here run with 32 KB page sizes; any ELF whose PT_LOAD
#     segments are not congruent mod 32 KB SIGSEGVs at load (error 139).
#   * Alpine >= 3.18 and Debian bookworm/trixie userland ship 4 KB-aligned
#     binaries. Measured exhaustively: debian:trixie's own base image contains
#     6 broken ELFs (find, xargs, libacl, libbsd, libdb, libgmp) and 23/196
#     packages in the NextCloud/MariaDB dependency closures are broken
#     (libacl1 -> sed/php-fpm, libargon2-1 -> php, libaio1t64 -> mariadbd...).
#     trixie is therefore REJECTED.
#   * ubuntu:22.04 is a frozen release with one uniform toolchain: measured
#     732 ELFs in the base image and 218/218 packages across the full MariaDB
#     10.6 + PHP 8.3 + nginx closures are 64 KB-aligned (0 broken).
#     It matches the community compatibility table (laroy-sh/qnap-32k-containers:
#     ubuntu:22.04 = works on QTS 5.2.9 / kernel 4.2.8).
#   * jammy security updates: standard support until 2027-04, Ubuntu Pro ESM
#     until 2032 (free for <= 5 machines). Better than EOL Alpine 3.17.
#
# PHP 8.3 comes from the ondrej/php PPA (jammy's native PHP is 8.1, too old for
# NextCloud 35). The PPA signing key is bundled as a pre-dearmored binary
# keyring (nextcloud-ubuntu/ondrej-php.gpg) — no keyserver fetch, no gnupg.
#
# SECURITY UPDATES: rebuilt periodically (weekly CI, see
#   .github/workflows/build-ubuntu.yml). Each rebuild runs `apt-get update &&
#   apt-get install`, re-resolving the newest security-patched packages from
#   the jammy repos + PPA. No version pins. The CACHEBUST arg forces the apt
#   layer to re-run on local/manual rebuilds.
#
# Build (context = nextcloud-ubuntu/):
#   docker buildx build --platform linux/arm/v7 \
#     -t etzion/nextcloud-ubuntu-armv7:latest .
# =============================================================================
FROM --platform=linux/arm/v7 ubuntu:22.04

ARG NEXTCLOUD_VERSION=35.0.3
ARG NEXTCLOUD_URL="https://download.nextcloud.com/server/releases/nextcloud-${NEXTCLOUD_VERSION}.tar.bz2"
ARG TZ=UTC
ENV TZ=${TZ}
ENV DEBIAN_FRONTEND=noninteractive

# Bump this (or pass --build-arg CACHEBUST=$(date +%s)) to force the apt layer
# to re-run and pick up fresh security updates on rebuild.
ARG CACHEBUST=0

# ---- ondrej PPA (PHP 8.3 for jammy) ----------------------------------------
# The PPA signing key is BUNDLED (dearmored binary keyring, fingerprint
# B8DC7E53946656EFBCE4C1DD71DAEAAB4AD4CAB6, "Launchpad PPA for Ondrej Surý"),
# so the build needs no keyserver fetch and no gnupg — deterministic and
# network-independent. The PPA's InRelease also carries an older second
# signature (key 14AA40EC...); apt tolerates that as long as one signature
# verifies (apt's own integration tests confirm this behavior).
#
# WHY http:// (not https://) FOR THE PPA — measured 2026-12-18:
#   ppa.launchpad.net's TLS certificate (all three Canonical nodes,
#   185.125.189.186/187/188) only covers the SAN "private-ppa.launchpad.net"
#   (Let's Encrypt, issued 2026-11-23 — around when the PPA was marked
#   deprecated). Every https client gets a HOSTNAME MISMATCH, and apt treats
#   that as a WARNING ("Some index files failed to download ... ignored") and
#   EXITS 0 — silently skipping the PPA index. That is exactly why the CI
#   build failed with "Unable to locate package php8.3-*". http:// works and
#   is safe here: apt verifies the InRelease signature (bundled key) and all
#   .deb hashes against it, so transport tampering cannot slip anything in.
COPY ondrej-php.gpg /usr/share/keyrings/ondrej-php.gpg
RUN echo "deb [signed-by=/usr/share/keyrings/ondrej-php.gpg] http://ppa.launchpad.net/ondrej/php/ubuntu/ jammy main" \
        > /etc/apt/sources.list.d/ondrej-php.list

# ---- base tools -------------------------------------------------------------
RUN echo "[docker] cachebust=${CACHEBUST}" \
    && echo "[docker] apt update (base)..." \
    && apt-get update \
    && echo "[docker] install base tools..." \
    && apt-get install -y --no-install-recommends \
        ca-certificates curl \
    && rm -rf /var/lib/apt/lists/*

# ---- system + PHP 8.3 stack (prebuilt armhf packages; no compilation) -------
# Privilege drop for `occ` uses setpriv from util-linux — already Essential in
# the base image (C binary). gosu is deliberately NOT installed: it is written
# in Go and the Go runtime panics on this NAS's 32 KB-page kernel
# ("panic: unaligned 64-bit atomic operation" in syscall.Setgroups).
RUN echo "[docker] apt update (jammy + PPA)..." \
    && apt-get update \
    && echo "[docker] verifying PPA index loaded..." \
    && if ! ls /var/lib/apt/lists/*launchpad*Packages* >/dev/null 2>&1; then \
         echo "[docker] FATAL: ondrej PPA index missing after apt-get update"; \
         ls -la /var/lib/apt/lists/; \
         exit 1; \
       fi \
    && apt-cache policy php8.3-curl | head -n 3 \
    && echo "[docker] install nginx + php8.3 stack..." \
    && apt-get install -y --no-install-recommends \
        nginx \
        php8.3-fpm php8.3-cli php8.3-common php8.3-opcache \
        php8.3-xml php8.3-mbstring php8.3-gd php8.3-intl \
        php8.3-zip php8.3-bcmath php8.3-curl php8.3-mysql \
        php8.3-sqlite3 php8.3-bz2 \
        bzip2 tzdata \
    && echo "[docker] php stack installed: $(php8.3 -v 2>&1 | head -n1)" \
    && rm -rf /var/lib/apt/lists/*

# ---- PHP runtime tuning (fpm + cli) ----------------------------------------
# Upload/execution limits are PHP settings and live HERE (php.ini), NOT in
# nginx.conf. Applied to both the FPM (web) and CLI (occ) SAPIs.
# NOTE: sizes must stay under 2 GB — this is a 32-bit PHP build, so values
# above PHP_INT_MAX (2147483647 bytes) overflow and PHP warns
# "Invalid quantity ... value is out of range" (e.g. the old 16G).
RUN for ini in /etc/php/8.3/fpm/php.ini /etc/php/8.3/cli/php.ini; do \
        { \
          echo 'memory_limit=512M'; \
          echo 'upload_max_filesize=1024M'; \
          echo 'post_max_size=1024M'; \
          echo 'max_execution_time=600'; \
          echo 'max_input_time=600'; \
          echo 'expose_php=Off'; \
          echo 'cgi.fix_pathinfo=0'; \
          echo 'date.timezone=UTC'; \
          echo 'opcache.enable=1'; \
          echo 'opcache.memory_consumption=128'; \
          echo 'opcache.interned_strings_buffer=16'; \
          echo 'opcache.max_accelerated_files=10000'; \
        } >> "$ini"; \
    done

# ---- php-fpm pool: listen on localhost:9000 (TCP) --------------------------
# The packaged default pool listens on a Unix socket; our nginx proxies to
# 127.0.0.1:9000, so we ship our own complete config and point php-fpm at it.
RUN cat > /etc/php/8.3/fpm/php-fpm-nc.conf <<'EOF'
[global]
pid = /run/php-fpm8.3.pid
error_log = /var/log/php-fpm-error.log

[www]
listen = 127.0.0.1:9000
user = www-data
group = www-data
pm = dynamic
pm.max_children = 50
pm.start_servers = 5
pm.min_spare_servers = 5
pm.max_spare_servers = 35
pm.max_requests = 500
rlimit_files = 32768
catch_workers_output = yes
EOF

# ---- nginx -----------------------------------------------------------------
COPY nginx.conf /etc/nginx/nginx.conf
# The nginx package ships mime.types + fastcgi_params; sanity-check them.
RUN test -f /etc/nginx/mime.types && test -f /etc/nginx/fastcgi_params

# ---- NextCloud application -------------------------------------------------
RUN mkdir -p /var/www/nextcloud
# Download the release tarball for the selected version (override with
# --build-arg NEXTCLOUD_VERSION=x.y.z). bzip2 (installed above) is needed for
# the .tar.bz2 extraction.
RUN curl -fL "${NEXTCLOUD_URL}" -o /tmp/nc.tar.bz2 && \
    tar -xjf /tmp/nc.tar.bz2 -C /var/www/nextcloud --strip-components=1 && \
    rm -f /tmp/nc.tar.bz2

# run as www-data with a persistent data volume
RUN mkdir -p /var/www/nextcloud/data ; \
    chown -R www-data:www-data /var/www/nextcloud
WORKDIR /var/www/nextcloud

# ---- entrypoint -------------------------------------------------------------
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

EXPOSE 80

ENTRYPOINT ["/entrypoint.sh"]
CMD ["nginx", "-g", "daemon off;"]