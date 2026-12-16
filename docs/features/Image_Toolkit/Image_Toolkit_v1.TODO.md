# Image Toolkit — TODO (Image Toolkit v1)

**Spec:** [`Image_Toolkit_v1.SPEC.md`](Image_Toolkit_v1.SPEC.md)
**Feature:** [`FEATURE.md`](FEATURE.md)

---

## Decisions already taken

All recorded in the SPEC. Repeated here because the implementation turns on
them:

- **ONE tool, `image`**, with `op` discriminating. Every tool result is text;
  the image arrives as an attachment.
- **`attach_image` → `image_attach`** — one namespace: `image`, `image_attach`.
- **Source is a `path` OR a `digest`** (prefix accepted), everywhere.
- **Output is an optional `out_path`**; without it, a new attachment.
- **Labels: FreeType with a reported fallback** to numbered boxes.
- **A box is an outline** — `Brush.Style := bsClear`. A solid brush fills the
  interior and hides the thing it points at.

---

## Phase 1 — the operations, in `HildiImages.pas`

Every primitive exists (`DecodeFrom`, `EncodeTo`, `SniffMime`,
`ReadHeaderDimensions`). This phase is the operations over `TFPMemoryImage`,
with no tools wired yet — so it can be tested in isolation.

- [x] **1.1** `Crop(ASrc, ARegion)` → a new image the size of the region,
      clamped to the image bounds.
- [x] **1.2** `Scale(ASrc, AW, AH)` → a new image. Reuse the existing box
      average `Downscale` for shrinking; enlarge by pixel replication or the
      same box filter.
- [x] **1.3** `Invert(ASrc)` — 255 − luminance per channel.
- [x] **1.4** `Threshold(ASrc, ALevel)` — luminance > level → white, else black.
- [x] **1.5** `Stretch(ASrc, ALo, AHi)` — map `[lo..hi]` to `[0..255]`, clamp.
- [x] **1.6** `AlphaView(ASrc)` — alpha as greyscale.
- [x] **1.7** Tests for each on fixtures with **known pixel values** — the
      number is asserted, not eyeballed.

**Gate:** `make test SUITE=TImageOpsTest` green.

## Phase 2 — measurement

- [x] **2.1** `MeasureDimensions` — width × height + mime.
- [x] **2.2** `MeasureBoundingBox(ASrc, ARegion, APredicate, AThreshold)` —
      bounding box, centroid, count of matching pixels.
- [x] **2.3** `MeasureRowRuns(ASrc, AY, APredicate, AThreshold)` — horizontal
      runs on one row.
- [x] **2.4** Tests with the box **known by construction** — a throwaway probe
      of this printed 1×1 because a flood fill never updated its bounds; the
      test pins real numbers.

**Gate:** `make test SUITE=TImageOpsTest` green.

## Phase 3 — annotation

- [x] **3.1** `Annotate(ASrc, ABoxes, AColour)` — draw each box as an outline.
      **`Brush.Style := bsClear`** (a solid brush became a black block over the
      artwork in the probe).
- [x] **3.2** Labels: try FreeType + a font file; on any failure fall back to
      numbered boxes. **Report which happened** in the returned text.
- [x] **3.3** Tests: a box leaves the interior untouched; a label (or the
      fallback note) is present in the reply.

**Gate:** `make test SUITE=TImageOpsTest` green.

## Phase 4 — the `image` tool + the rename

- [ ] **4.1** Rename `attach_image` → `image_attach` in
      `RegisterDefaultTools` (and its doc mentions).
- [ ] **4.2** Add the `image` tool: `op` discriminates; `source` resolves to a
      path or a digest.
- [ ] **4.3** `TImageSource` resolution: a digest prefix that matches >1 blob is
      an **error naming the ambiguity**; no match is an error naming the digest.
- [ ] **4.4** `out_path` given → write the file; absent → attach as a NEW
      attachment through the existing put-and-queue path.
- [ ] **4.5** Tests: every `op` through the tool; digest input; ambiguous
      prefix; `out_path` writes a file and attaches nothing.

**Gate:** `make test SUITE=TImageToolTest` green.

## Phase 5 — validation

- [ ] `make check` green (both suite passes, all isolation checks).
- [ ] `make test-leak` clean: decoded images and output buffers freed.
- [ ] Register the feature's status in `docs/features/FEATURES.md`
      (`Proposed` → `In Progress` → `Implemented`).
- [ ] A DONE.md when it is finished.

---

## Dependencies & ordering

- Phase 1 before Phase 2 and 3 (they operate on the same image type).
- Phase 1–3 are pure functions — testable with no store, no tool registry.
- Phase 4 needs a wired `TBlobStore` for the digest source and the attachment
  output; it is the only phase that touches `HildiAgent`.
- The rename (4.1) is independent and can land first.

## Files to modify

- `src/domain/HildiImages.pas` — the operations and measurements.
- `src/domain/HildiAgent.pas` — the `image` handler, the rename.
- `tests/` — a new `TestImageOps.pas` (and `TestImageTool.pas` for Phase 4).
- `docs/features/FEATURES.md` — the status column.
