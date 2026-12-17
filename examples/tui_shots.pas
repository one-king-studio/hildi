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
  SysUtils, Classes, FPImage,
  TUIBase, TUIInput, TUISurface, TUITheme, TUIWidget,
  TUIWidgetsModal, TUIWidgetsForm, TUIWidgetsProgress,
  HildiChat, HildiChatPanel,
  HildiHarnessStats,
  HildiStore, HildiMCPConfig,
  HildiAgentForm, HildiProviderForm,
  HildiAgentDialog, HildiAgentDialogUi,
  HildiProviderDialog, HildiProviderDialogUi,
  HildiMcpModal, HildiSessionsModal, HildiSkillModal,
  HildiHistoryModal, HildiApproval, HildiApprovalModal,
  TUIRaster;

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
{ PaletteRGB lives in TUITheme now - one implementation, shared with the
  rasterizer. This file used to carry its own copy. }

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

{ THE BLOCK GLYPHS, in one screen: every block the renderer draws, then the
  two widgets that actually use them, so the shapes can be judged against
  something real rather than in a grid.

  Why this screen exists: the surface leans on these glyphs - the context bar
  builds [▓░░░░░░░░░] out of the shades and TProgress draws its eighths - and
  they were the last thing a renderer could get silently wrong (a full cell
  where a half was asked for). }
procedure PaintBlocks(const S: ISurface; ATheme: TTheme; AW, AH: Integer);
const
  { All 20 block glyphs, in code-point order. }
  Glyphs: array[0..19] of Cardinal = (
    $2580, $2581, $2582, $2583, $2584, $2585, $2586, $2587,
    $2588, $2589, $258A, $258B, $258C, $258D, $258E, $258F,
    $2590, $2591, $2592, $2593);
var
  X, Y, I: Integer;
  C: TCell;
  P: TProgress;
  R: TRect;


  procedure Say(const AX, AY: Integer; const AText: string);
  begin
    PutText(S, AX, AY, UnicodeString(AText), ATheme.Muted);
  end;

  procedure Glyph(const AX, AY: Integer; ACode: Cardinal);
  begin
    C := Default(TCell);
    C.Ch := UnicodeString(WideChar(ACode));
    C.Attr := OnBg(ATheme.Text, ATheme.SunkenBg);
    { A sunken well behind each, so the shape is read against the surface it
      would really sit on. }
    S.FillRect(RectOf(AX, AY, 3, 3), OnBg(ATheme.Text, ATheme.SunkenBg));
    S.Put(AX + 1, AY + 1, C);
  end;

begin
  Say(1, 0, 'block glyphs U+2580..U+2593  (each on the sunken well it sits on)');

  { Five per row, each in a 3x3 well with one column of gap. }
  for I := 0 to High(Glyphs) do
  begin
    X := 1 + (I mod 5) * 4;
    Y := 2 + (I div 5) * 3;
    Glyph(X, Y, Glyphs[I]);
  end;

  Y := 2 + 4 * 3 + 1;
  Say(1, Y, 'the context bar, built by FormatContextUsage:');
  Inc(Y);
  { FIVE samples, and the 15% is the point of them: a FULL tenth is a solid
    block (▓), and a >=5% remainder is the HALF cell (▒). The earlier set
    (0/12/50/100) never produced a ▒, so the half cell was never seen. }
  PutText(S, 2, Y, UnicodeString(FormatContextUsage(0, 1000000)), ATheme.Text);
  PutText(S, 22, Y, UnicodeString(FormatContextUsage(121000, 1000000)), ATheme.Text);
  PutText(S, 46, Y, UnicodeString(FormatContextUsage(150000, 1000000)), ATheme.Text);
  PutText(S, 70, Y, UnicodeString(FormatContextUsage(500000, 1000000)), ATheme.Text);
  Inc(Y);
  PutText(S, 2, Y, UnicodeString(FormatContextUsage(1000000, 1000000)), ATheme.Text);
  Inc(Y, 2);

  Say(1, Y, 'TProgress - the eighth blocks, 0..100%:');
  Inc(Y);
  for I := 0 to 8 do
  begin
    P := TProgress.Create(20);
    try
      P.Value := I * 12;          { 0, 12, 24 ... 96 of 100 }
      P.Attr := OnBg(ATheme.Accent, ATheme.Bg);
      R := RectOf(2, Y + I, 20, 1);
      P.Arrange(R);
      P.Render(S);
      PutText(S, 24, Y + I,
        UnicodeString(Format('%3d%%', [I * 12])), ATheme.Muted);
    finally
      P.Free;
    end;
  end;

  { An indeterminate spinner, which is a FullBlock bouncing. }
  P := TProgress.Create(20);
  try
    P.Indeterminate := True;
    P.Attr := OnBg(ATheme.Accent, ATheme.Bg);
    P.Arrange(RectOf(2, Y + 9, 20, 1));
    P.Advance(0);
    P.Render(S);
    PutText(S, 24, Y + 9, 'indeterminate', ATheme.Muted);
  finally
    P.Free;
  end;
