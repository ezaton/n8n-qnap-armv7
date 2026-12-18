#!/usr/bin/env bash
# Build the Ubuntu 22.04 jammy NextCloud armv7 image and push it.
#
# Unlike the Alpine variant there is NO base/app split: jammy installs PHP 8.3
# (ondrej PPA),
# nginx and the extensions as PREBUILT armhf packages (no QEMU compilation), so
# a single image builds in minutes. A rebuild re-runs apt and picks up the latest
# security-patched packages.
#
# Usage:
#   REG=etzion ./build-and-push.sh [NEXTCLOUD_VERSION]
#   e.g. REG=etzion ./build-and-push.sh 35.0.3
#
# CACHEBUST forces the apt layer to re-run even with a warm build cache.
set -euo pipefail

NC_VERSION="${1:-35.0.3}"
REG="${REG:-}"                      # Docker Hub user/org, e.g. etzion
CACHEBUST="${CACHEBUST:-$(date +%s)}"

if [ -z "${REG}" ]; then
  echo "REG is not set. Set it to your Docker Hub user, e.g."
  echo "  REG=etzion ./build-and-push.sh"
  echo "Without REG the image is only built locally (no push)."
fi

docker buildx inspect qnap-armv7 >/dev/null 2>&1 \
  || docker buildx create --name qnap-armv7 --driver docker-container
docker buildx use qnap-armv7
docker buildx inspect --bootstrap >/dev/null

BUILD_ARGS=( --platform linux/arm/v7 )
[ -n "${REG}" ] && BUILD_ARGS+=( --push )

FULL="${REG:+${REG}/}nextcloud-ubuntu-armv7:latest"
echo ">> Building ${FULL} (NextCloud ${NC_VERSION}, Ubuntu 22.04 jammy)"
docker buildx build "${BUILD_ARGS[@]}" \
  --build-arg NEXTCLOUD_VERSION="${NC_VERSION}" \
  --build-arg CACHEBUST="${CACHEBUST}" \
  -t "${FULL}" \
  -t "${REG:+${REG}/}nextcloud-ubuntu-armv7:${NC_VERSION}" \
  .

echo ">> Done."
if [ -n "${REG}" ]; then
  echo ">> Pull on the QNAP with:"
  echo "      system-docker pull ${REG}/nextcloud-ubuntu-armv7:latest"
fi