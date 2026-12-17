unit TUIRaster;
{ Surface -> pixels -> PNG, with no operating-system tool and no system font.

  The screenshot path used to outsource the two things that make a screenshot a
  screenshot: the rasterizer (macOS Quick Look) and the glyph shapes (whatever
  font the viewer has). That made it macOS-only and non-reproducible - two
  machines rendered the same screen differently, which is what stopped a
  screenshot from being a golden-image test.

  This does it in-process:
    - fcl-image is already linked (TFPMemoryImage / TFPWriterPNG)
    - ASCII comes from a checked-in 8x16 table (TUIAsciiFont, generated from the
      BSD-2-Clause Spleen font by scripts/gen-font.py)
    - braille, box drawing and blocks are DRAWN, not stored: braille is a
      bitmask (U+2800 + dots), box drawing is lines, blocks are rectangles.
      Together they are 89 of the 107 distinct non-ASCII chars the surface uses.

  Determinism: integer pixel maths only, no floats, so the same surface renders
  to identical bytes every time. }

{$mode delphi}{$H+}

interface

uses
  SysUtils,
  FPImage, FPWritepng,
  TUIBase, TUISurface, TUITheme,
  TUIAsciiFont;

type
  { Cell size in pixels. The glyph is scaled from its 8x16 bitmap into this. }
  TRasterizer = class
  private
    FCellW, FCellH: Integer;
    FImg: TFPMemoryImage;
    procedure FillRectPx(AX, AY, AW, AH: Integer; AR, AG, AB: Byte);
    procedure DrawGlyphBits(AX, AY: Integer; const ABits: array of Byte;
      AR, AG, AB: Byte; ABold: Boolean);
    procedure DrawBraille(AX, AY: Integer; AMask: Byte; AR, AG, AB: Byte);
    procedure DrawBox(AX, AY: Integer; ACode: Cardinal; AR, AG, AB: Byte);
    procedure DrawBlock(AX, AY: Integer; ACode: Cardinal; AR, AG, AB: Byte);
    { The glyphs that are neither ASCII, braille, box nor block: the bullets,
      arrows, ticks and stars the surface uses. Drawn from primitives, a few
      code points at a time; anything unhandled falls to the placeholder. }
    function DrawOther(AX, AY: Integer; ACode: Cardinal;
      AR, AG, AB: Byte): Boolean;
    procedure DrawPlaceholder(AX, AY: Integer; AR, AG, AB: Byte);
  public
    constructor Create(ACellW, ACellH: Integer);
    { Paint ASurface into a fresh image. Caller owns the result. }
    function Render(ASurface: TSurfaceMemory; ATheme: TTheme): TFPMemoryImage;
  end;

{ Write an image as a PNG. Returns False on an I/O failure. }
function WritePng(AImage: TFPMemoryImage; const APath: string): Boolean;

implementation

constructor TRasterizer.Create(ACellW, ACellH: Integer);
begin
  inherited Create;
  if ACellW < AsciiGlyphW then
    ACellW := AsciiGlyphW;
  if ACellH < AsciiGlyphH then
    ACellH := AsciiGlyphH;
  FCellW := ACellW;
  FCellH := ACellH;
end;

procedure TRasterizer.FillRectPx(AX, AY, AW, AH: Integer; AR, AG, AB: Byte);
var
  X, Y: Integer;
  C: TFPColor;
begin
  if AW <= 0 then
    Exit;
  C.Red := AR * $101;
  C.Green := AG * $101;
  C.Blue := AB * $101;
  C.Alpha := $FFFF;
  if AX < 0 then
  begin
    Inc(AW, AX);
    AX := 0;
  end;
  if AY < 0 then
  begin
    Inc(AH, AY);
    AY := 0;
  end;
  if AX + AW > FImg.Width then
    AW := FImg.Width - AX;
  if AY + AH > FImg.Height then
    AH := FImg.Height - AY;
  for Y := AY to AY + AH - 1 do
    for X := AX to AX + AW - 1 do
      FImg.Colors[X, Y] := C;
end;