end;

{ --- the other dialogs, so every one of them can be eyeballed ----------- }

{ A list dialog: the frame + footer belong to TModal, the rows to a child
  widget. Centred like the forms. }
procedure PaintAgents(const S: ISurface; ATheme: TTheme; AW, AH: Integer);
var
  Wrap: TContainer;
  M: TAgentModal;
  Items: TAgentListItemArray;
begin
  M := TAgentModal.Create(ATheme);
  SetLength(Items, 4);
  Items[0].Name := 'hildi'; Items[0].ProviderName := 'fireworks';
  Items[0].Model := 'kimi-k2-instruct'; Items[0].Active := True;
  Items[0].ProviderExists := True;
  Items[0].Summary := 'fireworks - kimi-k2-instruct';
  Items[1].Name := 'reviewer'; Items[1].ProviderName := 'openrouter';
  Items[1].Model := 'openai/gpt-4o'; Items[1].ProviderExists := True;
  Items[1].Summary := 'openrouter - openai/gpt-4o - temp 0.2 - prompt';
  Items[2].Name := 'summariser'; Items[2].ProviderName := '';
  Items[2].ProviderExists := True;
  Items[2].Summary := 'no provider - inherits the active selection';
  Items[3].Name := 'legacy'; Items[3].ProviderName := 'gone-provider';
  Items[3].Model := 'm1'; Items[3].ProviderExists := False;
  Items[3].Summary := 'gone-provider - m1 (provider missing)';
  M.SetItems(Items);
  Wrap := Centre(M, AW, AH);
  try
    Wrap.Render(S);
  finally
    Wrap.Free;
  end;
end;

procedure PaintProviders(const S: ISurface; ATheme: TTheme; AW, AH: Integer);
var
  Wrap: TContainer;
  M: TProviderModal;
  Items: TProviderListItemArray;
begin
  M := TProviderModal.Create(ATheme);
  SetLength(Items, 3);
  Items[0].Name := 'work'; Items[0].Key := 'fireworks';
  Items[0].Model := 'kimi-k2-instruct'; Items[0].Active := True;
  Items[0].Usable := True;
  Items[0].Summary := 'fireworks - kimi-k2-instruct';
  Items[1].Name := 'personal'; Items[1].Key := 'openrouter';
  Items[1].Model := 'openai/gpt-4o'; Items[1].Usable := True;
  Items[1].Summary := 'openrouter - openai/gpt-4o';
  Items[2].Name := 'broken'; Items[2].Key := 'nope';
  Items[2].Usable := False;
  Items[2].Summary := 'nope - no adapter (unusable)';
  M.SetItems(Items);
  Wrap := Centre(M, AW, AH);
  try
    Wrap.Render(S);
  finally
    Wrap.Free;
  end;
end;

procedure PaintMcp(const S: ISurface; ATheme: TTheme; AW, AH: Integer);
var
  Wrap: TContainer;
  M: TMcpModal;
  Rows: TMcpRowStatusArray;
