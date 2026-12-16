# Component Specification: Image Toolkit v1

**Related Feature:** [FEATURE.md](FEATURE.md)

## Purpose

Let the model **examine** an image the way a person does — crop it, enlarge a
region, invert it, threshold it, measure it — using the `fcl-image` the harness
already links, and get the result back as an attachment it can look at.

Today the harness can see an image and nothing more. This adds the examination
loop: **transform → attach → look → measure → repeat.**

## Requirements

### Functional

- [ ] A **transform** returns an image, attached and visible next turn.
- [ ] A **measurement** returns text: numbers about the pixels.
- [ ] Operations: crop, scale, invert, threshold, contrast-stretch, alpha view.
- [ ] Measurements: dimensions; bounding box and centroid of matching pixels
      within a region; a row or column run profile.
- [ ] Every failure is a readable error naming the reason.
- [ ] No new dependency; no external binary; works where the harness builds.

### Non-Functional

- **Bounded**: an output over the configured pixel cap is refused, not attempted.
- **Bomb-safe**: dimensions are read from the header before any decode.
- **Leak-free** under `make test-leak`.
- **Conditional**: the tools are offered only when a blob store is wired, and
  cost nothing in a text-only session.

## Contracts & Interfaces

### Public API

**ONE tool, not eight** (decided by the operator, 2026-12-16): a single
`image` tool whose `op` discriminates.

The earlier argument for two was that a transform returns an image and a
measurement returns text. That is wrong about the *tool* result: every call
returns TEXT — an acknowledgement for a transform, numbers for a measurement.
The image never rides the result at all; it arrives as an attachment (or a file
the operator names). So there is one return channel, and one tool.

```pascal
type
  { A rectangle in pixels. X2/Y2 optional: 0 means "to the edge". }
  TImageRegion = record
    X1, Y1: Integer;
    X2, Y2: Integer;
  end;

  TImageOpKind = (
    ioCrop,        // region -> an image
    ioScale,       // Scale to a new size (or by factor)
    ioInvert,      // 255 - luminance
    ioThreshold,   // luminance > T -> white, else black
    ioStretch,     // stretch [Lo..Hi] luminance to 0..255
    ioAlphaView,   // alpha channel as greyscale
    ioAnnotate     // draw labelled boxes onto the original image
  );

  { Pixels matching a predicate. Deliberately a CLOSED SET: "find pixels
    matching an expression" is a query language by the back door. }
  TImagePredicate = (
    ipBright,      // luminance > Threshold
    ipDark,        // luminance <= Threshold
    ipNotBackground  // differs from the corner pixel colour by more than Threshold
  );

  TImageMeasureKind = (
    imDimensions,  // width x height, mime
    imBoundingBox, // box + centroid + count of matching pixels in a region
    imRowRuns      // horizontal runs of matching pixels on one row
  );

  { One box to draw, and what to call it. The counting case: one of these per
    item the agent counted. }
  TImageBox = record
    Region: TImageRegion;
    Label: string;      // '' -> the box is drawn anyway, unlabelled
  end;

  TImageBoxArray = array of TImageBox;
```

**A box is an OUTLINE, never a filled block.** `Brush.Style := bsClear` is
load-bearing — a filled rectangle hides the very thing it points at. Verified
against the canvas: with `bsBrush` the interior pixel changes; with `bsClear`
it does not.


Both tools take the same shape — an operation, a SOURCE, and the operation's
parameters — and differ only in what they return.

**Tool names are namespaced**, matching the existing `file_read` / `file_edit` /
`file_glob` convention. One name: **`image`**.

`attach_image` is RENAMED to **`image_attach`** (decided by the operator) so the
whole image surface is one namespace: `image`, `image_attach`.