procedure TRasterizer.DrawGlyphBits(AX, AY: Integer; const ABits: array of Byte;
  AR, AG, AB: Byte; ABold: Boolean);
var
  GX, GY, PX, PY, PW, PH: Integer;
begin
  { Scale the 8x16 bitmap into the cell. Integer steps: a column is PW pixels
    wide, so the mapping is the same on every machine. }
  PW := FCellW div AsciiGlyphW;
  if PW < 1 then
    PW := 1;
  PH := FCellH div AsciiGlyphH;
  if PH < 1 then
    PH := 1;
  for GY := 0 to AsciiGlyphH - 1 do
  begin
    if GY > High(ABits) then
      Break;
    for GX := 0 to AsciiGlyphW - 1 do
      if (ABits[GY] and (1 shl (7 - GX))) <> 0 then
      begin
        PX := AX + GX * PW;
        PY := AY + GY * PH;
        FillRectPx(PX, PY, PW, PH, AR, AG, AB);
        { BOLD: the bitmap font has one weight, so a bold cell is a second
          strike one pixel to the right - the classic double-strike. }
        if ABold then
          FillRectPx(PX + 1, PY, 1, PH, AR, AG, AB);
      end;
  end;
end;

procedure TRasterizer.DrawBraille(AX, AY: Integer; AMask: Byte;
  AR, AG, AB: Byte);
const
  { Braille dot bit -> (dx, dy) in the 2x4 cell. Dot 1 is top-left (bit 0),
    dots 1-3 are the left column, 4-6 the right, 7-8 the bottom pair. }
  DotDX: array[0..7] of Integer = (0, 0, 0, 1, 1, 1, 0, 1);
  DotDY: array[0..7] of Integer = (0, 1, 2, 0, 1, 2, 3, 3);
var
  I: Integer;
  DW, DH, PX, PY: Integer;
begin
  DW := FCellW div 2;
  DH := FCellH div 4;
  if DW < 1 then
    DW := 1;
  if DH < 1 then
    DH := 1;
  for I := 0 to 7 do
    if (AMask and (1 shl I)) <> 0 then
    begin
      PX := AX + DotDX[I] * DW;
      PY := AY + DotDY[I] * DH;
      FillRectPx(PX + 1, PY + 1, DW - 2, DH - 2, AR, AG, AB);
    end;
end;

procedure TRasterizer.DrawBox(AX, AY: Integer; ACode: Cardinal;
  AR, AG, AB: Byte);
var
  MidX, MidY, T: Integer;

  procedure HLine(AX1, AX2, AY1, AThick: Integer);
  begin
    FillRectPx(AX1, AY1, AX2 - AX1 + 1, AThick, AR, AG, AB);
  end;

  procedure VLine(AX1, AY1, AY2, AThick: Integer);
  begin
    FillRectPx(AX1, AY1, AThick, AY2 - AY1 + 1, AR, AG, AB);
  end;

