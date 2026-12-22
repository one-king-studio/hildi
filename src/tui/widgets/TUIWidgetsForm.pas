unit TUIWidgetsForm;
{ A form container and its field kinds.

  THREE LANES were about to hand-roll the same ~400 lines: a container of wrapped
  inputs, index-based focus cycling with a wrap, validation living in the widget,
  and a deferred-close callback. This is that, once.

  The model is an HTML form, which is the operator's own description:

    - a field REGISTERS with its form by name; a duplicate name is refused at
      add time rather than discovered at submit
    - the form brokers values, so a field can validate against its siblings
    - Submit validates everything, marks the invalid fields, and emits the
      name->value map ONLY when all of them pass

  The form is a CONTAINER of fields, not a dialog. It sits inside TModal, which
  already owns the frame, the title, the 80% cap and the fixed CTA footer - so a
  form dialog is a TForm inside a TModal and nothing else.

  TWO RULES THIS UNIT EXISTS TO ENFORCE, each paid for by a bug:

  1. Validation is pairwise. A field reads its siblings through ValueOf, so
     "a model needs a provider" is expressible at all.
  2. The field RENDERS its own error. A field that can be invalid but cannot
     draw why looks like nothing happened - and did, for weeks, in the provider
     form, which set FError and painted nothing.

  DELIBERATELY NO "Touched" GATING. An earlier design defered errors until a
  field lost focus; the operator chose to skip it, so validation is direct: a
  field reports its own verdict immediately and Submit marks everything. That
  removes a whole state machine and the "who blurs?" question with it.

  DELIBERATELY NOT A TContainer. A grid with one column and one row holds ONE
  child - every field after the first is silently dropped by TContainer.Add and,
  because it is dropped, never owned (a leak, not an error). TForm arranges and
  renders its fields itself and owns them outright. }

{$mode delphi}{$H+}{$codepage utf8}

interface

uses
  SysUtils, Classes, Math,
  TUIBase, TUIInput,
  TUISurface, TUITheme, TUIWidget,
  TUIGrapheme,
  TUIWidgetsText, TUIWidgetsPrompt, TUIWidgetsFocus,
  TUIWidgetsEdit;

