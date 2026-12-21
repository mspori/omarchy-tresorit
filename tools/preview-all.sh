#!/usr/bin/env bash
# Render every preview fixture to PNG.
#
#   tools/preview-all.sh [--onscreen] [--strict] [--] [outdir]
#
# Writes <outdir>/<fixture>.png for each tools/preview/fixtures/*.json
# (outdir defaults to a new temp dir) and, when ImageMagick's `magick` is
# installed, <outdir>/contact-sheet.png with every image labelled by its
# fixture name. Like preview-panel.sh it renders offscreen unless given
# --onscreen; --onscreen and --strict are passed on. Prints each
# fixture's result and warnings. Exit status: 0 if every fixture rendered,
# 1 if any failed (or, with --strict, warned), 2 on usage errors. Ctrl-C or
# SIGTERM stops the running preview (and its Quickshell) before exiting.
set -uo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
usage="Usage: tools/preview-all.sh [--onscreen] [--strict] [--] [outdir]"
outdir=""
pass=()
set_outdir() {
  [[ -z $outdir ]] || { echo "$usage" >&2; exit 2; }
  outdir=$1
}
while (($#)); do
  case $1 in
    --onscreen|--offscreen|--strict) pass+=("$1"); shift ;;
    -h|--help) sed -n '2,/^set -uo/{/^set -uo/d;s/^# \{0,1\}//;p}' "$0"; exit 0 ;;
    --) shift
      (($# <= 1)) || { echo "$usage" >&2; exit 2; }
      (($#)) && set_outdir "$1"
      break ;;
    -*) echo "unknown option: $1" >&2; echo "$usage" >&2; exit 2 ;;
    *) set_outdir "$1"; shift ;;
  esac
done
[[ -n $outdir ]] || outdir=$(mktemp -d "${TMPDIR:-/tmp}/tresorit-previews-XXXXXX")
mkdir -p "$outdir"

shopt -s nullglob
fixtures=("$repo_root"/tools/preview/fixtures/*.json)
((${#fixtures[@]})) || { echo "no fixtures in tools/preview/fixtures" >&2; exit 2; }

# Each preview runs in the background so a signal reaches this script while
# it waits. A background job in a non-interactive shell ignores SIGINT, so
# the child is stopped with SIGTERM, which its own trap turns into cleaning
# up its Quickshell.
child=""
output_file=$(mktemp "${TMPDIR:-/tmp}/tresorit-preview-all-XXXXXX")
stop_child() {
  if [[ -n $child ]]; then
    kill -TERM "$child" 2>/dev/null
    wait "$child" 2>/dev/null
    child=""
  fi
}
trap 'stop_child; rm -f "$output_file"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

failed=()
images=()
for fixture in "${fixtures[@]}"; do
  name=$(basename "$fixture" .json)
  png="$outdir/$name.png"
  rm -f "$png"
  "$repo_root/tools/preview-panel.sh" --out "$png" "${pass[@]}" -- "$fixture" >"$output_file" 2>&1 &
  child=$!
  wait "$child"
  rc=$?
  child=""
  output=$(<"$output_file")
  if ((rc == 0)); then
    echo "ok   $name"
    images+=("$png")
  else
    echo "FAIL $name (exit $rc)"
    failed+=("$name")
    [[ -s $png ]] && images+=("$png")
  fi
  # Warnings, errors and fake calls; the saved path is already implied.
  grep -v '^PREVIEW_SAVED ' <<<"$output" | sed '/^$/d; s/^/     /'
done

if command -v magick >/dev/null 2>&1 && ((${#images[@]})); then
  # Without an explicit font some ImageMagick builds draw no labels at all.
  font=$(magick -list font 2>/dev/null | awk '/^ *Font:/ { print $2; exit }')
  if magick montage ${font:+-font "$font"} -label '%t' "${images[@]}" -tile 4x -geometry '+12+12' \
      -background '#808080' -fill white -pointsize 14 "$outdir/contact-sheet.png" 2>/dev/null; then
    echo "contact sheet: $outdir/contact-sheet.png"
  else
    echo "contact sheet: magick montage failed (images are still in $outdir)"
  fi
fi

echo "${#fixtures[@]} fixtures, ${#failed[@]} failed: $outdir"
((${#failed[@]} == 0))
