unit TUITheme;
{ Named colour roles for the widget kit, so widgets do not hard-code attributes.
  Indices are 256-colour palette entries (see TAttr).

  Every role paints the app's screen background (sfScreenBg) rather than its own
  Bg index, so text never sits on a mismatched box; the app sets that background
  from TTheme.Bg. The theme itself is chosen by TThemeMode: detected from the
  terminal (auto) or forced (dark/light). }

{$mode delphi}{$H+}

interface

uses
  TUIBase;

type
  TTheme = record
    Bg: Byte;         // the app background painted for sfScreenBg cells
    RaisedBg: Byte;   // slightly lighter: user bubble, input box
    SunkenBg: Byte;   // slightly darker: tool output
    Base: TAttr;      // screen background
    Panel: TAttr;     // panel / box background
    Border: TAttr;    // box-drawing frame
    Title: TAttr;     // panel title
    Text: TAttr;      // primary text
    Muted: TAttr;     // secondary text
    Accent: TAttr;    // focus / selection
    AccentSoft: TAttr; // a quieter accent, for large areas of selection
    Warn: TAttr;      // tool / caution
    Error: TAttr;
    Success: TAttr;
  end;

  { How the theme is chosen: detect from the terminal (auto) or force one,
    regardless of the system's own setting. }
  TThemeMode = (tmAuto, tmDark, tmLight);

const
  DarkBg = 234;    // #1c1c1c - a neutral near-black
  LightBg = 255;   // #eeeeee

function DarkTheme: TTheme;
function LightTheme: TTheme;

{ Pick a theme: force dark/light, or follow the detected terminal background. }
function SelectTheme(AMode: TThemeMode; ALightDetected: Boolean): TTheme;

{ Parse `dark`/`light`/`auto` (anything else is auto). }
function ThemeModeFromString(const S: string): TThemeMode;
function ThemeModeName(AMode: TThemeMode): string;

{ Move a role onto an explicit background (a raised or sunken surface) instead
  of the app's screen background. }
function OnBg(const AAttr: TAttr; ABg: Byte): TAttr;
{ Add rendition flags to a role. }
function WithStyle(const AAttr: TAttr; AStyle: TStyle): TAttr;

{ The 256-colour index a TAttr stores, as RGB. ONE implementation, here: it is
  the xterm palette, and both the SVG writer and the rasterizer need it - it
  used to be copied into examples/tui_shots.pas, which is the copy this ends.

  0..15 base ANSI, 16..231 the 6x6x6 cube, 232..255 the greyscale ramp. }
procedure PaletteRGB(AIndex: Byte; out R, G, B: Byte);

implementation

uses
  SysUtils;

function MakeAttr(AFg: Byte; AStyle: TStyle = []): TAttr;
begin
  { All roles use the app's screen background (sfScreenBg), so the UI does not
    paint a second, mismatched grey behind the text. }
  Result := DefaultAttr;
  Result.Fg := AFg;
  Result.Style := AStyle + [sfScreenBg];
end;

function DarkTheme: TTheme;
begin
  Result.Bg := DarkBg;
  Result.RaisedBg := 235;
  Result.SunkenBg := 233;
  Result.Base := MakeAttr(252);
  Result.Panel := MakeAttr(252);
  Result.Border := MakeAttr(240);
  Result.Title := MakeAttr(81, [sfBold]);
  Result.Text := MakeAttr(252);
  Result.Muted := MakeAttr(244, [sfDim]);
  Result.Accent := MakeAttr(81, [sfBold]);
  Result.AccentSoft := MakeAttr(74);
  Result.Warn := MakeAttr(215);
  Result.Error := MakeAttr(203, [sfBold]);
  Result.Success := MakeAttr(114, [sfBold]);
end;

function LightTheme: TTheme;
begin
  Result.Bg := LightBg;
  Result.RaisedBg := 254;
  Result.SunkenBg := 252;
  Result.Base := MakeAttr(235);
  Result.Panel := MakeAttr(235);
  Result.Border := MakeAttr(245);
  Result.Title := MakeAttr(25, [sfBold]);
  Result.Text := MakeAttr(235);
  Result.Muted := MakeAttr(242, [sfDim]);
  Result.Accent := MakeAttr(25, [sfBold]);
  Result.AccentSoft := MakeAttr(31);
  Result.Warn := MakeAttr(130);
  Result.Error := MakeAttr(160, [sfBold]);
  Result.Success := MakeAttr(28, [sfBold]);
end;

function SelectTheme(AMode: TThemeMode; ALightDetected: Boolean): TTheme;
begin
  case AMode of
    tmDark:
      Result := DarkTheme;
    tmLight:
      Result := LightTheme;
  else
    if ALightDetected then
      Result := LightTheme
    else
      Result := DarkTheme;
  end;
end;

function ThemeModeFromString(const S: string): TThemeMode;
begin
  if SameText(S, 'dark') then
    Result := tmDark
  else if SameText(S, 'light') then
    Result := tmLight
  else
    Result := tmAuto;
end;

function ThemeModeName(AMode: TThemeMode): string;
begin
  case AMode of
    tmDark:
      Result := 'dark';
    tmLight:
      Result := 'light';
  else
    Result := 'auto';
  end;
end;

function OnBg(const AAttr: TAttr; ABg: Byte): TAttr;
begin
  { Move a role onto an explicit background (a raised or sunken surface) instead
    of the app's screen background. }
  Result := AAttr;
  Exclude(Result.Style, sfScreenBg);
  Result.Bg := ABg;
end;

function WithStyle(const AAttr: TAttr; AStyle: TStyle): TAttr;
begin
  Result := AAttr;
  Result.Style := Result.Style + AStyle;
end;

procedure PaletteRGB(AIndex: Byte; out R, G, B: Byte);
var
  V: Integer;
begin
  if AIndex < 16 then
  begin
    { The 16 base ANSI colours, at xterm's values. }
    case AIndex of
      0:  begin R := 0;   G := 0;   B := 0;   end;
      1:  begin R := 128; G := 0;   B := 0;   end;
      2:  begin R := 0;   G := 128; B := 0;   end;
      3:  begin R := 128; G := 128; B := 0;   end;
      4:  begin R := 0;   G := 0;   B := 128; end;
      5:  begin R := 128; G := 0;   B := 128; end;
      6:  begin R := 0;   G := 128; B := 128; end;
      7:  begin R := 192; G := 192; B := 192; end;
      8:  begin R := 128; G := 128; B := 128; end;
      9:  begin R := 255; G := 0;   B := 0;   end;
      10: begin R := 0;   G := 255; B := 0;   end;
      11: begin R := 255; G := 255; B := 0;   end;
      12: begin R := 0;   G := 0;   B := 255; end;
      13: begin R := 255; G := 0;   B := 255; end;
      14: begin R := 0;   G := 255; B := 255; end;
    else begin R := 255; G := 255; B := 255; end;
    end;
  end
  else if AIndex < 232 then
  begin
    { The 6x6x6 cube: 0 stays 0, otherwise 55 + 40 * level. }
    V := AIndex - 16;
    if V div 36 = 0 then R := 0 else R := 55 + 40 * (V div 36);
    if (V div 6) mod 6 = 0 then G := 0 else G := 55 + 40 * ((V div 6) mod 6);
    if V mod 6 = 0 then B := 0 else B := 55 + 40 * (V mod 6);
  end
  else
  begin
    { The 24-step greyscale ramp, 8 apart. }
    V := 8 + 10 * (AIndex - 232);
    R := V; G := V; B := V;
  end;
end;

end.
