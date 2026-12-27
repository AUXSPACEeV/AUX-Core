#!/usr/bin/env bash
# Generate the manufacturing data for one board revision with kicad-cli.
#
# Usage: ./export.sh [options] <revision>
#   e.g. ./export.sh rev-03
#   (or ./export-docker.sh with the same arguments, if KiCad isn't installed)
#
# Works for any repository made from the AUXSPACE stack template; the KiCad
# project and the export folder are found automatically (see "Project" below).
# Per-project settings go in export.conf next to this script.
#
# Output: <export dir>/<revision>/
#   <project>.pdf                     schematic
#   <project>_{front,back,iso}.png    3D renders, transparent background
#   <project>.step                    3D model
#   <project>-fab.zip                 Gerbers + drill files for the fab house
#   Layers/Gerber/                    Gerbers, job file, drill files + drill map
#   Layers/PDF/                       one PDF per layer
#   Assembly/                         BOM + pick & place (front/back)
#   Reports/                          ERC + DRC reports
#   export-info.txt                   git commit / KiCad version the export came from
#
# The project is copied to a temp dir and its zones are refilled there before
# anything is exported, so a stale zone fill in the committed board can't end
# up in the Gerbers. The working tree is never modified.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
    cat <<EOF
Usage: $(basename "$0") [options] <revision>

Options:
  -p, --project FILE   KiCad project (.kicad_pro) to export, if not found
                       automatically
  -f, --force          Delete and regenerate <revision> if it already exists
  -i, --ignore-errors  Export even if ERC/DRC report errors
  -q, --fast           Basic-quality renders (much faster than ray tracing)
  -h, --help           Show this help

Settings: $REPO_ROOT/export.conf (optional)
EOF
}

# ── Settings (export.conf overrides these) ───────────────────────────────────
PROJECT_FILE=""      # .kicad_pro, relative to the repo root; empty = auto-detect
EXPORT_DIR=""        # relative to the repo root; empty = the <n>_Export* folder
FAB_LAYERS=""        # empty = all copper layers + paste, silkscreen, mask, edge cuts
BOM_FIELDS=""        # empty = the columns set up in KiCad's BOM dialog
BOM_LABELS=""
BOM_GROUP_BY=""
STEP_NAME=""         # empty = <project>.step
RENDER_SIZE=2048     # final square render size in px
RENDER_MARGIN=3      # empty border around the board, % of the image per side
RENDER_ZOOM=0.9      # front/back renders; lower it if a render is clipped
RENDER_ISO_ZOOM=0.75 # isometric render
# KICAD_IMAGE is read by export-docker.sh only.

if [[ -f "$REPO_ROOT/export.conf" ]]; then
    # shellcheck source=/dev/null
    source "$REPO_ROOT/export.conf"
fi

# ── Arguments ────────────────────────────────────────────────────────────────
FORCE=0
IGNORE_ERRORS=0
RENDER_QUALITY=user
REVISION=""
SHOW_HELP=0
PRINT=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        -p|--project)
            [[ $# -ge 2 ]] || { echo "$1 needs a file" >&2; exit 2; }
            PROJECT_FILE="$2"; shift ;;
        --project=*)        PROJECT_FILE="${1#*=}" ;;
        -f|--force)         FORCE=1 ;;
        -i|--ignore-errors) IGNORE_ERRORS=1 ;;
        -q|--fast)          RENDER_QUALITY=basic ;;
        -h|--help)          SHOW_HELP=1 ;;
        # For tooling: print the project (.kicad_pro, relative to the repo root)
        # or its KiCad version and exit. Used by export-docker.sh and the CI.
        --print-project)       PRINT=project ;;
        --print-kicad-version) PRINT=kicad-version ;;
        -*)                 echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
        *)
            [[ -z "$REVISION" ]] || { echo "Only one revision allowed" >&2; exit 2; }
            REVISION="$1" ;;
    esac
    shift
done

if [[ $SHOW_HELP -eq 1 && -z "$PRINT" ]]; then
    usage; exit 0
fi

