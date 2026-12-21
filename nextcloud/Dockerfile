# =============================================================================
# NextCloud for QNAP armv7 NAS (32 KB kernel page size)
# -----------------------------------------------------------------------------
# Thin layer on top of nextcloud-base-armv7 (base/Dockerfile: Alpine 3.17 +
# PHP 8.3 + extensions + nginx, ~30 min to build under QEMU). This Dockerfile
# only downloads the NextCloud tarball, so a version bump rebuild takes
# minutes. Rebuild the base ONLY when the PHP/Alpine base changes.
#
# ⚠️ PINNED TO alpine 3.17 via the base image: on the tested QNAP, binaries
# from Alpine >= 3.18 segfault instantly (error 139, no logs). See
# README.md "Alpine version ceiling" before touching the base.
# =============================================================================
ARG BASE_IMAGE=docker.io/etzion/nextcloud-base-armv7:latest
FROM ${BASE_IMAGE}

# ---- build-time arguments ---------------------------------------------------
ARG NEXTCLOUD_VERSION=35.0.4
ARG NEXTCLOUD_URL="https://download.nextcloud.com/server/releases/nextcloud-${NEXTCLOUD_VERSION}.tar.bz2"
ARG TZ=UTC
ENV TZ=${TZ}

# ---- NextCloud application --------------------------------------------------
RUN mkdir -p /var/www/nextcloud

# Download the release tarball for the selected version.
# To pin/override, pass: --build-arg NEXTCLOUD_VERSION=35.0.3
RUN curl -fL "${NEXTCLOUD_URL}" -o /tmp/nc.tar.gz && \
    tar -xjf /tmp/nc.tar.gz -C /var/www/nextcloud --strip-components=1 && \
    rm -f /tmp/nc.tar.gz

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