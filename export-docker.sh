#!/usr/bin/env bash
# Run export.sh inside a container (see Dockerfile), so the only thing needed
# on the host is docker or podman. Takes the same arguments as export.sh.
#
# Usage: ./export-docker.sh [export.sh options] <revision>
#   e.g. ./export-docker.sh --fast rev-03
#
# The KiCad version is taken from the board file (generator_version), so the
# export runs with the KiCad release the project is saved with. Pin an exact
# image with KICAD_IMAGE in export.conf or the environment.
#
# Env:
#   CONTAINER_RUNTIME  docker or podman (default: whichever is found first)
#   KICAD_IMAGE        base image, e.g. kicad/kicad:10.0.9-full
#
# Only the repository is visible in the container: libraries and 3D models
# must live inside it (or be embedded in the board), not next to it.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

RUNTIME="${CONTAINER_RUNTIME:-}"
if [[ -z "$RUNTIME" ]]; then
    for r in docker podman; do
        command -v "$r" >/dev/null && { RUNTIME="$r"; break; }
    done
fi
[[ -n "$RUNTIME" ]] || { echo "Neither docker nor podman found in PATH" >&2; exit 1; }

# The environment wins over export.conf.
if [[ -z "${KICAD_IMAGE:-}" ]]; then
    KICAD_IMAGE="$(
        KICAD_IMAGE=""
        # shellcheck source=/dev/null
        [[ -f "$REPO_ROOT/export.conf" ]] && source "$REPO_ROOT/export.conf"
        echo "$KICAD_IMAGE"
    )"
fi
if [[ -z "$KICAD_IMAGE" ]]; then
    # Finds the project the same way the export will (and with the same --project).
    KICAD_VERSION="$("$REPO_ROOT/export.sh" --print-kicad-version "$@")"
    # The -full images include KiCad's 3D model library.
    KICAD_IMAGE="kicad/kicad:$KICAD_VERSION-full"
fi

# One local image per KiCad image, e.g. kicad-export:kicad-kicad-10.0-full
IMAGE="kicad-export:$(echo "$KICAD_IMAGE" | tr -c 'A-Za-z0-9_.\n-' '-')"
echo "Using $KICAD_IMAGE"

# No build context needed: the Dockerfile copies nothing. Cached after the first run.
"$RUNTIME" build -q --build-arg "KICAD_IMAGE=$KICAD_IMAGE" -t "$IMAGE" \
    - < "$REPO_ROOT/Dockerfile" >/dev/null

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