```pascal
  { WHERE THE IMAGE COMES FROM. Either a file on disk or a blob already stored
    from a previous attachment. Both are first-class: the agent has paths from
    the operator, and digests from every acknowledgement it has ever seen. }
  TImageSourceKind = (
    isPath,     // a file path on disk
    isBlob      // a digest (or unambiguous prefix) of a stored blob
  );

  TImageSource = record
    Kind: TImageSourceKind;
    Ref: string;   // path, or digest/prefix
  end;

  { WHERE THE RESULT GOES. Both optional and mutually exclusive in effect:
    - OutPath <> '': the result is written THERE and nothing is attached.
    - OutPath = '':  the result is attached as a NEW attachment (the default),
                     so the model sees it next turn with no extra call.
    A measurement ignores this entirely - it produces no image. }
  TImageOutput = record
    OutPath: string;
  end;

  { THE tool. One handler, `op` discriminates. Always returns TEXT. }
  function Image(const AArgumentsJson: string;
    out AResult: string; out AError: string): Boolean;
```

**The source accepts either, everywhere.** Every operation that takes an image
takes `path` OR `digest`. That is the loop the feature exists for: attach →
the acknowledgement quotes `sha256:ef4f3386b501` → crop *by that digest* →
attach → crop again. No temp files, no path bookkeeping.

Resolution rules:

- **`digest` accepts a prefix** — the acknowledgement quotes 12 hex characters
  and that is what the model has. A prefix matching more than one blob is an
  ERROR naming the ambiguity, never a silent pick.
- A `digest` that matches nothing is a readable error naming the digest.
- If both `path` and `digest` are given, `path` wins (the more explicit).
- The digest resolves through the same `TBlobStore.Get` the resolver uses — one
  lookup path, not a second one for tools.

**The rename is a DECISION, not a suggestion.** `attach_image` becomes
`image_attach`. It is a one-line registry change (`Spec.Name` in
`RegisterDefaultTools`) and nothing is in production; the only cost is that the
old name appears in transcripts from before the change.

The rename is part of this feature, not a separate tidy-up: one namespace reads
as one capability, and leaving a lone `attach_image` beside `image` invites the
model to guess at a third name when it wants to crop by digest.

### Data Contracts

Every row's `source` is a `TImageSource` — `path` or `digest`, both accepted.

| Operation | Parameters | Returns |
| --- | --- | --- |
| crop | `source`, `x1`, `y1`, `x2`, `y2` | image |
| scale | `source`, `width` or `height` or `factor` | image |
| invert | `source` | image |
| threshold | `source`, `level` (0..255, default 128) | image |
| stretch | `source`, `lo`, `hi` (0..255) | image |
| alpha_view | `source` | image |
| annotate | `source`, `boxes` (array of `{x1,y1,x2,y2,label?}`), optional `colour` | image |
| dimensions | `source` | text |
| bounding_box | `source`, `predicate`, `threshold`, optional region | text |
| row_runs | `source`, `y`, `predicate`, `threshold` | text |

A transform's acknowledgement follows `image_attach`'s shape — name, size,
digest — so the model sees the same kind of line it already knows:

```
cropped head.png to 320x320 (18 KB, sha256:cdc3e9786fec)
```

A measurement answers in numbers, and names what was measured:

```
bounding box: x=251..381 y=145..438 (131x294), centroid (318,277), 17937 px
```

## Architecture

### Prior Art & Reuse

Apply the Ponytail ladder before writing anything:

| Need | Already exists | Build |
| --- | --- | --- |
| Decode PNG/JPEG/GIF | `HildiImages` (`ReaderFor`, `DecodeFrom`) | nothing |
| Encode | `HildiImages` (`WriterFor`, `EncodeTo`) | nothing |
| Sniff mime by magic bytes | `HildiImages.SniffMime` | nothing |
| Dimensions without decoding | `HildiImages.ReadHeaderDimensions` | nothing |
| Downscale | `HildiImages.Downscale` (box average) | nothing |
| Bomb guard + limits | `HildiImages.Optimize` | nothing |
| Attach a file | `TBuiltinTools.AttachImage` | nothing |
| The blob store | `TBlobStore` | nothing |
| Pixel access | `TFPMemoryImage.Colors[x, y]` | the operations |

**Every primitive already exists.** This feature is the operations on top, and
the tools that expose them.

### Component Boundaries

- **`src/domain/HildiImages.pas`** — gains the operations. It already owns the
  codec and the limits; a crop is another operation on the same image type.
