unit HildiApprovalModal;
{ The approval dialog: a modal box for one TApprovalAsk, drawn to the design in
  docs/design/chat_panel_tui.md.

    ╭─ Approval needed ─────────────────────────────────────────────╮
    │ reason: free space before the deploy                          │
    │ rm -rf build/                                                 │
    │                                                               │
    │ → allow once                                                1 │
    │ ◦ always this exact command                                 2 │
    │ ◦ always command with any arguments                         3 │
    │                                                               │
    │ scope: workspace                              tab / g w s     │
    ├───────────────────────────────────────────────────────────────┤
    │                             enter accept   esc deny           │
    ╰═══════════════════════════════════════════════════════════════╯

  Three text roles only, from the theme: normal (labels and unselected values),
  dimmed (the reason label, bullets, the scope label, and every keybinding), and
  the soft accent for the selected option and the active scope value.

  The reason sits beneath the title; the tool details follow on the sunken band,
  wrapped to the width and compacted when long, so a big command cannot grow the
  dialog without bound. The dialog keeps four columns and four rows clear of the
  screen edge.

  Keys: arrows or digits pick an option, Enter accepts it, Escape denies, Tab or
  g/w/s choose the persistence scope (default workspace, as the CLI). Picking is
  never the same as accepting: only Enter/Escape - or a click on the footer's
  accept/deny - leave the dialog.

  Mouse: moving over an option brightens it, clicking one selects it, and
  clicking the footer's accept or deny acts. }

{$mode delphi}{$H+}{$codepage utf8}

interface

uses
  TUIBase, TUIInput,
  TUISurface, TUIWidget,
  TUITheme, TUICompact,
  TUIWidgetsModal, TUIWidgetsScroll,
  HildiApproval;

type
  TApprovalChoiceEvent = procedure(const AChoice: TApprovalChoice) of object;

  { The three things the operator chooses, as TAB-CYCLED SECTIONS. Tab moves
    between them in order; the arrows act WITHIN the focused section:
      Options  Up/Down pick an option (or a digit)
      Scope    Left/Right change the persistence scope (or g/w/s)
      Actions  Left/Right move between the footer's accept/deny, Enter fires it }
  TApprovalSection = (secOptions, secScope, secActions);

  { One display row of the ask's script: the wrapped text and the part of it
    that falls inside the focus span (1-based within Text; HiLen 0 = outside). }
  TScriptRow = record
    Text: UnicodeString;
    HiStart, HiLen: Integer;
  end;
  TScriptRowArray = array of TScriptRow;

  TApprovalModal = class(TModal)
  private
    FAsk: TApprovalAsk;
    FSelected: Integer;
    FScope: TApprovalScope;
    FAnswered: Boolean;
    FChoice: TApprovalChoice;
    FOnChoose: TApprovalChoiceEvent;
    FHover: Integer;
    { The section Tab is on, and which footer CTA is picked inside secActions
      (0 = accept, 1 = deny). }
    FSection: TApprovalSection;
    FAction: Integer;
    { The script laid out for the current width, the row holding the focus, and
      the first row shown. Empty when the ask has no script (older producer). }
    FScriptRows: TScriptRowArray;
    FFocusRow: Integer;
    FScroll: Integer;
    FScriptWidth: Integer;
    { The body's scroll offset, in rows, and the band height of the last
      layout (min(script rows, MaxScriptRows): the band RESIZES to its content
      up to the maximum, then scrolls). }
    FBodyScroll: Integer;
    FBandView: Integer;
    { The body's total rows and its visible rows, for the scrollbar. }
    FBodyTotal: Integer;
    FBodyView: Integer;
    { Rows the band holds: the summary lines plus the script rows. }
    FBandContent: Integer;
    procedure BodyRowsInfo(AWidth, ATop: Integer;
      out AReasonRows, AWdirRow, ABandTop, ABandRows, AOption0, AScopeRow,
      ATotal: Integer);
    procedure ScrollBodyBy(ADelta: Integer);
    procedure ComputeBandScreen(out ATop, ARows: Integer);
    procedure DrawBar(const S: ISurface; AX, AY, AHeight, AContent, APage,
      AValue: Integer);
    procedure EnsureLayout(AWidth: Integer);
    function ScriptBandRows: Integer;
    procedure ScrollBy(ADelta: Integer);
    function SummaryLines(AWidth: Integer): TUnicodeLines;
    { The summary is shown when there is no script (an older producer), and
      beside one for an effect ask (`file:read` and friends), where the path is
      the thing being approved and the script is its context. }
    function ShowSummary: Boolean;
    function RightCol(const AText: UnicodeString): Integer;
    function RowOptionBase: Integer;
    function RowAt(AX, AY: Integer): Integer;
    procedure Choose(AIndex: Integer);
    procedure Deny;
    { The section ring: Tab cycles Options -> Scope -> Actions; the arrows act
      within the focused section. }
    procedure StepSection(AForward: Boolean);
    procedure StepScope(ADelta: Integer);
    procedure SyncFooterFocus;
    procedure AcceptOrDeny;
  public
    constructor Create(const AAsk: TApprovalAsk); overload;
    constructor Create(const AAsk: TApprovalAsk;
      const ATheme: TTheme); overload;
    { Replace the ask in place, resetting the answered state and the layout.

      This is what keeps a BATCHED command's dialog stable: the operator answers
      ask 1, the next ask arrives, and the same window swaps its content rather
      than closing and re-opening (which reflows the screen under the pointer).
      Only the content changes - the plane, its position and its size do not. }
    procedure ShowAsk(const AAsk: TApprovalAsk);
    function Measure(const AAvail: TSize): TSize; override;
    function HandleEvent(const E: TInputEvent): Boolean; override;
  protected
    { Rows only: TModal owns the frame, the title and the fixed CTA footer. }
    procedure RenderContent(const S: ISurface); override;
  public
    property Ask: TApprovalAsk read FAsk;
    { The option the arrow is on; accepting is a separate action. }
    property Selected: Integer read FSelected;
    property Answered: Boolean read FAnswered;
    { The first script row the details band shows. }
    property Scroll: Integer read FScroll;
    property Choice: TApprovalChoice read FChoice;
    property OnChoose: TApprovalChoiceEvent read FOnChoose write FOnChoose;
  end;

implementation

uses
  SysUtils, TUIGrapheme;

const
  { Rows after the last option: a blank, the scope line, the separator, the
    footer, and the heavy bottom border. }
  RowsAfterOptions = 5;
  { The dialog is at least this wide, so a short ask still reads as a dialog. }
  MinWidth = 55;
  { Columns kept clear at the inner right edge, so right-aligned keys are not
    tight against the border. }
  RightPad = 2;
  { Columns/rows kept clear of the screen edge when the dialog grows. }
  EdgePad = 4;
  { Columns inset from the frame on BOTH sides of the body. The body pads
    itself so nothing sits against a border - the frame's inner rect reaches
    the border column, the way a scroll container wants it. }
  BodyPadX = 2;
  { A blank row between the top border and the reason: the first thing the
    operator reads should not be glued to the frame. }
  BodyTopGap = 1;
  { One column of inset inside the sunken band, each side. }
  BandPad = 1;
  { The band's maximum height. It resizes to the script up to this, then
    scrolls on its own bar; a long command no longer grows the dialog. }
  MaxScriptRows = 8;
  { What the pointer is over. }
  HoverNone = -1;
  HitAccept = -2;
  HitDeny = -3;

function WrapPlain(const AText: UnicodeString; AWidth: Integer): TUnicodeLines; forward;

{ Word-wrap the script to AWidth columns, honouring explicit newlines and
  hard-breaking a word longer than the line, marking the characters inside the
  ask's focus span. The span is 1-based bytes into the UTF-8 script and the
  layout is in characters, so it is converted once: a span always ends on a
  token boundary, hence on a character boundary. AFocusRow = the row holding
  the span's first character, -1 when there is no focus. }
procedure LayoutScript(const AScript: string; AFocusStart, AFocusLen,
  AWidth: Integer; out ARows: TScriptRowArray; out AFocusRow: Integer);
var
  U: UnicodeString;
  F0, F1, RowCount, ParaStart, I: Integer;

  procedure Push(const AText: UnicodeString; AFrom, ATo: Integer);
  var
    Row: TScriptRow;
    HS, HE: Integer;
  begin
    Row := Default(TScriptRow);
    Row.Text := AText;
    if (F1 >= F0) and (ATo >= AFrom) then
    begin
      HS := F0;
      if HS < AFrom then
        HS := AFrom;
      HE := F1;
      if HE > ATo then
        HE := ATo;
      if HS <= HE then
      begin
        Row.HiStart := HS - AFrom + 1;
        Row.HiLen := HE - HS + 1;
      end;
      if (AFocusRow < 0) and (F0 >= AFrom) and (F0 <= ATo) then
        AFocusRow := RowCount;
    end;
    SetLength(ARows, RowCount + 1);
    ARows[RowCount] := Row;
    Inc(RowCount);
  end;

  procedure EmitPara(const APara: UnicodeString; const AParaStart: Integer);
  var
    C: TClusterArray;
    Prefix: array of Integer;
    K, J, Q, W, CurW, LastSpace, Start: Integer;

    function Slice(AFrom, ATo: Integer): UnicodeString;
    var
      X: Integer;
    begin
      Result := '';
      for X := AFrom to ATo do
        Result := Result + C[X];
    end;

    procedure Emit(AFrom, ATo: Integer);
    begin
      if AFrom > ATo then
        Push('', AParaStart, AParaStart - 1)
      else
        Push(Slice(AFrom, ATo), AParaStart + Prefix[AFrom],
          AParaStart + Prefix[ATo + 1] - 1);
    end;

  begin
    C := Clusters(APara);
    if Length(C) = 0 then
    begin
      Push('', AParaStart, AParaStart - 1);
      Exit;
    end;
    SetLength(Prefix, Length(C) + 1);
    Prefix[0] := 0;
    for Q := 0 to High(C) do
      Prefix[Q + 1] := Prefix[Q] + Length(C[Q]);
    Start := 0;
    CurW := 0;
    LastSpace := -1;
    K := 0;
    while K <= High(C) do
    begin
      W := ClusterWidth(C[K]);
      if (CurW + W > AWidth) and (K > Start) then
      begin
        if LastSpace > Start then
        begin
          Emit(Start, LastSpace - 1);
          Start := LastSpace + 1;
        end
        else
        begin
          Emit(Start, K - 1);
          Start := K;
        end;
        CurW := 0;
        LastSpace := -1;
        for J := Start to K - 1 do
        begin
          Inc(CurW, ClusterWidth(C[J]));
          if C[J] = ' ' then
            LastSpace := J;
        end;
        Continue;
      end;
      if C[K] = ' ' then
        LastSpace := K;
      Inc(CurW, W);
      Inc(K);
    end;
    Emit(Start, High(C));
  end;

begin
  ARows := nil;
  AFocusRow := -1;
  RowCount := 0;
  U := UnicodeString(AScript);
  F0 := 1;
  if AFocusStart > 1 then
    F0 := Length(UnicodeString(Copy(AScript, 1, AFocusStart - 1))) + 1;
  if (AFocusLen > 0) and (AFocusStart > 0) then
    F1 := F0 + Length(UnicodeString(Copy(AScript, AFocusStart, AFocusLen))) - 1
  else
    F1 := F0 - 1;

  ParaStart := 1;
  I := 1;
  while I <= Length(U) do
  begin
    if (U[I] = #13) or (U[I] = #10) then
    begin
      EmitPara(Copy(U, ParaStart, I - ParaStart), ParaStart);
      if (U[I] = #13) and (I < Length(U)) and (U[I + 1] = #10) then
        Inc(I);
      ParaStart := I + 1;
    end;
    Inc(I);
  end;
  EmitPara(Copy(U, ParaStart, Length(U) - ParaStart + 1), ParaStart);
end;

procedure TApprovalModal.EnsureLayout(AWidth: Integer);
var
  View: Integer;
begin
  if (FAsk.Script = '') or (AWidth < 1) then
  begin
    FScriptRows := nil;
    FFocusRow := -1;
    FScroll := 0;
    FScriptWidth := 0;
    Exit;
  end;
  if (FScriptWidth > 0) and (AWidth = FScriptWidth) then
    Exit;
  LayoutScript(FAsk.Script, FAsk.FocusStart, FAsk.FocusLen, AWidth,
    FScriptRows, FFocusRow);
  FScriptWidth := AWidth;
  FScroll := 0;
  { Open on the command being approved: a long command must not hide the
    segment the ask is about. The focus row is a SCRIPT row, which sits below
    the summary lines inside the band.

    CLAMPED HERE, against the script rows this layout just produced - NOT via
    ScrollBy, which clamps against FBandContent, and BodyRowsInfo has not set
    that yet. ScrollBy(0) here silently zeroed FScroll and the band always
    opened at the top. }
  if FFocusRow >= 0 then
  begin
    View := MaxScriptRows;
    if Length(FScriptRows) < View then
      View := Length(FScriptRows);
    if View < 1 then
      View := 1;
    FScroll := FFocusRow - (View div 2);
    if FScroll > Length(FScriptRows) - View then
      FScroll := Length(FScriptRows) - View;
    if FScroll < 0 then
      FScroll := 0;
  end;
end;
function TApprovalModal.SummaryLines(AWidth: Integer): TUnicodeLines;
begin
  Result := WrapPlain(CompactLines(UnicodeString(FAsk.Summary),
    DefaultCompactOptions), AWidth);
end;

function TApprovalModal.ShowSummary: Boolean;
begin
  Result := (FAsk.Script = '') or (FAsk.Subject.Path <> '');
end;

function TApprovalModal.ScriptBandRows: Integer;
begin
  { The band RESIZES to its content up to MaxScriptRows, then scrolls. FBandView
    is set by BodyRowsInfo for the current width. }
  Result := FBandView;
end;
procedure TApprovalModal.ScrollBy(ADelta: Integer);
var
  Max, View: Integer;
begin
  Inc(FScroll, ADelta);
  View := FBandView;
  if View < 1 then
    View := MaxScriptRows;
  Max := FBandContent - View;
  if Max < 0 then
    Max := 0;
  if FScroll > Max then
    FScroll := Max;
  if FScroll < 0 then
    FScroll := 0;
end;

procedure TApprovalModal.ComputeBandScreen(out ATop, ARows: Integer);
var
  ReasonRows, WdirRow, BandTop, BandRows, Option0, ScopeRow, Total: Integer;
begin
  BodyRowsInfo(FBounds.W, 0, ReasonRows, WdirRow, BandTop, BandRows, Option0,
    ScopeRow, Total);
  ATop := InnerRect.Y + BandTop - FBodyScroll;
  ARows := BandRows;
end;

procedure TApprovalModal.ScrollBodyBy(ADelta: Integer);
var
  Max: Integer;
begin
  Inc(FBodyScroll, ADelta);
  Max := FBodyTotal - FBodyView;
  if Max < 0 then
    Max := 0;
  if FBodyScroll > Max then
    FBodyScroll := Max;
  if FBodyScroll < 0 then
    FBodyScroll := 0;
end;
function ScopeName(AScope: TApprovalScope): string;
begin
  case AScope of
    asGlobal:
      Result := 'global';
    asSession:
      Result := 'session';
  else
    Result := 'workspace';
  end;
end;

function ScopeKeys: UnicodeString;
begin
  { The scope section is entered with Tab and changed with the horizontal
    arrows; g/w/s still set a scope directly from anywhere. }
  Result := '← → / g w s';
end;

function FooterKeys: UnicodeString;
begin
  Result := 'enter accept   esc deny';
end;

function Rc(AX, AY, AW, AH: Integer): TRect;
begin
  Result := Default(TRect);
  Result.X := AX;
  Result.Y := AY;
  Result.W := AW;
  Result.H := AH;
end;

function LongestLineWidth(const AText: UnicodeString): Integer;
var
  I, Start: Integer;

  procedure Consider(AFrom, ATo: Integer);
  var
    W: Integer;
  begin
    W := StringWidth(Copy(AText, AFrom, ATo - AFrom + 1));
    if W > Result then
      Result := W;
  end;

begin
  Result := 0;
  Start := 1;
  for I := 1 to Length(AText) + 1 do
    if (I > Length(AText)) or (AText[I] = #10) or (AText[I] = #13) then
    begin
      Consider(Start, I - 1);
      Start := I + 1;
    end;
end;

{ Word-wrap AText to AWidth columns, honouring explicit newlines and
  hard-breaking a word longer than the width. Cluster-aware. }
function WrapPlain(const AText: UnicodeString; AWidth: Integer): TUnicodeLines;
var
  Para: UnicodeString;
  I: Integer;

  procedure Push(const S: UnicodeString);
  begin
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := S;
  end;

  procedure WrapPara(const APara: UnicodeString);
  var
    C: TClusterArray;
    K, J, W, CurW, LastSpace, Start: Integer;

    function Slice(AFrom, ATo: Integer): UnicodeString;
    var
      Q: Integer;
    begin
      Result := '';
      for Q := AFrom to ATo do
        Result := Result + C[Q];
    end;

  begin
    if AWidth < 1 then
    begin
      Push(APara);
      Exit;
    end;
    C := Clusters(APara);
    if Length(C) = 0 then
    begin
      Push('');
      Exit;
    end;
    Start := 0;
    CurW := 0;
    LastSpace := -1;
    K := 0;
    while K <= High(C) do
    begin
      W := ClusterWidth(C[K]);
      if (CurW + W > AWidth) and (K > Start) then
      begin
        if LastSpace > Start then
        begin
          Push(Slice(Start, LastSpace - 1));
          Start := LastSpace + 1;
        end
        else
        begin
          Push(Slice(Start, K - 1));
          Start := K;
        end;
        CurW := 0;
        LastSpace := -1;
        for J := Start to K - 1 do
        begin
          Inc(CurW, ClusterWidth(C[J]));
          if C[J] = ' ' then
            LastSpace := J;
        end;
        Continue;
      end;
      if C[K] = ' ' then
        LastSpace := K;
      Inc(CurW, W);
      Inc(K);
    end;
    Push(Slice(Start, High(C)));
  end;

begin
  Result := nil;
  Para := '';
  I := 1;
  while I <= Length(AText) do
  begin
    if (AText[I] = #13) or (AText[I] = #10) then
    begin
      if (AText[I] = #13) and (I < Length(AText)) and (AText[I + 1] = #10) then
        Inc(I);
      WrapPara(Para);
      Para := '';
    end
    else
      Para := Para + AText[I];
    Inc(I);
  end;
  WrapPara(Para);
end;

{ The wrap widths for the reason text and the details band inside a box of
  ABoxW columns. The BODY is inset BodyPadX on each side (so nothing sits
  against a border), and the band adds its own BandPad inside that. The reason
  no longer carries a 'reason: ' label, so it uses the full body width. }
procedure ContentWidths(const ABoxW: Integer; out AReasonW, ADetailW: Integer);
var
  BodyW: Integer;
begin
  BodyW := ABoxW - 2 - 2 * BodyPadX;
  AReasonW := BodyW;
  ADetailW := BodyW - 2 * BandPad;
  if ADetailW < 1 then
    ADetailW := 1;
  if AReasonW < 1 then
    AReasonW := 1;
end;

{ The band's text width inside a box of ABoxW columns: the helper the scroll-key
  handlers need so EnsureLayout is laid out at the same width Render uses. }
function BandTextWidth(const ABoxW: Integer): Integer;
var
  R, D: Integer;
begin
  ContentWidths(ABoxW, R, D);
  Result := D;
end;

constructor TApprovalModal.Create(const AAsk: TApprovalAsk);
begin
  Create(AAsk, DarkTheme);
end;

constructor TApprovalModal.Create(const AAsk: TApprovalAsk;
  const ATheme: TTheme);
begin
  { No content widget: this dialog paints its own rows, so it wants TModal's
    frame, title and fixed CTA footer, not a container. }
  inherited Create(ATheme, nil, False);
  FAsk := AAsk;
  FSelected := 0;
  FScope := asWorkspace;
  FAnswered := False;
  FHover := HoverNone;
  FSection := secOptions;
  FAction := 0;
  SetTitle('Approval needed');
  SetFooter('enter accept   esc deny');
end;

procedure TApprovalModal.ShowAsk(const AAsk: TApprovalAsk);
begin
  { Same widget, new question. Everything that belonged to the previous ask is
    reset: the answered flag (or the next choice would be ignored), the
    selection, the hover, and the laid-out script - the new ask may name a
    different file or a different command entirely. }
  FAsk := AAsk;
  FSelected := 0;
  FAnswered := False;
  FHover := HoverNone;
  FSection := secOptions;
  FAction := 0;
  FScroll := 0;
  FBodyScroll := 0;
  FScriptRows := nil;
  FFocusRow := -1;
  FScriptWidth := 0;
  { EnsureLayout re-runs on the next Render because the width cache is cleared. }
end;

function TApprovalModal.RightCol(const AText: UnicodeString): Integer;
begin
  { Right-anchored inside the PADDED body: the text area ends BodyPadX columns
    short of the border, so nothing sits against the frame. }
  Result := FBounds.X + FBounds.W - 1 - 1 - BodyPadX - StringWidth(AText) + 1;
end;
procedure TApprovalModal.BodyRowsInfo(AWidth, ATop: Integer;
  out AReasonRows, AWdirRow, ABandTop, ABandRows, AOption0, AScopeRow,
  ATotal: Integer);
var
  ReasonW, DetailW, R, ContentRows: Integer;
begin
  ContentWidths(AWidth, ReasonW, DetailW);
  R := Length(WrapPlain(CompactLines(UnicodeString(FAsk.Reason),
    DefaultCompactOptions), ReasonW));
  if R < 1 then
    R := 1;
  AReasonRows := R;

  ContentRows := 0;
  if ShowSummary then
    Inc(ContentRows, Length(SummaryLines(DetailW)));
  if FAsk.Script <> '' then
  begin
    EnsureLayout(DetailW);
    Inc(ContentRows, Length(FScriptRows));
  end;
  if ContentRows < 1 then
    ContentRows := 1;
  FBandContent := ContentRows;
  { The band RESIZES to its content, up to MaxScriptRows; past that it scrolls
    on its own bar. A short command is a short band, not a padded one. }
  FBandView := ContentRows;
  if FBandView > MaxScriptRows then
    FBandView := MaxScriptRows;
  if FBandView < 1 then
    FBandView := 1;
  ABandRows := FBandView;
  { Now that the band view is known, clamp the scroll window to it (the
    focus-open position from EnsureLayout may be past the end for a short
    script). }
  ScrollBy(0);

  { The layout, top to bottom:
      reason lines          <- the first thing the operator reads
      blank
      wdir                  <- immediately above the band, no blank
      band
      blank
      options
      blank
      scope }
  AWdirRow := -1;
  ABandTop := BodyTopGap + AReasonRows + 1;
  if FAsk.WorkDir <> '' then
  begin
    AWdirRow := ABandTop;
    Inc(ABandTop);
  end;
  AOption0 := ABandTop + ABandRows + 1;
  AScopeRow := AOption0 + Length(FAsk.Options) + 1;
  ATotal := AScopeRow + 1;
end;

procedure TApprovalModal.DrawBar(const S: ISurface; AX, AY, AHeight, AContent,
  APage, AValue: Integer);
var
  Bar: TScrollBar;
begin
  { The SAME scrollbar the chat uses: no track (the border reads as the track),
    a thick thumb. Reused rather than re-drawn, so the UI cannot drift. }
  if (AHeight < 1) or (AContent <= APage) then
    Exit;
  Bar := TScrollBar.Create(soVertical);
  try
    Bar.TrackVisible := False;
    Bar.Range := AContent;
    Bar.Page := APage;
    Bar.Value := AValue;
    Bar.Arrange(Rc(AX, AY, 1, AHeight));
    Bar.Render(S);
  finally
    Bar.Free;
  end;
end;

function TApprovalModal.RowOptionBase: Integer;
var
  ReasonRows, WdirRow, BandTop, BandRows, Option0, ScopeRow, Total: Integer;
begin
  BodyRowsInfo(FBounds.W, 0, ReasonRows, WdirRow, BandTop, BandRows, Option0,
    ScopeRow, Total);
  FBodyTotal := Total;
  FBodyView := InnerRect.H;
  { Options are anchored in BODY coordinates minus the scroll offset. }
  Result := InnerRect.Y + Option0 - FBodyScroll;
end;
function TApprovalModal.RowAt(AX, AY: Integer): Integer;
var
  N, L, R, T, B, X, Option0, FooterRow: Integer;
begin
  Result := HoverNone;
  N := Length(FAsk.Options);
  L := FBounds.X;
  R := FBounds.X + FBounds.W - 1;
  T := FBounds.Y;
  B := FBounds.Y + FBounds.H - 1;
  if (AX <= L + 1) or (AX >= R - 1) or (AY <= T) or (AY >= B) then
    Exit;
  Option0 := RowOptionBase;
  if (AY >= Option0) and (AY < Option0 + N) then
    Exit(AY - Option0);
  { The footer is TModal's now: it draws the CTA row one row above the bottom
    border, inset ModalFooterPad. Hit-test against the SAME geometry it drew
    with (FooterWidth is the shared rule), or the two drift a column. }
  FooterRow := FBounds.Y + FBounds.H - ModalFooterRows;
  if AY = FooterRow then
  begin
    X := FBounds.X + FBounds.W - 1 - ModalFooterPad - FooterWidth;
    if (AX >= X) and (AX < X + 12) then
      Exit(HitAccept);
    if (AX >= X + 15) and (AX < X + 23) then
      Exit(HitDeny);
  end;
end;
function TApprovalModal.Measure(const AAvail: TSize): TSize;
var
  I, W, OptW, ScopeW, InnerW, MaxW, MaxH, BodyCap: Integer;
  NaturalW: Integer;
  ReasonRows, WdirRow, BandTop, BandRows, Option0, ScopeRow, Total: Integer;
begin
  Result := Default(TSize);
  ScopeW := StringWidth(UnicodeString('scope: ') +
    UnicodeString(ScopeName(FScope))) + 2 + StringWidth(ScopeKeys);
  if StringWidth(FooterKeys) > ScopeW then
    ScopeW := StringWidth(FooterKeys);
  OptW := 0;
  for I := 0 to High(FAsk.Options) do
  begin
    InnerW := 2 + StringWidth(UnicodeString(FAsk.Options[I].Caption)) + 2 +
      StringWidth(UnicodeString(IntToStr(I + 1)));
    if InnerW > OptW then
      OptW := InnerW;
  end;
  W := OptW;
  if ScopeW > W then
    W := ScopeW;
  if W < MinWidth then
    W := MinWidth;
  NaturalW := LongestLineWidth(UnicodeString(FAsk.Summary)) + 4;
  if LongestLineWidth(UnicodeString(FAsk.Reason)) + 4 > NaturalW then
    NaturalW := LongestLineWidth(UnicodeString(FAsk.Reason)) + 4;
  if NaturalW > W then
    W := NaturalW;
  MaxW := AAvail.W - 2 * EdgePad;
  if MaxW < MinWidth then
    MaxW := AAvail.W;
  if W > MaxW then
    W := MaxW;
  if W < 4 then
    W := 4;
  Result.W := W;

  BodyRowsInfo(W, 0, ReasonRows, WdirRow, BandTop, BandRows, Option0,
    ScopeRow, Total);
  FBodyTotal := Total;

  { The BODY scrolls when it is taller than the dialog: the height is capped
    and the rest is reached on the body's bar. The footer is never surrendered. }
  MaxH := AAvail.H - 2 * EdgePad;
  if MaxH < 7 then
    MaxH := AAvail.H;
  BodyCap := MaxH - (ModalChromeRows + ModalFooterRows);
  if BodyCap < 1 then
    BodyCap := 1;
  FBodyView := Total;
  if FBodyView > BodyCap then
    FBodyView := BodyCap;
  Result.H := FBodyView + ModalChromeRows + ModalFooterRows;
end;
procedure TApprovalModal.RenderContent(const S: ISurface);
var
  L, R, T, B, N, I, Row, ContentL, ContentR, Option0: Integer;
  BodyTop, BodyBottom, Col, RowIdx, Y: Integer;
  D: Integer;
  ReasonW, DetailW: Integer;
  MutedAttr, ActiveAttr, NormalAttr, DetailAttr: TAttr;
  DimAttr, FocusAttr, ReasonAttr, WdAttr: TAttr;
  Key: UnicodeString;
  SRow: TScriptRow;
  ReasonLines, DetailLines: TUnicodeLines;
  ReasonRows, WdirRow, BandTop, BandRows, ScopeRow, Total: Integer;
  BarX, SummaryCount: Integer;

  procedure Text(ACol, ARow: Integer; const AText: UnicodeString;
    const AAttr: TAttr);
  begin
    PutText(S, ACol, ARow, AText, AAttr);
  end;

begin
  if (FBounds.W < 8) or (FBounds.H < 6) then
    Exit;
  N := Length(FAsk.Options);
  L := FBounds.X;
  R := FBounds.X + FBounds.W - 1;

  { TModal drew the frame, the title and the fixed CTA footer. The BODY is
    inset BodyPadX on each side so nothing sits against a border, and it starts
    one row below the title border. }
  BodyTop := InnerRect.Y;
  BodyBottom := BodyTop + InnerRect.H;
  ContentL := L + 1 + BodyPadX;
  ContentR := R - 1 - BodyPadX;
  BarX := R - 1;

  MutedAttr := OnBg(Theme.Muted, Theme.RaisedBg);
  ActiveAttr := OnBg(Theme.AccentSoft, Theme.RaisedBg);
  NormalAttr := OnBg(Theme.Text, Theme.RaisedBg);
  ReasonAttr := OnBg(WithStyle(Theme.Text, [sfBold]), Theme.RaisedBg);
  WdAttr := OnBg(Theme.AccentSoft, Theme.RaisedBg);
  DetailAttr := OnBg(Theme.Text, Theme.SunkenBg);
  DimAttr := OnBg(WithStyle(Theme.Text, [sfDim]), Theme.SunkenBg);
  FocusAttr := OnBg(WithStyle(Theme.Text, [sfBold]), Theme.SunkenBg);

  ContentWidths(FBounds.W, ReasonW, DetailW);
  ReasonLines := WrapPlain(CompactLines(UnicodeString(FAsk.Reason),
    DefaultCompactOptions), ReasonW);
  DetailLines := WrapPlain(CompactLines(UnicodeString(FAsk.Summary),
    DefaultCompactOptions), DetailW);

  { The body's geometry for this width: reason rows, wdir, band, options,
    scope. FBodyTotal / FBodyView drive the body scrollbar. }
  BodyRowsInfo(FBounds.W, 0, ReasonRows, WdirRow, BandTop, BandRows, Option0,
    ScopeRow, Total);
  FBodyTotal := Total;
  FBodyView := InnerRect.H;
  if FBodyView < 1 then
    FBodyView := 1;
  { The summary lines are only PART of the band when ShowSummary says so -
    BodyRowsInfo counts them that way, so the render must too, or an empty
    summary's blank line eats a band row. }
  if ShowSummary then
    SummaryCount := Length(DetailLines)
  else
    SummaryCount := 0;

  S.PushClip(Rc(L + 1, BodyTop, R - L - 1, InnerRect.H));
  try
    { THE REASON FIRST: the first readable thing in the dialog, no label.
      An empty reason still says something - a bare blank line reads as a
      broken dialog rather than "the model gave no reason". }
    if FAsk.Reason = '' then
    begin
      Y := BodyTop + BodyTopGap - FBodyScroll;
      if (Y >= BodyTop) and (Y < BodyBottom) then
        Text(ContentL, Y, '—', MutedAttr);
    end
    else
      for I := 0 to High(ReasonLines) do
      begin
        Y := BodyTop + BodyTopGap + I - FBodyScroll;
        if Y >= BodyBottom then
          Break;
        if Y >= BodyTop then
          Text(ContentL, Y, ReasonLines[I], ReasonAttr);
      end;

    { A blank row, then the wdir immediately above the band with no gap. }
    if FAsk.WorkDir <> '' then
    begin
      Y := BodyTop + WdirRow - FBodyScroll;
      if (Y >= BodyTop) and (Y < BodyBottom) then
      begin
        Text(ContentL, Y, 'wdir: ', MutedAttr);
        Text(ContentL + 6, Y, UnicodeString(FAsk.WorkDir), WdAttr);
      end;
    end;

    { The sunken band: summary + script rows, its own scroll window when taller
      than its resized height. }
    for I := 0 to BandRows - 1 do
    begin
      Y := BodyTop + BandTop + I - FBodyScroll;
      if (Y < BodyTop) or (Y >= BodyBottom) then
        Continue;
      S.FillRect(Rc(ContentL - 1, Y, ContentR - ContentL + 3, 1), DetailAttr);
      RowIdx := FScroll + I;
      if RowIdx < SummaryCount then
      begin
        Text(ContentL - 1 + BandPad, Y, DetailLines[RowIdx], DetailAttr);
        Continue;
      end;
      { Script rows: the summary lines offset the script inside the band. }
      D := RowIdx - SummaryCount;
      if (D < 0) or (D > High(FScriptRows)) then
        Continue;
      SRow := FScriptRows[D];
      if SRow.HiLen > 0 then
      begin
        Col := ContentL - 1 + BandPad;
        if SRow.HiStart > 1 then
        begin
          Text(Col, Y, Copy(SRow.Text, 1, SRow.HiStart - 1), DimAttr);
          Inc(Col, StringWidth(Copy(SRow.Text, 1, SRow.HiStart - 1)));
        end;
        Text(Col, Y, Copy(SRow.Text, SRow.HiStart, SRow.HiLen), FocusAttr);
        Inc(Col, StringWidth(Copy(SRow.Text, SRow.HiStart, SRow.HiLen)));
        Text(Col, Y, Copy(SRow.Text, SRow.HiStart + SRow.HiLen, MaxInt),
          DimAttr);
      end
      else
        Text(ContentL - 1 + BandPad, Y, SRow.Text, DimAttr);
    end;

    { Options, bolted to the body offset. }
    for I := 0 to N - 1 do
    begin
      Y := BodyTop + Option0 + I - FBodyScroll;
      if (Y < BodyTop) or (Y >= BodyBottom) then
        Continue;
      Key := UnicodeString(IntToStr(I + 1));
      Text(ContentL, Y, '◦ ', MutedAttr);
      if (I = FSelected) or (I = FHover) then
        Text(ContentL + 2, Y, UnicodeString(FAsk.Options[I].Caption), ActiveAttr)
      else
        Text(ContentL + 2, Y, UnicodeString(FAsk.Options[I].Caption), NormalAttr);
      Text(ContentR - StringWidth(Key) + 1, Y, Key, MutedAttr);
    end;
    if (FSelected >= 0) and (FSelected < N) then
    begin
      Y := BodyTop + Option0 + FSelected - FBodyScroll;
      if (Y >= BodyTop) and (Y < BodyBottom) then
        Text(ContentL, Y, '→ ', MutedAttr);
    end;

    { Scope line. The focused section is visible: with Tab on Scope the label
      brightens from muted to normal text (same columns, so nothing shifts). }
    Y := BodyTop + ScopeRow - FBodyScroll;
    if (Y >= BodyTop) and (Y < BodyBottom) then
    begin
      if FSection = secScope then
        Text(ContentL, Y, 'scope: ', NormalAttr)
      else
        Text(ContentL, Y, 'scope: ', MutedAttr);
      Text(ContentL + 7, Y, UnicodeString(ScopeName(FScope)), ActiveAttr);
      Text(ContentR - StringWidth(ScopeKeys) + 1, Y, ScopeKeys, MutedAttr);
    end;
  finally
    S.PopClip;
  end;

  { The TWO scrollbars, same look as the chat's: no track (the border reads as
    the track), thick thumb, drawn only when the content overflows. }
  DrawBar(S, BarX, BodyTop, InnerRect.H, Total, FBodyView, FBodyScroll);
  if FAsk.Script <> '' then
    DrawBar(S, ContentR, BodyTop + BandTop - FBodyScroll, BandRows,
      FBandContent, FBandView, FScroll);

end;

procedure TApprovalModal.Choose(AIndex: Integer);
begin
  if FAnswered then
    Exit;
  FChoice := Default(TApprovalChoice);
  if (AIndex >= 0) and (AIndex < Length(FAsk.Options)) then
  begin
    FChoice.Allowed := True;
    FChoice.OptionKey := FAsk.Options[AIndex].Key;
    FChoice.Scope := FScope;
  end;
  FAnswered := True;
  if Assigned(FOnChoose) then
    FOnChoose(FChoice);
end;

procedure TApprovalModal.Deny;
begin
  Choose(-1);
end;

{ --- the section ring ---------------------------------------------------- }

{ Hand the footer highlight to the CTA the Actions section is on, or clear it
  when Tab is on Options or Scope. }
procedure TApprovalModal.SyncFooterFocus;
begin
  if FSection = secActions then
    FooterFocusIndex := FAction + 1
  else
    FooterFocusIndex := 0;
end;

procedure TApprovalModal.StepSection(AForward: Boolean);
begin
  if AForward then
  begin
    case FSection of
      secOptions: FSection := secScope;
      secScope: FSection := secActions;
    else
      FSection := secOptions;
    end;
  end
  else
  begin
    case FSection of
      secOptions: FSection := secActions;
      secScope: FSection := secOptions;
    else
      FSection := secScope;
    end;
  end;
  SyncFooterFocus;
end;

{ The scope cycles through the three persistence scopes. ADelta +1 walks the
  list in its declared order (global, workspace, session) - Left/Right flip. }
procedure TApprovalModal.StepScope(ADelta: Integer);
var
  N: Integer;
begin
  N := Ord(High(TApprovalScope)) + 1;
  FScope := TApprovalScope((Ord(FScope) + ADelta + N) mod N);
end;

{ Enter in the Actions section fires the highlighted CTA - what a click on it
  does. Outside Actions, Enter accepts the highlighted option as before. }
procedure TApprovalModal.AcceptOrDeny;
begin
  if FAction = 0 then
  begin
    if Length(FAsk.Options) = 0 then
      Deny
    else
      Choose(FSelected);
  end
  else
    Deny;
end;

function TApprovalModal.HandleEvent(const E: TInputEvent): Boolean;
var
  N, Hit, Delta, BandTopAt, BandRowsAt: Integer;
begin
  if FAnswered then
    Exit(False);

  if E.Kind = ikMouse then
  begin
    { Where the band is on screen right now - the wheel's area test. }
    BandTopAt := 0;
    BandRowsAt := 0;
    if FAsk.Script <> '' then
    begin
      ComputeBandScreen(BandTopAt, BandRowsAt);
    end;
    Hit := RowAt(E.Mouse.X, E.Mouse.Y);
    if E.Mouse.Button = mbNone then
    begin
      { Motion (or a release): brighten whatever is under the pointer. }
      if Hit = FHover then
        Exit(False);
      FHover := Hit;
      Exit(True);
    end;
    if (E.Mouse.Button = mbWheelUp) or (E.Mouse.Button = mbWheelDown) then
    begin
      { The wheel scrolls the surface UNDER THE POINTER: the command band when
        it is over the band, the body otherwise. Two scrollbars, two areas,
        same look. }
      Delta := 3;
      if E.Mouse.Button = mbWheelUp then
        Delta := -3;
      if FAsk.Script <> '' then
        EnsureLayout(BandTextWidth(FBounds.W));
      if (FAsk.Script <> '') and (BandRowsAt > 0) and
         (E.Mouse.Y >= BandTopAt) and (E.Mouse.Y < BandTopAt + BandRowsAt) then
        ScrollBy(Delta)
      else
        ScrollBodyBy(Delta);
      Exit(True);
    end;
    if E.Mouse.Button = mbLeft then
    begin
      if Hit = HitAccept then
      begin
        if Length(FAsk.Options) = 0 then
          Deny
        else
          Choose(FSelected);
        Exit(True);
      end;
      if Hit = HitDeny then
      begin
        Deny;
        Exit(True);
      end;
      if Hit >= 0 then
      begin
        { Selecting is not accepting; Enter (or the footer) is. }
        FSelected := Hit;
        Exit(True);
      end;
    end;
    Exit(False);
  end;

  if E.Kind <> ikKey then
    Exit(False);
  case E.Key.Kind of
    kkTab:
      begin
        { The three sections, cycled: Options -> Scope -> Actions. Shift+Tab
          walks back. The arrows below act WITHIN the focused section. }
        StepSection(not (moShift in E.Key.Mods));
        Exit(True);
      end;
    kkUp:
      begin
        { Within Options the vertical arrows pick an option. }
        if (FSection = secOptions) and (FSelected > 0) then
          Dec(FSelected);
        Exit(True);
      end;
    kkDown:
      begin
        if (FSection = secOptions) and
           (FSelected < Length(FAsk.Options) - 1) then
          Inc(FSelected);
        Exit(True);
      end;
    kkLeft:
      begin
        { Within Scope the horizontal arrows flip the scope; within Actions
          they move between accept and deny. }
        if FSection = secScope then
          StepScope(-1)
        else if FSection = secActions then
        begin
          if FAction > 0 then
            Dec(FAction);
          SyncFooterFocus;
        end;
        Exit(True);
      end;
    kkRight:
      begin
        if FSection = secScope then
          StepScope(1)
        else if FSection = secActions then
        begin
          if FAction < 1 then
            Inc(FAction);
          SyncFooterFocus;
        end;
        Exit(True);
      end;
    kkPageUp:
      begin
        EnsureLayout(BandTextWidth(FBounds.W));
        if FBodyTotal > FBodyView then
          ScrollBodyBy(-FBodyView)
        else
          ScrollBy(-(FBandView - 1));
        Exit(True);
      end;
    kkPageDown:
      begin
        EnsureLayout(BandTextWidth(FBounds.W));
        if FBodyTotal > FBodyView then
          ScrollBodyBy(FBodyView)
        else
          ScrollBy(FBandView - 1);
        Exit(True);
      end;
    kkEnter:
      begin
        { In the Actions section Enter fires the highlighted footer CTA (accept
          or deny). Elsewhere it accepts the highlighted option, as always. }
        if FSection = secActions then
          AcceptOrDeny
        else if Length(FAsk.Options) = 0 then
          Deny
        else
          Choose(FSelected);
        Exit(True);
      end;
    kkEscape:
      begin
        Deny;
        Exit(True);
      end;
    kkChar:
      begin
        { g/w/s still pick a scope directly, in any section. }
        if E.Key.Ch = 'g' then
        begin
          FScope := asGlobal;
          Exit(True);
        end;
        if E.Key.Ch = 'w' then
        begin
          FScope := asWorkspace;
          Exit(True);
        end;
        if E.Key.Ch = 's' then
        begin
          FScope := asSession;
          Exit(True);
        end;
        N := StrToIntDef(string(E.Key.Ch), 0);
        if (N >= 1) and (N <= Length(FAsk.Options)) then
        begin
          { A digit selects only; accepting stays a separate action. }
          FSelected := N - 1;
          Exit(True);
        end;
        Exit(False);
      end;
  else
    ;
  end;
  Result := False;
end;

end.
