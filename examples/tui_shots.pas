program tui_shots;
{ Render a TUI screen to something you can LOOK AT.

  Why this exists: every widget in src/tui is verified by arithmetic and unit
  tests, and none of it has ever been seen. Six times a component was correct in
  isolation and broken in assembly, and the operator found it by opening the
  app. A text dump (RowText) catches geometry; it cannot answer "does this read
  as an inset well". This turns a screen into an IMAGE, so a human and a
  machine can both look at it and say what is wrong.

  Two stages, because the rasterizer is the platform's:
      tui-shots <screen> <out.svg> [WxH]   this program: widgets -> SVG
      scripts/shoot.sh <screen>            adds the SVG -> PNG step (qlmanage)

  SCREENS
    provider        the provider add/edit dialog, centred
    agent           the agent add/edit dialog, centred
    app             the chat panel alone (the shell, no dialog)
    app+agent       the composite: chat panel, dimmed, with the agent dialog
                    centred over it - the way the operator actually sees it

  DIMENSIONS
    Optional third argument, "100x34" (cells). The default is 100x34. A wider
    window reflows the panels, which is the point: a layout bug at 80 columns
    is invisible at 120.

  Each run also writes <out>.cells.txt: one line per cell, "x,y,char,U+XXXX".
  That is the machine-readable half - a lost glyph or a mis-sized box is a diff
  there, not an opinion about a picture.

  The pipeline is a CONSUMER of the library: it lives in examples/ and builds
  with -Fu to src/tui, never the other way round.

  Run: make shot NAME=provider   (or: make shots for every screen) }

{$mode delphi}{$H+}{$codepage utf8}

uses
  {$ifdef unix}cthreads, cwstring,{$endif}
  SysUtils, Classes,
  TUIBase, TUIInput, TUISurface, TUITheme, TUIWidget,
  TUIWidgetsModal, TUIWidgetsForm,
  HildiChat, HildiChatPanel,
  HildiStore,
  HildiAgentForm, HildiProviderForm;

const
  DefaultW = 100;
  DefaultH = 34;

  {- Cell pixel size. Monospace; 9x17 is close to a real terminal's 8x16 at the
    font size a screenshot is read at. }
  CellW = 9;
  CellH = 17;

type
  { A screen paints itself into a surface of AW x AH cells. It owns whatever it
    builds. A procedure rather than a "return the widget" factory because a
    COMPOSITE is several widgets and a backdrop, not one tree. }
  TPaintScreen = procedure(const S: ISurface; ATheme: TTheme; AW, AH: Integer);

var
  Theme: TTheme;

{ --- small helpers ------------------------------------------------------ }

function RectOf(AX, AY, AW, AH: Integer): TRect;
begin
  Result := Default(TRect);
  Result.X := AX;
  Result.Y := AY;
  Result.W := AW;
  Result.H := AH;
end;

{ Centre a widget the way TModalHost.Open does: a 3x3 grid whose middle cell is
  Auto on both axes, so the widget gets exactly the size it measured and the
  rest is the backdrop. The returned container OWNS the widget. }
function Centre(const AWidget: TWidget; AW, AH: Integer): TContainer;
begin
  Result := TContainer.Create([Fill(1), Auto, Fill(1)],
    [Fill(1), Auto, Fill(1)]);
  Result.Add(AWidget, 1, 1);
  Result.Arrange(RectOf(0, 0, AW, AH));
end;

{ --- colour: the 256-colour palette to RGB ------------------------------ }

procedure PaletteRGB(AIndex: Byte; out R, G, B: Byte);
var
  V: Integer;
begin
  if AIndex < 16 then
  begin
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
    { The 6x6x6 cube. }
    V := AIndex - 16;
    if V div 36 = 0 then R := 0 else R := 55 + 40 * (V div 36);
    if (V div 6) mod 6 = 0 then G := 0 else G := 55 + 40 * ((V div 6) mod 6);
    if V mod 6 = 0 then B := 0 else B := 55 + 40 * (V mod 6);
  end
  else
  begin
    { The 24-step greyscale ramp. }
    V := 8 + 10 * (AIndex - 232);
    R := V; G := V; B := V;
  end;
end;

function Hex2(V: Byte): string;
begin
  Result := IntToHex(V, 2);
end;

function Col(AIndex: Byte): string;
var
  R, G, B: Byte;
begin
  PaletteRGB(AIndex, R, G, B);
  Result := '#' + Hex2(R) + Hex2(G) + Hex2(B);
end;

function EscSvg(const S: UnicodeString): UnicodeString;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to Length(S) do
    case S[I] of
      '&': Result := Result + '&amp;';
      '<': Result := Result + '&lt;';
      '>': Result := Result + '&gt;';
    else
      Result := Result + S[I];
    end;
end;

{ --- screens ------------------------------------------------------------ }

{ A representative agent row, so the dialog is shot with content in it rather
  than as an empty add form. The values are the ones a real row would carry. }