# Paths are taken relative to the repo root; that is also where the container
# mounts the repo, so relative paths work the same inside and outside of it.
abspath() { [[ "$1" == /* ]] && echo "$1" || echo "$REPO_ROOT/$1"; }
relpath() { echo "${1#"$REPO_ROOT"/}"; }

# ── Project ──────────────────────────────────────────────────────────────────
# Without --project / PROJECT_FILE: the one .kicad_pro in the repo (up to two
# folders deep). KiCad project templates (a folder with meta/info.html, like
# METER-Avionic-Stack-Template) only count if there is no other project.
if [[ -z "$PROJECT_FILE" ]]; then
    mapfile -t found < <(find "$REPO_ROOT" -maxdepth 3 \
        \( -name .git -o -name .history -o -name '*-backups' \) -prune \
        -o -name '*.kicad_pro' -print | sort)
    projects=()
    for f in "${found[@]}"; do
        [[ -f "$(dirname "$f")/meta/info.html" ]] || projects+=("$f")
    done
    [[ ${#projects[@]} -gt 0 ]] || projects=("${found[@]}")
    if [[ ${#projects[@]} -ne 1 ]]; then
        if [[ ${#projects[@]} -eq 0 ]]; then
            echo "No KiCad project (.kicad_pro) found in $REPO_ROOT" >&2
        else
            echo "Several KiCad projects found:" >&2
            for f in "${projects[@]}"; do echo "  $(relpath "$f")" >&2; done
        fi
        echo "Pick one with --project or PROJECT_FILE in export.conf." >&2
        exit 2
    fi
    PROJECT_FILE="${projects[0]}"
fi
PROJECT_FILE="$(abspath "$PROJECT_FILE")"
[[ "$PROJECT_FILE" == *.kicad_pro && -f "$PROJECT_FILE" ]] \
    || { echo "Not a KiCad project: $PROJECT_FILE" >&2; exit 2; }
KICAD_DIR="$(dirname "$PROJECT_FILE")"
PROJECT="$(basename "$PROJECT_FILE" .kicad_pro)"
[[ -f "$KICAD_DIR/$PROJECT.kicad_sch" && -f "$KICAD_DIR/$PROJECT.kicad_pcb" ]] || {
    echo "$(relpath "$KICAD_DIR") needs $PROJECT.kicad_sch and $PROJECT.kicad_pcb" >&2
    exit 2
}

case "$PRINT" in
    project)
        relpath "$PROJECT_FILE"
        exit 0 ;;
    kicad-version)
        # "10.0" from (generator_version "10.0"), KiCad 8 and newer
        ver="$(grep -m1 -o '(generator_version "[0-9.]*")' "$KICAD_DIR/$PROJECT.kicad_pcb" \
            | grep -o '[0-9][0-9.]*' || true)"
        [[ -n "$ver" ]] || { echo "Can't tell the KiCad version of $PROJECT.kicad_pcb" >&2; exit 1; }
        echo "$ver"
        exit 0 ;;
esac

# ── Export folder ────────────────────────────────────────────────────────────
if [[ -z "$EXPORT_DIR" ]]; then
    mapfile -t found < <(find "$REPO_ROOT" -mindepth 1 -maxdepth 1 -type d \
        -name '[0-9]*_Export*' | sort)
    if [[ ${#found[@]} -ne 1 ]]; then
        echo "Expected one <n>_Export* folder in the repo root, found ${#found[@]}." >&2
        echo "Set EXPORT_DIR in export.conf." >&2
        exit 2
    fi
    EXPORT_DIR="${found[0]}"
fi
EXPORT_ROOT="$(abspath "$EXPORT_DIR")"
[[ -d "$EXPORT_ROOT" ]] || { echo "Export folder $EXPORT_ROOT does not exist" >&2; exit 2; }

[[ -n "$REVISION" ]] || { usage >&2; exit 2; }
if [[ ! "$REVISION" =~ ^[A-Za-z0-9._-]+$ || "$REVISION" == "." || "$REVISION" == ".." ]]; then
    echo "Invalid revision name '$REVISION' (allowed: letters, digits, . _ -)" >&2
    exit 2
fi

for tool in kicad-cli zip rsync magick python3; do
    command -v "$tool" >/dev/null || {
        echo "$tool not found in PATH (or use ./export-docker.sh)" >&2; exit 1; }
done

OUT="$EXPORT_ROOT/$REVISION"
if [[ -e "$OUT" ]]; then
    if [[ $FORCE -eq 1 ]]; then
        echo "Removing existing $(relpath "$OUT")"
        rm -rf -- "$OUT"
    else
        echo "$(relpath "$OUT") already exists; use --force to regenerate it" >&2
        exit 1
    fi
fi

echo "Project: $(relpath "$PROJECT_FILE")"
echo "Output:  $(relpath "$OUT")"

# ── Work on a copy so refilling zones never touches the working tree ─────────
WORK="$(mktemp -d "${TMPDIR:-/tmp}/kicad-export.XXXXXX")"
trap 'rm -rf -- "$WORK"' EXIT
rsync -a --exclude '.history' --exclude '*-backups' --exclude '~*.lck' \
    --exclude '_autosave-*' "$KICAD_DIR/" "$WORK/"
SCH="$WORK/$PROJECT.kicad_sch"
PCB="$WORK/$PROJECT.kicad_pcb"

mkdir -p "$OUT"/{Layers/Gerber,Layers/PDF,Assembly,Reports}

step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

# ── Checks ───────────────────────────────────────────────────────────────────
FAILED=()

step "ERC"
if ! kicad-cli sch erc --severity-error --severity-warning --exit-code-violations \
        -o "$OUT/Reports/$PROJECT-erc.rpt" "$SCH"; then
    # Warnings are in the report too, but only errors block the export.
    kicad-cli sch erc --severity-error --exit-code-violations \
        -o "$WORK/erc-errors.rpt" "$SCH" >/dev/null || FAILED+=(ERC)
fi

step "Refill zones + DRC"
if ! kicad-cli pcb drc --refill-zones --save-board --schematic-parity \
        --severity-error --severity-warning --exit-code-violations \
        -o "$OUT/Reports/$PROJECT-drc.rpt" "$PCB"; then
    kicad-cli pcb drc --schematic-parity --severity-error --exit-code-violations \
        -o "$WORK/drc-errors.rpt" "$PCB" >/dev/null || FAILED+=(DRC)
fi

if [[ ${#FAILED[@]} -gt 0 ]]; then
    echo >&2
    echo "${FAILED[*]} reported errors, see $(relpath "$OUT")/Reports/" >&2
    if [[ $IGNORE_ERRORS -eq 0 ]]; then
        echo "Aborting. Fix them or rerun with --ignore-errors." >&2
        exit 1
    fi
    echo "Continuing anyway (--ignore-errors)." >&2
fi

# ── Fabrication ──────────────────────────────────────────────────────────────
if [[ -z "$FAB_LAYERS" ]]; then
    # Copper layers in stack order, from the board's own layer table:
    #   (layers
    #       (0 "F.Cu" signal)
    #       (4 "In1.Cu" signal) ...
    COPPER="$(awk '/^\t\(layers$/ { in_layers = 1; next }
                   in_layers && /^\t\)/ { exit }
                   in_layers && match($0, /"(F|B|In[0-9]+)\.Cu"/) {
                       printf "%s%s", sep, substr($0, RSTART + 1, RLENGTH - 2); sep = ","
                   }' "$PCB")"
    [[ -n "$COPPER" ]] || { echo "No copper layers found in $PROJECT.kicad_pcb; set FAB_LAYERS" >&2; exit 1; }
    FAB_LAYERS="$COPPER,F.Paste,B.Paste,F.Silkscreen,B.Silkscreen,F.Mask,B.Mask,Edge.Cuts"
fi
echo "Layers: $FAB_LAYERS"

step "Gerbers"
kicad-cli pcb export gerbers -l "$FAB_LAYERS" --no-protel-ext \
    -o "$OUT/Layers/Gerber/" "$PCB"

step "Drill files"
kicad-cli pcb export drill --format excellon --excellon-units mm \
    --excellon-separate-th --generate-map --map-format pdf \
    -o "$OUT/Layers/Gerber/" "$PCB"

step "Fab zip"
(cd "$OUT/Layers/Gerber" && zip -q -X "$OUT/$PROJECT-fab.zip" ./*)

# ── Documentation ────────────────────────────────────────────────────────────
step "Schematic PDF"
kicad-cli sch export pdf -o "$OUT/$PROJECT.pdf" "$SCH"

step "Layer PDFs"
kicad-cli pcb export pdf -l "$FAB_LAYERS" --cl Edge.Cuts --mode-separate \
    -o "$OUT/Layers/PDF/" "$PCB"

# ── Assembly ─────────────────────────────────────────────────────────────────
step "BOM"
if [[ -z "$BOM_FIELDS" ]]; then
    # The columns shown in KiCad's "Edit Symbol Fields" / BOM dialog, as saved
    # in the .kicad_pro, so the CSV matches what you see in KiCad.
    { read -r BOM_FIELDS; read -r BOM_LABELS; read -r BOM_GROUP_BY; } < <(
        python3 -I - "$WORK/$PROJECT.kicad_pro" <<'PY'
import json, sys
try:
    with open(sys.argv[1]) as f:
        cols = json.load(f)["schematic"]["bom_settings"]["fields_ordered"]
except (OSError, ValueError, KeyError, TypeError):
    cols = []
shown = [c for c in cols if c.get("show")]
print(",".join(c["name"] for c in shown))
print(",".join(c.get("label") or c["name"] for c in shown))
print(",".join(c["name"] for c in cols if c.get("group_by")))
PY
    )
fi
bom_args=()
if [[ -n "$BOM_FIELDS" ]]; then
    bom_args+=(--fields "$BOM_FIELDS")
    [[ -n "$BOM_LABELS" ]] && bom_args+=(--labels "$BOM_LABELS")
    echo "Columns: ${BOM_LABELS:-$BOM_FIELDS}"
else
    echo "No BOM columns set up in the project; using kicad-cli's defaults"
fi
[[ -n "$BOM_GROUP_BY" ]] && bom_args+=(--group-by "$BOM_GROUP_BY")
kicad-cli sch export bom "${bom_args[@]}" -o "$OUT/Assembly/$PROJECT-bom.csv" "$SCH"

step "Pick & place"
for side in front back; do
    kicad-cli pcb export pos --format csv --units mm --side "$side" --exclude-dnp \
        -o "$OUT/Assembly/$PROJECT-pos-$side.csv" "$PCB"
done

# ── 3D ───────────────────────────────────────────────────────────────────────
step "STEP"
kicad-cli pcb export step --subst-models -f -o "$OUT/${STEP_NAME:-$PROJECT.step}" "$PCB"

step "Renders ($RENDER_QUALITY quality, transparent background)"
# --quality high turns on a floor plane whose shadow ends up as a grey,
# semi-transparent halo around the board. Instead use --quality user with a
# private 3D viewer config (full ray tracing, no floor), so the result is the
# same on every machine and only the board itself is opaque.
RENDER_CFG="$WORK/kicad-config"
KICAD_VER="$(kicad-cli version | cut -d. -f1,2)"
mkdir -p "$RENDER_CFG/kicad/$KICAD_VER"
cat > "$RENDER_CFG/kicad/$KICAD_VER/3d_viewer.json" <<'EOF'
{
  "render": {
    "raytrace_anti_aliasing": true,
    "raytrace_backfloor": false,
    "raytrace_post_processing": true,
    "raytrace_procedural_textures": true,
    "raytrace_reflections": true,
    "raytrace_refractions": true,
    "raytrace_shadows": true
  }
}
EOF
RENDER_RAW=$(( RENDER_SIZE * 120 / 100 ))  # square raw render; the board is cropped out of it
render() {
    local name="$1"; shift
    local raw="$WORK/render-$name.png" out="$OUT/${PROJECT}_$name.png"
    # stdout is the raytracer's per-layer progress log; errors still go to stderr
    XDG_CONFIG_HOME="$RENDER_CFG" \
    kicad-cli pcb render --quality "$RENDER_QUALITY" --background transparent \
        -w "$RENDER_RAW" -h "$RENDER_RAW" "$@" -o "$raw" "$PCB" >/dev/null

    # The zoom levels leave room around the board; if the board touches the
    # frame it was cut off, and cropping would hide that.
    local w h x y W H
    read -r w h x y W H < <(magick "$raw" -format '%@ %W %H\n' info: | tr 'x+' '  ')
    if (( x == 0 || y == 0 || x + w >= W || y + h >= H )); then
        echo "Render '$name' is clipped at the image edge; lower RENDER_ZOOM / RENDER_ISO_ZOOM in export.conf" >&2
        exit 1
    fi

    # Crop to the board, pad to a square with a small margin, scale to size.
    magick "$raw" -trim +repage \
        -set option:side "%[fx:round(max(w,h)*(1+2*$RENDER_MARGIN/100))]" \
        -background none -gravity center -extent '%[side]x%[side]' \
        -resize "${RENDER_SIZE}x${RENDER_SIZE}" "$out"
    echo "${PROJECT}_$name.png"
}
render front --side top    --zoom "$RENDER_ZOOM"
render back  --side bottom --zoom "$RENDER_ZOOM"
render iso   --side top    --zoom "$RENDER_ISO_ZOOM" --rotate '-45,0,45' --perspective

# ── Provenance ───────────────────────────────────────────────────────────────
step "export-info.txt"
COMMIT="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
DIRTY="$(git -C "$REPO_ROOT" status --porcelain -- "$KICAD_DIR" 2>/dev/null || true)"
{
    echo "revision:  $REVISION"
    echo "project:   $(relpath "$PROJECT_FILE")"
    echo "date:      $(date -Iseconds)"
    echo "commit:    $COMMIT"
    if [[ -n "$DIRTY" ]]; then
        echo "worktree:  DIRTY (uncommitted changes in $(relpath "$KICAD_DIR"), export does not match the commit)"
        echo "$DIRTY" | sed 's/^/           /'
    else
        echo "worktree:  clean"
    fi
    echo "kicad-cli: $(kicad-cli version)"
    if [[ ${#FAILED[@]} -gt 0 ]]; then
        echo "checks:    ${FAILED[*]} FAILED, exported anyway (--ignore-errors); see Reports/"
    else
        echo "checks:    ERC/DRC passed (errors only; see Reports/ for warnings)"
    fi
} > "$OUT/export-info.txt"
cat "$OUT/export-info.txt"

if [[ -n "$DIRTY" ]]; then
    echo >&2
    echo "WARNING: $(relpath "$KICAD_DIR") has uncommitted changes; commit before ordering." >&2
fi

step "Done: $(relpath "$OUT")"
