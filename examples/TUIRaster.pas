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
      AR, AG, AB: Byte);
    procedure DrawBraille(AX, AY: Integer; AMask: Byte; AR, AG, AB: Byte);
    procedure DrawBox(AX, AY: Integer; ACode: Cardinal; AR, AG, AB: Byte);
    procedure DrawBlock(AX, AY: Integer; ACode: Cardinal; AR, AG, AB: Byte);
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
  AR, AG, AB: Byte);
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
var
  W, H, I, J: Integer;
  Density: Integer;
begin
  W := FCellW;
  H := FCellH;
  case ACode of
    $2588: FillRectPx(AX, AY, W, H, AR, AG, AB);                  { █ }
    $2589: FillRectPx(AX, AY, (W * 7) div 8, H, AR, AG, AB);      { ▉ }
    $258A: FillRectPx(AX, AY, (W * 6) div 8, H, AR, AG, AB);      { ▊ }
    $258B: FillRectPx(AX, AY, (W * 5) div 8, H, AR, AG, AB);      { ▋ }
    $258C: FillRectPx(AX, AY, W div 2, H, AR, AG, AB);            { ▌ }
    $258D: FillRectPx(AX, AY, (W * 3) div 8, H, AR, AG, AB);      { ▍ }
    $258E: FillRectPx(AX, AY, (W * 2) div 8, H, AR, AG, AB);      { ▎ }
    $258F: FillRectPx(AX, AY, W div 8, H, AR, AG, AB);            { ▏ }
    $2591, $2592, $2593:                                          { ░ ▒ ▓ }
      begin
        { Dither by an integer pattern - 25%, 50%, 75% coverage. }
        if ACode = $2591 then
          Density := 25
        else if ACode = $2592 then
          Density := 50
        else
          Density := 75;
        for J := 0 to H - 1 do
          for I := 0 to W - 1 do
            if ((I * 4 + J * 4) mod 16) < (Density * 16) div 100 then
              FillRectPx(AX + I, AY + J, 1, 1, AR, AG, AB);
      end;
  else
    FillRectPx(AX, AY, W, H, AR, AG, AB);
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
          DrawGlyphBits(X * FCellW, Y * FCellH, AsciiGlyphs[CP], FgR, FgG, FgB)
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
      else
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
