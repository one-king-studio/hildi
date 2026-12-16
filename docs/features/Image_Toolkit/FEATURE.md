# Image Toolkit

## Overview

Built-in image manipulation for the harness: crop, scale, invert, threshold,
contrast-stretch, alpha view — and measurement — so the model can *examine* an
image the way a person does, with no library or external binary installed.

Today the harness can **see** an image (`attach_image`) but cannot **examine**
it. This closes that gap with the same `fcl-image` the attachments feature
already links.

## Problem Statement

A real investigation in this workspace made the gap obvious. Given a wordmark
with a figure hidden in one letter, the agent attached the image, described it
wrongly four times, and only found the figure after:

- **cropping and zooming** it — `sips` (macOS only) for the crop, `sips -z` to
  enlarge;
- **inverting** it, **thresholding** it to pure black/white, **stretching the
  dark range** ×8 to look for a low-contrast layer, and rendering the **alpha
  channel** as greyscale;
- **measuring**: a flood-fill scan for small round blobs, a connected-components
  bounding box, column-run segmentation, the **tilt** of the head loop's inner
  axis (top 274 → bottom 305, ~6°), and **ring thickness** at one row (47 px
  left vs 2 px right) — the two numbers that finally settled which way the
  figure faces.

All of that was done with **throwaway Free Pascal probes in `/tmp`** and one
macOS-only CLI. Neither is a harness capability:

- **`sips` exists on macOS and nowhere else.** On Linux the crop step — the most
  used operation of the whole session — has no equivalent available.
- **The probes required a compiler on PATH and hand-written Pascal.** An agent
  in a fresh checkout, or on a machine without FPC, is stuck at "the model can
  look at a picture and guess".
- **The capability was already in the binary.** `src/domain/HildiImages.pas`
  links `FPImage`, `FPReadPNG`, `FPWritePNG` for attachment optimization. The
  decoder, the encoder and a downscaler are *already there* — the model just
  cannot reach them.

The cost is not theoretical: four wrong readings of the same image, each one a
turn spent looking rather than measuring.

## Goals

- **Out of the box.** No installed library, no CLI, no compiler. `fcl-image` is
  already linked; this exposes what it can already do.
- **A tight loop.** transform → attach → look → measure → repeat, without the
  operator's help and without leaving the session.
- **Two kinds of answer.** One that returns an *image* (for looking at) and one
  that returns *text* (for reasoning about). The investigation needed both, and
  the text half is what actually settled the question.
- **Show the operator what it found.** Annotation: draw boxes around what the
  agent counted or matched, so a claim is *checkable* on the operator's own
  screen — the "I counted 12 of them" case, where a number is not evidence but
  a boxed image is.
- **Cheap when unused.** No image work, no allocation, no extra tools offered
  unless an attachment store exists.

## User Stories

- As an agent investigating a screenshot, I want to **crop and enlarge** a
  region so that I can read a detail too small to see in the whole image.
- As an agent looking for a hidden figure, I want to **threshold, invert or
  stretch contrast** so that I can separate figure from ground.
- As an agent, I want to **measure** — bounding boxes, centroids, run profiles,
  an axis angle — so that a conclusion is a number and not an impression.
- As an operator on Linux, I want this to work **without installing anything**.
- As an agent that counted 12 items, I want to **draw a box around each** and
  say which is which, so the operator can check my count by looking.
- As an agent, I want the manipulated image **to come back to me as an
  attachment** so that the next thing I do is look at it.

## Acceptance Criteria

### Functional Requirements

- [ ] **Crop** a rectangle from an image, by pixel offsets.
- [ ] **Scale** — enlarge (to inspect) and shrink.
- [ ] **Invert** the luminance.
- [ ] **Threshold** at a luminance cutoff, to pure black and white.
- [ ] **Contrast-stretch** a luminance range, so a low-contrast layer becomes
      visible (the dark-range stretch that proved there was *no* hidden layer).
- [ ] **Alpha view** — render the alpha channel as greyscale, to see what is
      transparent.
- [ ] **Measure**: image dimensions; the bounding box of pixels matching a
      predicate inside a region; their centroid; a row or column profile (run
      lengths) for segmentation.
- [ ] **Annotate**: draw one or more boxes on an image, each with a label, and
      return the annotated image as an attachment. Boxes are outlines — never
      opaque blocks, which would hide what they point at.
- [ ] A transformed image **arrives as an attachment** — visible in the next
      turn — without a separate attach call.
- [ ] Every failure is a **readable error** naming the reason (no such file,
      not an image, region out of bounds, output too large).

### Non-Functional Requirements

- [ ] **No new dependency.** `fcl-image` ships with FPC and is already linked by
      `src/domain/HildiImages.pas`. No installed package, no external binary.
- [ ] **macOS + Linux** (and wherever the harness builds). A platform-specific
      CLI is explicitly not acceptable.
- [ ] **No leaks** under `make test-leak`: transformed buffers and images are
      owned and freed.
- [ ] **Bounded memory.** A scale-up can allocate absurdly (10× of a 1155×600
      image is 69 M pixels). Output dimensions are capped and an over-cap
      request is *refused with a reason*, never attempted.
- [ ] **A decompression bomb is refused before allocation** — the same guard
      `Optimize` already has.
- [ ] The tools are **only offered when a blob store is wired**, and add no
      cost to a text-only session.

## Success Metrics

### Quantitative