begin
  { The line runs through the middle of the cell; heavy variants are 2px. }
  MidX := AX + FCellW div 2;
  MidY := AY + FCellH div 2;
  case ACode of
    $2500, $2508: HLine(AX, AX + FCellW - 1, MidY, 1);            { ─ ┈ }
    $2501:        HLine(AX, AX + FCellW - 1, MidY, 2);            { ━ }
    $2502:        VLine(MidX, AY, AY + FCellH - 1, 1);            { │ }
    $2503:        VLine(MidX, AY, AY + FCellH - 1, 2);            { ┃ }
    $2550:        HLine(AX, AX + FCellW - 1, MidY, 2);            { ═ }
    $250C:                                                        { ┌ }
      begin
        HLine(MidX, AX + FCellW - 1, MidY, 1);
        VLine(MidX, MidY, AY + FCellH - 1, 1);
      end;
    $2510:                                                        { ┐ }
      begin
        HLine(AX, MidX, MidY, 1);
        VLine(MidX, MidY, AY + FCellH - 1, 1);
      end;
    $2514:                                                        { └ }
      begin
        HLine(MidX, AX + FCellW - 1, MidY, 1);
        VLine(MidX, AY, MidY, 1);
      end;
    $2518:                                                        { ┘ }
      begin
        HLine(AX, MidX, MidY, 1);
        VLine(MidX, AY, MidY, 1);
      end;
    $251C:                                                        { ├ }
      begin
        HLine(MidX, AX + FCellW - 1, MidY, 1);
        VLine(MidX, AY, AY + FCellH - 1, 1);
      end;
    $2524:                                                        { ┤ }
      begin
        HLine(AX, MidX, MidY, 1);
        VLine(MidX, AY, AY + FCellH - 1, 1);
      end;
    $252C:                                                        { ┬ }
      begin
        HLine(AX, AX + FCellW - 1, MidY, 1);
        VLine(MidX, MidY, AY + FCellH - 1, 1);
      end;
    $2534:                                                        { ┴ }
      begin
        HLine(AX, AX + FCellW - 1, MidY, 1);
        VLine(MidX, AY, MidY, 1);
      end;
    $253C:                                                        { ┼ }
      begin
        HLine(AX, AX + FCellW - 1, MidY, 1);
        VLine(MidX, AY, AY + FCellH - 1, 1);
      end;
    $256D:                                                        { ╭ }
      begin
        { Rounded corner: draw the two arms and clip the inside corner. An
          exact arc is not worth it at 8 pixels; a chamfer reads the same. }
        HLine(MidX + 1, AX + FCellW - 1, MidY, 1);
        VLine(MidX, MidY + 1, AY + FCellH - 1, 1);
        FillRectPx(MidX, MidY, 1, 1, AR, AG, AB);
      end;
    $256E:                                                        { ╮ }
      begin
        HLine(AX, MidX - 1, MidY, 1);
        VLine(MidX, MidY + 1, AY + FCellH - 1, 1);
        FillRectPx(MidX, MidY, 1, 1, AR, AG, AB);
      end;
    $256F:                                                        { ╯ }
      begin
        HLine(AX, MidX - 1, MidY, 1);
        VLine(MidX, AY, MidY - 1, 1);
        FillRectPx(MidX, MidY, 1, 1, AR, AG, AB);
      end;
    $2570:                                                        { ╰ }
      begin
        HLine(MidX + 1, AX + FCellW - 1, MidY, 1);
        VLine(MidX, AY, MidY - 1, 1);
        FillRectPx(MidX, MidY, 1, 1, AR, AG, AB);
      end;
  else
    { An unknown box glyph: draw a mid dot so the border still reads as a line
      rather than vanishing. }
    FillRectPx(MidX, MidY, 1, 1, AR, AG, AB);
  end;
  T := 0;   { silence the unused warning for the local kept for clarity }
end;

procedure TRasterizer.DrawBlock(AX, AY: Integer; ACode: Cardinal;
  AR, AG, AB: Byte);
const
  { The 4x4 BAYER matrix - an ordered dither. Each entry is a threshold 0..15;
    a pixel is lit when its threshold is below the target coverage, which is
    what makes 25/50/75% come out as an even stipple rather than as diagonal
    stripes. }
  Bayer4: array[0..3, 0..3] of Byte = (
    ( 0,  8,  2, 10),
    (12,  4, 14,  6),
    ( 3, 11,  1,  9),
    (15,  7, 13,  5));
var
  W, H, I, J, N, Threshold, Density: Integer;

  { The block range is a rectangle cut out of the cell: `▁` is the bottom
    eighth, `▄` the bottom half, `▀` the top half, `▐` the right half. One
    helper per edge, all integer maths so the split lands on the same pixel
    every run. }
  procedure UpperEighths(AEighths: Integer);
  begin
    N := (H * AEighths) div 8;
    if N < 1 then N := 1;
    FillRectPx(AX, AY, W, N, AR, AG, AB);
  end;

  procedure LowerEighths(AEighths: Integer);
  begin
    N := (H * AEighths) div 8;
    if N < 1 then N := 1;
    FillRectPx(AX, AY + H - N, W, N, AR, AG, AB);
  end;

  procedure LeftEighths(AEighths: Integer);
  begin
    N := (W * AEighths) div 8;
    if N < 1 then N := 1;
    FillRectPx(AX, AY, N, H, AR, AG, AB);
  end;

  procedure RightEighths(AEighths: Integer);
  begin
    N := (W * AEighths) div 8;
    if N < 1 then N := 1;
    FillRectPx(AX + W - N, AY, N, H, AR, AG, AB);
  end;

