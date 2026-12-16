# Component Specification: Rasterizer v1

**Related Feature:** [FEATURE.md](FEATURE.md)

## Purpose

Turn a `TSurfaceMemory` into a **PNG** without an operating-system tool, and
without an operating-system font — so a screenshot is possible on any platform
and identical on every platform.

Three pieces, in the order they are needed:

| Piece | Where | Why |
| --- | --- | --- |
| `PaletteRGB` | `src/tui/core/` | index → RGB is needed by both the SVG and raster paths; today it is copied into the example |
| Glyph drawing | the **tool**, not the library | a font is a renderer's concern; `src/tui` must not carry one |
| PNG writing | the tool, via `fcl-image` | already linked through `HildiImages` |

## Requirements

### Functional

- [x] `PaletteRGB(AIndex: Byte; out R, G, B: Byte)` exists once, in `src/tui/core`.
- [x] A screen (cells + attributes) rasterizes to an RGB image.
- [x] The image is written as a PNG by `fcl-image` — `TFPWriterPNG`, no external process.
- [x] Glyphs come from a bundled table, not the OS font.
- [x] Braille (U+2800–28FF) is computed from its bitmask, not stored.
- [x] Box drawing (U+2500–257F) is drawn from line primitives.
- [x] A glyph the renderer cannot draw becomes a visible placeholder, never a blank cell.
- [x] Rendering the same screen twice produces identical bytes.

### Non-Functional

- **Deterministic:** integer pixel arithmetic only; no floats in the pixel path.
- **No new dependency:** `fcl-image` is already linked (`HildiImages`).
- **Portability:** macOS + Linux; nothing platform-specific.
- **Isolation:** the font data and the renderer live in the tool; `src/tui/core` gains only `PaletteRGB`.

## Contracts & Interfaces

> Types only. The implementer decides the bodies.

### The palette (in `src/tui/core`)

```pascal
{ The 256-colour index the surface stores, as RGB. One implementation, shared
  by the SVG writer and the rasterizer - it is the same 256 entries xterm has.

  Announce it in TUIBase or TUITheme; TUITheme is where colour lives today. }
procedure PaletteRGB(AIndex: Byte; out R, G, B: Byte);
```

### The glyph source (in the tool)

```pascal
{ The bundled ASCII table, generated from a BSD-2-Clause 8x16 bitmap font by
  scripts/gen-font.py (examples/TUIAsciiFont.pas). ONE 8x16 bitmap per
  printable code point - no other glyph is stored. }
const
  AsciiGlyphW = 8;
  AsciiGlyphH = 16;
  AsciiGlyphs: array[32..126] of array[0..15] of Byte;

{ The renderer asks: what do I do with this code point? It does not have a
  GlyphKindOf helper - the dispatch is a handful of range checks in Render. }
```

**A bitmap table for ASCII only.** The remaining categories are drawn by code:

- **Braille** — `U+2800 + mask`: bit 0 is dot 1 (top-left), bits 0–2 are the
  left column top-to-bottom, bits 3–5 the right column, bits 6–7 the bottom
  pair. A 2x4 grid; set the dot pixels for each set bit. No data.
- **Box drawing** — a `│` is a vertical line, `╭` is a quarter arc. Drawn as
  rectangles (and a short arc or a chamfer) in the cell's foreground.
- **Blocks** — the whole block range, each drawn as its own rectangle: `▀▁▂▃▄▅▆▇`
  (upper/lower halves and eighths), `█▉▊▋▌▍▎▏` (full and left eighths),
  `▐▔▕` (right half, upper eighth, right eighth). The three shades `░▒▓` are an
  ordered 4x4 Bayer dither at 25/50/75% coverage. An unhandled block draws a
  placeholder, never a full cell.

### Colour and attributes

`sfScreenBg` resolves to `Theme.Bg` before the glyph is painted — exactly what
the SVG writer does today. There is no separate cell-paint record: `Render`
reads the `TCell` the surface already holds and resolves its `Attr` through
`PaletteRGB` as it walks. A field of a `TAttr` is a palette index; a field of a
`TCell.Ch` is a `UnicodeString` whose first code point is the glyph.

### The renderer (in the tool)

```pascal
type
  TRasterizer = class
  public
    { Cell size in pixels. The 8x16 glyph is scaled into this by integer steps. }
    constructor Create(ACellW, ACellH: Integer);
    { Paint a whole surface into a fresh image. Caller owns the result. }
    function Render(ASurface: TSurfaceMemory; ATheme: TTheme): TFPMemoryImage;
  end;

{ Write an image as PNG (fcl-image TFPWriterPNG). A free function, not a method:
  it is a plain encoder and needs no rasterizer state. Returns False on an I/O
  failure rather than raising. }
function WritePng(AImage: TFPMemoryImage; const APath: string): Boolean;
```

