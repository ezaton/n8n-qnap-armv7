# syntax=docker/dockerfile:1
# =============================================================================
# NextCloud on Debian trixie (armv7 / armhf) — the future non-EOL base.
# -----------------------------------------------------------------------------
# WHY trixie (not Alpine 3.17):
#   * Alpine >= 3.18 binaries are linked 4 KB-aligned and SIGSEGV (error 139,
#     no logs) on the QNAP 32 KB-page kernel; Alpine <= 3.17 works but 3.17 is
#     EOL/frozen. Debian trixie core binaries are 64 KB-aligned (measured SAFE
#     on the NAS: `system-docker run --rm debian:trixie` -> TRIXIE_OK).
#   * Debian 13 (trixie) is supported until 2028-08 (+ LTS to 2030-06), so it
#     keeps receiving security updates for years.
#   * trixie ships PHP 8.4, nginx 1.26 and MariaDB 11.8 as PREBUILT armhf
#     packages — there is NO PHP compilation, so this image builds in minutes
#     (the Alpine base needed ~30 min of QEMU-compiled extensions).
#
# SECURITY UPDATES: this image is rebuilt periodically (weekly CI, see
#   .github/workflows/build-trixie.yml). Each rebuild runs `apt-get update &&
#   apt-get install`, which re-resolves the newest security-patched
#   PHP/nginx packages from the trixie repos. No version pins to maintain.
#   The CACHEBUST arg lets local/manual rebuilds force the apt layer to rerun.
#
# Build (context = nextcloud-debian/):
#   docker buildx build --platform linux/arm/v7 \
#     -t etzion/nextcloud-debian-armv7:latest .
# =============================================================================
FROM --platform=linux/arm/v7 debian:trixie

ARG NEXTCLOUD_VERSION=35.0.3
ARG NEXTCLOUD_URL="https://download.nextcloud.com/server/releases/nextcloud-${NEXTCLOUD_VERSION}.tar.bz2"
ARG TZ=UTC
ENV TZ=${TZ}
ENV DEBIAN_FRONTEND=noninteractive

# Bump this (or pass --build-arg CACHEBUST=$(date +%s)) to force the apt layer
# to re-run and pick up fresh security updates on rebuild.
ARG CACHEBUST=0

# ---- system + PHP 8.4 stack (prebuilt armhf packages; no compilation) -------
# gosu = privilege drop for `occ` (the Debian analog of Alpine's su-exec).
RUN echo "cachebust=${CACHEBUST}" \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
        nginx \
        gosu \
        php8.4-fpm php8.4-cli php8.4-common php8.4-opcache \
        php8.4-xml php8.4-mbstring php8.4-gd php8.4-intl \
        php8.4-zip php8.4-bcmath php8.4-curl php8.4-mysql \
        php8.4-sqlite3 php8.4-bz2 \
        bzip2 ca-certificates curl tzdata \
    && rm -rf /var/lib/apt/lists/*

# ---- PHP runtime tuning (fpm + cli) ----------------------------------------
# Upload/execution limits are PHP settings and live HERE (php.ini), NOT in
# nginx.conf. Applied to both the FPM (web) and CLI (occ) SAPIs.
RUN for ini in /etc/php/8.4/fpm/php.ini /etc/php/8.4/cli/php.ini; do \
        { \
          echo 'memory_limit=512M'; \
          echo 'upload_max_filesize=16G'; \
          echo 'post_max_size=16G'; \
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
RUN cat > /etc/php/8.4/fpm/php-fpm-nc.conf <<'EOF'
[global]
pid = /run/php-fpm8.4.pid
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
# Debian's nginx package ships mime.types + fastcgi_params; sanity-check them.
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