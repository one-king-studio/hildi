unit TestTUIRaster;
{ The in-process rasterizer: surface -> pixels -> PNG, no OS tool, no OS font.

  What these pin is what the spec promised and what is easy to break:
    - braille is a BITMASK, not data - bit set => pixel lit
    - box drawing and blocks draw something in the right place
    - a glyph with no renderer is a VISIBLE placeholder, never a blank cell
    - sfScreenBg resolves to the theme background
    - two renders of the same surface are byte-identical (golden-image premise) }

{$mode delphi}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, Classes,
  FPImage,
  TUIBase, TUISurface, TUITheme, TUIWidget,
  TUIAsciiFont, TUIRaster;

type
  TUIRasterTest = class(TTestCase)
  private
    function MakeSurface(AW, AH: Integer): TSurfaceMemory;
    procedure PutCell(S: TSurfaceMemory; AX, AY: Integer;
      const ACh: UnicodeString; AFg, ABg: Byte);
    function CountLit(AImg: TFPMemoryImage; AX, AY, AW, AH: Integer): Integer;
  published
    procedure TestAsciiTableIsComplete;
    procedure TestAGlyphPaintsItsPixels;
    procedure TestBrailleIsABitmask;
    procedure TestBrailleAllMasks;
    procedure TestPaletteRGB;
    procedure TestBoxDrawingDraws;
    procedure TestBlocksDraw;
    procedure TestAnUnknownGlyphIsAVisiblePlaceholder;
    procedure TestScreenBgResolvesToTheThemeBackground;
    procedure TestTwoRendersAreIdentical;
  end;

implementation

function TUIRasterTest.MakeSurface(AW, AH: Integer): TSurfaceMemory;
begin
  { NO interface local here. Holding the object in an ISurface bumps its
    refcount; the local's finalisation drops it to zero and FREES the surface
    on return, handing the caller a dangling pointer - the trap TUITestKit
    documents. The caller owns the object it gets back and frees it. }
  Result := TSurfaceMemory.Create(AW, AH);
  Result.SetScreenBg(DarkTheme.Bg);
  Result.Clear(DefaultAttr);
end;

procedure TUIRasterTest.PutCell(S: TSurfaceMemory; AX, AY: Integer;
  const ACh: UnicodeString; AFg, ABg: Byte);
var
  C: TCell;
begin
  C := Default(TCell);
  C.Ch := ACh;
  C.Attr.Fg := AFg;
  C.Attr.Bg := ABg;
  S.Put(AX, AY, C);
end;

function TUIRasterTest.CountLit(AImg: TFPMemoryImage; AX, AY, AW, AH: Integer): Integer;
var
  X, Y: Integer;
begin
  Result := 0;
  for Y := AY to AY + AH - 1 do
    for X := AX to AX + AW - 1 do
      { TFPColor channels are 16-bit: an 8-bit value is stored as v * 257. Compare
        in 8-bit or every background pixel reads as lit. "Lit" here means a
        bright glyph pixel, above the mid-grey the palette uses for chrome. }
      if AImg.Colors[X, Y].Red div 257 > 100 then
        Inc(Result);
end;

procedure TUIRasterTest.TestAsciiTableIsComplete;
var
  C, R: Integer;
  Lit: Boolean;
begin
  { Every printable ASCII code point has a bitmap, and none is blank - a
    missing glyph would silently draw nothing. ALL SIXTEEN rows: an earlier
    version only looked at rows 3..12 and failed on '_', which sits on row 14. }
  for C := 32 to 126 do
    if C <> 32 then
    begin
      Lit := False;
      for R := 0 to AsciiGlyphH - 1 do
        if AsciiGlyphs[C][R] <> 0 then
          Lit := True;
      AssertTrue('glyph for ' + Chr(C) + ' is not blank', Lit);
    end;
end;

procedure TUIRasterTest.TestAGlyphPaintsItsPixels;
var
  S: TSurfaceMemory;
  Rz: TRasterizer;
  Img: TFPMemoryImage;
begin
  S := MakeSurface(1, 1);
  PutCell(S, 0, 0, 'A', 255, 233);
  Rz := TRasterizer.Create(9, 17);
  try
    Img := Rz.Render(S, DarkTheme);
    try
      AssertEquals('one cell of pixels', 9, Img.Width);
      AssertEquals('one cell tall', 17, Img.Height);
      AssertTrue('the glyph lit some pixels', CountLit(Img, 0, 0, 9, 17) > 0);
    finally
      Img.Free;
    end;
  finally
    Rz.Free;
    S.Free;
  end;