function SampleAgentRow: TAgentRow;
begin
  Result := Default(TAgentRow);
  Result.Name := 'reviewer';
  Result.ProviderName := 'fireworks';
  Result.Model := 'kimi-k2-instruct';
  Result.SystemPrompt := 'Review diffs for regressions.';
  Result.ReasoningEffort := 'medium';
  Result.HasTemperature := True;
  Result.Temperature := 0.7;
end;

function MakeAgentForm(ATheme: TTheme): TAgentForm;
var
  Providers: TStringArray;
begin
  SetLength(Providers, 2);
  Providers[0] := 'fireworks';
  Providers[1] := 'openrouter';
  Result := TAgentForm.Create(ATheme, Providers, True);
  Result.LoadFrom(SampleAgentRow);
end;

function MakeProviderForm(ATheme: TTheme): TProviderForm;
var
  Keys: TStringArray;
begin
  Keys := RegisteredProviderKeys;
  Result := TProviderForm.Create(ATheme, Keys, False);
end;

procedure PaintAgent(const S: ISurface; ATheme: TTheme; AW, AH: Integer);
var
  Wrap: TContainer;
begin
  Wrap := Centre(MakeAgentForm(ATheme), AW, AH);
  try
    Wrap.Render(S);
  finally
    Wrap.Free;
  end;
end;

procedure PaintProvider(const S: ISurface; ATheme: TTheme; AW, AH: Integer);
var
  Wrap: TContainer;
begin
  Wrap := Centre(MakeProviderForm(ATheme), AW, AH);
  try
    Wrap.Render(S);
  finally
    Wrap.Free;
  end;
end;

{ The chat panel alone - the shell the operator lives in. }
procedure PaintChat(const S: ISurface; ATheme: TTheme; AW, AH: Integer);
var
  P: TChatPanel;
begin
  P := TChatPanel.Create(ATheme, 'Hildi · kimi-k2-instruct',
    'shift+enter newline');
  try
    P.SetHeader('agent-1 - Fix the login redirect', '18% ctx');
    P.SetStatus('~/code/hildi');
    P.SetStats('12 turns · 18% ctx');
    P.SetRecentSessions(['Fix the login redirect', 'Docs sweep']);
    P.SetState(psReady, 'Idle');
    P.Arrange(RectOf(0, 0, AW, AH));
    { One tick at t=0 so the sparkle shows its first frame, exactly as the app
      and ui_capture do before a render. }
    P.Advance(0);
    P.Render(S);
  finally
    P.Free;
  end;
end;

{ THE COMPOSITE: the shell, dimmed, with a dialog centred over it - the way the
  operator actually sees a modal. A single widget shot cannot show the backdrop
  or the framing, and those are half of what reads as "right". }
procedure PaintChatWithAgent(const S: ISurface; ATheme: TTheme; AW, AH: Integer);
var
  Wrap: TContainer;
begin
  PaintChat(S, ATheme, AW, AH);
  { Dim AFTER the background, BEFORE the dialog - the order TUIApp renders
    planes: non-modal, then the dim, then the modal. }
  S.DimRect(RectOf(0, 0, AW, AH));
  Wrap := Centre(MakeAgentForm(ATheme), AW, AH);
  try
    Wrap.Render(S);
  finally
    Wrap.Free;
  end;
end;

{ --- SVG emission ------------------------------------------------------- }

function SvgHeader(AW, AH: Integer): string;
begin
  Result := '<svg xmlns="http://www.w3.org/2000/svg" width="' +
    IntToStr(AW * CellW) + '" height="' + IntToStr(AH * CellH) +
    '" viewBox="0 0 ' + IntToStr(AW * CellW) + ' ' + IntToStr(AH * CellH) +
    '"><rect width="' + IntToStr(AW * CellW) + '" height="' +
    IntToStr(AH * CellH) + '" fill="' + Col(Theme.Bg) + '"/>';
end;

procedure EmitRun(var AOut: TStringList; const ARun: UnicodeString;
  AStartX, ARow: Integer; const AAttr: TAttr);
var
  Draw: UnicodeString;
  UseBg: Byte;
  Opacity: string;
begin
  if ARun = '' then
    Exit;
  UseBg := AAttr.Bg;
  if sfScreenBg in AAttr.Style then
    UseBg := Theme.Bg;
  if sfDim in AAttr.Style then
    Opacity := ' opacity="0.55"'
  else
    Opacity := '';
  AOut.Add('<rect x="' + IntToStr(AStartX * CellW) + '" y="' +
    IntToStr(ARow * CellH) + '" width="' + IntToStr(Length(ARun) * CellW) +
    '" height="' + IntToStr(CellH) + '" fill="' + Col(UseBg) + '"/>');
  { Trailing spaces are already covered by the rect; counting them in the run
    stretched every glyph across them. }
  Draw := ARun;
  while (Draw <> '') and (Draw[Length(Draw)] = ' ') do
    Delete(Draw, Length(Draw), 1);
  if Draw <> '' then
    AOut.Add('<text x="' + IntToStr(AStartX * CellW) + '" y="' +
      IntToStr(ARow * CellH + CellH - 4) + '" fill="' + Col(AAttr.Fg) +
      '" font-family="Menlo,Monaco,monospace" font-size="' + IntToStr(CellH - 3) +
      '"' + Opacity + ' textLength="' + IntToStr(Length(Draw) * CellW) +
      '" lengthAdjust="spacingAndGlyphs">' + UTF8Encode(EscSvg(Draw)) + '</text>');