- **`src/domain/HildiAgent.pas`** — `TBuiltinTools` gains ONE handler (`Image`);
  `RegisterDefaultTools` offers it beside `image_attach`, under the same
  `Blobs <> nil` condition. The `attach_image` name is renamed there too
  (`Spec.Name := 'image_attach'`).
- **`src/llm/`** — untouched. No new contract there.

A transform writes its output to a temp file and then **reuses the attach
path** (`AttachImage`'s read → optimize → put → queue). One code path for "an
image becomes an attachment", so a transformed image is subject to the same
size limits as an attached one — a 10× scale-up cannot smuggle a 100 MB blob
past the cap.

### Drawing: what works, what does not

**Verified against fcl-image on this machine, not assumed:**

- **Boxes work.** `TFPImageCanvas` (from `FPImgCanv`) draws `Rectangle`,
  `FillRect`, `Line`, `Polygon` onto a `TFPMemoryImage`.
- **`Brush.Style := bsClear` is required** for an outline. With a solid brush
  the rectangle's interior is filled — a red box around an item became a black
  block that *hid* the item. This is the one annotation bug that would ship
  silently, because a filled box still looks like a box.
- **TEXT DOES NOT WORK.** `TFPPixelCanvas.DoTextOut` is `NotImplemented` —
  literally, not a stub that degrades. The only font path in fcl-image is
  `ftfont.pp` (`TFreeTypeFont`), which needs the **external FreeType library**,
  and there is no built-in bitmap font anywhere in the package.

That last point is a fork, and the operator challenged the first answer: a FONT
FILE is not a LIBRARY, and system fonts are everywhere. Measured, now:

**FreeType is not "rejected" — it is already compiled in, and it works when it
lands.**

- `ftfont.pp` (`TFreeTypeFont`) is the font path, and `freetypehdyn.pp` loads
  the library **dynamically** (`DynLibs`) — `{$DEFINE DYNAMIC}` is set in
  `ftfont.pp`, so nothing links it at build time. The units are compiled for
  3.3.1 alongside the rest of fcl-image.
- **On this Mac it fails out of the box**: `EInOutError: Can not load Freetype
  library "libfreetype.dylib"`. The library is in `/opt/homebrew/lib` (and
  inside app bundles) — **not** in a standard loader path. macOS does not ship a
  system libfreetype.
- **With `DYLD_LIBRARY_PATH=/opt/homebrew/lib` it works.** Verified: a probe
  drew a red box on the brand image and `TextOut(50, 55, 'item 1')` with
  `/System/Library/Fonts/Supplemental/Arial.ttf` rendered the text in yellow.
- On Linux `libfreetype.so` is in the normal paths on essentially every desktop
  install — it is a dependency of most GUI toolkits — so it would load without
  help.
- The repo already **vendors C libraries** (`deps/sqlite3`, `deps/mbedtls`,
  `deps/cacert`): fetched, checksummed, built into static archives. Vendoring
  FreeType (~640 KB dylib) would be the same shape, at a larger size.

So the three options, with the corrected cost:

| Option | Needs | Notes |
| --- | --- | --- |
| **A. Hand-rolled bitmap glyph table** | nothing | a few KB of embedded data, one font. Self-contained, guaranteed everywhere. Only the glyphs labels use (digits, `A-Z`, `:`, `-`, space) |
| **B. Numbered boxes + a legend in the text reply** | nothing | draw `1`, `2`, `3`… and return `1: (40,40)  2: …` as text. ~10 digit glyphs. Enough for the counting case |
| **C. FreeType + a system font** | the library at runtime, and a font file | renders real labels with a real typeface. **Works when the library is findable** — proven on this machine with `DYLD_LIBRARY_PATH`. Fails on a Mac without Homebrew's lib unless it is vendored |

### DECIDED: C with a fallback to B

**Decided by the operator, 2026-12-16.**

Try FreeType and a system font file. If either fails, draw numbered boxes and
say in the reply that labels degraded — a missing label must never be silent.
That gives real text where the library exists (Linux nearly always; macOS when
Homebrew or a vendored copy is present) and still works everywhere else.

The order of attempts, and what each does:

1. **FreeType + a font file** → real labels. Font discovery: a configured path,
   then a short list of platform candidates (`/System/Library/Fonts/Supplemental/
   Arial.ttf`, a DejaVu path on Linux, …). The first that loads wins.
2. **Any failure** → numbered boxes (`1`, `2`, …) with the legend in the text
   reply, and the reply says so.

**One rule holds either way: the outcome must be reported.** A box whose label
silently vanished is the "never silently dropped" rule broken again — the tool
reply says which of the two it did.

**Vendoring FreeType (macOS without Homebrew) is NOT part of v1.** It is the
documented upgrade path if a Mac without the library becomes a problem: the repo
already vendors C libraries, so the shape is known. Not doing it now keeps v1
free of a 640 KB dependency for a case that has not bitten yet.

### Data Flow

1. **Transform** — read the file, decode, apply the operation, encode.
2. **Attach** — the encoded bytes go through the existing optimize-and-put
   path, queue for promotion like any other attachment.
3. **Look** — the model sees the result in the next turn.
4. **Measure** — pure computation over decoded pixels; returns text, attaches
   nothing.

### Integration Patterns

- Synchronous, on the same thread as the other tool handlers.
- The output image is bounded by the same `TImageLimits` as an attachment.

## Validation Rules

### Input

- `path` is required and must exist; a missing file is an ordinary tool error.
- A region outside the image is **clamped** to the image, and the reply says so.
- `level`/`lo`/`hi` are 0..255; out of range is an error, not a clamp.
- `scale` must give at least one of width/height/factor; a result over the pixel
  cap is refused with a reason.
- `predicate` outside the closed set is an error naming the accepted values.

### Output Guarantees

- A transform either returns an image that is attached, or an error. Never a
  silent no-op.
- A measurement returns a number or an error; never "maybe".

## Error Handling

| Condition | Behaviour |
| --- | --- |
| No such file | readable tool error naming the path |
| Not an image | readable error (sniffed from magic bytes, not extension) |
| Region out of bounds | clamped, and the reply says so |
| Scale over the pixel cap | refused, naming the cap |
| Bomb header | refused before allocation (`ieDimensionsTooLarge`) |
| Unsupported predicate | error listing the accepted values |

## Testing Requirements

### Unit Tests

- [ ] Crop returns exactly the rectangle asked for, on a fixture with known
      pixel values.
- [ ] Scale up and down; the result's dimensions are what was asked.
- [ ] Invert: a known pixel becomes 255 − its luminance.
- [ ] Threshold at a level: a fixture with two known luminances separates them.
- [ ] Stretch `[lo..hi]`: a pixel at `lo` becomes 0, at `hi` becomes 255.
- [ ] Alpha view: a fixture with one transparent region shows it.
- [ ] Bounding box on a fixture whose box is known **by construction** — the
      number is asserted, not eyeballed. (A throwaway probe of this got it
      wrong earlier: a flood fill that never updated its bounds printed 1×1.)
- [ ] Row runs on a fixture with known runs.
- [ ] A region out of bounds is clamped and reported.
- [ ] A scale over the cap is refused; nothing is written.

### Integration Tests

- [ ] A transform's result arrives as an attachment the model can see.
- [ ] A measurement leaves no attachment behind.

### Leak / Isolation

- [ ] `make test-leak` clean: decoded images, output buffers.
- [ ] `make llm-standalone` unaffected — `src/llm/` gains nothing.

## Performance Targets

- Crop/invert/threshold of a 1155×600 image: one decode, one encode.
- A measurement decodes once and computes in one pass.
- No operation allocates beyond the image and its output.

## Security Considerations

- **Bounded output.** A scale-up is a denial of service against ourselves: an
  unbounded factor on a large image allocates without limit. Cap the output
  pixels and refuse over-cap.
- **Bomb before decode.** `ReadHeaderDimensions` first, as `Optimize` does.
- **No new attack surface.** No network, no external process, no shell — the
  same bytes-in-bytes-out posture as the attachment path.
- **Temp files** are written under the workspace build directory and removed
  after the attachment is made.
