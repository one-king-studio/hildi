#!/bin/sh
# Render a TUI screen to images you can look at.
#
#   scripts/shoot.sh <tui-shots-binary> <out-dir> [screen...]
#
# ONE stage, ours: tui-shots paints the screen and writes, beside each other:
#   <screen>.svg          the diffable text form
#   <screen>.svg.cells.txt  x,y,char,U+XXXX per cell - the machine-readable half
#   <screen>.png          rasterized IN-PROCESS by TUIRaster - no OS tool and no
#                         system font, so the same screen renders to the same
#                         bytes on any machine
#
# The PNG no longer depends on sips or qlmanage. Those are kept only as a
# FALLBACK for a machine where the in-process PNG could not be written: an SVG
# is still produced and still opens in a browser.
set -e

BIN="$1"
OUT="$2"
shift 2

if [ -z "$BIN" ] || [ -z "$OUT" ]; then
  echo "usage: shoot.sh <tui-shots> <out-dir> [screen...]" >&2
  exit 2
fi

if [ "$#" -eq 0 ]; then
  set -- provider agent blocks
fi

mkdir -p "$OUT"

for SCREEN in "$@"; do
  SVG="$OUT/$SCREEN.svg"
  "$BIN" "$SCREEN" "$SVG"

  # The tool writes the PNG itself. Only when it did not (a machine where the
  # PNG write failed) do we fall back to an OS rasterizer, and only to say so.
  if [ -f "$OUT/$SCREEN.png" ]; then
    continue
  fi
  if command -v sips >/dev/null 2>&1 &&
     sips -s format png "$SVG" --out "$OUT/$SCREEN.png" >/dev/null 2>&1 &&
     [ -f "$OUT/$SCREEN.png" ]; then
    echo "wrote $OUT/$SCREEN.png (sips fallback)"
  else
    echo "no in-process PNG and no fallback: wrote $SVG only" >&2
  fi
done