begin
  W := FCellW;
  H := FCellH;
  case ACode of
    $2580: UpperEighths(4);                                   { ▀ upper half }
    $2581: LowerEighths(1);                                   { ▁ }
    $2582: LowerEighths(2);                                   { ▂ }
    $2583: LowerEighths(3);                                   { ▃ }
    $2584: LowerEighths(4);                                   { ▄ lower half }
    $2585: LowerEighths(5);                                   { ▅ }
    $2586: LowerEighths(6);                                   { ▆ }
    $2587: LowerEighths(7);                                   { ▇ }
    $2588: FillRectPx(AX, AY, W, H, AR, AG, AB);              { █ full block }
    $2589: LeftEighths(7);                                    { ▉ }
    $258A: LeftEighths(6);                                    { ▊ }
    $258B: LeftEighths(5);                                    { ▋ }
    $258C: LeftEighths(4);                                    { ▌ left half }
    $258D: LeftEighths(3);                                    { ▍ }
    $258E: LeftEighths(2);                                    { ▎ }
    $258F: LeftEighths(1);                                    { ▏ }
    $2590: RightEighths(4);                                   { ▐ right half }
    $2594: UpperEighths(1);                                   { ▔ }
    $2595: RightEighths(1);                                   { ▕ }
    $2591, $2592, $2593:                                      { ░ ▒ ▓ }
      begin
        { The three shades: 25%, 50%, 75% coverage, Bayer-dithered. }
        if ACode = $2591 then
          Density := 25
        else if ACode = $2592 then
          Density := 50
        else
          Density := 75;
        Threshold := (Density * 16) div 100;
        for J := 0 to H - 1 do
          for I := 0 to W - 1 do
            if Bayer4[J mod 4, I mod 4] < Threshold then
              FillRectPx(AX + I, AY + J, 1, 1, AR, AG, AB);
      end;
  else
    { An unhandled block must not pretend to be a FULL block - that is a solid
      rectangle where the operator asked for something else. }
    DrawPlaceholder(AX, AY, AR, AG, AB);
  end;
end;

function TRasterizer.DrawOther(AX, AY: Integer; ACode: Cardinal;
  AR, AG, AB: Byte): Boolean;
const
  { A dot is this wide and tall at the centre of the cell. }
  DotR = 1;
var
  CX, CY, I, W, H: Integer;