type
  TFormState = (fsPristine, fsValid, fsInvalid);

  { The field->value mapping handed to OnSubmit. An ARRAY OF RECORDS rather than
    a TStringList: it has no ownership question, so a handler cannot forget to
    free it, and registration order is preserved so a caller can rely on it. }
  TFieldValue = record
    Name: string;
    Value: string;
  end;
  TFieldValueArray = array of TFieldValue;

  TFormSubmitEvent = procedure(const AValues: TFieldValueArray) of object;
  TFormEvent = procedure of object;

  TForm = class;

  { One field. A TFocusable, so TFocusGroup can drive focus over a form without
    the form re-implementing index arithmetic. }
  TFormField = class(TFocusable)
  private
    FForm: TForm;
    FName: string;
    FLabel: string;
    FForceInvalid: Boolean;
    FShowError: Boolean;
    FReadOnly: Boolean;
  protected
    { Whether THIS field's value is acceptable. May consult FForm.ValueOf for a
      cross-field rule - that is the whole reason the field keeps a form link. }
    function FieldValid: Boolean; virtual;
    { Draw the field's own CONTROL. ARow is already the control row, on the
      sunken surface - a kind does not draw its own label or box. }
    procedure RenderField(const S: ISurface; const ARow: TRect); virtual;
    { The control area: everything below the label row. }
    function ControlRect: TRect;
    procedure RenderLabel(const S: ISurface; const ARect: TRect);
    { Paint the error at the right edge of ARow, if there is one. Shared so every
      kind draws it the same way - and so a new kind cannot forget. }
    procedure PaintError(const S: ISurface; const ARow: TRect);
    { Setter for ReadOnly: a virtual so a kind with an inner editor can react
      (TTextField turns its marquee on, so a long read-only value scrolls). }
    procedure SetReadOnly(AValue: Boolean); virtual;
  public
    constructor Create(AForm: TForm; const AName: string);
    { The value as the form sees it. }
    function Value: string; virtual;
    procedure SetValue(const AValue: string); virtual;
    procedure Render(const S: ISurface); override;
    { Label + control. A kind that needs more rows overrides; a kind that does
      NOT override would otherwise inherit TWidget.Measure, which returns 0 and
      makes the form size itself too small. }
    function Measure(const AAvail: TSize): TSize; override;
    { Focus drives the caret: this is the ONE place a kind learns it is active. }
    procedure FocusChanged; override;
    property Form: TForm read FForm;
    property FieldName: string read FName;
    property LabelText: string read FLabel write FLabel;
    { Valid = this field's own verdict AND not externally forced invalid. }
    function Valid: Boolean;
    { Why it is invalid. '' when valid. Usually RENDERED BY THE FIELD, but a host
      also needs to read it: a form-level summary or a status line wants the
      reason, not just the fact. }
    function ErrorText: string; virtual;
    { A host can mark a field invalid for a reason the field cannot know (a
      server-side rejection), without inventing a second error channel. }
    property ForceInvalid: Boolean read FForceInvalid write FForceInvalid;
    { Whether an error may be DRAWN. Off until the form has been submitted once:
      an empty required field is not wrong yet, it is simply unfilled, and
      shouting at a form the operator has not touched reads as broken. This is
      the piece that replaces a blur state machine - one flag, set by Submit. }
    property ShowError: Boolean read FShowError write FShowError;
    { A READ-ONLY field shows its value but takes no edits: the provider form
      uses it for the values a known provider fills in, so the operator sees
      the name and base URL without being able to type over them. }
    property ReadOnly: Boolean read FReadOnly write SetReadOnly;
  end;

  { A single line of text. Composes TPromptLine rather than replacing it, so
    caret, wrapping and history come from the editor. }
  TTextField = class(TFormField)
  private
    FEdit: TPromptLine;
    FRequired: Boolean;
    FPlaceholder: string;
  protected
    function FieldValid: Boolean; override;
    procedure RenderField(const S: ISurface; const ARow: TRect); override;
  public
    procedure FocusChanged; override;
    function ErrorText: string; override;
    constructor Create(AForm: TForm; const AName: string);
    destructor Destroy; override;
    function Value: string; override;
    procedure SetValue(const AValue: string); override;
    function HandleEvent(const E: TInputEvent): Boolean; override;
    function Measure(const AAvail: TSize): TSize; override;
    procedure Arrange(const ABounds: TRect); override;
    { A read-only text field scrolls its value when it is wider than the control
      (a marquee): with no caret there is nothing else to bring the tail into
      view, so a long read-only Base URL would otherwise be unreadable. }
    procedure SetReadOnly(AValue: Boolean); override;
    function Advance(const ANowMs: Int64): Boolean; override;
    function Animating: Boolean; override;
    property Required: Boolean read FRequired write FRequired;
    property Placeholder: string read FPlaceholder write FPlaceholder;
    property Edit: TPromptLine read FEdit;
  end;

  { Masked on screen, plain in value. Composes TPromptLine with Maskson, because
    masking is a RENDERING concern and the real text must stay untouched - a
    field whose value silently became asterisks would corrupt what it collected.

    Clear() exists because '' cannot mean both "leave it alone" and "delete it"
    when editing an existing record. }
  TSecretField = class(TTextField)
  private
    FWantsClear: Boolean;
    function GetMasked: Boolean;
    procedure SetMasked(AValue: Boolean);
  public
    constructor Create(AForm: TForm; const AName: string);
    { Mark for removal, and empty the visible text. The host decides what to do
      with WantsClear - the form deals in strings and has no store. }
    procedure Clear;
    function WantsClear: Boolean;
    property Masked: Boolean read GetMasked write SetMasked;
  end;

  { Cycles a known list. The value is the selected item. Deliberately a PICK and
    not a text box: a free-typed name that does not resolve is how a broken row
    gets created. This is the provider/model field. }
  TPickField = class(TFormField)
  private
    FItems: TStringArray;
    { Optional DISPLAY labels: a pick whose visible text differs from its value
      (the provider type shows "Fireworks.ai" while the value is the slug
      "fireworks"). '' per item => the value is shown. }
    FLabels: TStringArray;
    FIndex: Integer;
    FAllowEmpty: Boolean;
    FExpanded: Boolean;
  protected
    function FieldValid: Boolean; override;
    procedure RenderField(const S: ISurface; const ARow: TRect); override;
  public
    function ErrorText: string; override;
    constructor Create(AForm: TForm; const AName: string);
    procedure SetItems(const AItems: array of string);
    { Items whose DISPLAY text differs from the value: the pick shows the label
      and returns the value. }
    procedure SetLabelledItems(const AValues, ALabels: array of string);
    { Append one item. Used when a stored value is not in the offered list (a
      provider row naming an adapter this build does not register): it must stay
      selectable, or an edit would silently turn the row into some other one. }
    procedure AppendItem(const AValue, ALabel: string);
    function LabelAt(AIndex: Integer): string;
    function SelectedLabel: string;
    function ItemCount: Integer;
    function SelectedIndex: Integer;
    procedure Select(AIndex: Integer);
    procedure Cycle(ADelta: Integer);
    function Value: string; override;
    procedure SetValue(const AValue: string); override;
    function HandleEvent(const E: TInputEvent): Boolean; override;
    { The list, drawn separately from the field so it can sit ON TOP of the
      fields below it. TForm calls this after every field, because a form clips
      its render to its own bounds and a dropdown painted in field order would be
      covered by the next field. }
    procedure RenderOverlay(const S: ISurface);
    function OverlayRows: Integer;
    property AllowEmpty: Boolean read FAllowEmpty write FAllowEmpty;
    property Expanded: Boolean read FExpanded write FExpanded;
  end;

  { An OPTIONAL number. Empty means ABSENT (HasValue = False), never zero:
    temperature=0 is a real setting, and a field that defaults to 0 has silently
    overwritten it.

    Out of range is INVALID, never CLAMPED - clamping substitutes a number the
    operator did not choose. }
  TNumberField = class(TTextField)
  private
    FHasValue: Boolean;
    FAsFloat: Double;
    FWhole: Boolean;
    FMinValue, FMaxValue: Double;
    FHasMin, FHasMax: Boolean;
  protected
    function FieldValid: Boolean; override;
  public
    function ErrorText: string; override;
    constructor Create(AForm: TForm; const AName: string);
    { Re-parse the text. Called by the form before validation. }
    procedure Commit;
    property HasValue: Boolean read FHasValue;
    property AsFloat: Double read FAsFloat;
    function AsInteger: Integer;
    property Whole: Boolean read FWhole write FWhole;
    property MinValue: Double read FMinValue write FMinValue;
    property MaxValue: Double read FMaxValue write FMaxValue;
    { Set to open the range. Without these the bound is absent, not zero. }
    procedure SetMin(AValue: Double);
    procedure SetMax(AValue: Double);
  end;

  { Several rows of word-wrapped text. Composes TTextEdit, which already wraps
    and keeps its own caret - so a textarea is the SAME shape as every other
    kind, with a taller control area. }
  TTextAreaField = class(TFormField)
  private
    FEdit: TTextEdit;
    FRows: Integer;
    FRequired: Boolean;
  protected
    function FieldValid: Boolean; override;
    procedure RenderField(const S: ISurface; const ARow: TRect); override;
  public
    procedure FocusChanged; override;
    constructor Create(AForm: TForm; const AName: string);
    destructor Destroy; override;
    function Value: string; override;
    procedure SetValue(const AValue: string); override;
    function HandleEvent(const E: TInputEvent): Boolean; override;
    function Measure(const AAvail: TSize): TSize; override;
    procedure Arrange(const ABounds: TRect); override;
    { Text rows in the control area, excluding the label. Default 3. }
    property Rows: Integer read FRows write FRows;
    property Required: Boolean read FRequired write FRequired;
    property Edit: TTextEdit read FEdit;
  end;

  { A CTA that is part of the form: it sits in the TAB ORDER, shows an active
    state when focused, and fires on SPACE or a CLICK.

    It is a TFormField rather than a loose TButton for one reason: the form's tab
    order IS its field list, so anything the operator can tab onto must be
    registered or it becomes a tab stop that highlights nothing - which is
    exactly what the footer CTAs were.

    Space is the activation key because Return already means "submit the form"
    in a text field; a button that also took Return would make the two
    indistinguishable while typing. }
  TFormAction = class(TFormField)
  private
    FCaption: string;
    FOnActivate: TFormEvent;
    FDefault: Boolean;
  protected
    procedure RenderField(const S: ISurface; const ARow: TRect); override;
    procedure Arrange(const ABounds: TRect); override;
  public
    constructor Create(AForm: TForm; const AName: string; const ACaption: string);
    function Measure(const AAvail: TSize): TSize; override;
    function HandleEvent(const E: TInputEvent): Boolean; override;
    procedure Activate;
    property Caption: string read FCaption write FCaption;
    property OnActivate: TFormEvent read FOnActivate write FOnActivate;
    { The primary action: what Return submits. NOT named "Default" - that
      shadows the Default() intrinsic inside the class, and every Default(TSize)
      in the same class stops compiling. }
    property IsDefault: Boolean read FDefault write FDefault;
  end;

  TForm = class(TWidget)
  private
    FFields: array of TFormField;
    FTheme: TTheme;
    FState: TFormState;
    FFocused: Integer;
    FOnSubmit: TFormSubmitEvent;
    FOnInvalid: TFormEvent;
    FOnDirty: TFormEvent;
    FFocusSeeded: Boolean;
    function IndexOfField(const AName: string): Integer;
    { The next field from AFrom in direction AStep that can take focus. Skips
      READ-ONLY fields: a value the operator cannot edit should not be a tab
      stop - a cursor that types nothing is worse than no cursor. -1 when none. }
    function NextFocusable(AFrom, AStep: Integer): Integer;
    { The one height rule, shared by Measure and Arrange. }
    function FieldHeight(AIndex: Integer; const AAvail: TSize): Integer;
  protected
    procedure RenderContent(const S: ISurface); virtual;
  public
    constructor Create(const ATheme: TTheme);
    destructor Destroy; override;
    { Register a field. A duplicate name is refused HERE, at add time, because
      discovering it at submit means the operator's input silently goes to the
      wrong key. Returns the field for chaining. }
    function AddField(AField: TFormField): TFormField;
    function FieldCount: Integer;
    function FieldAt(AIndex: Integer): TFormField;
    function FieldNamed(const AName: string): TFormField;
    { A sibling's value during validation, so cross-field rules can exist. }
    function ValueOf(const AName: string): string;
    function Valid: Boolean;
    { Validate every field, mark each one, then emit OnSubmit with the mapping
      ONLY when all pass. OnInvalid fires instead, so a host can beep or focus
      the first bad field. A form that half-submits is how you get a row with a
      name and no endpoint. }
    procedure Submit;
    { Clear every field's error state, e.g. after a server-side failure has been
      dealt with. }
    procedure ClearErrors;
    procedure FocusNext;
    procedure FocusPrev;
    function FocusedField: TFormField;
    { The action Return submits, if any. }
    function DefaultAction: TFormAction;
    function FirstInvalid: TFormField;
    { Told by a field when its value changed, so a host can enable a Save button
      or mark the dialog dirty. }
    procedure FieldChanged(AField: TFormField);
    function Measure(const AAvail: TSize): TSize; override;
    procedure Arrange(const ABounds: TRect); override;
    procedure Render(const S: ISurface); override;
    function HandleEvent(const E: TInputEvent): Boolean; override;
    { Forward the frame clock to the fields, so a read-only field's marquee
      scrolls. A composite that does not forward Advance has made its children
      unreachable - the same rule the forwarding gate enforces for Measure,
      Render, HandleEvent and CopySelection. }
    function Advance(const ANowMs: Int64): Boolean; override;
    function Animating: Boolean; override;
    { THE TAB RING. Focus is a ring owned by the modal: Tab steps through the
      form's fields and the modal's footer CTAs as ONE sequence. So the form's
      own step is NON-WRAPPING - it reports False at the last field and the
      modal takes over. }
    function FocusStep(AForward: Boolean): Boolean; override;
    function FocusFirst(AFirst: Boolean): Boolean; override;
    function HasFocus: Boolean; override;
    procedure ClearFocus; override;
    property State: TFormState read FState;
    property Theme: TTheme read FTheme;
    property OnSubmit: TFormSubmitEvent read FOnSubmit write FOnSubmit;
    property OnInvalid: TFormEvent read FOnInvalid write FOnInvalid;
    property OnDirty: TFormEvent read FOnDirty write FOnDirty;
  end;

{ Optional-number parsing, shared rather than copied into a third form. Absent
  (empty or whitespace) is Has=False and value 0; a non-empty unparseable string
  is Has=False too, and ValidOpt tells the caller which it was. }
function ParseOptFloat(const AText: string; out AValue: Double;
  out AHas: Boolean): Boolean;
function ParseOptInt(const AText: string; out AValue: Integer;
  out AHas: Boolean): Boolean;

const
  { The widest a form may be, in cells. Exported because a dialog puts its frame
    around the form and has to clamp the MODAL to the same number - the form
    cannot do it alone. A form is a column of short values; across a wide
    terminal it reads as a spreadsheet. }
  FormMaxWidth = 56;

implementation

const
  { A label row and a control row. The control is what the operator types into;
    the label is chrome above it. }
  FieldRows = 2;

  { A blank row between one label/control pair and the next. Without it the
    controls sit back to back and the form reads as one grey stripe. }
  FieldGap = 1;

  { The form's own margin inside whatever rect it is given: the modal's inner
    rect reaches the border column (so a scrollbar can sit on it), and a field
    painted to that column overwrites the frame. One column on the left, one
    row at the top.

    THE RIGHT IS WIDER because the scrollbar lives there: with a one-column pad
    the control well ran right up against the border, so the thumb sat flush on
    the field with no air between them. Three columns leaves the gap. }
  FormPadLeft = 1;
  FormPadRight = 3;
  FormPadY = 1;


{ A '.' decimal separator regardless of locale. On a comma-decimal locale the
  default settings make StrToFloat('0.2') fail or read as 2, so a value typed
  here would disagree with what the provider sends. }
function InvariantFormat: TFormatSettings;
begin
  Result := DefaultFormatSettings;
  Result.DecimalSeparator := '.';
  Result.ThousandSeparator := #0;
end;

function IfThen(ACond: Boolean; const AIfTrue, AIfFalse: TAttr): TAttr;
begin
  if ACond then
    Result := AIfTrue
  else
    Result := AIfFalse;
end;

function Rc(AX, AY, AW, AH: Integer): TRect;
begin
  Result := Default(TRect);
  Result.X := AX;
  Result.Y := AY;
  Result.W := AW;
  Result.H := AH;
end;

function ParseOptFloat(const AText: string; out AValue: Double;
  out AHas: Boolean): Boolean;
var
  S: string;
  V: Double;
begin
  V := 0;
  AValue := 0;
  AHas := False;
  S := Trim(AText);
  if S = '' then
    Exit(True);          { absent, and that is not an error }
  { JSONFormatSettings: on a comma-decimal locale StrToFloat('0.2') is not 0.2. }
  if not TryStrToFloat(S, V, InvariantFormat) then
    Exit(False);
  AValue := V;
  AHas := True;
  Result := True;
end;

function ParseOptInt(const AText: string; out AValue: Integer;
  out AHas: Boolean): Boolean;
var
  S: string;
  V: Integer;
begin
  AValue := 0;
  AHas := False;
  S := Trim(AText);
  if S = '' then
    Exit(True);
  if not TryStrToInt(S, V) then
    Exit(False);
  AValue := V;
  AHas := True;
  Result := True;
end;

{ --- TFormField --------------------------------------------------------- }

constructor TFormField.Create(AForm: TForm; const AName: string);
begin
  inherited Create;
  FForm := AForm;
  FName := AName;
  FLabel := AName;
  FForceInvalid := False;
  FShowError := False;
  FReadOnly := False;
  if AForm <> nil then
    { Registration happens ONCE, here. An Add that registered too would make the
      second call a duplicate-name error for a field that is not a duplicate. }
    AForm.AddField(Self);
end;

function TFormField.FieldValid: Boolean;
begin
  Result := True;
end;

procedure TFormField.SetReadOnly(AValue: Boolean);
begin
  { The base field has no inner editor to reconfigure; a kind that does (a text
    field's marquee) overrides this. }
  FReadOnly := AValue;
end;

function TFormField.ErrorText: string;
begin
  Result := '';
end;

function TFormField.Value: string;
begin
  Result := '';
end;

procedure TFormField.SetValue(const AValue: string);
begin
  { Base field holds nothing; a kind that stores a value overrides. }
end;

function TFormField.Valid: Boolean;
begin
  if FForceInvalid then
    Exit(False);
  Result := FieldValid;
end;

procedure TFormField.PaintError(const S: ISurface; const ARow: TRect);
var
  Err: string;
  X, I: Integer;
  C: TCell;
begin
  { A forced-invalid field is the host saying "this was rejected", which must be
    visible immediately. Otherwise nothing shows until Submit. }
  if not (FShowError or FForceInvalid) then
    Exit;
  Err := ErrorText;
  { A forced-invalid field with no message still has to say SOMETHING, or the
    operator sees a rejected value with no reason. }
  if (Err = '') and FForceInvalid then
    Err := 'invalid';
  if Err = '' then
    Exit;
  X := ARow.X + ARow.W - StringWidth(UnicodeString(Err));
  if X < ARow.X then
    X := ARow.X;
  { One cluster per cell. Putting a whole string in one TCell worked by luck on
    a memory surface and is wrong on a terminal: a cell holds ONE grapheme. }
  C := Default(TCell);
  C.Attr := DefaultAttr;
  for I := 1 to Length(Err) do
  begin
    if X + I - 1 > ARow.X + ARow.W - 1 then
      Break;
    C.Ch := UnicodeString(Err[I]);
    S.Put(X + I - 1, ARow.Y, C);
  end;
end;

procedure TFormField.RenderField(const S: ISurface; const ARow: TRect);
begin
  { A kind that draws nothing still draws its label, box and error via Render. }
end;

procedure TFormField.FocusChanged;
begin
  { A kind with a caret overrides; the base has nothing to repaint. }
end;

function TFormField.Measure(const AAvail: TSize): TSize;
begin
  Result := Default(TSize);
  Result.W := AAvail.W;
  Result.H := FieldRows;
end;

function TFormField.ControlRect: TRect;
begin
  { One row of label, then the control. A field too short to have both gets the
    whole of itself as control - bad layout beats an invisible editor. }
  Result := Default(TRect);
  if FBounds.H < 2 then
    Exit(Rc(FBounds.X, FBounds.Y, FBounds.W, FBounds.H));
  Result := Rc(FBounds.X, FBounds.Y + 1, FBounds.W, FBounds.H - 1);
end;

procedure TFormField.RenderLabel(const S: ISurface; const ARect: TRect);
var
  I: Integer;
  C: TCell;
  T: UnicodeString;
begin
  if (ARect.W <= 0) or (FLabel = '') then
    Exit;
  T := UnicodeString(FLabel);
  { DIM: the label is chrome, the value is the content. ON THE FORM'S OWN
    BACKGROUND: Theme.Muted carries sfScreenBg, so on the raised card the label
    cells punched a dark hole in the form's background - the label did not
    match the surface it was printed on. }
  C := Default(TCell);
  C.Attr := OnBg(FForm.Theme.Muted, FForm.Theme.RaisedBg);
  for I := 1 to Length(T) do
  begin
    if I > ARect.W then
      Break;
    C.Ch := UnicodeString(T[I]);
    S.Put(ARect.X + I - 1, ARect.Y, C);
  end;
end;

procedure TFormField.Render(const S: ISurface);
var
  Lab, Ctl: TRect;
begin
  if (FBounds.W <= 0) or (FBounds.H <= 0) then
    Exit;

  Lab := Rc(FBounds.X, FBounds.Y, FBounds.W, 1);
  RenderLabel(S, Lab);

  Ctl := ControlRect;
  { The control sits on the SUNKEN surface, so a field reads as an inset well
    rather than as text floating on the panel. }
  S.FillRect(Ctl, OnBg(FForm.Theme.Text, FForm.Theme.SunkenBg));
  RenderField(S, Ctl);
  { The error replaces the tail of the LABEL row, not the control: it must not
    cover the value the operator is trying to fix. }
  PaintError(S, Lab);
end;

{ --- TTextField --------------------------------------------------------- }

constructor TTextField.Create(AForm: TForm; const AName: string);
begin
  inherited Create(AForm, AName);
  FEdit := TPromptLine.Create('');
  { The prompt is not drawn: the field's LABEL is the prompt, and a '> ' inside
    every control would be a second one. }
  FEdit.Prompt := '';
  { Inert until focused, so there is exactly ONE caret on screen. A field that
    blinks while another has focus tells the operator the wrong thing about where
    typing will land. }
  FEdit.Active := False;
  { ON THE SUNKEN WELL, not the screen background: the edit carries
    Theme.Text with sfScreenBg, so its text cells punched the screen colour
    through the inset well the field is drawn on. }
  FEdit.Attr := OnBg(AForm.Theme.Text, AForm.Theme.SunkenBg);
  FRequired := False;
  FPlaceholder := '';
end;

destructor TTextField.Destroy;
begin
  FEdit.Free;
  inherited Destroy;
end;

function TTextField.Value: string;
begin
  Result := FEdit.Text;
end;

procedure TTextField.SetValue(const AValue: string);
begin
  FEdit.SetText(AValue);
end;

function TTextField.FieldValid: Boolean;
begin
  Result := (not FRequired) or (Trim(FEdit.Text) <> '');
end;

function TTextField.ErrorText: string;
begin
  if FieldValid then
    Result := ''
  else if FRequired then
    Result := 'required'
  else
    Result := 'invalid';
end;

procedure TTextField.RenderField(const S: ISurface; const ARow: TRect);
begin
  FEdit.Render(S);
end;

function TTextField.HandleEvent(const E: TInputEvent): Boolean;
begin
  { A READ-ONLY field is a value the operator can read but not change. It
    declines every key, so Tab still moves focus and Enter still submits via
    the form's fallback. }
  if FReadOnly then
    Exit(False);
  { RETURN IS THE FORM'S, not the prompt line's. TPromptLine consumes Enter and
    calls its own Submit, which CLEARS the text and adds it to a history a form
    field does not have - so passing Enter through swallowed the key: the
    operator typed a name, pressed Return, and nothing was submitted while the
    value vanished. Declining the key lets TForm submit it (its DefaultAction,
    or Submit). }
  if (E.Kind = ikKey) and (E.Key.Kind = kkEnter) then
    Exit(False);
  Result := FEdit.HandleEvent(E);
  if Result and (FForm <> nil) then
    FForm.FieldChanged(Self);
end;

function TTextField.Measure(const AAvail: TSize): TSize;
begin
  Result := Default(TSize);
  Result.W := AAvail.W;
  { TWO rows: the dimmed label and the control beneath it. A field that reported
    one row would have its label clipped off by the form's own layout. }
  Result.H := FieldRows;
end;

procedure TTextField.FocusChanged;
begin
  { Focus is what lights the caret. A field that is not focused must not blink,
    or the operator sees two cursors and cannot tell where typing will land.
    A READ-ONLY field never carries a caret: it is a value to read, not to type. }
  FEdit.Active := Focused and (not FReadOnly);
end;

procedure TTextField.SetReadOnly(AValue: Boolean);
begin
  inherited SetReadOnly(AValue);
  { A read-only field marquees its value when it does not fit: with no caret
    there is nothing else to bring the tail into view. An editable field keeps
    the caret-follow scroll. }
  FEdit.Marquee := AValue;
  FEdit.Active := Focused and (not FReadOnly);
end;

function TTextField.Advance(const ANowMs: Int64): Boolean;
begin
  Result := FEdit.Advance(ANowMs);
end;

function TTextField.Animating: Boolean;
begin
  Result := FEdit.Animating;
end;

procedure TTextField.Arrange(const ABounds: TRect);
var
  Ctl: TRect;
begin
  inherited Arrange(ABounds);
  { The EDITOR gets the control area, not the whole field: the label row above it
    is the field's, and the editor must not paint over it. }
  Ctl := ControlRect;
  { Inset by one so the text does not touch the sunken edge. }
  FEdit.Arrange(Rc(Ctl.X + 1, Ctl.Y, Ctl.W - 2, 1));
end;

{ --- TSecretField ------------------------------------------------------- }

constructor TSecretField.Create(AForm: TForm; const AName: string);
begin
  inherited Create(AForm, AName);
  FEdit.Mask := True;
  FWantsClear := False;
end;

function TSecretField.GetMasked: Boolean;
begin
  Result := FEdit.Mask;
end;

procedure TSecretField.SetMasked(AValue: Boolean);
begin
  FEdit.Mask := AValue;
end;

procedure TSecretField.Clear;
begin
  inherited SetValue('');
  FWantsClear := True;
end;

function TSecretField.WantsClear: Boolean;
begin
  Result := FWantsClear;
end;

{ --- TPickField --------------------------------------------------------- }

constructor TPickField.Create(AForm: TForm; const AName: string);
begin
  inherited Create(AForm, AName);
  FIndex := 0;
  FAllowEmpty := False;
  FExpanded := False;
end;

function TPickField.OverlayRows: Integer;
begin
  if FExpanded then
    Result := Length(FItems)
  else
    Result := 0;
end;

procedure TPickField.RenderOverlay(const S: ISurface);
var
  Ctl: TRect;
  Attr, SelAttr: TAttr;
  I, J: Integer;
  C: TCell;
  T: UnicodeString;
begin
  if not FExpanded then
    Exit;
  Ctl := ControlRect;
  { Directly under the control, one row per item. }
  Attr := OnBg(FForm.Theme.Text, FForm.Theme.RaisedBg);
  SelAttr := OnBg(FForm.Theme.Text, FForm.Theme.SunkenBg);
  for I := 0 to High(FItems) do
  begin
    S.FillRect(Rc(Ctl.X, Ctl.Y + 1 + I, Ctl.W, 1),
      IfThen(I = FIndex, SelAttr, Attr));
    T := UnicodeString('  ' + LabelAt(I));
    C := Default(TCell);
    C.Attr := IfThen(I = FIndex, SelAttr, Attr);
    for J := 1 to Length(T) do
    begin
      if J > Ctl.W then
        Break;
      C.Ch := UnicodeString(T[J]);
      S.Put(Ctl.X + J - 1, Ctl.Y + 1 + I, C);
    end;
  end;
end;

procedure TPickField.SetItems(const AItems: array of string);
var
  I: Integer;
begin
  SetLength(FItems, Length(AItems));
  SetLength(FLabels, Length(AItems));
  for I := 0 to High(AItems) do
  begin
    FItems[I] := AItems[I];
    FLabels[I] := '';
  end;
  FIndex := 0;
end;

procedure TPickField.SetLabelledItems(const AValues, ALabels: array of string);
var
  I: Integer;
begin
  SetLength(FItems, Length(AValues));
  SetLength(FLabels, Length(AValues));
  for I := 0 to High(AValues) do
  begin
    FItems[I] := AValues[I];
    if I <= High(ALabels) then
      FLabels[I] := ALabels[I]
    else
      FLabels[I] := '';
  end;
  FIndex := 0;
end;

function TPickField.LabelAt(AIndex: Integer): string;
begin
  if (AIndex >= 0) and (AIndex <= High(FItems)) then
  begin
    if (AIndex <= High(FLabels)) and (FLabels[AIndex] <> '') then
      Result := FLabels[AIndex]
    else
      Result := FItems[AIndex];
  end
  else
    Result := '';
end;

function TPickField.SelectedLabel: string;
begin
  Result := LabelAt(FIndex);
end;

procedure TPickField.AppendItem(const AValue, ALabel: string);
begin
  SetLength(FItems, Length(FItems) + 1);
  FItems[High(FItems)] := AValue;
  SetLength(FLabels, Length(FLabels) + 1);
  FLabels[High(FLabels)] := ALabel;
end;

function TPickField.ItemCount: Integer;
begin
  Result := Length(FItems);
end;

function TPickField.SelectedIndex: Integer;
begin
  Result := FIndex;
end;

procedure TPickField.Select(AIndex: Integer);
begin
  if (AIndex >= 0) and (AIndex < Length(FItems)) then
    FIndex := AIndex;
end;

procedure TPickField.Cycle(ADelta: Integer);
begin
  if Length(FItems) = 0 then
    Exit;
  Inc(FIndex, ADelta);
  { Wrap, so a two-item pick is not a dead end in one direction. }
  while FIndex < 0 do
    Inc(FIndex, Length(FItems));
  while FIndex >= Length(FItems) do
    Dec(FIndex, Length(FItems));
end;

function TPickField.Value: string;
begin
  if (FIndex >= 0) and (FIndex < Length(FItems)) then
    Result := FItems[FIndex]
  else
    Result := '';
end;

procedure TPickField.SetValue(const AValue: string);
var
  I: Integer;
begin
  for I := 0 to High(FItems) do
    if FItems[I] = AValue then
    begin
      FIndex := I;
      Exit;
    end;
end;

function TPickField.FieldValid: Boolean;
begin
  if Length(FItems) = 0 then
    Exit(FAllowEmpty);
  { A selected index that has drifted out of range is invalid, not silent. }
  if (FIndex < 0) or (FIndex > High(FItems)) then
    Exit(FAllowEmpty);
  Result := True;
end;

function TPickField.ErrorText: string;
begin
  if FieldValid then
    Result := ''
  else
    Result := 'choose one';
end;

procedure TPickField.RenderField(const S: ISurface; const ARow: TRect);
var
  T: string;
  I: Integer;
  C: TCell;
begin
  { A chevron pair, so a PICK reads as a pick rather than as a text box - the
    difference matters, because one accepts typing and the other does not. }
  if ItemCount = 0 then
    T := '< >'
  else
    T := '< ' + SelectedLabel + ' >';
  { One column of inset, matching the text field, so both kinds sit on the sunken
    surface the same way. }
  for I := 1 to Length(T) do
  begin
    if ARow.X + I >= ARow.X + ARow.W then
      Break;
    C := Default(TCell);
    C.Ch := UnicodeString(T[I]);
    { ON THE SUNKEN WELL, like the text field: DefaultAttr carries sfScreenBg, so
      the pick's text punched the screen colour through the inset well. }
    C.Attr := OnBg(FForm.Theme.Text, FForm.Theme.SunkenBg);
    { Dim when unfocused: the same "this is not where typing goes" cue the text
      field gets from an inert caret. }
    if not Focused then
      C.Attr := WithStyle(C.Attr, [sfDim]);
    S.Put(ARow.X + I, ARow.Y, C);
  end;
end;

function TPickField.HandleEvent(const E: TInputEvent): Boolean;
begin
  Result := False;
  if E.Kind <> ikKey then
    Exit;
  if FReadOnly then
    Exit(False);

  { While the list is OPEN it owns the arrows and the return key, so the
    operator is choosing from what they can see rather than cycling blind. }
  if FExpanded then
  begin
    case E.Key.Kind of
      kkUp:
        begin
          Cycle(-1);
          Result := True;
        end;
      kkDown:
        begin
          Cycle(1);
          Result := True;
        end;
      kkEnter:
        begin
          FExpanded := False;
          if FForm <> nil then
            FForm.FieldChanged(Self);
          Result := True;
        end;
      kkEscape:
        begin
          FExpanded := False;
          Result := True;
        end;
    else
      Result := False;
    end;
    Exit;
  end;

  case E.Key.Kind of
    kkEnter:
      begin
        { Open the list. With no items there is nothing to show, so the key is
          not consumed and Enter can still submit the form. }
        Result := ItemCount > 0;
        if Result then
          FExpanded := True;
      end;
    kkLeft:
      begin
        Cycle(-1);
        if (FForm <> nil) and (ItemCount > 0) then
          FForm.FieldChanged(Self);
        Result := True;
      end;
    kkRight:
      begin
        Cycle(1);
        if (FForm <> nil) and (ItemCount > 0) then
          FForm.FieldChanged(Self);
        Result := True;
      end;
  else
    Result := False;
  end;
end;

{ --- TNumberField ------------------------------------------------------- }

constructor TNumberField.Create(AForm: TForm; const AName: string);
begin
  inherited Create(AForm, AName);
  FHasValue := False;
  FAsFloat := 0;
  FWhole := False;
  FHasMin := False;
  FHasMax := False;
end;

procedure TNumberField.SetMin(AValue: Double);
begin
  FMinValue := AValue;
  FHasMin := True;
end;

procedure TNumberField.SetMax(AValue: Double);
begin
  FMaxValue := AValue;
  FHasMax := True;
end;

procedure TNumberField.Commit;
var
  IV: Integer;
begin
  { Parse the text into the value. Unparseable leaves HasValue False, and
    FieldValid reports the reason - it does not silently become 0. }
  FHasValue := False;
  FAsFloat := 0;
  if Trim(Value) = '' then
    Exit;
  if FWhole then
  begin
    if TryStrToInt(Trim(Value), IV) then
    begin
      FAsFloat := IV;
      FHasValue := True;
    end;
  end
  else
    FHasValue := TryStrToFloat(Trim(Value), FAsFloat, InvariantFormat);
end;

function TNumberField.AsInteger: Integer;
begin
  Result := Round(FAsFloat);
end;

function TNumberField.FieldValid: Boolean;
begin
  if Trim(Value) = '' then
    { Absent is valid: the field is optional by construction. }
    Exit(True);
  if not FHasValue then
    Exit(False);
  if FHasMin and (FAsFloat < FMinValue) then
    Exit(False);
  if FHasMax and (FAsFloat > FMaxValue) then
    Exit(False);
  Result := True;
end;

function TNumberField.ErrorText: string;
begin
  if FieldValid then
    Exit('');
  if (Trim(Value) <> '') and (not FHasValue) then
  begin
    if FWhole then
      Exit('whole number');
    Exit('number');
  end;
  { Named as a RANGE, not "invalid": the operator needs to know the boundary. }
  if FHasMin and (FAsFloat < FMinValue) then
    Exit('min ' + FloatToStr(FMinValue, InvariantFormat));
  Exit('max ' + FloatToStr(FMaxValue, InvariantFormat));
end;

{ --- TTextAreaField ----------------------------------------------------- }

constructor TTextAreaField.Create(AForm: TForm; const AName: string);
begin
  inherited Create(AForm, AName);
  FEdit := TTextEdit.Create(wmWord);
  { Inert until focused: one caret on screen. }
  FEdit.Active := False;
  { Same as the text field: the textarea sits on the sunken well too. }
  FEdit.Attr := OnBg(AForm.Theme.Text, AForm.Theme.SunkenBg);
  FRows := 3;
  FRequired := False;
end;

destructor TTextAreaField.Destroy;
begin
  FEdit.Free;
  inherited Destroy;
end;

function TTextAreaField.Value: string;
begin
  Result := string(FEdit.Text);
end;

procedure TTextAreaField.SetValue(const AValue: string);
begin
  FEdit.SetText(UnicodeString(AValue));
end;

function TTextAreaField.FieldValid: Boolean;
begin
  Result := (not FRequired) or (Trim(Value) <> '');
end;

procedure TTextAreaField.FocusChanged;
begin
  { Same rule as the text field: focus is what lights the caret. }
  FEdit.Active := Focused;
end;

procedure TTextAreaField.RenderField(const S: ISurface; const ARow: TRect);
begin
  FEdit.Render(S);
end;

function TTextAreaField.HandleEvent(const E: TInputEvent): Boolean;
begin
  Result := FEdit.HandleEvent(E);
  if Result and (FForm <> nil) then
    FForm.FieldChanged(Self);
end;

function TTextAreaField.Measure(const AAvail: TSize): TSize;
begin
  Result := Default(TSize);
  Result.W := AAvail.W;
  { Label row plus its text rows. }
  Result.H := FRows + 1;
end;

procedure TTextAreaField.Arrange(const ABounds: TRect);
var
  Ctl: TRect;
begin
  inherited Arrange(ABounds);
  Ctl := ControlRect;
  FEdit.Arrange(Rc(Ctl.X + 1, Ctl.Y, Ctl.W - 2, Ctl.H));
end;

{ --- TFormAction -------------------------------------------------------- }

constructor TFormAction.Create(AForm: TForm; const AName: string;
  const ACaption: string);
begin
  inherited Create(AForm, AName);
  FCaption := ACaption;
  FDefault := False;
end;

function TFormAction.Measure(const AAvail: TSize): TSize;
begin
  Result := Default(TSize);
  { A one-row button: [ caption ]. Its own row, no separate label/control
    split - a CTA has no value to put under a label. }
  Result.W := StringWidth(UnicodeString(FCaption)) + 4;
  if Result.W > AAvail.W then
    Result.W := AAvail.W;
  Result.H := 1;
end;

procedure TFormAction.Arrange(const ABounds: TRect);
var
  Avail: TSize;
  B: TRect;
begin
  { MEASURE AND ARRANGE MUST AGREE. Measure reports a caption-sized button, but
    the form lays every field out at full width - so without this the row was
    arranged full-width and FillRect painted a band across the dialog while the
    caption sat at its left edge. A button reads as a button because it is the
    size of its label, not the width of the form. }
  Avail := Default(TSize);
  Avail.W := ABounds.W;
  Avail.H := ABounds.H;
  B := ABounds;
  B.W := Measure(Avail).W;
  if B.W > ABounds.W then
    B.W := ABounds.W;
  inherited Arrange(B);
end;

procedure TFormAction.RenderField(const S: ISurface; const ARow: TRect);
var
  T: UnicodeString;
  Attr: TAttr;
  I: Integer;
  C: TCell;
begin
  { Focused gets the ACCENT, unfocused the raised surface: the active state has
    to be visible or tabbing here looks like tabbing nowhere. }
  if Focused then
    Attr := OnBg(FForm.Theme.Accent, FForm.Theme.RaisedBg)
  else
    Attr := OnBg(FForm.Theme.Text, FForm.Theme.RaisedBg);
  S.FillRect(ARow, Attr);
  T := UnicodeString('[ ' + FCaption + ' ]');
  if StringWidth(T) > ARow.W then
    T := UnicodeString('[ ' + FCaption + ' ]');
  C := Default(TCell);
  C.Attr := Attr;
  for I := 1 to Length(T) do
  begin
    if I > ARow.W then
      Break;
    C.Ch := UnicodeString(T[I]);
    S.Put(ARow.X + I - 1, ARow.Y, C);
  end;
end;

procedure TFormAction.Activate;
begin
  if Assigned(FOnActivate) then
    FOnActivate();
end;

function TFormAction.HandleEvent(const E: TInputEvent): Boolean;
begin
  Result := False;
  if Focused then
  begin
    { SPACE activates. Return is deliberately NOT taken here: in a text field it
      submits the form, and a button that also answered Return would make the
      two indistinguishable. A Default action is what Return submits. }
    if (E.Kind = ikKey) and (E.Key.Kind = kkChar) and (E.Key.Ch = ' ') then
    begin
      Activate;
      Exit(True);
    end;
  end;
  { A click activates wherever the pointer is, focused or not - that is what a
    button is. }
  if (E.Kind = ikMouse) and (E.Mouse.Button = mbLeft) and
     (E.Mouse.Action = maPress) and
     (E.Mouse.X >= FBounds.X) and (E.Mouse.X < FBounds.X + FBounds.W) and
     (E.Mouse.Y >= FBounds.Y) and (E.Mouse.Y < FBounds.Y + FBounds.H) then
  begin
    Activate;
    Exit(True);
  end;
end;

{ --- TForm -------------------------------------------------------------- }

constructor TForm.Create(const ATheme: TTheme);
begin
  inherited Create;
  FTheme := ATheme;
  FState := fsPristine;
  FFocused := 0;
  FFocusSeeded := False;
end;

destructor TForm.Destroy;
var
  I: Integer;
begin
  { TForm owns its fields outright - it is not a container, so nothing else
    frees them. }
  for I := 0 to High(FFields) do
    FFields[I].Free;
  FFields := nil;
  inherited Destroy;
end;

function TForm.AddField(AField: TFormField): TFormField;
begin
  Result := AField;
  if AField = nil then
    Exit;
  { Refused here, not at submit: a duplicate name means one field's input goes
    silently to another field's key. }
  if IndexOfField(AField.FieldName) >= 0 then
    raise Exception.CreateFmt('TForm: duplicate field name "%s"',
      [AField.FieldName]);
  SetLength(FFields, Length(FFields) + 1);
  FFields[High(FFields)] := AField;
end;

function TForm.FieldHeight(AIndex: Integer; const AAvail: TSize): Integer;
var
  Want: TSize;
begin
  { THE single rule for how tall a field is. Measure and Arrange must agree or
    the dialog is sized from a number the layout does not use - the same class of
    bug the rendering guideline records for the chat stack. A field that reports
    nothing falls back to the standard two rows. }
  Want := FFields[AIndex].Measure(AAvail);
  if Want.H < 1 then
    Result := FieldRows
  else
    Result := Want.H;
end;

function TForm.IndexOfField(const AName: string): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to High(FFields) do
    if FFields[I].FieldName = AName then
      Exit(I);
end;

function TForm.FieldCount: Integer;
begin
  Result := Length(FFields);
end;

function TForm.FieldAt(AIndex: Integer): TFormField;
begin
  if (AIndex >= 0) and (AIndex <= High(FFields)) then
    Result := FFields[AIndex]
  else
    Result := nil;
end;

function TForm.FieldNamed(const AName: string): TFormField;
var
  I: Integer;
begin
  I := IndexOfField(AName);
  if I >= 0 then
    Result := FFields[I]
  else
    Result := nil;
end;

function TForm.ValueOf(const AName: string): string;
var
  F: TFormField;
begin
  F := FieldNamed(AName);
  if F <> nil then
    Result := F.Value
  else
    Result := '';
end;

function TForm.Valid: Boolean;
var
  I: Integer;
begin
  for I := 0 to High(FFields) do
    if (not (FFields[I] is TFormAction)) and (not FFields[I].Valid) then
      Exit(False);
  Result := True;
end;

function TForm.FirstInvalid: TFormField;
var
  I: Integer;
begin
  for I := 0 to High(FFields) do
    if not FFields[I].Valid then
      Exit(FFields[I]);
  Result := nil;
end;

procedure TForm.ClearErrors;
var
  I: Integer;
begin
  for I := 0 to High(FFields) do
  begin
    FFields[I].ForceInvalid := False;
    FFields[I].ShowError := False;
  end;
  FState := fsPristine;
end;

procedure TForm.Submit;
var
  I, N: Integer;
  Values: TFieldValueArray;
begin
  { Number fields re-parse first: validation must see the CURRENT text, not the
    value from when the field was last touched. }
  for I := 0 to High(FFields) do
    if FFields[I] is TNumberField then
      TNumberField(FFields[I]).Commit;

  { From here on the form may show why a field is wrong: the operator has asked
    for a verdict, so giving one is answerable rather than nagging. }
  for I := 0 to High(FFields) do
    FFields[I].ShowError := True;

  if not Valid then
  begin
    FState := fsInvalid;
    if Assigned(FOnInvalid) then
      FOnInvalid();
    Exit;
  end;

  FState := fsValid;
  if not Assigned(FOnSubmit) then
    Exit;

  { Registration order, so a caller can rely on it. }
  { ACTIONS are not values: a button has no name/value pair to submit, and
    including it would put 'save=' in the mapping every caller then has to
    ignore. }
  N := 0;
  for I := 0 to High(FFields) do
    if not (FFields[I] is TFormAction) then
      Inc(N);
  SetLength(Values, N);
  N := 0;
  for I := 0 to High(FFields) do
    if not (FFields[I] is TFormAction) then
    begin
      Values[N].Name := FFields[I].FieldName;
      Values[N].Value := FFields[I].Value;
      Inc(N);
    end;
  FOnSubmit(Values);
end;

function TForm.NextFocusable(AFrom, AStep: Integer): Integer;
var
  I, N, K: Integer;
begin
  Result := -1;
  N := Length(FFields);
  if N = 0 then
    Exit;
  I := AFrom;
  { At most one full lap: a form with no focusable field must not spin. }
  for K := 0 to N - 1 do
  begin
    I := I + AStep;
    if I > High(FFields) then
      I := 0
    else if I < 0 then
      I := High(FFields);
    if (FFields[I].Visible) and (not FFields[I].ReadOnly) then
      Exit(I);
  end;
end;

procedure TForm.FocusNext;
var
  I: Integer;
begin
  if Length(FFields) = 0 then
    Exit;
  I := NextFocusable(FFocused, 1);
  if I < 0 then
    Exit;
  if (FFocused >= 0) and (FFocused <= High(FFields)) then
    FFields[FFocused].Focused := False;
  FFocused := I;
  FFields[FFocused].Focused := True;
end;

procedure TForm.FocusPrev;
var
  I: Integer;
begin
  if Length(FFields) = 0 then
    Exit;
  I := NextFocusable(FFocused, -1);
  if I < 0 then
    Exit;
  if (FFocused >= 0) and (FFocused <= High(FFields)) then
    FFields[FFocused].Focused := False;
  FFocused := I;
  FFields[FFocused].Focused := True;
end;

function TForm.DefaultAction: TFormAction;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to High(FFields) do
    if (FFields[I] is TFormAction) and TFormAction(FFields[I]).IsDefault then
      Exit(TFormAction(FFields[I]));
end;

function TForm.FocusedField: TFormField;
begin
  Result := FieldAt(FFocused);
end;

procedure TForm.FieldChanged(AField: TFormField);
begin
  if FState <> fsPristine then
    FState := fsPristine;
  if Assigned(FOnDirty) then
    FOnDirty();
end;

procedure TForm.RenderContent(const S: ISurface);
var
  I: Integer;
begin
  for I := 0 to High(FFields) do
    if FFields[I].Visible then
      FFields[I].Render(S);
end;

procedure TForm.Render(const S: ISurface);
var
  I: Integer;
  P: TPickField;
begin
  if (FBounds.W <= 0) or (FBounds.H <= 0) then
    Exit;
  S.PushClip(FBounds);
  RenderContent(S);
  { Overlays LAST. A dropdown must sit on top of the fields below it, and this
    form renders in registration order - so drawing a list with its own field
    would put the next field's label straight through it. }
  for I := 0 to High(FFields) do
    if (FFields[I] is TPickField) and FFields[I].Visible then
    begin
      P := TPickField(FFields[I]);
      P.RenderOverlay(S);
    end;
  S.PopClip;
end;

function TForm.Measure(const AAvail: TSize): TSize;
var
  I: Integer;
begin
  Result := Default(TSize);
  { The form is at most FormMaxWidth wide (and never wider than what it is
    given), then padded on both sides. A column of short values does not want a
    94-column dialog. }
  Result.W := AAvail.W;
  if Result.W > FormMaxWidth then
    Result.W := FormMaxWidth;
  { ONE row per gap between pairs, one at the top, and one for a form-level
    message line. Measure and Arrange share these constants or they disagree -
    the bug this file already records. }
  Result.H := FormPadY + 1;
  for I := 0 to High(FFields) do
  begin
    Inc(Result.H, FieldHeight(I, AAvail));
    if I < High(FFields) then
      Inc(Result.H, FieldGap);
  end;
end;

procedure TForm.Arrange(const ABounds: TRect);
var
  I, Y, Want: Integer;
  Avail: TSize;
  X, W: Integer;
begin
  inherited Arrange(ABounds);
  { THE FIRST FIELD IS FOCUSED from the first layout. Before this no field was
    marked focused, so the first TAB advanced from index 0 to index 1 and landed
    on the SECOND field - the off-by-one the operator saw. READ-ONLY fields are
    not candidates: the seed goes to the first field that can take focus. }
  if (not FFocusSeeded) and (Length(FFields) > 0) then
  begin
    FFocusSeeded := True;
    FFocused := NextFocusable(High(FFields), 1);
    if FFocused < 0 then
      FFocused := 0;
    FFields[FFocused].Focused := True;
  end;
  { Full width, in registration order - the order the operator sees. The form
    PADS ITSELF: the modal's inner rect reaches the border column, so a field
    painted to that column overwrites the frame. One column each side, one row
    at the top. }
  X := ABounds.X + FormPadLeft;
  W := ABounds.W - FormPadLeft - FormPadRight;
  if W < 1 then
    W := 1;
  Y := ABounds.Y + FormPadY;
  for I := 0 to High(FFields) do
  begin
    { Each field says how tall it is - a textarea is taller than a text field,
      and the form must not assume one height. }
    Avail := Default(TSize);
    Avail.W := W;
    Avail.H := ABounds.H;
    Want := FieldHeight(I, Avail);
    FFields[I].Arrange(Rc(X, Y, W, Want));
    Inc(Y, Want);
    if I < High(FFields) then
      Inc(Y, FieldGap);
  end;
end;

function TForm.HandleEvent(const E: TInputEvent): Boolean;
var
  F: TFormField;
  P: TPickField;
  A: TFormAction;
  I: Integer;
begin
  Result := False;

  { MOUSE: click a field (its control OR its label row) and it takes focus, then
    the event goes to it. Without this arm the form dropped every mouse event -
    `if E.Kind <> ikKey then Exit` - so clicking a text field did nothing and a
    CTA could never be clicked. }
  if E.Kind = ikMouse then
  begin
    for I := 0 to High(FFields) do
      if FFields[I].Visible and (not FFields[I].ReadOnly) and
         FFields[I].HitTest(E.Mouse.X, E.Mouse.Y) then
      begin
        if not FFields[I].Focused then
        begin
          if (FFocused >= 0) and (FFocused <= High(FFields)) then
            FFields[FFocused].Focused := False;
          FFocused := I;
          FFields[I].Focused := True;
        end;
        Exit(FFields[I].HandleEvent(E));
      end;
    Exit(False);
  end;

  if E.Kind <> ikKey then
    Exit;

  { An OPEN dropdown traps the keys, even if the operator has since moved focus -
    otherwise Down would move focus instead of the highlighted item, and the list
    would stay open with a selection nobody can change. }
  for I := 0 to High(FFields) do
    if (FFields[I] is TPickField) and FFields[I].Visible then
    begin
      P := TPickField(FFields[I]);
      if P.Expanded then
        Exit(P.HandleEvent(E));
    end;
  case E.Key.Kind of
    kkTab:
      begin
        { SHIFT+TAB goes backwards, like every browser and OS form. The step is
          NON-WRAPPING and DECLINES the key at the ends, so a modal's tab ring
          (this form's fields, then its footer CTAs) takes over there. A form
          used standalone still wraps via FocusNext/FocusPrev on Down/Up. }
        Result := FocusStep(not (moShift in E.Key.Mods));
      end;
    kkDown:
      begin
        FocusNext;
        Result := True;
      end;
    kkUp:
      begin
        FocusPrev;
        Result := True;
      end;
  else
    { Everything else goes to the focused field, so typing reaches the editor
      without the form caring which kind it is. }
    F := FocusedField;
    if F <> nil then
      Result := F.HandleEvent(E);
    { RETURN submits when no field took it - that is what a Default action is
      for, and it means a form can be driven without tabbing to a button. }
    if (not Result) and (E.Key.Kind = kkEnter) then
    begin
      A := DefaultAction;
      if A <> nil then
      begin
        A.Activate;
        Result := True;
      end
      else
      begin
        { NO default action: the form still means Submit. Return is the key
          every operator reaches for, and a form that silently ignored it made
          both dialogs unsubmittable from the keyboard - they have no
          TFormAction at all. A default ACTION stays preferred because it can
          do more than submit (the demo's save logs first). }
        Submit;
        Result := True;
      end;
    end;
  end;
end;

function TForm.Advance(const ANowMs: Int64): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(FFields) do
    if FFields[I].Visible and FFields[I].Advance(ANowMs) then
      Result := True;
end;

function TForm.Animating: Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(FFields) do
    if FFields[I].Visible and FFields[I].Animating then
      Exit(True);
end;

{ --- the tab ring ------------------------------------------------------- }

function TForm.FocusStep(AForward: Boolean): Boolean;
var
  I, From: Integer;
begin
  { NON-WRAPPING on purpose. The modal owns the ring (fields then footer CTAs),
    so the last field must report False and let the footer take the next Tab.
    NextFocusable WRAPS, so the walk is done here directly. }
  if Length(FFields) = 0 then
    Exit(False);
  if (FFocused >= 0) and (FFocused <= High(FFields)) then
    From := FFocused
  else if AForward then
    From := -1
  else
    From := Length(FFields);
  I := From;
  repeat
    if AForward then
      Inc(I)
    else
      Dec(I);
    if (I < 0) or (I > High(FFields)) then
      Exit(False);
    if FFields[I].Visible and (not FFields[I].ReadOnly) then
    begin
      if (FFocused >= 0) and (FFocused <= High(FFields)) then
        FFields[FFocused].Focused := False;
      FFocused := I;
      FFields[FFocused].Focused := True;
      Exit(True);
    end;
  until False;
end;

function TForm.FocusFirst(AFirst: Boolean): Boolean;
var
  I: Integer;
begin
  Result := False;
  if Length(FFields) = 0 then
    Exit;
  if AFirst then
    I := NextFocusable(High(FFields), 1)
  else
    I := NextFocusable(0, -1);
  if I < 0 then
    Exit;
  if (FFocused >= 0) and (FFocused <= High(FFields)) then
    FFields[FFocused].Focused := False;
  FFocused := I;
  FFields[FFocused].Focused := True;
  Result := True;
end;

function TForm.HasFocus: Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(FFields) do
    if FFields[I].Focused then
      Exit(True);
end;

procedure TForm.ClearFocus;
var
  I: Integer;
begin
  { Drop the highlight everywhere - the footer CTA has it now, and two
    highlights on screen at once is the "two cursors" confusion again. }
  for I := 0 to High(FFields) do
    FFields[I].Focused := False;
end;

end.