`Render` walks the surface cell by cell, fills the background rectangle, then
draws the glyph in the foreground colour.

### Determinism

```pascal
{ The contract a golden-image test relies on:
    Render(surface) twice -> identical bytes
  Asserted by a test, not a promise (TestTwoRendersAreIdentical). }
```

## Architecture

### Prior Art & Reuse

| Need | Already exists | Build |
| --- | --- | --- |
| PNG encode | `HildiImages` links `TFPWriterPNG`; `TryIndexedPng` | nothing |
| Pixel buffer | `TFPMemoryImage`, `TFPImageCanvas` (fcl-image) | nothing |
| Palette | the 256-colour table is in `examples/tui_shots.pas:89` | move it to `src/tui/core` |
| Cell model | `TCell` (`Ch`, `Attr`) in `TUIBase` | read it |
| A raster path | does not exist | the renderer |

**Routes rejected, so they are not re-derived** (measured on board #1003):

- `TFPPixelCanvas.DoTextOut` — `NotImplemented`.
- `TFreeTypeFont` — needs an external `libfreetype`; fails out of the box here.
- FPC `graph` — 8x8 Latin-1 font only, and on aarch64-darwin only `ptcgraph`
  is built, which opens a window.

### Component Boundaries

- **`src/tui/core`** — gains `PaletteRGB` only. No font, no pixel code: the
  library stays free of a renderer's concerns.
- **The tool** (`examples/tui_shots.pas`, or a unit beside it) — owns the
  glyph table, the braille/box/block drawing, the image buffer and the PNG
  write.
- **`src/domain/HildiImages.pas`** — untouched; the tool may reuse
  `TryIndexedPng` if the link allows, or call `TFPWriterPNG` directly.

### Data Flow

1. `tui-shots` paints a screen into a `TSurfaceMemory` (as today).
2. The rasterizer reads each cell: `Ch` → code point, `Attr` → RGB via
   `PaletteRGB` (applying `sfScreenBg` → `Theme.Bg`).
3. Fill the cell's background rectangle; draw its glyph in the foreground.
4. `WritePng` encodes the image with `TFPWriterPNG`.
5. The `.cells.txt` dump stays — it is still the machine-readable half.

## Validation Rules

- A cell with an empty `Ch` draws only its background (a blank is a space, not
  a missing glyph).
- A code point with no glyph → `DrawPlaceholder`: a visible box outline, never a
  blank cell.
- `ACellW`, `ACellH` must be at least the bitmap's size, or the glyph is
  clipped rather than corrupted.

## Testing Requirements

### Unit Tests

- [x] `PaletteRGB` — the 16 base colours, a cube entry, a greyscale entry.
      (`TestPaletteRGB`)
- [x] Braille — all 256 masks: bit set → pixel lit; bit clear → not.
      (`TestBrailleAllMasks`, `TestBrailleIsABitmask`)
- [x] Box drawing — the 17 chars used by the surface produce the right edges.
      (`TestBoxDrawingDraws`)
- [x] Blocks — the whole range: halves, eighths, the three shade densities.
      (`TestBlocksDraw`)
- [x] A missing code point → placeholder, not a blank cell.
      (`TestAnUnknownGlyphIsAVisiblePlaceholder`)
- [x] `sfScreenBg` resolves to `Theme.Bg`.
      (`TestScreenBgResolvesToTheThemeBackground`)
- [x] Determinism: render twice, compare bytes.
      (`TestTwoRendersAreIdentical`)

### Integration Tests

- [x] A named screen rasterizes and the PNG has the expected dimensions
      (`AW*CellW` x `AH*CellH`).
- [x] `make shots` produces a PNG without any external tool on `PATH`.

### Leak / Isolation

- [x] `make test-leak` clean: images and glyph buffers freed.
- [x] `tui-standalone` still builds — `src/tui/core` gains no font.

## Performance Targets

- A 100x34 screen rasterizes in well under a second; the PNG is a few hundred
  KB at most (an indexed PNG is smaller — a screen has few colours).

## Security Considerations

None beyond the existing tool: it writes a file to a path the operator names.

## Success Criteria

### Functional

- [x] A PNG is produced with no OS rasterizer.
- [x] Braille, box drawing and ASCII all draw.
- [x] `make check` green, isolation gates green.

### Quality

- [x] Determinism asserted, not assumed.
- [x] The palette has one implementation, in `src/tui/core`.

## Future Considerations

- Golden-image tests in the suite.
- A shot per dialog, asserted.
- Bundled TrueType via `fcl-image` if a bitmap font proves too crude.
