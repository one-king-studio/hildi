unit HildiSessionsModal;
{ The /sessions modal: list the workspace's sessions, search them, and manage a
  row (rename, pin/unpin, archive/restore). It reads the titles and keywords
  Reply Metadata persists; it does not derive them. Opening a session is out of
  v1 (the driver seam). Modelled on TApprovalModal: dim, trap input, theme roles.
  See docs/features/Session_Management/Session_Modal_v1.SPEC.md. }

{$mode delphi}{$H+}{$codepage utf8}

interface

uses
  Classes, SysUtils,
  TUIBase, TUIInput,
  TUISurface, TUIWidget,
  TUITheme, TUIGrapheme, TUIWidgetsModal,
  FuzzyMath;

type
  { One row as the modal needs it: already resolved for DISPLAY. This is the
    TUI's own type rather than the store's TSessionRow, so the widget tier has no
    dependency on the application (and none on the database). The host maps its
    richer row onto this - only these five fields are ever read here. }
  TSessionViewRow = record
    Id: string;
    Title: string;
    Keywords: TStringArray;
    Pinned: Boolean;
    Archived: Boolean;
  end;
  TSessionViewRowArray = array of TSessionViewRow;

  { Long enough to tell sessions apart in a list, short enough to leave the title
    room. A prefix, not a hash, so it is stable and needs no lookup. Duplicated
    from the app layer deliberately: a display truncation is the widget's
    business, and importing the session unit for six characters is what made
    this tier unexportable. }
function ShortId(const AId: string): string;

type
  { A row action; the host performs the store write and re-reads the rows. }
  TSessionAction = (saRename, saTogglePin, saToggleArchive);
  TSessionActionEvent = procedure(const ASessionId: string;
    AAction: TSessionAction) of object;
  TSessionRenameEvent = procedure(const ASessionId, ANewTitle: string) of object;
  { Fired when the operator activates a row (Enter): open that session. Separate
    from the management actions, which write a store row. }
  TSessionActivateEvent = procedure(const ASessionId: string) of object;

  TSessionsModal = class(TModal)
  private
    FRows: TSessionViewRowArray;
    FCurrent: string;
    FSelected: Integer;
    FFilter: string;
    FShowArchived: Boolean;
    FRenaming: Boolean;
    FRenameText: string;
    FOnAction: TSessionActionEvent;
    FOnRename: TSessionRenameEvent;
    FOnActivate: TSessionActivateEvent;
    function Match(AIndex: Integer): Boolean;
    function VisibleRows: TArray<Integer>;
    function RowHeight: Integer;
    function InnerWidth: Integer;
    procedure MoveSelection(ADelta: Integer);
    function SelectedVisibleId: string;
    procedure FireAction(AAction: TSessionAction);
  public
    constructor Create(const ATheme: TTheme);
    { Replace the row set (already resolved: title, keywords, flags). }
    procedure SetRows(const ARows: TSessionViewRowArray);
    procedure SetCurrent(const ASessionId: string);
    { The number of rows that pass the current filter. }
    function VisibleCount: Integer;
    function SelectedSessionId: string;
    property ShowArchived: Boolean read FShowArchived write FShowArchived;
    property Filter: string read FFilter write FFilter;
    property Renaming: Boolean read FRenaming;
    property OnAction: TSessionActionEvent read FOnAction write FOnAction;
    property OnRename: TSessionRenameEvent read FOnRename write FOnRename;
    { Enter on the selected row: open that session. Not fired for an empty list. }
    property OnActivate: TSessionActivateEvent read FOnActivate write FOnActivate;
    function Measure(const AAvail: TSize): TSize; override;
    function HandleEvent(const E: TInputEvent): Boolean; override;
  protected
    { Rows only: TModal owns the frame, the title and the fixed CTA footer. }
    procedure RenderContent(const S: ISurface); override;
  end;

const
  { The dialog's minimum width and the chrome rows (borders + title + filter +
    footer). }
  SessionsMinWidth = 56;
  SessionsChromeRows = 5;