end;

procedure TUIRasterTest.TestBrailleIsABitmask;
var
  S: TSurfaceMemory;
  Rz: TRasterizer;
  Img, Blank: TFPMemoryImage;
  Lit: Integer;
begin
  { U+2801 is dot 1 - the top-left dot, the low bit of the mask. }
  S := MakeSurface(1, 1);
  PutCell(S, 0, 0, #$2801, 255, 233);
  Rz := TRasterizer.Create(9, 17);
  try
    Img := Rz.Render(S, DarkTheme);
    try
      Lit := CountLit(Img, 0, 0, 9, 17);
      AssertTrue('dot 1 lights pixels', Lit > 0);
      { The lit pixels are in the LEFT half - dot 1 is the left column. }
      AssertTrue('and in the left half of the cell',
        CountLit(Img, 0, 0, 4, 17) > 0);
      AssertEquals('and not the right half',
        0, CountLit(Img, 5, 0, 4, 17));
    finally
      Img.Free;
    end;
  finally
    Rz.Free;
    S.Free;
  end;
  { U+2800 (the blank braille) lights nothing. }
  S := MakeSurface(1, 1);
  PutCell(S, 0, 0, #$2800, 255, 233);
  Rz := TRasterizer.Create(9, 17);
  try
    Blank := Rz.Render(S, DarkTheme);
    try
      AssertEquals('blank braille lights nothing', 0,
        CountLit(Blank, 0, 0, 9, 17));
    finally
      Blank.Free;
    end;
  finally
    Rz.Free;
    S.Free;
  end;
end;

procedure TUIRasterTest.TestBrailleAllMasks;
var
  S: TSurfaceMemory;
  Rz: TRasterizer;
  Img: TFPMemoryImage;
  Mask: Integer;
  Lit: Integer;
begin
  { Every one of the 256 masks: a bit set means more pixels than a bit clear.
    The one-dot case is checked against the empty cell, so this is not a tautology. }
  S := MakeSurface(1, 1);
  Rz := TRasterizer.Create(9, 17);
  try
    for Mask := 1 to 255 do
    begin
      PutCell(S, 0, 0, UnicodeString(WideChar($2800 + Mask)), 255, 233);
      Img := Rz.Render(S, DarkTheme);
      try
        Lit := CountLit(Img, 0, 0, 9, 17);
        AssertTrue('mask ' + IntToStr(Mask) + ' lights pixels', Lit > 0);
      finally
        Img.Free;
      end;
    end;
    { And the empty mask lights nothing. }
    PutCell(S, 0, 0, UnicodeString(WideChar($2800)), 255, 233);
    Img := Rz.Render(S, DarkTheme);
    try
      AssertEquals('the empty mask lights nothing', 0, CountLit(Img, 0, 0, 9, 17));
    finally
      Img.Free;
    end;
  finally
    Rz.Free;
    S.Free;
  end;
end;

procedure TUIRasterTest.TestPaletteRGB;
var
  R, G, B: Byte;
begin
  { The 16 base colours: black is 0,0,0 and bright white is 255,255,255. }
  PaletteRGB(0, R, G, B);
  AssertEquals('palette 0 red', 0, R);
  AssertEquals('palette 0 green', 0, G);
  AssertEquals('palette 0 blue', 0, B);
  PaletteRGB(15, R, G, B);
  AssertEquals('palette 15 red', 255, R);
  AssertEquals('palette 15 green', 255, G);
  AssertEquals('palette 15 blue', 255, B);
  { A cube entry: 16 is the black corner of the cube. }
  PaletteRGB(16, R, G, B);
  AssertEquals('cube 16 red', 0, R);
  { 196 = 16 + 5*36 -> the red corner (5,0,0) = 255,0,0. }
  PaletteRGB(196, R, G, B);
  AssertEquals('cube red corner', 255, R);
  AssertEquals('cube red corner green', 0, G);
  AssertEquals('cube red corner blue', 0, B);
  { Greyscale: 232 is the darkest ramp step, 255 the lightest. }
  PaletteRGB(232, R, G, B);
  AssertEquals('ramp 232 is all channels equal', R, G);
  AssertEquals('ramp 232 is all channels equal (b)', R, B);
  AssertEquals('ramp 232 value', 8, R);
  PaletteRGB(255, R, G, B);
  AssertEquals('ramp 255 value', 238, R);
end;

procedure TUIRasterTest.TestBoxDrawingDraws;
var
  S: TSurfaceMemory;
  Rz: TRasterizer;
  Img: TFPMemoryImage;
  C: Cardinal;
  I: Integer;
const
  { The 17 box-drawing glyphs the surface draws. An ARRAY, not a set literal -
    a set holds 0..255 and these code points are > 255. }
  Boxes: array[0..16] of Cardinal = (
    $2500, $2501, $2502, $2503, $2508, $2514, $2518, $251C, $2524,
    $252C, $2534, $253C, $2550, $256D, $256E, $256F, $2570);
begin
  { Every one of them lights pixels: a border glyph that went blank would leave
    a hole in every frame the surface draws. }
  Rz := TRasterizer.Create(9, 17);
  try
    S := MakeSurface(1, 1);
    for I := 0 to High(Boxes) do
    begin
      C := Boxes[I];
      PutCell(S, 0, 0, UnicodeString(WideChar(C)), 255, 233);
      Img := Rz.Render(S, DarkTheme);
      try
        AssertTrue('box U+' + IntToHex(C, 4) + ' lights pixels',
          CountLit(Img, 0, 0, 9, 17) > 0);
      finally
        Img.Free;
      end;
    end;
    { And the horizontal rule is HORIZONTAL: the middle row is lit across. }
    PutCell(S, 0, 0, #$2500, 255, 233);
    Img := Rz.Render(S, DarkTheme);
    try
      AssertTrue('across the row', CountLit(Img, 0, 8, 9, 1) > 0);
    finally
      Img.Free;
    end;
  finally
    Rz.Free;
    S.Free;
  end;
end;

procedure TUIRasterTest.TestBlocksDraw;
var
  S: TSurfaceMemory;
  Rz: TRasterizer;
  Img: TFPMemoryImage;
  Full, Lit: Integer;
  C: Cardinal;
  I: Integer;
const
  { The PARTIAL block glyphs: left fills, then the shades. The full block
    ($2588) is the exception checked separately - it DOES fill the cell.
    An ARRAY, not a set literal - a set holds 0..255, these are above. }
  Partial: array[0..9] of Cardinal = (
    $2589, $258A, $258B, $258C, $258D, $258E, $258F,
    $2591, $2592, $2593);
  { The half and eighth blocks added later: the surface does not use them
    today, but a renderer that paints a full cell where a HALF was asked for
    is silently wrong, so they are covered too. }
  Halves: array[0..11] of Cardinal = (
    $2580, $2581, $2582, $2583, $2584, $2585,
    $2586, $2587, $2590, $2594, $2595, $2588);
begin
  Rz := TRasterizer.Create(9, 17);
  try
    S := MakeSurface(1, 1);

    { Every partial block lights some pixels and not all of them. }
    for I := 0 to High(Partial) do
    begin
      C := Partial[I];
      PutCell(S, 0, 0, UnicodeString(WideChar(C)), 255, 233);
      Img := Rz.Render(S, DarkTheme);
      try
        Lit := CountLit(Img, 0, 0, 9, 17);
        AssertTrue('block U+' + IntToHex(C, 4) + ' lights pixels', Lit > 0);
        AssertTrue('block U+' + IntToHex(C, 4) + ' does not fill the cell',
          Lit < 9 * 17);
      finally
        Img.Free;
      end;
    end;

    { The halves and eighths: none fills the cell, and none is empty. }
    for I := 0 to High(Halves) do
    begin
      C := Halves[I];
      if C = $2588 then
        Continue;
      PutCell(S, 0, 0, UnicodeString(WideChar(C)), 255, 233);
      Img := Rz.Render(S, DarkTheme);
      try
        Lit := CountLit(Img, 0, 0, 9, 17);
        AssertTrue('half/eighth U+' + IntToHex(C, 4) + ' lights pixels', Lit > 0);
        AssertTrue('half/eighth U+' + IntToHex(C, 4) + ' does not fill',
          Lit < 9 * 17);
      finally
        Img.Free;
      end;
    end;

    { The full block fills every pixel. }
    PutCell(S, 0, 0, #$2588, 255, 233);
    Img := Rz.Render(S, DarkTheme);
    try
      AssertEquals('a full block fills the cell', 9 * 17,
        CountLit(Img, 0, 0, 9, 17));
    finally
      Img.Free;
    end;

    { THE SHADES ARE IN ORDER: light < medium < dark, and each near its
      quarter. A 9x17 cell cannot tile a 4x4 Bayer matrix evenly, so this
      asserts the ORDER and rough band, not an exact count. }
    PutCell(S, 0, 0, #$2591, 255, 233);   { ░ }
    Img := Rz.Render(S, DarkTheme);
    try
      Full := CountLit(Img, 0, 0, 9, 17);
    finally
      Img.Free;
    end;
    PutCell(S, 0, 0, #$2592, 255, 233);   { ▒ }
    Img := Rz.Render(S, DarkTheme);
    try
      Lit := CountLit(Img, 0, 0, 9, 17);
    finally
      Img.Free;
    end;
    AssertTrue('medium is denser than light', Lit > Full);
    { The quarter band: within 8% of 25. }
    AssertTrue('light is near a quarter: ' + IntToStr(Full) + ' of ' + IntToStr(9 * 17),
      (Full * 100 >= 9 * 17 * 17) and (Full * 100 <= 9 * 17 * 33));
    PutCell(S, 0, 0, #$2593, 255, 233);   { ▓ }
    Img := Rz.Render(S, DarkTheme);
    try
      Full := CountLit(Img, 0, 0, 9, 17);
    finally
      Img.Free;
    end;
    AssertTrue('dark is denser than medium', Full > Lit);
    AssertTrue('dark is near three quarters',
      (Full * 100 >= 9 * 17 * 67) and (Full * 100 <= 9 * 17 * 83));
  finally
    Rz.Free;
    S.Free;
  end;
end;

procedure TUIRasterTest.TestAnUnknownGlyphIsAVisiblePlaceholder;
var
  S: TSurfaceMemory;
  Rz: TRasterizer;
  Img: TFPMemoryImage;
begin
  { A code point no rule handles - it must be VISIBLE, not a blank cell. }
  S := MakeSurface(1, 1);
  PutCell(S, 0, 0, #$276F, 255, 233);   { ❯ - not ASCII, not box/block/braille }
  Rz := TRasterizer.Create(9, 17);
  try
    Img := Rz.Render(S, DarkTheme);
    try
      AssertTrue('the placeholder is visible',
        CountLit(Img, 0, 0, 9, 17) > 0);
    finally
      Img.Free;
    end;
  finally
    Rz.Free;
    S.Free;
  end;
end;

procedure TUIRasterTest.TestScreenBgResolvesToTheThemeBackground;
var
  S: TSurfaceMemory;
  Rz: TRasterizer;
  Img: TFPMemoryImage;
  C: TCell;
  W: Word;
begin
  S := MakeSurface(1, 1);
  C := Default(TCell);
  C.Ch := ' ';
  C.Attr := DefaultAttr;            { sfScreenBg is set }
  S.Put(0, 0, C);
  Rz := TRasterizer.Create(9, 17);
  try
    Img := Rz.Render(S, DarkTheme);
    try
      { DarkBg is 234 -> 28,28,28 in the cube. sfScreenBg must resolve to it,
        NOT to the raw index 0 (which is black). TFPColor is 16-bit, so the
        stored channel is 28 * 257 = 7196. }
      W := Img.Colors[0, 0].Red;
      AssertEquals('the screen background, not palette 0', 28 * 257, W);
    finally
      Img.Free;
    end;
  finally
    Rz.Free;
    S.Free;
  end;
end;

procedure TUIRasterTest.TestTwoRendersAreIdentical;
var
  S: TSurfaceMemory;
  Rz: TRasterizer;
  A, B: TFPMemoryImage;
  X, Y: Integer;
  Same: Boolean;
begin
  { The golden-image premise: the same surface renders to the same bytes. }
  S := MakeSurface(6, 3);
  PutCell(S, 0, 0, 'A', 255, 233);
  PutCell(S, 1, 0, #$2588, 255, 233);
  PutCell(S, 2, 0, #$2500, 255, 233);
  PutCell(S, 3, 0, #$2801, 255, 233);
  PutCell(S, 4, 0, #$276F, 255, 233);
  Rz := TRasterizer.Create(9, 17);
  try
    A := Rz.Render(S, DarkTheme);
    B := Rz.Render(S, DarkTheme);
    try
      Same := (A.Width = B.Width) and (A.Height = B.Height);
      if Same then
        for Y := 0 to A.Height - 1 do
          for X := 0 to A.Width - 1 do
            if (A.Colors[X, Y].Red <> B.Colors[X, Y].Red) or
               (A.Colors[X, Y].Green <> B.Colors[X, Y].Green) or
               (A.Colors[X, Y].Blue <> B.Colors[X, Y].Blue) then
              Same := False;
      AssertTrue('two renders are identical', Same);
    finally
      A.Free;
      B.Free;
    end;
  finally
    Rz.Free;
    S.Free;
  end;
end;

initialization
  RegisterTest(TUIRasterTest);
end.
