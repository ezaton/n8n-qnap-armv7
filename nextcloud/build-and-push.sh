#!/usr/bin/env bash
# Build the NextCloud armv7 image with buildx and push it to a registry.
#
# Usage:
#   ./build-and-push.sh [IMAGE_NAME] [TAG] [NEXTCLOUD_VERSION]
#   e.g.
#   ./build-and-push.sh nextcloud-armv7 latest 29
#
# Prerequisites (see README.md):
#   - Docker installed + your user in the 'docker' group
#   - buildx installed
#   - A builder that supports linux/arm/v7 (see below)
set -euo pipefail

IMAGE="${1:-nextcloud-armv7}"
TAG="${2:-latest}"
NC_VERSION="${3:-29}"
REG="${REG:-}"                      # set to your Docker Hub user/org, e.g. ezaton
if [ -z "${REG}" ]; then
  echo "REG is not set. Set it to your Docker Hub user, e.g."
  echo "  REG=ezaton ./build-and-push.sh"
  echo "Without REG the image is only built locally (no push)."
fi
FULL="${REG:+${REG}/}${IMAGE}:${TAG}"

echo ">> Building ${FULL} (NextCloud ${NC_VERSION}) for linux/arm/v7"

# Create a dedicated buildx builder using the docker-container driver.
# The buildkit container that this driver ships already contains qemu-user
# static binaries, so cross-compiling to arm/v7 from an x86_64 host works
# out of the box (no separate qemu-user-static install required).
docker buildx create --name qnap-armv7 --driver docker-container 2>/dev/null \
  || docker buildx rm qnap-armv7 2>/dev/null || true
docker buildx use qnap-armv7
docker buildx inspect --bootstrap >/dev/null

BUILD_ARGS=(
  --platform linux/arm/v7
  --build-arg NEXTCLOUD_VERSION="${NC_VERSION}"
)
[ -n "${REG}" ] && BUILD_ARGS+=( --push )

docker buildx build "${BUILD_ARGS[@]}" -t "${FULL}" .

echo ">> Done."
if [ -n "${REG}" ]; then
  echo ">> Pushed to ${FULL}"
  echo ">> Pull on the QNAP with:"
  echo "      system-docker pull ${REG}/${IMAGE}:${TAG}"
else
  echo ">> Built locally only. Push manually with:"
  echo "      docker buildx build --push --platform linux/arm/v7 -t ${FULL} ."
fi
