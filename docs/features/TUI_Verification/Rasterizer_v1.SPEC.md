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

- [ ] `PaletteRGB(AIndex: Byte; out R, G, B: Byte)` exists once, in `src/tui/core`.
- [ ] A screen (cells + attributes) rasterizes to an RGB image.
- [ ] The image is written as a PNG by `fcl-image` — `TFPWriterPNG`, no external process.
- [ ] Glyphs come from a bundled table, not the OS font.
- [ ] Braille (U+2800–28FF) is computed from its bitmask, not stored.
- [ ] Box drawing (U+2500–257F) is drawn from line primitives.
- [ ] A glyph the renderer cannot draw becomes a visible placeholder, never a blank cell.
- [ ] Rendering the same screen twice produces identical bytes.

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
type
  TGlyphKind = (
    gkBitmap,     // from the bundled table; ASCII
    gkBraille,    // U+2800..U+28FF - a bitmask, computed
    gkBox,        // U+2500..U+257F - line primitives
    gkBlock,      // U+2580..U+259F - filled rectangles
    gkPlaceholder // no glyph exists: draw something visible that says so
  );

  { One cell of glyph coverage. A bitmap is a row-major bit field, MSB first,
    sized the same for every glyph so drawing is a shift-and-test. }
  TGlyphBitmap = record
    Width, Height: Byte;
    { Row-major, one bit per pixel, MSB-first in each byte. }
    Bits: array of Byte;
  end;

{ The renderer asks: what do I do with this code point? }
function GlyphKindOf(ACodepoint: Cardinal): TGlyphKind;
```

**A bitmap table for ASCII only.** The remaining categories are drawn by code:

- **Braille** — `U+2800 + mask`: bit 0 is dot 1 (top-left), bits 0–2 are the
  left column top-to-bottom, bits 3–5 the right column, bits 6–7 the bottom
  pair. A 2x4 grid; set the dot pixels for each set bit. No data.
- **Box drawing** — a `│` is a vertical line, `╭` is a quarter arc. Drawn as
  rectangles (and a short arc or a chamfer) in the cell's foreground.
- **Blocks** — `░▒▓█` are fills at 25/50/75/100% and `▀▄` are halves: rectangles.

### Colour and attributes

```pascal
type
  { What the rasterizer needs from one cell. It reads the surface; it does not
    own it. }
  TCellPaint = record
    Codepoint: Cardinal;    // the glyph
    FgR, FgG, FgB: Byte;    // resolved by PaletteRGB - sfScreenBg already applied
    BgR, BgG, BgB: Byte;
    Bold, Dim: Boolean;     // the two rendition flags the theme uses
  end;
```

`sfScreenBg` resolves to `Theme.Bg` before the cell becomes a `TCellPaint` —
exactly what the SVG writer does today.

### The renderer (in the tool)

```pascal
type
  TRasterizer = class
  public
    { Cell size in pixels. A glyph bitmap is copied scaled to this, or 1:1. }
    constructor Create(ACellW, ACellH: Integer);
    { Paint a whole surface into a new image. Caller owns the result. }
    function Render(ASurface: TSurfaceMemory; ATheme: TTheme): TFPMemoryImage;
    { Write the image as PNG. }
    function WritePng(AImage: TFPMemoryImage; const APath: string): Boolean;
  end;
```

`Render` walks the surface cell by cell, fills the background rectangle, then
draws the glyph in the foreground colour.

### Determinism

```pascal
{ The contract a golden-image test relies on:
    Render(surface) twice -> identical bytes
    WritePng twice        -> identical bytes
  Asserted by a test, not a promise. }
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
- A code point with no glyph → `gkPlaceholder`: a visible box or `?`, never a
  blank cell.
- `ACellW`, `ACellH` must be at least the bitmap's size, or the glyph is
  clipped rather than corrupted.

## Testing Requirements

### Unit Tests

- [ ] `PaletteRGB` — the 16 base colours, a cube entry, a greyscale entry.
- [ ] Braille — all 256 masks: bit set → pixel lit; bit clear → not.
- [ ] Box drawing — the 17 chars used by the surface produce the right edges.
- [ ] Blocks — `░▒▓█` densities; `▀▄` halves.
- [ ] A missing code point → placeholder, not a blank cell.
- [ ] `sfScreenBg` resolves to `Theme.Bg`.
- [ ] Determinism: render twice, compare bytes.

### Integration Tests

- [ ] A named screen rasterizes and the PNG has the expected dimensions
      (`AW*CellW` x `AH*CellH`).
- [ ] `make shots` produces a PNG without any external tool on `PATH`.

### Leak / Isolation

- [ ] `make test-leak` clean: images and glyph buffers freed.
- [ ] `tui-standalone` still builds — `src/tui/core` gains no font.

## Performance Targets

- A 100x34 screen rasterizes in well under a second; the PNG is a few hundred
  KB at most (an indexed PNG is smaller — a screen has few colours).

## Security Considerations

None beyond the existing tool: it writes a file to a path the operator names.

## Success Criteria

### Functional

- [ ] A PNG is produced with no OS rasterizer.
- [ ] Braille, box drawing and ASCII all draw.
- [ ] `make check` green, isolation gates green.

### Quality

- [ ] Determinism asserted, not assumed.
- [ ] The palette has one implementation, in `src/tui/core`.

## Future Considerations

- Golden-image tests in the suite.
- A shot per dialog, asserted.
- Bundled TrueType via `fcl-image` if a bitmap font proves too crude.
