#!/usr/bin/env bash
# Generate the manufacturing data for one board revision with kicad-cli.
#
# Usage: ./export.sh [options] <revision>
#   e.g. ./export.sh rev-03
#   (or ./export-docker.sh with the same arguments, if KiCad isn't installed)
#
# Output: 6_Export-Fertigungsdaten/<revision>/
#   AUXSPACE_core_pcb.pdf               schematic
#   AUXSPACE_core_pcb_{front,back,iso}.png  3D renders, 2048x2048, transparent background
#   Aux-core.step                       3D model
#   AUXSPACE_core_pcb-fab.zip           Gerbers + drill files for the fab house
#   Layers/Gerber/                      Gerbers, job file, drill files + drill map
#   Layers/PDF/                         one PDF per layer
#   Assembly/                           BOM + pick & place (front/back)
#   Reports/                            ERC + DRC reports
#   export-info.txt                     git commit / KiCad version the export came from
#
# The project is copied to a temp dir and its zones are refilled there before
# anything is exported, so a stale zone fill in the committed board can't end
# up in the Gerbers. The working tree is never modified.

set -euo pipefail

usage() {
    cat <<EOF
Usage: $(basename "$0") [options] <revision>

Options:
  -f, --force          Delete and regenerate <revision> if it already exists
  -i, --ignore-errors  Export even if ERC/DRC report errors
  -q, --fast           Basic-quality renders (much faster than ray tracing)
  -h, --help           Show this help
EOF
}

FORCE=0
IGNORE_ERRORS=0
RENDER_QUALITY=user
REVISION=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        -f|--force)         FORCE=1 ;;
        -i|--ignore-errors) IGNORE_ERRORS=1 ;;
        -q|--fast)          RENDER_QUALITY=basic ;;
        -h|--help)          usage; exit 0 ;;
        -*)                 echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
        *)
            [[ -z "$REVISION" ]] || { echo "Only one revision allowed" >&2; exit 2; }
            REVISION="$1" ;;
    esac
    shift
done

[[ -n "$REVISION" ]] || { usage >&2; exit 2; }
if [[ ! "$REVISION" =~ ^[A-Za-z0-9._-]+$ || "$REVISION" == "." || "$REVISION" == ".." ]]; then
    echo "Invalid revision name '$REVISION' (allowed: letters, digits, . _ -)" >&2
    exit 2
fi

command -v kicad-cli >/dev/null || { echo "kicad-cli not found in PATH" >&2; exit 1; }
command -v zip       >/dev/null || { echo "zip not found in PATH" >&2; exit 1; }
command -v magick    >/dev/null || { echo "magick (ImageMagick 7) not found in PATH" >&2; exit 1; }

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EXPORT_ROOT="$REPO_ROOT/6_Export-Fertigungsdaten"
KICAD_DIR="$REPO_ROOT/3_Elektronik/KiCad"
PROJECT=AUXSPACE_core_pcb
OUT="$EXPORT_ROOT/$REVISION"

if [[ -e "$OUT" ]]; then
    if [[ $FORCE -eq 1 ]]; then
        echo "Removing existing $OUT"
        rm -rf -- "$OUT"
    else
        echo "$OUT already exists; use --force to regenerate it" >&2
        exit 1
    fi
fi

# ── Work on a copy so refilling zones never touches the working tree ─────────
WORK="$(mktemp -d "${TMPDIR:-/tmp}/aux-core-export.XXXXXX")"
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
    echo "${FAILED[*]} reported errors, see $OUT/Reports/" >&2
    if [[ $IGNORE_ERRORS -eq 0 ]]; then
        echo "Aborting. Fix them or rerun with --ignore-errors." >&2
        exit 1
    fi
    echo "Continuing anyway (--ignore-errors)." >&2
fi

