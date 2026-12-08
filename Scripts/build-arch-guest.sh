#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
state="${1:-$PWD/.runtime/archlinuxarm}"
mkdir -p "$state"
state="$(cd "$state" && pwd)"

builder=$(docker build --platform linux/arm64 --quiet -f Guest/ArchBuilder.Dockerfile Guest)
docker run --rm --platform linux/arm64 \
    --mount "type=bind,src=$PWD,dst=/project,readonly" \
    --mount "type=bind,src=$state,dst=/state" \
    "$builder" /bin/bash /project/Guest/arch-image.sh