type
  { A footer hint: the keybinding (dimmed) and its action (normal), matching the
    approval modal's `enter accept   esc deny` convention. }
  TSessionsFooterHint = record
    Key: string;
    Action: string;
  end;

const
  SessionsFooter: array[0..5] of TSessionsFooterHint = (
    (Key: 'enter'; Action: ' open'),
    (Key: 'ctrl+p'; Action: ' pin'),
    (Key: 'ctrl+a'; Action: ' archive'),
    (Key: 'ctrl+r'; Action: ' rename'),
    (Key: 'ctrl+x'; Action: ' archived'),
    (Key: 'esc'; Action: ' close'));
  FooterGap = '   ';

function SessionsFooterWidth: Integer;

implementation

const
  ShortIdLen = 6;

function ShortId(const AId: string): string;
begin
  if Length(AId) > ShortIdLen then
    Result := Copy(AId, 1, ShortIdLen)
  else
    Result := AId;
end;

function SessionsFooterWidth: Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := Low(SessionsFooter) to High(SessionsFooter) do
  begin
    if I > Low(SessionsFooter) then
      Inc(Result, StringWidth(UnicodeString(FooterGap)));
    Inc(Result, StringWidth(UnicodeString(SessionsFooter[I].Key)));
    Inc(Result, StringWidth(UnicodeString(SessionsFooter[I].Action)));
  end;
end;

constructor TSessionsModal.Create(const ATheme: TTheme);
var
  I: Integer;
  Footer: string;
begin
  { No content widget: this dialog draws its own rows and moves its own
    selection, so it wants TModal's frame and fixed footer, not a container. }
  inherited Create(ATheme, nil, False);
  SetTitle('Sessions');
  SetMaxWidth(ListDialogMaxWidth);
  { The footer table becomes the modal's key/action pairs, joined by the space
    runs the shared splitter understands - no punctuation on screen. }
  Footer := '';
  for I := Low(SessionsFooter) to High(SessionsFooter) do
  begin
    if Footer <> '' then
      Footer := Footer + '   ';
    Footer := Footer + SessionsFooter[I].Key + SessionsFooter[I].Action;
  end;
  SetFooter(Footer);
  FRows := nil;
  FSelected := 0;
end;

procedure TSessionsModal.SetRows(const ARows: TSessionViewRowArray);
begin
  FRows := ARows;
  if FSelected > VisibleCount - 1 then
    FSelected := VisibleCount - 1;
  if FSelected < 0 then
    FSelected := 0;
end;

procedure TSessionsModal.SetCurrent(const ASessionId: string);
begin
  FCurrent := ASessionId;
end;

function TSessionsModal.RowHeight: Integer;
begin
  Result := 1;   { one line per row: title, and keywords appended }
end;

function TSessionsModal.InnerWidth: Integer;
begin
  Result := FBounds.W - 4;
  if Result < 1 then
    Result := 1;
end;

function TSessionsModal.Match(AIndex: Integer): Boolean;
var
  I: Integer;
begin
  if FRows[AIndex].Archived and (not FShowArchived) then
    Exit(False);
  if FFilter = '' then
    Exit(True);
  Result := FuzzyMatches(FFilter, FRows[AIndex].Title) or
    FuzzyMatches(FFilter, FRows[AIndex].Id);
  if not Result then
    for I := 0 to High(FRows[AIndex].Keywords) do
      if FuzzyMatches(FFilter, FRows[AIndex].Keywords[I]) then
        Exit(True);
end;

function TSessionsModal.VisibleRows: TArray<Integer>;
var
  I, N: Integer;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(FRows) do
    if Match(I) then
    begin
      SetLength(Result, N + 1);
      Result[N] := I;
      Inc(N);
    end;
end;

function TSessionsModal.VisibleCount: Integer;
begin
  Result := Length(VisibleRows);
end;

function TSessionsModal.SelectedVisibleId: string;
var
  V: TArray<Integer>;
begin
  Result := '';
  V := VisibleRows;
  if (FSelected >= 0) and (FSelected <= High(V)) then
    Result := FRows[V[FSelected]].Id;
end;

function TSessionsModal.SelectedSessionId: string;
begin
  Result := SelectedVisibleId;
end;

procedure TSessionsModal.MoveSelection(ADelta: Integer);
var
  N: Integer;
begin
  N := VisibleCount;
  if N = 0 then
    Exit;
  FSelected := FSelected + ADelta;
  if FSelected < 0 then
    FSelected := 0;
  if FSelected > N - 1 then
    FSelected := N - 1;
end;

procedure TSessionsModal.FireAction(AAction: TSessionAction);
var
  Id: string;
begin
  Id := SelectedVisibleId;
  if Id = '' then
    Exit;
  if Assigned(FOnAction) then
    FOnAction(Id, AAction);
end;

function TSessionsModal.Measure(const AAvail: TSize): TSize;
begin
  Result := Default(TSize);
  Result.W := SessionsMinWidth;
  { At least wide enough for the footer hints, plus the two border columns and
    the two inner pads. }
  if SessionsFooterWidth + 4 > Result.W then
    Result.W := SessionsFooterWidth + 4;
  { The dialog's own ceiling still applies: this Measure does not call inherited,
    so the clamp TModal.Measure does would otherwise be skipped - measured 90
    wide against an 80 ceiling on a 160-column terminal. }
  if (MaxWidth > 0) and (Result.W > MaxWidth) then
    Result.W := MaxWidth;
  if Result.W > AAvail.W then
    Result.W := AAvail.W;
  Result.H := VisibleCount * RowHeight + SessionsChromeRows;
  if Result.H > AAvail.H then
    Result.H := AAvail.H;
  if Result.H < SessionsChromeRows + 1 then
    Result.H := SessionsChromeRows + 1;
end;

function IfThenStr(ACond: Boolean; const ATrue, AFalse: string): string;
begin
  if ACond then
    Result := ATrue
  else
    Result := AFalse;
end;

procedure TSessionsModal.RenderContent(const S: ISurface);
var
  L, R, T, B, X, Row, I, Idx, First, Shown, K: Integer;
  NormalAttr, MutedAttr, ActiveAttr, DimAttr: TAttr;
  V: TArray<Integer>;
  Line, Chips, Mark: UnicodeString;
begin
  if (FBounds.W < 4) or (FBounds.H < 4) then
    Exit;
  L := FBounds.X;
  R := FBounds.X + FBounds.W - 1;
  T := FBounds.Y;
  B := FBounds.Y + FBounds.H - 1;

  NormalAttr := OnBg(Theme.Text, Theme.RaisedBg);
  MutedAttr := OnBg(Theme.Muted, Theme.RaisedBg);
  ActiveAttr := OnBg(Theme.AccentSoft, Theme.RaisedBg);
  DimAttr := OnBg(Theme.Muted, Theme.RaisedBg);

  { The frame, the title and the CTA footer belong to TModal; this draws the
    filter line and the rows, inside the frame it drew. FBounds is the whole
    modal, so the top border is at T and the footer's divider row is
    B - ModalFooterRows. }
  T := FBounds.Y;
  B := FBounds.Y + FBounds.H - 1;

  { The filter line. }
  if FRenaming then
    PutText(S, L + 2, T + 1, UnicodeString('rename: ' + FRenameText + '_'),
      ActiveAttr)
  else
    PutText(S, L + 2, T + 1,
      UnicodeString('filter: ' + FFilter +
        IfThenStr(FShowArchived, '   [archived shown]', '')), MutedAttr);

  V := VisibleRows;
  { Rows between the filter line and the footer. The footer is ModalFooterRows
    tall (divider + CTA) and sits above the bottom border, so it costs more than
    the old hand-drawn single row did. }
  Shown := (B - ModalFooterRows) - (T + 1);
  if Shown < 1 then
    Shown := 1;
  First := 0;
  if FSelected >= Shown then
    First := FSelected - Shown + 1;
  if Length(V) = 0 then
    PutText(S, L + 2, T + 2, '(no sessions)', MutedAttr);
  for I := 0 to Shown - 1 do
  begin
    Idx := First + I;
    if Idx > High(V) then
      Break;
    Row := T + 2 + I;
    Mark := '  ';
    if FRows[V[Idx]].Id = FCurrent then
      Mark := '» ';
    Line := Mark + UnicodeString(FRows[V[Idx]].Title);
    if Line = Mark then
      Line := Mark + UnicodeString(ShortId(FRows[V[Idx]].Id));
    Chips := '';
    for K := 0 to High(FRows[V[Idx]].Keywords) do
    begin
      if K > 0 then
        Chips := Chips + ' · ';
      Chips := Chips + UnicodeString(FRows[V[Idx]].Keywords[K]);
    end;
    if FRows[V[Idx]].Pinned then
      Line := '★ ' + Line;
    if Idx = FSelected then
      PutText(S, L + 2, Row, Line, ActiveAttr)
    else if FRows[V[Idx]].Archived then
      PutText(S, L + 2, Row, Line, DimAttr)
    else
      PutText(S, L + 2, Row, Line, NormalAttr);
    if (Chips <> '') and (Idx <> FSelected) then
      PutText(S, L + 2 + StringWidth(Line) + 2, Row, Chips, MutedAttr);
  end;

  { The CTA footer is TModal's: it draws the divider and the pairs, and owns the
    click regions. }
end;

function TSessionsModal.HandleEvent(const E: TInputEvent): Boolean;
var
  Id: string;
begin
  { The footer ring first: Tab and a focused CTA's Enter are the modal's. But
    NOT while a rename is being typed: keys there belong to the name. }
  if (not FRenaming) and FooterRingKey(E) then
    Exit(True);
  Result := True;
  if E.Kind <> ikKey then
    Exit(False);
  if FRenaming then
  begin
    if E.Key.Kind = kkEscape then
    begin
      FRenaming := False;
      Exit;
    end;
    if E.Key.Kind = kkEnter then
    begin
      Id := SelectedVisibleId;
      FRenaming := False;
      if (Id <> '') and Assigned(FOnRename) then
        FOnRename(Id, FRenameText);
      Exit;
    end;
    if E.Key.Kind = kkBackspace then
    begin
      if FRenameText <> '' then
        SetLength(FRenameText, Length(FRenameText) - 1);
      Exit;
    end;
    if (E.Key.Kind = kkChar) and (E.Key.Ch <> '') then
      { Encode explicitly: the implicit UnicodeString->string conversion writes
        '?' for non-ASCII, so a non-ASCII filter/rename char would be lost. }
      FRenameText := FRenameText + UTF8Encode(E.Key.Ch);
    Exit;
  end;
  case E.Key.Kind of
    kkUp: MoveSelection(-1);
    kkDown: MoveSelection(1);
    kkPageUp: MoveSelection(-5);
    kkPageDown: MoveSelection(5);
    kkHome: FSelected := 0;
    kkEnd: FSelected := VisibleCount - 1;
    kkEnter:
      begin
        { Enter opens the selected row (management is the Ctrl-modified keys). }
        Id := SelectedVisibleId;
        if (Id <> '') and Assigned(FOnActivate) then
          FOnActivate(Id);
      end;
    kkBackspace:
      if FFilter <> '' then
        SetLength(FFilter, Length(FFilter) - 1);
    kkChar:
      begin
        if E.Key.Ch = '' then
          Exit;
        { Actions are Ctrl-modified, so plain typing only filters (a stray 'a'
          while typing must not archive a session). }
        if moCtrl in E.Key.Mods then
        begin
          if (E.Key.Ch = 'p') or (E.Key.Ch = 'P') then
            FireAction(saTogglePin)
          else if (E.Key.Ch = 'a') or (E.Key.Ch = 'A') then
            FireAction(saToggleArchive)
          else if (E.Key.Ch = 'x') or (E.Key.Ch = 'X') then
            FShowArchived := not FShowArchived
          else if (E.Key.Ch = 'r') or (E.Key.Ch = 'R') then
          begin
            FRenaming := True;
            FRenameText := '';
          end
          else
            Result := False;
        end
        else
          FFilter := FFilter + UTF8Encode(E.Key.Ch);
      end;
  else
    Result := False;
  end;
end;

end.
