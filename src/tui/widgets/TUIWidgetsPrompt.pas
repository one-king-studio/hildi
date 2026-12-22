unit TUIWidgetsPrompt;
{ A single-line prompt editor for the TUI: cursor editing by grapheme cluster,
  submit on Enter, and Up/Down history. Width-aware, so combining marks and wide
  characters count for what they display.}

{$mode delphi}{$H+}

interface

uses
  TUIBase, TUIGrapheme,
  TUIInput, TUISurface,
  TUIWidget;

type
  TPromptSubmittedEvent = procedure(const AText: string) of object;

  { The marquee cadence: one display cell per interval while a read-only field
    scrolls. Exported so a test can drive Advance at known times. }
const
  MarqueeIntervalMs = 150;
  { Blank cells held at the end of the text before the marquee snaps back, so
    the last characters are readable before the eye loses them. }
  MarqueeGapCells = 3;

type
  { A leaf widget: a prompt marker followed by an editable line. The cursor
    position is a grapheme-cluster index; the view scrolls horizontally so the
    cursor stays visible. When inactive it ignores input and renders dimmed.

    MARQUEE: when Marquee is set and the text is wider than the control, the
    view scrolls the text continuously (a read-only field has no caret to keep
    in view, so the cursor-follow logic cannot expose the rest of the value).
    The timer lives in Advance, like every other animation in the kit. }
  TPromptLine = class(TWidget)
  private
    FText: UnicodeString;
    FCursor: Integer;
    FHistory: array of string;
    FHistoryPos: Integer;
    FHistoryDraft: UnicodeString;
    FPrompt: UnicodeString;
    FActive: Boolean;
    FAttr: TAttr;
    { When set, the text is DRAWN as this character repeated, one per cluster.
      The real text is untouched: masking is a rendering concern, and a field
      whose value silently became asterisks would corrupt what it collected. }
    FMask: Boolean;
    FOnSubmit: TPromptSubmittedEvent;
    FMarquee: Boolean;
    FMarqueeCol: Integer;
    procedure SetActive(AValue: Boolean);
    procedure SetMarquee(AValue: Boolean);
    function TotalWidth: Integer;
    procedure UpdateMarqueeAnimation;
    procedure InsertText(const ACh: UnicodeString);
    procedure Backspace;
    procedure DeleteForward;
    procedure MoveLeft;
    procedure MoveRight;
    procedure RecallHistory(ADelta: Integer);
    procedure Submit;
  public
    constructor Create(const APrompt: string = '> ');
    destructor Destroy; override;
    { Clears the text and cursor; history is kept. }
    procedure Clear;
    { Replace the text and put the caret at its end. A FORM needs to seed a field
      from stored values; InsertText is private because typing and seeding are
      different operations with different caret expectations. (Two lanes added
      this within hours of each other - the provider form and TForm both needed
      to prefill, which is itself evidence it was missing.) }
    procedure SetText(const AText: string);
    procedure AddHistory(const AText: string);
    function Text: string;
    function Measure(const AAvail: TSize): TSize; override;
    procedure Arrange(const ABounds: TRect); override;
    procedure Render(const S: ISurface); override;
    function HandleEvent(const E: TInputEvent): Boolean; override;
    { Advances the marquee. True when the visible window moved, so the app
      repaints only the frames that actually changed. }
    function Advance(const ANowMs: Int64): Boolean; override;
    function Animating: Boolean; override;

    property Active: Boolean read FActive write SetActive;
    property Prompt: UnicodeString read FPrompt write FPrompt;
    property Attr: TAttr read FAttr write FAttr;
    { Draw the text masked. The VALUE is still Text; only the glyphs change. }
    property Mask: Boolean read FMask write FMask;
    { Scroll the text when it is wider than the control. For read-only fields:
      with no caret there is nothing else to bring the tail into view. }
    property Marquee: Boolean read FMarquee write SetMarquee;
    { The first display column currently shown; 0 before any Advance. }
    property MarqueeCol: Integer read FMarqueeCol;
    property OnSubmit: TPromptSubmittedEvent read FOnSubmit write FOnSubmit;
  end;