begin
  Result := True;
  CX := AX + FCellW div 2;
  CY := AY + FCellH div 2;
  W := FCellW;
  H := FCellH;
  case ACode of
    $00B7: { · } FillRectPx(CX, CY, 1, 1, AR, AG, AB);
    $2022: { • } FillRectPx(CX - DotR, CY - DotR, DotR * 2 + 1, DotR * 2 + 1,
      AR, AG, AB);
    $25E6: { ◦ } FillRectPx(CX - 1, CY - 1, 3, 1, AR, AG, AB);
    $25CB: { ○ }
      begin
        FillRectPx(CX - 2, CY - 2, 5, 1, AR, AG, AB);
        FillRectPx(CX - 2, CY + 2, 5, 1, AR, AG, AB);
        FillRectPx(CX - 2, CY - 1, 1, 3, AR, AG, AB);
        FillRectPx(CX + 2, CY - 1, 1, 3, AR, AG, AB);
      end;
    $2026: { … } for I := -2 to 2 do
      if I mod 2 = 0 then
        FillRectPx(CX + I, CY, 1, 1, AR, AG, AB);
    $2014: { — } FillRectPx(AX + 1, CY, W - 2, 1, AR, AG, AB);
    $00BB: { » }
      begin
        FillRectPx(CX - 2, CY - 2, 1, 1, AR, AG, AB);
        FillRectPx(CX - 1, CY - 1, 1, 1, AR, AG, AB);
        FillRectPx(CX - 2, CY, 1, 1, AR, AG, AB);
        FillRectPx(CX, CY - 2, 1, 1, AR, AG, AB);
        FillRectPx(CX + 1, CY - 1, 1, 1, AR, AG, AB);
        FillRectPx(CX, CY, 1, 1, AR, AG, AB);
      end;
    $2192: { → }
      begin
        FillRectPx(AX + 1, CY, W - 3, 1, AR, AG, AB);
        FillRectPx(CX + 1, CY - 1, 1, 1, AR, AG, AB);
        FillRectPx(CX + 2, CY - 2, 1, 1, AR, AG, AB);
        FillRectPx(CX + 1, CY + 1, 1, 1, AR, AG, AB);
        FillRectPx(CX + 2, CY + 2, 1, 1, AR, AG, AB);
      end;
    $25B2: { ▲ }
      begin
        FillRectPx(CX, AY + 3, 1, 1, AR, AG, AB);
        FillRectPx(CX - 1, AY + 4, 3, 1, AR, AG, AB);
        FillRectPx(CX - 2, AY + 5, 5, 1, AR, AG, AB);
        FillRectPx(CX - 3, AY + 6, 7, 1, AR, AG, AB);
      end;
    $25BC: { ▼ }
      begin
        FillRectPx(CX - 3, AY + H - 7, 7, 1, AR, AG, AB);
        FillRectPx(CX - 2, AY + H - 6, 5, 1, AR, AG, AB);
        FillRectPx(CX - 1, AY + H - 5, 3, 1, AR, AG, AB);
        FillRectPx(CX, AY + H - 4, 1, 1, AR, AG, AB);
      end;
    $25B6: { ▶ }
      begin
        FillRectPx(CX - 2, CY - 2, 1, 1, AR, AG, AB);
        FillRectPx(CX - 2, CY - 1, 2, 1, AR, AG, AB);
        FillRectPx(CX - 2, CY, 3, 1, AR, AG, AB);
        FillRectPx(CX - 2, CY + 1, 2, 1, AR, AG, AB);
        FillRectPx(CX - 2, CY + 2, 1, 1, AR, AG, AB);
      end;
    $2713: { ✓ }
      begin
        FillRectPx(CX - 3, CY, 1, 1, AR, AG, AB);
        FillRectPx(CX - 2, CY + 1, 1, 1, AR, AG, AB);
        FillRectPx(CX - 1, CY + 2, 1, 1, AR, AG, AB);
        FillRectPx(CX, CY + 1, 1, 1, AR, AG, AB);
        FillRectPx(CX + 1, CY, 1, 1, AR, AG, AB);
        FillRectPx(CX + 2, CY - 1, 1, 1, AR, AG, AB);
        FillRectPx(CX + 3, CY - 2, 1, 1, AR, AG, AB);
      end;
    $2717: { ✗ }
      begin
        FillRectPx(CX - 2, CY - 2, 1, 1, AR, AG, AB);
        FillRectPx(CX - 1, CY - 1, 1, 1, AR, AG, AB);
        FillRectPx(CX, CY, 1, 1, AR, AG, AB);
        FillRectPx(CX + 1, CY + 1, 1, 1, AR, AG, AB);
        FillRectPx(CX + 2, CY + 2, 1, 1, AR, AG, AB);
        FillRectPx(CX + 2, CY - 2, 1, 1, AR, AG, AB);
        FillRectPx(CX + 1, CY - 1, 1, 1, AR, AG, AB);
        FillRectPx(CX - 1, CY + 1, 1, 1, AR, AG, AB);
        FillRectPx(CX - 2, CY + 2, 1, 1, AR, AG, AB);
      end;
    $276F: { ❯ }
      begin
        FillRectPx(CX - 2, CY - 2, 1, 1, AR, AG, AB);
        FillRectPx(CX - 1, CY - 1, 1, 1, AR, AG, AB);
        FillRectPx(CX, CY, 1, 1, AR, AG, AB);
        FillRectPx(CX - 1, CY + 1, 1, 1, AR, AG, AB);
        FillRectPx(CX - 2, CY + 2, 1, 1, AR, AG, AB);
      end;
    $2605: { ★ }
      begin
        FillRectPx(CX, CY - 3, 1, 2, AR, AG, AB);
        FillRectPx(CX - 3, CY - 1, 7, 2, AR, AG, AB);
        FillRectPx(CX - 1, CY + 1, 3, 1, AR, AG, AB);
        FillRectPx(CX - 2, CY + 2, 1, 1, AR, AG, AB);
        FillRectPx(CX + 2, CY + 2, 1, 1, AR, AG, AB);
      end;
  else
    Result := False;
  end;