end;

procedure Dump(const S: TSurfaceMemory; AW, AH: Integer; const AOutPath: string);
var
  X, Y: Integer;
  C: TCell;
  Run: UnicodeString;
  RunStart: Integer;
  RunAttr: TAttr;
  Svg, Cells: TStringList;
begin
  Svg := TStringList.Create;
  Cells := TStringList.Create;
  try
    Svg.Add(SvgHeader(AW, AH));

    for Y := 0 to AH - 1 do
    begin
      Run := '';
      RunStart := 0;
      RunAttr := Default(TAttr);
      for X := 0 to AW - 1 do
      begin
        C := S.CellAt(X, Y);
        { One line per cell: the machine-readable half of the shot. }
        if C.Ch = '' then
          Cells.Add(Format('%d,%d,,', [X, Y]))
        else
          Cells.Add(Format('%d,%d,%s,U+%s',
            [X, Y, string(C.Ch), IntToHex(Ord(C.Ch[1]), 4)]));

        if (Run <> '') and (C.Attr.Fg = RunAttr.Fg) and
           (C.Attr.Bg = RunAttr.Bg) and (C.Attr.Style = RunAttr.Style) then
        begin
          if C.Ch = '' then
            Run := Run + ' '
          else
            Run := Run + C.Ch;
        end
        else
        begin
          EmitRun(Svg, Run, RunStart, Y, RunAttr);
          RunStart := X;
          RunAttr := C.Attr;
          if C.Ch = '' then
            Run := ' '
          else
            Run := C.Ch;
        end;
      end;
      EmitRun(Svg, Run, RunStart, Y, RunAttr);
    end;

    Svg.Add('</svg>');
    Svg.SaveToFile(AOutPath, TEncoding.UTF8);
    Cells.SaveToFile(AOutPath + '.cells.txt', TEncoding.UTF8);
  finally
    Svg.Free;
    Cells.Free;
  end;
  writeln('wrote ', AOutPath, ' (', AW, 'x', AH, ' cells)');
end;

{ --- the registry ------------------------------------------------------- }

function ScreenFor(const AName: string): TPaintScreen;
begin
  if AName = 'provider' then
    Result := @PaintProvider
  else if AName = 'agent' then
    Result := @PaintAgent
  else if AName = 'app' then
    Result := @PaintChat
  else if AName = 'app+agent' then
    Result := @PaintChatWithAgent
  else
    Result := nil;
end;

procedure Usage;
begin
  writeln('usage: tui-shots <screen> <out.svg> [WxH]');
  writeln('screens: provider agent app app+agent');
  writeln('  WxH   drawing area in cells (default ', DefaultW, 'x', DefaultH, ')');
end;

var
  Screen: string;
  OutPath: string;
  ABW, ABH: Integer;
  Paint: TPaintScreen;
  S: TSurfaceMemory;
  SR: ISurface;
  Sep: Integer;
  SizeStr: string;
begin
  if ParamCount < 2 then
  begin
    Usage;
    Halt(2);
  end;

  Screen := ParamStr(1);
  OutPath := ParamStr(2);

  ABW := DefaultW;
  ABH := DefaultH;
  if ParamStr(3) <> '' then
  begin
    SizeStr := ParamStr(3);
    Sep := Pos('x', SizeStr);
    if Sep = 0 then
      Sep := Pos('X', SizeStr);
    if Sep = 0 then
    begin
      writeln('bad size "', SizeStr, '": expected WxH, e.g. 120x40');
      Halt(2);
    end;
    ABW := StrToIntDef(Copy(SizeStr, 1, Sep - 1), -1);
    ABH := StrToIntDef(Copy(SizeStr, Sep + 1, Length(SizeStr)), -1);
    if (ABW < 20) or (ABH < 6) then
    begin
      writeln('size must be at least 20x6, got ', ABW, 'x', ABH);
      Halt(2);
    end;
  end;

  Paint := ScreenFor(Screen);
  if not Assigned(Paint) then
  begin
    writeln('unknown screen: ', Screen);
    Usage;
    Halt(2);
  end;

  Theme := DarkTheme;
  S := TSurfaceMemory.Create(ABW, ABH);
  SR := S;
  try
    S.SetScreenBg(Theme.Bg);
    S.Clear(DefaultAttr);
    Paint(SR, Theme, ABW, ABH);
    Dump(S, ABW, ABH, OutPath);
  finally
    SR := nil;
    S := nil;
  end;
end.