implementation

uses
  SysUtils;

type
  TPromptCell = record
    Ch: UnicodeString;
    Attr: TAttr;
    Width: Integer;
  end;
  TPromptCellArray = array of TPromptCell;

function AsCell(const C: TPromptCell): TCell;
begin
  Result := Default(TCell);
  Result.Ch := C.Ch;
  Result.Attr := C.Attr;
end;

procedure AddCells(var ACells: TPromptCellArray; const S: UnicodeString;
  const AAttr: TAttr);
var
  C: TClusterArray;
  I: Integer;
  Cell: TPromptCell;
begin
  C := Clusters(S);
  for I := 0 to High(C) do
  begin
    Cell := Default(TPromptCell);
    Cell.Ch := C[I];
    Cell.Attr := AAttr;
    Cell.Width := ClusterWidth(C[I]);
    SetLength(ACells, Length(ACells) + 1);
    ACells[High(ACells)] := Cell;
  end;
end;

constructor TPromptLine.Create(const APrompt: string);
begin
  inherited Create;
  FPrompt := UnicodeString(APrompt);
  FAttr := DefaultAttr;
  FActive := True;
  FHistoryPos := 0;
  FMarquee := False;
  FMarqueeCol := 0;
  Clear;
end;

destructor TPromptLine.Destroy;
begin
  ClearAnimation;
  inherited Destroy;
end;

function TPromptLine.TotalWidth: Integer;
begin
  Result := StringWidth(FPrompt) + StringWidth(FText);
end;

{ A marquee needs a timer only while the text is wider than the control AND
  the marquee is on: anything else would keep the app's frame clock awake for
  nothing. Registration happens on state changes (Marquee set, Arrange, text
  changed), never per frame. }
procedure TPromptLine.UpdateMarqueeAnimation;
begin
  if FMarquee and (FBounds.W > 0) and (TotalWidth > FBounds.W) then
    SetAnimation(MarqueeIntervalMs)
  else
  begin
    ClearAnimation;
    if FMarqueeCol <> 0 then
      FMarqueeCol := 0;
  end;
end;

procedure TPromptLine.SetMarquee(AValue: Boolean);
begin
  if FMarquee = AValue then
    Exit;
  FMarquee := AValue;
  FMarqueeCol := 0;
  UpdateMarqueeAnimation;
end;

procedure TPromptLine.SetText(const AText: string);
begin
  FText := UnicodeString(AText);
  FCursor := Length(FText);
  FMarqueeCol := 0;
  UpdateMarqueeAnimation;
end;

procedure TPromptLine.Clear;
begin
  FText := '';
  FCursor := 0;
  FHistoryPos := Length(FHistory);
  FHistoryDraft := '';
  if FBounds.W > 0 then
    FVisible := True;
end;

function TPromptLine.Text: string;
begin
  Result := string(FText);
end;

procedure TPromptLine.SetActive(AValue: Boolean);
begin
  FActive := AValue;
end;

procedure TPromptLine.AddHistory(const AText: string);
begin
  SetLength(FHistory, Length(FHistory) + 1);
  FHistory[High(FHistory)] := AText;
  FHistoryPos := Length(FHistory);
  FHistoryDraft := '';
end;

procedure TPromptLine.InsertText(const ACh: UnicodeString);
var
  Starts: TClusterOffsetArray;
  CodePos: Integer;
begin
  Starts := ClusterStarts(FText);
  if FCursor < Length(Starts) then
    CodePos := Starts[FCursor]
  else
    CodePos := Length(FText) + 1;
  FText := Copy(FText, 1, CodePos - 1) + ACh +
    Copy(FText, CodePos, Length(FText) - CodePos + 1);
  Inc(FCursor);
end;

procedure TPromptLine.Backspace;
var
  Starts: TClusterOffsetArray;
  StartPos, EndPos: Integer;