- The investigation above — find the figure in the wordmark — is completable
  with **no tool outside the harness**: no `sips`, no `/tmp` probes, no shell.
- **Zero** new third-party dependencies; `make check` unchanged in shape.
- Tools added: **at most two** (the tools array is the largest recurring
  per-request cost — see the Task List feature for the same reasoning).

### Qualitative

- An agent reaches for these naturally when an image needs looking at closely.
- A measurement answers "where", "how big", "which way" with numbers.
- The operations read like verbs a person would use on an image.

## Constraints

### Technical

- `fcl-image` decoders: PNG, JPEG, GIF (and BMP/TIFF/PSD/TGA/PCX/PNM/QOI/XPM).
  **No WebP reader** — and no GIF *writer*: a re-encoded GIF is written as PNG,
  which `HildiImages` already does for attachments.
- Decode/encode/downscale already exist in `src/domain/HildiImages.pas`
  (`SniffMime`, `ReadHeaderDimensions`, `Optimize`). This feature builds on
  them; it does not re-implement them.
- `attach_image` already exists and already attaches a *path*. A transform that
  produces an image should reach the same attachment path.
- The tools registry is conditional on a wired blob store (`BuiltinTools.Blobs`).

### Business / Time

- No external deadline. The investigation that motivated it is done; the
  capability is for the next one.

## Dependencies

### Internal

- **Attachments** (implemented): the blob store, the attachment record, the
  promotion into a user message, and `attach_image` as the template.
- **`HildiImages`**: the codec, the header reader and the limits.
- **`TBuiltinTools`**: where the tool handlers live.

### External

- **None.** That is the point.

## Risks

- **Tool-count creep.** Each tool is a recurring per-request cost. ONE tool with
  an operation discriminator, not eight tools — plus the renamed `image_attach`.
- **A query language by the back door.** "Find pixels matching a predicate" can
  grow into an expression parser. Keep the predicate to a small closed set
  (luminance below/above, colour equals) and refuse the rest.
- **Labels depend on FreeType, and it is not loadable out of the box on macOS.**
  `TFPPixelCanvas.DoTextOut` is `NotImplemented`, so the only font path is
  `ftfont.pp` (`TFreeTypeFont`) — which loads `libfreetype` DYNAMICALLY at
  runtime. On this Mac that fails: `Can not load Freetype library
  "libfreetype.dylib"` when the library is only in Homebrew's path. With
  `DYLD_LIBRARY_PATH=/opt/homebrew/lib` a probe drew a box and rendered
  `item 1` in Arial onto the brand image — so it WORKS when the library is
  findable, and fails when it is not. On Linux `libfreetype.so` is in the normal
  paths. Mitigation: try FreeType and a font file; fall back to numbered boxes
  with the legend in the tool reply, and SAY which one happened — a missing
  label must never be silent.
- **Memory.** An unbounded scale-up is a denial of service against ourselves.
  Cap it, refuse over-cap.
- **Silent wrong answers.** A measurement that is subtly wrong is worse than no
  measurement — it reads as fact. The tilt was 6°, the thickness 47-vs-2; both
  were computed by a throwaway probe that had a bug in an earlier version (a
  flood fill that never updated its bounding box printed 1×1). Tests must pin
  the numbers on a fixture with a known answer.

## Out of Scope

- Image *generation*.
- OCR or any text extraction.
- Colour-space management beyond simple luminance operations.
- Animated GIF.
- Video or audio.

## Future Considerations

- A measurement that returns a *mask* rather than a box.
- Writing results back to a file path, for the snapshot exporter that was
  dropped with Attachments Phase 7.

## Open Questions

All the open questions are settled. What follows is the record.

1. **Namespaced tool names.** Decided (operator, 2026-12-16): the tool is
   **`image`** — one name — and `attach_image` is RENAMED to **`image_attach`**
   so the image surface is one namespace, matching the existing `file_read` /
   `file_edit` / `file_glob` convention.

2. **One tool or two?** Decided: **ONE**. A transform returns an image, a
   measurement returns text — but every *tool result* is text either way (the
   image arrives as an attachment, not in the result). So there is one return
   channel and one tool, with `op` discriminating.

3. **Path in, or attachment reference in?** Decided: **BOTH.** Every operation
   takes a `source` that is a `path` OR a `digest` — a previous attachment is as
   valid an input as a file on disk. The digest accepts a prefix (the
   acknowledgement quotes 12 hex chars) and an ambiguous prefix is an error,
   never a silent pick. The repeat loop this feature exists for is
   attach → crop by digest → attach.

4. **Where does a transform's output go?** Decided: **an optional `out_path`.**
   With one, the result is written to that file and nothing is attached. Without
   one — the default — the result comes back as a NEW attachment, so the model
   sees it next turn with no extra call. A measurement has no image to place.

5. **How is a label drawn?** Decided (operator, 2026-12-16): FreeType with a
   reported fallback. Try FreeType and a system font file; if either fails, draw
   numbered boxes and say so in the reply. Vendoring FreeType for
   macOS-without-Homebrew is NOT v1 — it is the documented upgrade path. See the
   SPEC's "DECIDED: C with a fallback to B".

## Notes

- Written after a live investigation that used `sips` (macOS-only) plus
  fourteen throwaway Pascal probes, all untracked — the whole point is that
  none of that should be necessary.
- The four wrong readings of the image are part of the case for this feature:
  the failure was not insufficient intelligence but insufficient *tools*.
