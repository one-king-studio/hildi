#!/bin/sh
# Render a TUI screen to an SVG and a PNG you can look at.
#
#   scripts/shoot.sh <tui-shots-binary> <out-dir> [screen...]
#
# Two stages, deliberately separate:
#   1. tui-shots     widgets -> SVG      (our code; knows nothing about images)
#   2. qlmanage      SVG -> PNG          (the platform's rasterizer)
#
# The SVG is kept beside the PNG: it is text, so a change is a DIFF, and
# <screen>.cells.txt (written by tui-shots) is the machine-readable half.
#
# qlmanage is macOS-only. Where it is absent the SVG is still written and the
# script says so rather than failing silently - an SVG opens in any browser.
set -e

BIN="$1"
OUT="$2"
shift 2

if [ -z "$BIN" ] || [ -z "$OUT" ]; then
  echo "usage: shoot.sh <tui-shots> <out-dir> [screen...]" >&2
  exit 2
fi

if [ "$#" -eq 0 ]; then
  set -- provider agent
fi

mkdir -p "$OUT"

# Which rasterizer? sips first: it renders the SVG at the DOCUMENT's size,
# exactly. qlmanage draws a THUMBNAIL on a square canvas, so a 900x578 image
# comes back 1000x1000 letterboxed in dead margin. Both hand the glyphs to the
# system font - that is what the bundled-font work (Rasterizer_v1.SPEC.md) fixes.
RASTER=""
if command -v sips >/dev/null 2>&1; then
  RASTER="sips"
elif command -v qlmanage >/dev/null 2>&1; then
  RASTER="qlmanage"
fi

for SCREEN in "$@"; do
  SVG="$OUT/$SCREEN.svg"
  "$BIN" "$SCREEN" "$SVG"
  case "$RASTER" in
    sips)
      rm -f "$OUT/$SCREEN.png"
      if sips -s format png "$SVG" --out "$OUT/$SCREEN.png" >/dev/null 2>&1 &&
         [ -f "$OUT/$SCREEN.png" ]; then
        echo "wrote $OUT/$SCREEN.png"
      else
        echo "sips produced no PNG for $SCREEN (the SVG is still there)" >&2
      fi
      ;;
    qlmanage)
      rm -f "$OUT/$SCREEN.svg.png"
      qlmanage -t -s 1000 -o "$OUT" "$SVG" >/dev/null 2>&1 || true
      if [ -f "$OUT/$SCREEN.svg.png" ]; then
        mv "$OUT/$SCREEN.svg.png" "$OUT/$SCREEN.png"
        echo "wrote $OUT/$SCREEN.png"
      else
        echo "qlmanage produced no PNG for $SCREEN (the SVG is still there)" >&2
      fi
      ;;
    *)
      echo "no rasterizer (sips or qlmanage): wrote $SVG only (open it in a browser)" >&2
      ;;
  esac
done