begin
  if FCursor <= 0 then
    Exit;
  Starts := ClusterStarts(FText);
  StartPos := Starts[FCursor - 1];
  if FCursor < Length(Starts) then
    EndPos := Starts[FCursor]
  else
    EndPos := Length(FText) + 1;
  FText := Copy(FText, 1, StartPos - 1) +
    Copy(FText, EndPos, Length(FText) - EndPos + 1);
  Dec(FCursor);
end;

procedure TPromptLine.DeleteForward;
var
  Starts: TClusterOffsetArray;
  StartPos, EndPos: Integer;
begin
  Starts := ClusterStarts(FText);
  if FCursor >= Length(Starts) then
    Exit;
  StartPos := Starts[FCursor];
  if FCursor + 1 < Length(Starts) then
    EndPos := Starts[FCursor + 1]
  else
    EndPos := Length(FText) + 1;
  FText := Copy(FText, 1, StartPos - 1) +
    Copy(FText, EndPos, Length(FText) - EndPos + 1);
end;

procedure TPromptLine.MoveLeft;
begin
  if FCursor > 0 then
    Dec(FCursor);
end;

procedure TPromptLine.MoveRight;
begin
  if FCursor < Length(ClusterStarts(FText)) then
    Inc(FCursor);
end;

procedure TPromptLine.RecallHistory(ADelta: Integer);
var
  NewPos: Integer;
begin
  if Length(FHistory) = 0 then
    Exit;
  if FHistoryPos > Length(FHistory) then
    FHistoryPos := Length(FHistory);
  NewPos := FHistoryPos + ADelta;
  if NewPos < 0 then
    NewPos := 0;
  if NewPos > Length(FHistory) then
    NewPos := Length(FHistory);
  if (ADelta < 0) and (FHistoryPos = Length(FHistory)) then
    FHistoryDraft := FText;
  if NewPos = Length(FHistory) then
    FText := FHistoryDraft
  else
    FText := UnicodeString(FHistory[NewPos]);
  FHistoryPos := NewPos;
  FCursor := Length(ClusterStarts(FText));
end;

procedure TPromptLine.Submit;
var
  Submitted: string;
begin
  Submitted := Trim(string(FText));
  if Submitted = '' then
    Exit;
  AddHistory(Submitted);
  Clear;
  if Assigned(FOnSubmit) then
    FOnSubmit(Submitted);
end;

function TPromptLine.Measure(const AAvail: TSize): TSize;
begin
  Result := Default(TSize);
  Result.W := StringWidth(FPrompt) + StringWidth(FText) + 1;
  if Result.W > AAvail.W then
    Result.W := AAvail.W;
  Result.H := 1;
end;

procedure TPromptLine.Render(const S: ISurface);
var
  PromptCells, TextCells: TPromptCellArray;
  TextAttr, CursorAttr: TAttr;
  I, PromptW, CursorCol, Total, StartCol, Col, X: Integer;
  Cell: TCell;
