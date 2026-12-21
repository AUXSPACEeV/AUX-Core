#!/usr/bin/env bash
# Run export.sh inside the toolchain container (see Dockerfile), so the only
# thing needed on the host is docker or podman.
#
# Usage: ./export-docker.sh [export.sh options] <revision>
#   e.g. ./export-docker.sh --fast rev-03
#
# Env:
#   CONTAINER_RUNTIME  docker or podman (default: whichever is found first)
#   KICAD_IMAGE        base image, e.g. kicad/kicad:10.0.9-full
#   EXPORT_IMAGE       tag for the built image (default: aux-core-export)

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGE="${EXPORT_IMAGE:-aux-core-export}"

RUNTIME="${CONTAINER_RUNTIME:-}"
if [[ -z "$RUNTIME" ]]; then
    for r in docker podman; do
        command -v "$r" >/dev/null && { RUNTIME="$r"; break; }
    done
fi
[[ -n "$RUNTIME" ]] || { echo "Neither docker nor podman found in PATH" >&2; exit 1; }

# No build context needed: the Dockerfile copies nothing. Cached after the first run.
build_args=()
[[ -n "${KICAD_IMAGE:-}" ]] && build_args+=(--build-arg "KICAD_IMAGE=$KICAD_IMAGE")
"$RUNTIME" build -q "${build_args[@]}" -t "$IMAGE" - < "$REPO_ROOT/Dockerfile" >/dev/null

# Write the output as the calling user, not the image's uid.
if "$RUNTIME" --version 2>/dev/null | grep -qi podman; then
    user_args=(--userns=keep-id)
else
    user_args=(--user "$(id -u):$(id -g)")
fi

# Same timezone as the host for the date in export-info.txt.
tz_args=()
[[ -e /etc/localtime ]] && tz_args+=(-v /etc/localtime:/etc/localtime:ro)

tty_args=()
[[ -t 1 ]] && tty_args+=(-t)

exec "$RUNTIME" run --rm "${tty_args[@]}" "${user_args[@]}" "${tz_args[@]}" \
    -v "$REPO_ROOT:/repo:z" \
    "$IMAGE" "$@"
