# TUI Verification

## Overview

A way to **see** what the TUI draws. `src/tui` is verified by arithmetic and
unit tests, and its own feature index records the consequence: *"nothing in
this feature has been driven in a terminal except by the operator, who found
four missing-forwarding bugs that no test could see."*

`examples/tui_shots.pas` (`make shots`) now paints a named screen into a
`TSurfaceMemory` and emits an **SVG**, which a platform tool rasterizes to a
PNG. That made it possible to look at a render and find a bug — the
`TFormAction` band, where Measure said caption-sized and Arrange said full
width. Every cell was individually correct; only the *picture* showed the
disagreement.

This feature closes the remaining gap: the raster is currently done by an
**operating-system tool** (macOS Quick Look), and the glyph shapes come from
an **operating-system font**. Neither is deterministic, and neither exists
on Linux. This is the spec for doing it in-process.

## Problem Statement

Three things are wrong with the current `shoot.sh` pipeline:

1. **`qlmanage` is macOS-only.** On Linux there is no rasterizer at all; the
   script falls back to "SVG only, open it in a browser". The verification
   loop this lane depends on would silently disappear on another platform.
2. **A raster should be reproducible.** A PNG rendered on one machine is not
   byte-identical to the same PNG on another, because the rasterizer and the
   font are the OS's. That is what stops a screenshot from becoming a
   **golden-image test** — the thing `TUITestKit` gives us for text but not
   for pixels.
3. **The SVG path is not self-contained either.** It emits
   `<text font-family="Menlo,Monaco,monospace">`; the glyph shapes are the
   viewer's. Two machines render the same SVG differently.

The decision on the board (#1003) settles the constraint: *the renderer is a
testing/debugging tool, not the delivered binary*, so **a font (and if needed
a rasterizer) may be bundled with it**.

## Goals

- **Rasterize in-process.** `fcl-image` is already linked; PNG writing is one
  call. No OS tool, no platform gate.
- **One font, bundled, for the rasterizer only.** The shipped binary is
  unchanged; the tool carries its own glyph data.
- **Deterministic output.** Same cells + same font = same PNG, byte for byte.
  That is the precondition for golden-image tests.
- **Keep the SVG path.** It is readable, diffable and viewable anywhere; the
  raster is the addition, not the replacement.

## User Stories

- As the agent working this lane, I want to render a screen to a PNG and look
  at it, on any platform, without a platform tool deciding whether the shot is
  possible.
- As the operator, I want a screenshot I can be shown in the transcript — and
  the same screenshot to be a *diff* tomorrow, not a re-render.
- As a harness author, I want a golden-image test: this screen, this many
  pixels, fail if they move.

## Acceptance Criteria

### Functional Requirements

- [x] `tui-shots` can emit a PNG directly, with no external process.
- [x] The glyphs it draws come from a bundled table, not the OS font stack.
- [x] Braille (U+2800–28FF) is drawn procedurally — it is a bitmask, not data.
- [x] Box drawing (U+2500–257F) and blocks (U+2580–259F) are drawn as
      line/rect primitives.
- [x] ASCII is drawn from a bundled bitmap table.
- [x] The remaining glyphs (the 18 "other" — bullets, arrows, chevrons, ticks)
      are drawn, or degrade to a visible placeholder that says so.
- [x] A screenshot of the same screen twice is byte-identical.
- [x] The SVG path is unchanged and still works.

### Non-Functional Requirements

- [x] No new third-party dependency. No `libfreetype`, no image library beyond
      `fcl-image` (already linked).
- [ ] macOS and Linux, from source. **Not yet verified on Linux** — the
      rasterizer has no platform conditionals and only uses `fcl-image`, so it
      should build, but no Linux build has been run.
- [x] The font data lives with the **tool**, not in `src/tui/` — the library
      must not grow a font dependency for a writer it does not need.
- [x] `make check` green, including the isolation gates.

## Success Metrics

### Quantitative

- A 100x34 screen renders to a PNG in well under a second.
- Two renders of the same screen are byte-identical (asserted by test).

### Qualitative

- A screenshot in a transcript is enough to judge a dialog.
- A changed pixel is a diff, not an invisible re-render.

## Constraints

### Technical

- FPC 3.3.1, `{$mode delphi}{$H+}`; Conventional Commits; `make check`.
- `fcl-image` (`TFPMemoryImage`, `TFPImageCanvas`, `TFPWriterPNG`) is already
  linked via `HildiImages` — no new library.
- The rasterizer is a **consumer**: it lives in `examples/` or a tool
  directory, builds with `-Fu` to `src/tui`, and never the other way round.
- `src/tui/core` has no font; `PaletteRGB` (index → RGB) belongs there,
  because both the SVG path and the raster path need it.

## Dependencies

### Internal

- `examples/tui_shots.pas` — the existing screen painter and SVG emitter.
- `scripts/shoot.sh` — the rasterization step this replaces (or keeps as a
  fallback).
- `src/tui/core/TUISurface.pas` — the cell buffer the painter reads.
- `src/domain/HildiImages.pas` — the existing `TFPWriterPNG` use, and
  `TryIndexedPng`: a screen has few colours, so an indexed PNG is smaller for
  free.

### External

- Board #1003 — the decision that permits a bundled font.
- FPC `fcl-image` — already available.

## Risks

- **Glyph coverage.** The surface draws **107 distinct non-ASCII chars**
  (measured: braille 61, box 17, blocks 11, other 18). Mitigation: most is
  procedural; the rest is a small table; a missing glyph degrades to a
  visible placeholder, never to nothing.
- **Determinism is easy to lose.** A floating-point scale factor or a
  dithering step makes two renders differ. Mitigation: integer pixel maths,
  and a test that renders twice and compares bytes.
- **Scope creep into the shipped binary.** Mitigation: the font is the
  tool's, in the tool's directory; the isolation gates keep it out of
  `src/tui`.
- **Two raster paths at once.** Mitigation: keep SVG as the primary output
  until the raster is proven; the raster is opt-in.

## Out of Scope

- Rendering to a window on screen (that is what the app is for).
- Antialiasing, subpixel rendering, ligatures.
- Emoji and wide-character grapheme rendering beyond what the surface already
  draws.
- Replacing the SVG output.

## Future Considerations

- Golden-image tests in the suite, once a byte-identical raster exists.
- A shot of every dialog, asserted for regressions.
- Video/gif capture of an animation.

## Notes

**ICE score:** Impact 7, Confidence 8, Ease 6 → **21/30**. The decision is
made and the rasterizer is already in the binary; the work is the glyph layer
and the plumbing.