begin
  if (FBounds.W <= 0) or (FBounds.H <= 0) then
    Exit;
  TextAttr := FAttr;
  if not FActive then
    Include(TextAttr.Style, sfDim);
  PromptCells := nil;
  TextCells := nil;
  AddCells(PromptCells, FPrompt, FAttr);
  if FMask then
  begin
    { One bullet per cluster, so the cursor column stays aligned with what is
      drawn. Using the real text for WIDTH and a bullet for the GLYPH is what
      keeps a wide character from shifting the caret. }
    TextCells := nil;
    for I := 0 to High(Clusters(FText)) do
      AddCells(TextCells, UnicodeString(#$2022), TextAttr);
  end
  else
    AddCells(TextCells, FText, TextAttr);

  PromptW := 0;
  for I := 0 to High(PromptCells) do
    Inc(PromptW, PromptCells[I].Width);
  CursorCol := PromptW;
  for I := 0 to FCursor - 1 do
    if I <= High(TextCells) then
      Inc(CursorCol, TextCells[I].Width);
  Total := PromptW;
  for I := 0 to High(TextCells) do
    Inc(Total, TextCells[I].Width);

  if FMarquee and (Total > FBounds.W) then
    { MARQUEE: a read-only field has no caret to keep in view, so the cursor
      logic below would park the window on the tail and hide the head. Scroll
      through the text continuously instead, with a gap before it wraps. }
    StartCol := FMarqueeCol
  else if CursorCol >= FBounds.W then
    StartCol := CursorCol - FBounds.W + 1
  else if Total >= FBounds.W then
    StartCol := Total - FBounds.W + 1
  else
    StartCol := 0;
  if StartCol < 0 then
    StartCol := 0;

  CursorAttr := FAttr;
  Include(CursorAttr.Style, sfReverse);

  S.PushClip(FBounds);
  Col := 0;
  for I := 0 to High(PromptCells) do
  begin
    if (Col >= StartCol) and (Col - StartCol < FBounds.W) then
      S.Put(FBounds.X + (Col - StartCol), FBounds.Y, AsCell(PromptCells[I]));
    Inc(Col, PromptCells[I].Width);
  end;
  for I := 0 to High(TextCells) do
  begin
    if (Col >= StartCol) and (Col - StartCol < FBounds.W) then
      if FActive and (I = FCursor) then
      begin
        Cell := Default(TCell);
        Cell.Ch := TextCells[I].Ch;
        Cell.Attr := CursorAttr;
        S.Put(FBounds.X + (Col - StartCol), FBounds.Y, Cell);
      end
      else
        S.Put(FBounds.X + (Col - StartCol), FBounds.Y, AsCell(TextCells[I]));
    Inc(Col, TextCells[I].Width);
  end;
  if FActive and (FCursor > High(TextCells)) and (Col >= StartCol) and
    (Col - StartCol < FBounds.W) then
  begin
    Cell := Default(TCell);
    Cell.Ch := ' ';
    Cell.Attr := CursorAttr;
    X := FBounds.X + (Col - StartCol);
    S.Put(X, FBounds.Y, Cell);
  end;
  S.PopClip;
end;

procedure TPromptLine.Arrange(const ABounds: TRect);
begin
  inherited Arrange(ABounds);
  { The control width changed: the marquee may now be needed, or may no
    longer be. Re-evaluate the animation registration. }
  UpdateMarqueeAnimation;
end;

function TPromptLine.Advance(const ANowMs: Int64): Boolean;
var
  Span, NewCol: Integer;
begin
  if not (FMarquee and (FBounds.W > 0) and (TotalWidth > FBounds.W)) then
    Exit(False);
  { One display cell per tick, then a gap of blank cells, then wrap. The gap
    holds the tail on screen for a moment before it snaps back. }
  Span := TotalWidth + MarqueeGapCells;
  NewCol := Integer((ANowMs div MarqueeIntervalMs) mod Span);
  Result := NewCol <> FMarqueeCol;
  FMarqueeCol := NewCol;
end;

function TPromptLine.Animating: Boolean;
begin
  Result := FMarquee and (FBounds.W > 0) and (TotalWidth > FBounds.W);
end;

function TPromptLine.HandleEvent(const E: TInputEvent): Boolean;
begin
  if not FActive then
    Exit(False);
  if E.Kind <> ikKey then
    Exit(False);
  case E.Key.Kind of
    kkChar:
      begin
        InsertText(E.Key.Ch);
        Exit(True);
      end;
    kkBackspace:
      begin
        Backspace;
        Exit(True);
      end;
    kkDelete:
      begin
        DeleteForward;
        Exit(True);
      end;
    kkLeft:
      begin
        MoveLeft;
        Exit(True);
      end;
    kkRight:
      begin
        MoveRight;
        Exit(True);
      end;
    kkHome:
      begin
        FCursor := 0;
        Exit(True);
      end;
    kkEnd:
      begin
        FCursor := Length(ClusterStarts(FText));
        Exit(True);
      end;
    kkUp:
      begin
        RecallHistory(-1);
        Exit(True);
      end;
    kkDown:
      begin
        RecallHistory(1);
        Exit(True);
      end;
    kkEnter:
      begin
        Submit;
        Exit(True);
      end;
  else
    ;
  end;
  Result := False;
end;

end.