begin
  M := TMcpModal.Create(ATheme);
  SetLength(Rows, 3);
  Rows[0].Key := 'github'; Rows[0].LabelText := 'GitHub';
  Rows[0].Description := 'Issues and PRs'; Rows[0].Scope := msGlobal;
  Rows[0].Transport := mtStdio; Rows[0].Connection := mcConnected;
  Rows[0].Enabled := True; Rows[0].Active := True;
  Rows[1].Key := 'playwright'; Rows[1].LabelText := 'Playwright';
  Rows[1].Description := 'Browser automation'; Rows[1].Scope := msWorkspace;
  Rows[1].Transport := mtHttp; Rows[1].Connection := mcUnknown;
  Rows[1].Enabled := True;
  Rows[2].Key := 'internal'; Rows[2].Scope := msGlobal;
  Rows[2].Transport := mtStdio; Rows[2].Connection := mcDisconnected;
  Rows[2].Enabled := False;
  Rows[2].Error := 'connect failed: connection refused';
  M.SetRows(Rows);
  Wrap := Centre(M, AW, AH);
  try
    Wrap.Render(S);
  finally
    Wrap.Free;
  end;
end;

procedure PaintSessions(const S: ISurface; ATheme: TTheme; AW, AH: Integer);
var
  Wrap: TContainer;
  M: TSessionsModal;
  Rows: TSessionViewRowArray;
begin
  M := TSessionsModal.Create(ATheme);
  SetLength(Rows, 3);
  Rows[0].Id := '4830c2f17d9c'; Rows[0].Title := 'Fix the login redirect';
  Rows[0].Keywords := nil; Rows[0].Pinned := True;
  Rows[1].Id := '9ba95d98ac9d'; Rows[1].Title := 'Docs sweep';
  Rows[1].Keywords := nil;
  Rows[2].Id := '0a1b2c3d4e5f'; Rows[2].Title := 'A very long session title that must be truncated somewhere near the right edge';
  Rows[2].Keywords := nil;
  M.SetRows(Rows);
  Wrap := Centre(M, AW, AH);
  try
    Wrap.Render(S);
  finally
    Wrap.Free;
  end;
end;

procedure PaintSkill(const S: ISurface; ATheme: TTheme; AW, AH: Integer);
var
  Wrap: TContainer;
  M: TSkillModal;
  D: TSkillDetail;
begin
  M := TSkillModal.Create(ATheme);
  D := Default(TSkillDetail);
  D.Key := 'pdf-tools'; D.Name := 'pdf-tools';
  D.Description := 'Fill, merge and split PDF documents.';
  D.License := 'MIT';
  D.Compatibility := 'harness 1.x';
  D.AllowedTools := 'bash, read';
  D.Location := '~/.hildi/skills/pdf-tools';
  D.Resources := nil;
  D.Body := 'Use this skill when the operator asks about a PDF.';
  M.SetDetail(D);
  Wrap := Centre(M, AW, AH);
  try
    Wrap.Render(S);
  finally
    Wrap.Free;
  end;
end;

{ The history dialog: one list, three intents. A long title shows the
  truncation; an undone row the colour difference. }
procedure PaintHistory(const S: ISurface; ATheme: TTheme; AW, AH: Integer);
var
  Wrap: TContainer;
  M: THistoryModal;
  Rows: THistoryRowArray;
begin
  M := THistoryModal.Create(ATheme);
  SetLength(Rows, 4);
  Rows[0].TurnId := 30; Rows[0].Seq := 3;
  Rows[0].Title := 'fix the login redirect'; Rows[0].Files := 2;
  Rows[0].Added := 10; Rows[0].Removed := 4; Rows[0].CountsKnown := True;
  Rows[0].Selectable := True;
  Rows[1].TurnId := 20; Rows[1].Seq := 2;
  Rows[1].Title := 'a very long turn title that must be truncated somewhere before the right border';
  Rows[1].Files := 1; Rows[1].Added := 3; Rows[1].Removed := 0;
  Rows[1].CountsKnown := True; Rows[1].Selectable := True;
  Rows[2].TurnId := 10; Rows[2].Seq := 1;
  Rows[2].Title := 'a turn with no patch'; Rows[2].Files := 2;
  Rows[2].CountsKnown := False; Rows[2].Selectable := True;
  Rows[3].TurnId := 5; Rows[3].Seq := 0;
  Rows[3].Title := 'already undone'; Rows[3].Files := 1;
  Rows[3].Added := 1; Rows[3].Removed := 1; Rows[3].CountsKnown := True;
  Rows[3].Undone := True; Rows[3].Selectable := True;
  M.SetRows(Rows);
  Wrap := Centre(M, AW, AH);
  try
    Wrap.Render(S);
  finally
    Wrap.Free;
  end;