# ── Fabrication ──────────────────────────────────────────────────────────────
FAB_LAYERS="F.Cu,In1.Cu,In2.Cu,B.Cu,F.Paste,B.Paste,F.Silkscreen,B.Silkscreen,F.Mask,B.Mask,Edge.Cuts"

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
kicad-cli sch export bom \
    --fields 'Reference,Value,Footprint,${QUANTITY},MPN,Manufacturer,LCSC_PTNBR,MOUSER_PTNBR,WE_PTNBR,VOELKNER_PTNBR,Description,${DNP}' \
    --labels 'Reference,Value,Footprint,Qty,MPN,Manufacturer,LCSC,Mouser,Wuerth,Voelkner,Description,DNP' \
    --group-by 'Value,Footprint,MPN' \
    -o "$OUT/Assembly/$PROJECT-bom.csv" "$SCH"

step "Pick & place"
for side in front back; do
    kicad-cli pcb export pos --format csv --units mm --side "$side" \
        -o "$OUT/Assembly/$PROJECT-pos-$side.csv" "$PCB"
done

# ── 3D ───────────────────────────────────────────────────────────────────────
step "STEP"
kicad-cli pcb export step --subst-models -f -o "$OUT/Aux-core.step" "$PCB"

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
RENDER_RAW=2400   # square raw render; the board is cropped out of it
RENDER_SIZE=2048  # final square image size in px
RENDER_MARGIN=3   # empty border around the board, % of the image per side
render() {
    local name="$1"; shift
    local raw="$WORK/render-$name.png" out="$OUT/${PROJECT}_$name.png"
    # stdout is the raytracer's per-layer progress log; errors still go to stderr
    XDG_CONFIG_HOME="$RENDER_CFG" \
    kicad-cli pcb render --quality "$RENDER_QUALITY" --background transparent \
        -w "$RENDER_RAW" -h "$RENDER_RAW" "$@" -o "$raw" "$PCB" >/dev/null

    # The zoom levels below leave room around the board; if the board touches
    # the frame it was cut off, and cropping would hide that.
    local w h x y W H
    read -r w h x y W H < <(magick "$raw" -format '%@ %W %H\n' info: | tr 'x+' '  ')
    if (( x == 0 || y == 0 || x + w >= W || y + h >= H )); then
        echo "Render '$name' is clipped at the image edge; lower its --zoom" >&2
        exit 1
    fi

    # Crop to the board, pad to a square with a small margin, scale to size.
    magick "$raw" -trim +repage \
        -set option:side "%[fx:round(max(w,h)*(1+2*$RENDER_MARGIN/100))]" \
        -background none -gravity center -extent '%[side]x%[side]' \
        -resize "${RENDER_SIZE}x${RENDER_SIZE}" "$out"
    echo "${PROJECT}_$name.png"
}
render front --side top    --zoom 0.9
render back  --side bottom --zoom 0.9
render iso   --side top    --zoom 0.75 --rotate '-45,0,45' --perspective

# ── Provenance ───────────────────────────────────────────────────────────────
step "export-info.txt"
COMMIT="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
DIRTY="$(git -C "$REPO_ROOT" status --porcelain -- "$KICAD_DIR" 2>/dev/null || true)"
{
    echo "revision:  $REVISION"
    echo "date:      $(date -Iseconds)"
    echo "commit:    $COMMIT"
    if [[ -n "$DIRTY" ]]; then
        echo "worktree:  DIRTY (uncommitted changes in 3_Elektronik/KiCad, export does not match the commit)"
        echo "$DIRTY" | sed 's/^/           /'
    else
        echo "worktree:  clean"
    fi
    echo "kicad-cli: $(kicad-cli version)"
    echo "checks:    ${FAILED[*]:-ERC/DRC passed (errors only; see Reports/ for warnings)}"
} > "$OUT/export-info.txt"
cat "$OUT/export-info.txt"

if [[ -n "$DIRTY" ]]; then
    echo >&2
    echo "WARNING: 3_Elektronik/KiCad has uncommitted changes; commit before ordering." >&2
fi

step "Done: $OUT"