end;

procedure TRasterizer.DrawPlaceholder(AX, AY: Integer; AR, AG, AB: Byte);
begin
  { A glyph the renderer cannot draw must be VISIBLE, not a blank cell. A
    small box says "something was here" without pretending to be the glyph. }
  FillRectPx(AX + 2, AY + 2, FCellW - 4, 1, AR, AG, AB);
  FillRectPx(AX + 2, AY + FCellH - 3, FCellW - 4, 1, AR, AG, AB);
  FillRectPx(AX + 2, AY + 2, 1, FCellH - 4, AR, AG, AB);
  FillRectPx(AX + FCellW - 3, AY + 2, 1, FCellH - 4, AR, AG, AB);
end;

function TRasterizer.Render(ASurface: TSurfaceMemory;
  ATheme: TTheme): TFPMemoryImage;
var
  X, Y: Integer;
  Cell: TCell;
  CP: Cardinal;
  FgR, FgG, FgB, BgR, BgG, BgB: Byte;
  BgIdx: Byte;
begin
  FImg := TFPMemoryImage.Create(ASurface.Width * FCellW,
    ASurface.Height * FCellH);
  Result := FImg;
  for Y := 0 to ASurface.Height - 1 do
    for X := 0 to ASurface.Width - 1 do
    begin
      Cell := ASurface.CellAt(X, Y);
      { sfScreenBg means "the app background", not a palette entry. }
      BgIdx := Cell.Attr.Bg;
      if sfScreenBg in Cell.Attr.Style then
        BgIdx := ATheme.Bg;
      PaletteRGB(BgIdx, BgR, BgG, BgB);
      PaletteRGB(Cell.Attr.Fg, FgR, FgG, FgB);

      FillRectPx(X * FCellW, Y * FCellH, FCellW, FCellH, BgR, BgG, BgB);

      if Cell.Ch = '' then
        Continue;
      CP := Ord(Cell.Ch[1]);
      if Cell.Ch = ' ' then
        Continue;
      if CP < 128 then
      begin
        if (CP >= 32) and (CP <= 126) then
          DrawGlyphBits(X * FCellW, Y * FCellH, AsciiGlyphs[CP], FgR, FgG, FgB,
            sfBold in Cell.Attr.Style)
        else
          DrawPlaceholder(X * FCellW, Y * FCellH, FgR, FgG, FgB);
      end
      else if (CP >= $2800) and (CP <= $28FF) then
        DrawBraille(X * FCellW, Y * FCellH, Byte((CP - $2800) and $FF),
          FgR, FgG, FgB)
      else if (CP >= $2500) and (CP <= $257F) then
        DrawBox(X * FCellW, Y * FCellH, CP, FgR, FgG, FgB)
      else if (CP >= $2580) and (CP <= $259F) then
        DrawBlock(X * FCellW, Y * FCellH, CP, FgR, FgG, FgB)
      else if not DrawOther(X * FCellW, Y * FCellH, CP, FgR, FgG, FgB) then
        DrawPlaceholder(X * FCellW, Y * FCellH, FgR, FgG, FgB);
    end;
end;

function WritePng(AImage: TFPMemoryImage; const APath: string): Boolean;
var
  W: TFPWriterPNG;
begin
  Result := False;
  if AImage = nil then
    Exit;
  W := TFPWriterPNG.Create;
  try
    W.Indexed := False;
    W.WordSized := False;
    try
      AImage.SaveToFile(APath, W);
      Result := True;
    except
      Result := False;
    end;
  finally
    W.Free;
  end;
end;

end.