end;

{ The approval dialog: reason, the command on the sunken band, options, scope
  and the fixed footer. A long command shows the FIXED-height band and its
  scroll window. }
{ --- approval cases ----------------------------------------------------- }

procedure MakeApprovalAsk(const AReason, AWorkDir, AScript, AFocus: string;
  AOptions: Integer; out AAsk: TApprovalAsk; out AFocusStart, AFocusLen: Integer);
begin
  AAsk := Default(TApprovalAsk);
  AAsk.Reason := AReason;
  AAsk.WorkDir := AWorkDir;
  AAsk.Script := AScript;
  AAsk.Summary := 'run a command';
  AFocusStart := 0;
  AFocusLen := 0;
  if AFocus <> '' then
  begin
    AFocusStart := Pos(AFocus, AScript);
    AFocusLen := Length(AFocus);
  end;
  SetLength(AAsk.Options, AOptions);
  if AOptions > 0 then
  begin
    AAsk.Options[0].Key := 'once';  AAsk.Options[0].Caption := 'allow once';
  end;
  if AOptions > 1 then
  begin
    AAsk.Options[1].Key := 'exact'; AAsk.Options[1].Caption := 'always this exact command';
  end;
  if AOptions > 2 then
  begin
    AAsk.Options[2].Key := 'any';   AAsk.Options[2].Caption := 'always command with any arguments';
  end;
  if AOptions > 3 then
  begin
    AAsk.Options[3].Key := 'deny';  AAsk.Options[3].Caption := 'deny and stop';
  end;
end;

procedure PaintApprovalWith(const S: ISurface; ATheme: TTheme; AW, AH: Integer;
  const AAsk: TApprovalAsk; AFocusStart, AFocusLen: Integer);
var
  Wrap: TContainer;
  M: TApprovalModal;
  A: TApprovalAsk;
begin
  A := AAsk;
  A.FocusStart := AFocusStart;
  A.FocusLen := AFocusLen;
  M := TApprovalModal.Create(A, ATheme);
  Wrap := Centre(M, AW, AH);
  try
    Wrap.Render(S);
  finally
    Wrap.Free;
  end;
end;

{ THE COMMON CASE: a short command, one reason, no wdir. Every band row is
  content - the band resized to the single command line. }
procedure PaintApproval(const S: ISurface; ATheme: TTheme; AW, AH: Integer);
var
  Ask: TApprovalAsk;
  FS, FL: Integer;
begin
  MakeApprovalAsk('free space before the deploy', '', 'rm -rf build/',
    'rm -rf build/', 3, Ask, FS, FL);
  PaintApprovalWith(S, ATheme, AW, AH, Ask, FS, FL);
end;

{ A LONG command: the band is capped at MaxScriptRows and scrolls on its own
  bar, opened on the highlighted segment. The dialog did NOT grow. }
procedure PaintApprovalLong(const S: ISurface; ATheme: TTheme; AW, AH: Integer);
var
  Ask: TApprovalAsk;
  FS, FL, I: Integer;
  Script: string;
begin
  Script := '';
  for I := 0 to 11 do
    Script := Script + 'rm -rf build/cache-' + IntToStr(I) + ' && '#10;
  Script := Script + 'rm -rf build/';
  MakeApprovalAsk('free space before the deploy', '/tmp', Script,
    'rm -rf build/', 3, Ask, FS, FL);
  PaintApprovalWith(S, ATheme, AW, AH, Ask, FS, FL);
end;

{ A VERY LONG command with the focus deep inside: the band scrolls TO the
  segment being approved. }
procedure PaintApprovalDeepFocus(const S: ISurface; ATheme: TTheme;
  AW, AH: Integer);
var
  Ask: TApprovalAsk;
  FS, FL, I: Integer;
  Script: string;
