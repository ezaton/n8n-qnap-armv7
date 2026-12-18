#!/usr/bin/env bash
# Build the NextCloud armv7 images (two layers) and push them.
#
#   1) nextcloud-base-armv7 : php:8.3-fpm-alpine3.17 + extensions + nginx
#      (slow: ~30 min under QEMU; rebuild only when PHP/Alpine changes)
#   2) nextcloud-armv7      : FROM base + NextCloud tarball (minutes)
#
# Usage:
#   REG=etzion ./build-and-push.sh [NEXTCLOUD_VERSION]
#   e.g. REG=etzion ./build-and-push.sh 35.0.3
#
# Flags:
#   SKIP_BASE=1   skip rebuilding/pushing the base image (default when the
#                 base tag already exists — set FORCE_BASE=1 to rebuild)
set -euo pipefail

NC_VERSION="${1:-35.0.3}"
REG="${REG:-}"                      # Docker Hub user/org, e.g. etzion
SKIP_BASE="${SKIP_BASE:-1}"
FORCE_BASE="${FORCE_BASE:-0}"

BASE_IMAGE="nextcloud-base-armv7"

if [ -z "${REG}" ]; then
  echo "REG is not set. Set it to your Docker Hub user, e.g."
  echo "  REG=etzion ./build-and-push.sh"
  echo "Without REG the images are only built locally (no push)."
fi

docker buildx inspect qnap-armv7 >/dev/null 2>&1 \
  || docker buildx create --name qnap-armv7 --driver docker-container
docker buildx use qnap-armv7
docker buildx inspect --bootstrap >/dev/null

BUILD_ARGS=( --platform linux/arm/v7 )
[ -n "${REG}" ] && BUILD_ARGS+=( --push )

# ---- 1) base image ----------------------------------------------------------
FULL_BASE="${REG:+${REG}/}${BASE_IMAGE}:latest"
if [ "${FORCE_BASE}" = "1" ] || [ "${SKIP_BASE}" != "1" ]; then
  echo ">> Building ${FULL_BASE} (slow: PHP extensions under QEMU)"
  docker buildx build "${BUILD_ARGS[@]}" \
    -f base/Dockerfile \
    -t "${FULL_BASE}" .
else
  echo ">> Skipping base build (SKIP_BASE=1; FORCE_BASE=1 to rebuild)"
fi

# ---- 2) app image -----------------------------------------------------------
FULL_APP="${REG:+${REG}/}nextcloud-armv7:latest"
echo ">> Building ${FULL_APP} (NextCloud ${NC_VERSION})"
docker buildx build "${BUILD_ARGS[@]}" \
  --build-arg BASE_IMAGE="${FULL_BASE:-docker.io/etzion/${BASE_IMAGE}:latest}" \
  --build-arg NEXTCLOUD_VERSION="${NC_VERSION}" \
  -t "${FULL_APP}" \
  -t "${REG:+${REG}/}nextcloud-armv7:${NC_VERSION}" \
  .

echo ">> Done."
if [ -n "${REG}" ]; then
  echo ">> Pull on the QNAP with:"
  echo "      system-docker pull ${REG}/nextcloud-armv7:latest"
fi