begin
  Script := '';
  for I := 0 to 39 do
    Script := Script + 'echo step-' + IntToStr(I) + ' && '#10;
  Script := Script + 'rm -rf /tmp/scratch';
  MakeApprovalAsk('the last step writes outside the workspace', '/tmp', Script,
    'rm -rf /tmp/scratch', 3, Ask, FS, FL);
  PaintApprovalWith(S, ATheme, AW, AH, Ask, FS, FL);
end;

{ NO REASON (an older producer): the placeholder stands on the first line. }
procedure PaintApprovalNoReason(const S: ISurface; ATheme: TTheme;
  AW, AH: Integer);
var
  Ask: TApprovalAsk;
  FS, FL: Integer;
begin
  MakeApprovalAsk('', '', 'git status', 'git status', 2, Ask, FS, FL);
  PaintApprovalWith(S, ATheme, AW, AH, Ask, FS, FL);
end;

{ ZERO OPTIONS: a denial-only ask. }
procedure PaintApprovalNoOptions(const S: ISurface; ATheme: TTheme;
  AW, AH: Integer);
var
  Ask: TApprovalAsk;
  FS, FL: Integer;
begin
  MakeApprovalAsk('this command is refused', '', 'rm -rf /', 'rm -rf /', 0,
    Ask, FS, FL);
  PaintApprovalWith(S, ATheme, AW, AH, Ask, FS, FL);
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
  { BOLD is a real style flag on the cell - the reason text and the focus span
    use it - and the SVG was drawing everything at one weight. }
  if sfBold in AAttr.Style then
    Opacity := Opacity + ' font-weight="bold"';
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
        { One line per cell: the machine-readable half of the shot.
          CONCATENATION + UTF8Encode, not Format('%s'): Format round-trips the
          UnicodeString through AnsiString and writes '?' for every non-ASCII
          glyph - the box drawing and the blocks this dump exists to describe. }
        if C.Ch = '' then
          Cells.Add(IntToStr(X) + ',' + IntToStr(Y) + ',,')
        else
          Cells.Add(IntToStr(X) + ',' + IntToStr(Y) + ',' +
            UTF8Encode(C.Ch) + ',U+' + IntToHex(Ord(C.Ch[1]), 4));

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

{ The PNG, rendered in-process: no OS rasterizer, no system font. The path is
  AOutPath with .png for its extension, so a shot writes both beside each
  other - the SVG is the diffable text form, the PNG is the picture. }
procedure Rasterise(const S: TSurfaceMemory; const AOutPath: string);
var
  Rz: TRasterizer;
  Img: TFPMemoryImage;
  PngPath: string;
begin
  PngPath := ChangeFileExt(AOutPath, '.png');
  Rz := TRasterizer.Create(9, 17);
  try
    Img := Rz.Render(S, Theme);
    try
      if WritePng(Img, PngPath) then
        writeln('wrote ', PngPath, ' (', Img.Width, 'x', Img.Height, ' px)')
      else
        writeln('could not write ', PngPath);
    finally
      Img.Free;
    end;
  finally
    Rz.Free;
  end;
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
  else if AName = 'blocks' then
    Result := @PaintBlocks
  else if AName = 'agents' then
    Result := @PaintAgents
  else if AName = 'providers' then
    Result := @PaintProviders
  else if AName = 'mcp' then
    Result := @PaintMcp
  else if AName = 'sessions' then
    Result := @PaintSessions
  else if AName = 'skill' then
    Result := @PaintSkill
  else if AName = 'history' then
    Result := @PaintHistory
  else if AName = 'approval' then
    Result := @PaintApproval
  else if AName = 'approval-long' then
    Result := @PaintApprovalLong
  else if AName = 'approval-deep' then
    Result := @PaintApprovalDeepFocus
  else if AName = 'approval-noreason' then
    Result := @PaintApprovalNoReason
  else if AName = 'approval-nooptions' then
    Result := @PaintApprovalNoOptions
  else
    Result := nil;
end;

procedure Usage;
begin
  writeln('usage: tui-shots <screen> <out.svg> [WxH]');
  writeln('screens: provider agent app app+agent blocks');
  writeln('         agents providers mcp sessions skill history');
  writeln('         approval approval-long approval-deep approval-noreason');
  writeln('         approval-nooptions');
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
    Rasterise(S, OutPath);
  finally
    SR := nil;
    S := nil;
  end;
end.
