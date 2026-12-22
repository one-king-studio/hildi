unit TestTUIForm;
{ fpcunit tests for TUIWidgetsForm.

  The unit exists to enforce two rules, each of which cost a real bug in the
  hand-rolled forms it replaces:

    1. Validation is PAIRWISE, so a field can see its siblings.
    2. The field RENDERS its own error. A field that can be invalid but cannot
       draw why looks like nothing happened - and did, for weeks.

  Touched/blur gating was considered and deliberately skipped, so validation is
  direct: a field reports its verdict immediately and Submit marks everything. }

{$mode delphi}{$H+}{$codepage utf8}

interface

uses
  SysUtils, fpcunit, testregistry,
  TUIBase, TUIInput, TUISurface, TUITheme, TUIWidget,
  TUIGrapheme, TUIWidgetsForm;

type
  TFormTest = class(TTestCase)
  private
    FTheme: TTheme;
    FSubmitted: Integer;
    FInvalid: Integer;
    FDirty: Integer;
    FActivated: Integer;
    FCount: Integer;
    FNames: string;
    FValues: string;
    procedure OnInit(const AValues: TFieldValueArray);
    procedure OnBad;
    { Counts activations. FPC delphi mode has no anonymous methods, so a button
      callback has to be an of-object method - a real one, not a helper I invent. }
    procedure OnActivated;
    procedure OnDirty;
    function Rc(AX, AY, AW, AH: Integer): TRect;
    function Down: TInputEvent;
    function Left: TInputEvent;
  protected
    procedure SetUp; override;
  published
    { Registration }
    procedure TestFieldRegistersWithItsForm;
    procedure TestDuplicateNameIsRefusedAtAddTime;
    procedure TestFieldNamedFinds;

    { The two rules }
    procedure TestFieldCanValidateAgainstASibling;
    procedure TestFieldRendersItsOwnError;
    procedure TestForcedInvalidRendersSomething;

    { Submission }
    procedure TestSubmitEmitsValuesInRegistrationOrder;
    procedure TestSubmitEmitsNothingWhenInvalid;
    procedure TestSubmitReportsInvalidInstead;
    procedure TestEmptyOptionalIsAValue;
    procedure TestClearErrorsResetsState;

    { Pick field }
    procedure TestPickCyclesAndWraps;
    procedure TestPickWithNoItemsIsInvalid;
    procedure TestPickAllowEmptyToleratesNoItems;
    procedure TestPickSetValueSelects;

    { Secret field }
    procedure TestSecretFieldMasksAndKeepsItsValue;
    procedure TestSecretClearWantsClearAndEmpties;

    { Number field }
    procedure TestNumberEmptyIsAbsentNotZero;
    procedure TestNumberZeroIsPresentAndZero;
    procedure TestNumberUnparseableIsInvalid;
    procedure TestNumberOutOfRangeIsInvalidNotClamped;
    procedure TestNumberWholeRejectsAFraction;

    { Structure - label above, control below }
    procedure TestFieldHasALabelRowAndAControlRow;
    procedure TestFormLaysFieldsTwoRowsEachFullWidth;
    procedure TestCaretIsInertUntilFocused;

    { Dropdown overlay }
    procedure TestPickExpandsOnEnter;
    procedure TestExpandedPickMovesWithoutChangingFocus;
    procedure TestEnterChoosesAndCloses;
    procedure TestExpandedPickRendersTheList;

    { Textarea }
    procedure TestTextAreaTakesMoreRowsThanATextField;
    procedure TestTextAreaHoldsMultipleLines;
    procedure TestTextAreaRequired;

    { End to end: typing actually reaches a field }
    procedure TestTypingReachesTheFocusedField;
    procedure TestTypingDoesNotReachAnUnfocusedField;
    procedure TestTabWalksEveryField;

    { CTA actions }
    procedure TestActionIsATabStop;
    procedure TestActionActivatesOnSpace;
    procedure TestSpaceDoesNothingWhenUnfocused;
    procedure TestActionActivatesOnClick;
    procedure TestActionsAreNotSubmitted;
    procedure TestDefaultActionTakesReturn;
    procedure TestShiftTabGoesBackwards;
    procedure TestAnActionIsTheWidthOfItsCaption;
    { Enter in a text field must reach the form's submit. TPromptLine consumes
      Enter and calls its own Submit, which CLEARS the field, so a field that
      does not tell the form swallows the key. }
    procedure TestReturnInATextFieldSubmitsTheForm;
    procedure TestReturnInATextFieldDoesNotEatTheValue;

    { Focus }
    procedure TestFirstFieldIsFocusedAfterArrange;
    procedure TestClickingAFieldFocusesIt;
    procedure TestClickingACtasLabelRowFocusesIt;
    procedure TestFocusMovesBetweenFields;
    { A READ-ONLY field is not a tab stop: Tab skips it, in both directions,
      and the focus seed goes to the first field that can take focus. Actions
      stay tab stops beside them. }
    procedure TestTabSkipsReadOnlyFields;
    procedure TestShiftTabSkipsReadOnlyFields;
    procedure TestFocusSeedSkipsALeadingReadOnlyField;
    procedure TestActionsRemainTabStopsBesideReadOnlyFields;

    { Parsing helpers }
    procedure TestParseOptFloatAbsentAndPresent;
    procedure TestParseOptIntRejectsAFraction;
  end;

implementation

procedure TFormTest.SetUp;
begin
  FTheme := DarkTheme;
  FSubmitted := 0;
  FInvalid := 0;
  FDirty := 0;
  FActivated := 0;
  FCount := 0;
  FNames := '';
  FValues := '';
end;

procedure TFormTest.OnInit(const AValues: TFieldValueArray);
var
  I: Integer;
begin
  Inc(FSubmitted);
  FCount := Length(AValues);
  for I := 0 to High(AValues) do
  begin
    if I > 0 then
    begin
      FNames := FNames + ',';
      FValues := FValues + ',';
    end;
    FNames := FNames + AValues[I].Name;
    FValues := FValues + AValues[I].Value;
  end;
end;

procedure TFormTest.OnBad;
begin
  Inc(FInvalid);
end;

procedure TFormTest.OnActivated;
begin
  Inc(FActivated);
end;

procedure TFormTest.OnDirty;
begin
  Inc(FDirty);
end;

function TFormTest.Rc(AX, AY, AW, AH: Integer): TRect;
begin
  Result := Default(TRect);
  Result.X := AX;
  Result.Y := AY;
  Result.W := AW;
  Result.H := AH;
end;

function TFormTest.Down: TInputEvent;
begin
  Result := Default(TInputEvent);
  Result.Kind := ikKey;
  Result.Key.Kind := kkDown;
end;

function TFormTest.Left: TInputEvent;
begin
  Result := Default(TInputEvent);
  Result.Kind := ikKey;
  Result.Key.Kind := kkLeft;
end;

{ --- Registration --- }

procedure TFormTest.TestFieldRegistersWithItsForm;
var
  F: TForm;
begin
  F := TForm.Create(FTheme);
  try
    TTextField.Create(F, 'name');
    TTextField.Create(F, 'endpoint');
    AssertEquals('both registered', 2, F.FieldCount);
    AssertTrue('and findable', F.FieldNamed('endpoint') <> nil);
  finally
    F.Free;   { owns the fields }
  end;
end;

procedure TFormTest.TestDuplicateNameIsRefusedAtAddTime;
var
  F: TForm;
  Raised: Boolean;
begin
  F := TForm.Create(FTheme);
  try
    TTextField.Create(F, 'name');
    Raised := False;
    try
      TTextField.Create(F, 'name');
    except
      on E: Exception do
        Raised := True;
    end;
    { Discovering this at submit means one field's input silently goes to the
      other's key. }
    AssertTrue('a duplicate raises at construction', Raised);
    AssertEquals('and was not added', 1, F.FieldCount);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestFieldNamedFinds;
var
  F: TForm;
  A, B: TTextField;
begin
  F := TForm.Create(FTheme);
  try
    A := TTextField.Create(F, 'a');
    B := TTextField.Create(F, 'b');
    AssertTrue('finds a', F.FieldNamed('a') = A);
    AssertTrue('finds b', F.FieldNamed('b') = B);
    AssertTrue('absent is nil', F.FieldNamed('zzz') = nil);
  finally
    F.Free;
  end;
end;

{ --- The two rules --- }

procedure TFormTest.TestFieldCanValidateAgainstASibling;
var
  F: TForm;
begin
  F := TForm.Create(FTheme);
  try
    TTextField.Create(F, 'provider').SetValue('openai');
    TTextField.Create(F, 'model');
    { Pairwise: the form brokers values, so a field can ask about its siblings.
      A per-field Valid boolean cannot express "a model needs a provider". }
    AssertEquals('a sibling value is visible', 'openai', F.ValueOf('provider'));
    AssertEquals('an absent sibling is empty', '', F.ValueOf('nope'));
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestFieldRendersItsOwnError;
var
  F: TForm;
  T: TTextField;
  M: TSurfaceMemory;
begin
  F := TForm.Create(FTheme);
  M := TSurfaceMemory.Create(30, 4);
  try
    T := TTextField.Create(F, 'name');
    T.Required := True;
    F.Arrange(Rc(0, 0, 30, 4));
    M.SetScreenBg(FTheme.Bg);
    T.Arrange(Rc(0, 0, 30, 1));
    { BEFORE a submit the field says nothing: an empty required field is not
      wrong yet, it is simply unfilled. }
    T.Render(M);
    AssertTrue('no error before the operator asks for a verdict',
      Pos('required', string(UTF8Encode(M.RowText(0, 0, 30)))) = 0);

    { Submit asks the question, so the answer may be shown. }
    T.ShowError := True;
    T.Render(M);
    { The error must be DRAWN. FError set with nothing painting it is how
      "name is required" went unseen for weeks. }
    AssertTrue('the error text reached the surface',
      Pos('required', string(UTF8Encode(M.RowText(0, 0, 30)))) > 0);
  finally
    M.Free;
    F.Free;
  end;
end;

procedure TFormTest.TestForcedInvalidRendersSomething;
var
  F: TForm;
  T: TTextField;
  M: TSurfaceMemory;
begin
  F := TForm.Create(FTheme);
  M := TSurfaceMemory.Create(30, 4);
  try
    T := TTextField.Create(F, 'name');
    T.SetValue('looks fine');
    { A host can reject a value for a reason the field cannot know. It must still
      say SOMETHING, or the operator sees a refusal with no reason. }
    T.ForceInvalid := True;
    T.Arrange(Rc(0, 0, 30, 1));
    M.SetScreenBg(FTheme.Bg);
    T.Render(M);
    AssertTrue('a forced-invalid field still says why',
      Pos('invalid', string(UTF8Encode(M.RowText(0, 0, 30)))) > 0);
    AssertFalse('and reports invalid', T.Valid);
  finally
    M.Free;
    F.Free;
  end;
end;

{ --- Submission --- }

procedure TFormTest.TestSubmitEmitsValuesInRegistrationOrder;
var
  F: TForm;
begin
  F := TForm.Create(FTheme);
  try
    F.OnSubmit := OnInit;
    TTextField.Create(F, 'name').SetValue('alpha');
    TTextField.Create(F, 'endpoint').SetValue('http://x');
    F.Submit;
    AssertEquals('submitted once', 1, FSubmitted);
    AssertEquals('two values', 2, FCount);
    { Registration order, so a caller can rely on it rather than sorting. }
    AssertEquals('names in order', 'name,endpoint', FNames);
    AssertEquals('values in order', 'alpha,http://x', FValues);
    AssertTrue('and the form is valid', F.State = fsValid);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestSubmitEmitsNothingWhenInvalid;
var
  F: TForm;
begin
  F := TForm.Create(FTheme);
  try
    F.OnSubmit := OnInit;
    TTextField.Create(F, 'name').Required := True;
    { Empty and required: submit must NOT emit a half-filled mapping. That is
      how you get a provider row with a name and no endpoint. }
    F.Submit;
    AssertEquals('nothing submitted', 0, FSubmitted);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestSubmitReportsInvalidInstead;
var
  F: TForm;
begin
  F := TForm.Create(FTheme);
  try
    F.OnInvalid := OnBad;
    TTextField.Create(F, 'name').Required := True;
    F.Submit;
    AssertEquals('the host was told', 1, FInvalid);
    AssertTrue('and the form says so', F.State = fsInvalid);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestEmptyOptionalIsAValue;
var
  F: TForm;
begin
  F := TForm.Create(FTheme);
  try
    F.OnSubmit := OnInit;
    { An optional field left empty is valid, and its empty value is still part of
      the mapping - a caller can tell "present and empty" from "absent". }
    TTextField.Create(F, 'nickname');
    F.Submit;
    AssertEquals('submitted', 1, FSubmitted);
    AssertEquals('the empty value is in the mapping', 'nickname', FNames);
    AssertEquals('with an empty value', '', FValues);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestClearErrorsResetsState;
var
  F: TForm;
begin
  F := TForm.Create(FTheme);
  try
    F.OnInvalid := OnBad;
    TTextField.Create(F, 'name').Required := True;
    F.Submit;
    AssertTrue('invalid', F.State = fsInvalid);
    F.ClearErrors;
    { A server-side failure that has been dealt with should not leave the form
      stuck showing an error. }
    AssertTrue('pristine again', F.State = fsPristine);
  finally
    F.Free;
  end;
end;

{ --- Pick field --- }

procedure TFormTest.TestPickCyclesAndWraps;
var
  F: TForm;
  P: TPickField;
begin
  F := TForm.Create(FTheme);
  try
    P := TPickField.Create(F, 'provider');
    P.SetItems(['alpha', 'beta', 'gamma']);
    AssertEquals('starts on the first', 'alpha', P.Value);
    P.Cycle(1);
    AssertEquals('next', 'beta', P.Value);
    P.Cycle(1);
    P.Cycle(1);
    { Wrap, or a two-item pick is a dead end in one direction. }
    AssertEquals('wraps forward', 'alpha', P.Value);
    P.Cycle(-1);
    AssertEquals('wraps backward', 'gamma', P.Value);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestPickWithNoItemsIsInvalid;
var
  F: TForm;
  P: TPickField;
begin
  F := TForm.Create(FTheme);
  try
    P := TPickField.Create(F, 'model');
    AssertFalse('nothing to pick is invalid', P.Valid);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestPickAllowEmptyToleratesNoItems;
var
  F: TForm;
  P: TPickField;
begin
  F := TForm.Create(FTheme);
  try
    P := TPickField.Create(F, 'model');
    P.AllowEmpty := True;
    { An optional pick with nothing to pick from is legal - the operator simply
      did not choose. }
    AssertTrue('allowed to be empty', P.Valid);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestPickSetValueSelects;
var
  F: TForm;
  P: TPickField;
begin
  F := TForm.Create(FTheme);
  try
    P := TPickField.Create(F, 'provider');
    P.SetItems(['alpha', 'beta']);
    P.SetValue('beta');
    AssertEquals('selected by value', 1, P.SelectedIndex);
    AssertEquals('and reports it', 'beta', P.Value);
    P.SetValue('not-in-list');
    { An unknown value must not silently select something else. }
    AssertEquals('unknown value leaves the selection alone', 1, P.SelectedIndex);
  finally
    F.Free;
  end;
end;

{ --- Secret field --- }

procedure TFormTest.TestSecretFieldMasksAndKeepsItsValue;
var
  F: TForm;
  S: TSecretField;
  M: TSurfaceMemory;
begin
  F := TForm.Create(FTheme);
  M := TSurfaceMemory.Create(20, 2);
  try
    S := TSecretField.Create(F, 'key');
    S.SetValue('sk-secret-123');
    S.Arrange(Rc(0, 0, 20, 1));
    M.SetScreenBg(FTheme.Bg);
    S.Render(M);
    { Masking is a RENDERING concern: the value must survive untouched, and no
      part of it may appear on screen. }
    AssertEquals('the value is intact', 'sk-secret-123', S.Value);
    AssertTrue('nothing of it is drawn',
      Pos('sk-secret', string(UTF8Encode(M.RowText(0, 0, 20)))) = 0);
  finally
    M.Free;
    F.Free;
  end;
end;

procedure TFormTest.TestSecretClearWantsClearAndEmpties;
var
  F: TForm;
  S: TSecretField;
begin
  F := TForm.Create(FTheme);
  try
    S := TSecretField.Create(F, 'key');
    S.SetValue('sk-secret-123');
    AssertFalse('not marked before clearing', S.WantsClear);
    S.Clear;
    { '' cannot mean both "leave it" and "delete it". }
    AssertTrue('clear marks it for removal', S.WantsClear);
    AssertEquals('and empties the visible text', '', S.Value);
  finally
    F.Free;
  end;
end;

{ --- Number field --- }

procedure TFormTest.TestNumberEmptyIsAbsentNotZero;
var
  F: TForm;
  N: TNumberField;
begin
  F := TForm.Create(FTheme);
  try
    N := TNumberField.Create(F, 'temperature');
    N.SetValue('');
    N.Commit;
    { temperature=0 is a real setting, so absent must not read as 0. }
    AssertFalse('empty is absent', N.HasValue);
    AssertTrue('and is VALID - the field is optional', N.Valid);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestNumberZeroIsPresentAndZero;
var
  F: TForm;
  N: TNumberField;
begin
  F := TForm.Create(FTheme);
  try
    N := TNumberField.Create(F, 'temperature');
    N.SetValue('0');
    N.Commit;
    AssertTrue('zero is a value', N.HasValue);
    AssertEquals('and it is zero', 0, Round(N.AsFloat));
    AssertTrue('and valid', N.Valid);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestNumberUnparseableIsInvalid;
var
  F: TForm;
  N: TNumberField;
begin
  F := TForm.Create(FTheme);
  try
    N := TNumberField.Create(F, 'temperature');
    N.SetValue('abc');
    N.Commit;
    AssertFalse('nothing parsed', N.HasValue);
    { Invalid, NOT silently absent: the operator typed something. }
    AssertFalse('and it is invalid', N.Valid);
    AssertTrue('with a reason', N.ErrorText <> '');
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestNumberOutOfRangeIsInvalidNotClamped;
var
  F: TForm;
  N: TNumberField;
begin
  F := TForm.Create(FTheme);
  try
    N := TNumberField.Create(F, 'temperature');
    N.SetMin(0);
    N.SetMax(2);
    N.SetValue('9');
    N.Commit;
    { Clamping substitutes a number the operator did not choose. }
    AssertFalse('out of range is invalid', N.Valid);
    AssertEquals('and the value is NOT clamped', 9, Round(N.AsFloat));
    AssertTrue('with a range in the message', Pos('max', N.ErrorText) > 0);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestNumberWholeRejectsAFraction;
var
  F: TForm;
  N: TNumberField;
begin
  F := TForm.Create(FTheme);
  try
    N := TNumberField.Create(F, 'max_tokens');
    N.Whole := True;
    N.SetValue('1.5');
    N.Commit;
    AssertFalse('a fraction is not whole', N.Valid);
    AssertTrue('and says so', Pos('whole', N.ErrorText) > 0);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestFieldHasALabelRowAndAControlRow;
var
  F: TForm;
  T: TTextField;
  M: TSurfaceMemory;
begin
  F := TForm.Create(FTheme);
  M := TSurfaceMemory.Create(30, 6);
  try
    T := TTextField.Create(F, 'name');
    T.LabelText := 'name';
    T.SetValue('hello');
    F.Arrange(Rc(0, 0, 30, 6));
    M.SetScreenBg(FTheme.Bg);
    F.Render(M);
    { The form PADS one row at the top (FormPadY), so the field's first row is 1.
      The LABEL is there... }
    AssertTrue('the label is drawn',
      Pos('name', string(UTF8Encode(M.RowText(1, 0, 30)))) > 0);
    { ...and the VALUE on the row below it, not beside it. }
    AssertTrue('the value is on the control row',
      Pos('hello', string(UTF8Encode(M.RowText(2, 0, 30)))) > 0);
  finally
    M.Free;
    F.Free;
  end;
end;

procedure TFormTest.TestFormLaysFieldsTwoRowsEachFullWidth;
var
  F: TForm;
  A, B: TTextField;
begin
  F := TForm.Create(FTheme);
  try
    A := TTextField.Create(F, 'a');
    B := TTextField.Create(F, 'b');
    F.Arrange(Rc(0, 0, 40, 9));
    { FormPadY puts the first field on row 1; two rows each; FieldGap=1 between. }
    AssertEquals('first field on row 1', 1, A.Bounds.Y);
    AssertEquals('first field is two rows', 2, A.Bounds.H);
    AssertEquals('second field is one gap below', 4, B.Bounds.Y);
    { The fields span the PADDED form: 1 column left, 3 right (FormPadLeft /
      FormPadRight - the wider right margin leaves air between the control and
      the scrollbar). 40 - 1 - 3 = 36. }
    AssertEquals('first field spans the padded form', 36, A.Bounds.W);
    AssertEquals('second field spans the padded form', 36, B.Bounds.W);
    AssertEquals('and starts one column in', 1, A.Bounds.X);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestCaretIsInertUntilFocused;
var
  F: TForm;
  A, B: TTextField;
begin
  F := TForm.Create(FTheme);
  try
    A := TTextField.Create(F, 'a');
    B := TTextField.Create(F, 'b');
    { Exactly ONE caret on screen, or the operator cannot tell where typing
      lands. The focused field is the only one with an active editor. }
    AssertFalse('the unfocused field has no caret', B.Edit.Active);
    A.Focused := True;
    AssertTrue('the focused field has one', A.Edit.Active);
  finally
    F.Free;
  end;
end;

{ --- Dropdown overlay --- }

function EnterKey: TInputEvent;
begin
  Result := Default(TInputEvent);
  Result.Kind := ikKey;
  Result.Key.Kind := kkEnter;
end;

function UpKey: TInputEvent;
begin
  Result := Default(TInputEvent);
  Result.Kind := ikKey;
  Result.Key.Kind := kkUp;
end;

procedure TFormTest.TestPickExpandsOnEnter;
var
  F: TForm;
  P: TPickField;
begin
  F := TForm.Create(FTheme);
  try
    P := TPickField.Create(F, 'provider');
    P.SetItems(['alpha', 'beta']);
    P.Focused := True;
    AssertFalse('closed to begin with', P.Expanded);
    { Enter opens the list rather than submitting, so the operator can SEE the
      choices instead of cycling blind. }
    AssertTrue('enter consumed', F.HandleEvent(EnterKey));
    AssertTrue('and the list is open', P.Expanded);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestExpandedPickMovesWithoutChangingFocus;
var
  F: TForm;
  P: TPickField;
  Other: TTextField;
begin
  F := TForm.Create(FTheme);
  try
    P := TPickField.Create(F, 'provider');
    P.SetItems(['alpha', 'beta', 'gamma']);
    Other := TTextField.Create(F, 'name');
    P.Focused := True;
    F.HandleEvent(EnterKey);
    AssertEquals('starts on the first', 'alpha', P.Value);
    { While the list is OPEN, Down moves the HIGHLIGHT - not the form's focus.
      Otherwise the list stays open with a selection nobody can change. }
    F.HandleEvent(UpKey);
    AssertEquals('up moved the highlight, wrapping', 'gamma', P.Value);
    AssertTrue('focus did not move to the other field',
      F.FocusedField <> Other);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestEnterChoosesAndCloses;
var
  F: TForm;
  P: TPickField;
begin
  F := TForm.Create(FTheme);
  try
    P := TPickField.Create(F, 'provider');
    P.SetItems(['alpha', 'beta']);
    P.Focused := True;
    F.HandleEvent(EnterKey);
    P.Cycle(1);
    AssertTrue('open', P.Expanded);
    F.HandleEvent(EnterKey);
    AssertFalse('enter chose and closed', P.Expanded);
    AssertEquals('keeping the choice', 'beta', P.Value);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestExpandedPickRendersTheList;
var
  F: TForm;
  P: TPickField;
  M: TSurfaceMemory;
begin
  F := TForm.Create(FTheme);
  M := TSurfaceMemory.Create(30, 12);
  try
    P := TPickField.Create(F, 'provider');
    P.SetItems(['alpha', 'beta']);
    P.Focused := True;
    F.Arrange(Rc(0, 0, 30, 12));
    M.SetScreenBg(FTheme.Bg);
    { Closed: no list. }
    F.Render(M);
    AssertTrue('no list while closed',
      Pos('beta', string(UTF8Encode(M.RowText(4, 0, 30)))) = 0);
    { Open: the items appear BELOW the control, drawn by the form as an overlay
      so the next field cannot paint through them. }
    P.Expanded := True;
    F.Render(M);
    AssertTrue('the first item is drawn',
      Pos('alpha', string(UTF8Encode(M.RowText(3, 0, 30)))) > 0);
    AssertTrue('and the second', 
      Pos('beta', string(UTF8Encode(M.RowText(4, 0, 30)))) > 0);
  finally
    M.Free;
    F.Free;
  end;
end;

{ --- Textarea --- }

procedure TFormTest.TestTextAreaTakesMoreRowsThanATextField;
var
  F: TForm;
  T: TTextField;
  A: TTextAreaField;
begin
  F := TForm.Create(FTheme);
  try
    T := TTextField.Create(F, 'name');
    A := TTextAreaField.Create(F, 'notes');
    A.Rows := 3;
    { The form asks each field how tall it is rather than assuming one height,
      which is what lets a textarea exist at all. }
    AssertEquals('a text field is label + control', 2, T.Measure(Default(TSize)).H);
    AssertEquals('a three-row textarea is taller', 4, A.Measure(Default(TSize)).H);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestTextAreaHoldsMultipleLines;
var
  F: TForm;
  A: TTextAreaField;
begin
  F := TForm.Create(FTheme);
  try
    A := TTextAreaField.Create(F, 'notes');
    A.SetValue('first' + LineEnding + 'second');
    { Newlines survive: a textarea is the one kind where they are content and not
      a layout accident. }
    AssertTrue('both lines are in the value',
      Pos('first', A.Value) > 0);
    AssertTrue('and the second too', Pos('second', A.Value) > 0);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestTextAreaRequired;
var
  F: TForm;
  A: TTextAreaField;
begin
  F := TForm.Create(FTheme);
  try
    A := TTextAreaField.Create(F, 'notes');
    A.Required := True;
    AssertFalse('empty required textarea is invalid', A.Valid);
    A.SetValue('something');
    AssertTrue('filled is valid', A.Valid);
  finally
    F.Free;
  end;
end;

{ --- Focus --- }

procedure TFormTest.TestFocusMovesBetweenFields;
var
  F: TForm;
  A, B: TTextField;
begin
  F := TForm.Create(FTheme);
  try
    A := TTextField.Create(F, 'a');
    B := TTextField.Create(F, 'b');
    AssertTrue('starts on the first', F.FocusedField = A);
    F.HandleEvent(Down);
    AssertTrue('focus moved', F.FocusedField = B);
  finally
    F.Free;
  end;
end;

{ --- End to end: typing --- }

function CharKey(const ACh: string): TInputEvent;
begin
  Result := Default(TInputEvent);
  Result.Kind := ikKey;
  Result.Key.Kind := kkChar;
  Result.Key.Ch := UnicodeString(ACh);
end;

function TabKey: TInputEvent;
begin
  Result := Default(TInputEvent);
  Result.Kind := ikKey;
  Result.Key.Kind := kkTab;
end;

procedure TFormTest.TestTypingReachesTheFocusedField;
var
  F: TForm;
  A: TTextField;
begin
  F := TForm.Create(FTheme);
  try
    A := TTextField.Create(F, 'name');
    A.Focused := True;
    { The demo looked static because NO events reached the form. This pins that a
      key actually arrives at the focused field and lands in its value - the
      difference between a form and a picture of one. }
    F.HandleEvent(CharKey('h'));
    F.HandleEvent(CharKey('i'));
    AssertEquals('the typed text is the value', 'hi', A.Value);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestTypingDoesNotReachAnUnfocusedField;
var
  F: TForm;
  A, B: TTextField;
begin
  F := TForm.Create(FTheme);
  try
    A := TTextField.Create(F, 'a');
    B := TTextField.Create(F, 'b');
    A.Focused := True;
    F.HandleEvent(CharKey('x'));
    { One caret means one recipient. A field that accepted typing while another
      had focus would be the "two cursors" bug in data form. }
    AssertEquals('the focused field got it', 'x', A.Value);
    AssertEquals('the unfocused one did not', '', B.Value);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestTabWalksEveryField;
var
  F: TForm;
  A, B, C: TTextField;
begin
  F := TForm.Create(FTheme);
  try
    A := TTextField.Create(F, 'a');
    B := TTextField.Create(F, 'b');
    C := TTextField.Create(F, 'c');
    AssertTrue('starts on a', F.FocusedField = A);
    F.HandleEvent(TabKey);
    AssertTrue('tab to b', F.FocusedField = B);
    F.HandleEvent(TabKey);
    AssertTrue('tab to c', F.FocusedField = C);
    F.HandleEvent(TabKey);
    { NON-WRAPPING: the modal owns the ring (fields, then its footer CTAs), so
      the form declines Tab at its last stop rather than wrapping. }
    AssertTrue('tab at the last field leaves focus there', F.FocusedField = C);
    AssertFalse('and the key is declined for the modal to take',
      F.HandleEvent(TabKey));
  finally
    F.Free;
  end;
end;

{ --- CTA actions --- }

procedure TFormTest.TestActionIsATabStop;
var
  F: TForm;
  T: TTextField;
  A: TFormAction;
begin
  F := TForm.Create(FTheme);
  try
    T := TTextField.Create(F, 'name');
    A := TFormAction.Create(F, 'save', 'save');
    { The form's tab order IS its field list, so a CTA that is not registered is
      a tab stop that highlights nothing - which is what the footer CTAs were. }
    AssertEquals('the action is in the form', 2, F.FieldCount);
    AssertTrue('starts on the field', F.FocusedField = T);
    F.FocusNext;
    AssertTrue('and tabs onto the action', F.FocusedField = A);
    AssertTrue('which can show it is active', A.Focused);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestActionActivatesOnSpace;
var
  F: TForm;
  A: TFormAction;
begin
  F := TForm.Create(FTheme);
  try
    A := TFormAction.Create(F, 'save', 'save');
    A.OnActivate := OnActivated;
    A.Focused := True;
    AssertTrue('space consumed', F.HandleEvent(CharKey(' ')));
    AssertEquals('fired once', 1, FActivated);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestSpaceDoesNothingWhenUnfocused;
var
  F: TForm;
  A: TFormAction;
  T: TTextField;
begin
  F := TForm.Create(FTheme);
  try
    T := TTextField.Create(F, 'name');
    A := TFormAction.Create(F, 'save', 'save');
    A.OnActivate := OnActivated;
    T.Focused := True;
    { Space is a character while typing: an unfocused button must not take it. }
    F.HandleEvent(CharKey(' '));
    AssertEquals('did not fire', 0, FActivated);
    AssertEquals('the space went into the field', ' ', T.Value);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestActionActivatesOnClick;
var
  F: TForm;
  A: TFormAction;
  E: TInputEvent;
begin
  F := TForm.Create(FTheme);
  try
    A := TFormAction.Create(F, 'save', 'save');
    A.OnActivate := OnActivated;
    F.Arrange(Rc(0, 0, 40, 10));
    E := Default(TInputEvent);
    E.Kind := ikMouse;
    E.Mouse.Button := mbLeft;
    E.Mouse.Action := maPress;
    E.Mouse.X := A.Bounds.X;
    E.Mouse.Y := A.Bounds.Y;
    { A click activates without the button being focused first - that is what a
      button is. }
    AssertTrue('click consumed', A.HandleEvent(E));
    AssertEquals('fired', 1, FActivated);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestActionsAreNotSubmitted;
var
  F: TForm;
begin
  F := TForm.Create(FTheme);
  try
    F.OnSubmit := OnInit;
    TTextField.Create(F, 'name').SetValue('x');
    TFormAction.Create(F, 'save', 'save');
    F.Submit;
    { A button has no name/value pair: including it would put 'save=' in every
      mapping a caller then has to ignore. }
    AssertEquals('one value only', 1, FCount);
    AssertEquals('and it is the field', 'name', FNames);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestDefaultActionTakesReturn;
var
  F: TForm;
  A: TFormAction;
begin
  F := TForm.Create(FTheme);
  try
    A := TFormAction.Create(F, 'save', 'save');
    A.IsDefault := True;
    A.OnActivate := OnActivated;
    AssertTrue('return consumed', F.HandleEvent(EnterKey));
    AssertEquals('the default action fired', 1, FActivated);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestShiftTabGoesBackwards;
var
  F: TForm;
  A, B, C: TTextField;
  E: TInputEvent;
begin
  F := TForm.Create(FTheme);
  try
    A := TTextField.Create(F, 'a');
    B := TTextField.Create(F, 'b');
    C := TTextField.Create(F, 'c');
    F.FocusNext;
    F.FocusNext;
    AssertTrue('on c', F.FocusedField = C);
    E := Default(TInputEvent);
    E.Kind := ikKey;
    E.Key.Kind := kkTab;
    E.Key.Mods := [moShift];
    { SHIFT+TAB goes back, like every browser and OS form: otherwise the only
      way back to a field is a full lap. }
    F.HandleEvent(E);
    AssertTrue('back to b', F.FocusedField = B);
    F.HandleEvent(E);
    AssertTrue('back to a', F.FocusedField = A);
  finally
    F.Free;
  end;
end;

{ --- Focus from layout and from clicks --- }

procedure TFormTest.TestFirstFieldIsFocusedAfterArrange;
var
  F: TForm;
  A, B: TTextField;
begin
  F := TForm.Create(FTheme);
  try
    A := TTextField.Create(F, 'a');
    B := TTextField.Create(F, 'b');
    F.Arrange(Rc(0, 0, 40, 10));
    { Without this the first TAB advanced from index 0 to index 1 and landed on
      the SECOND field, because nothing was marked focused to begin with. }
    AssertTrue('the first field is focused', A.Focused);
    AssertTrue('and it is the form''s focus', F.FocusedField = A);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestClickingAFieldFocusesIt;
var
  F: TForm;
  A, B: TTextField;
  E: TInputEvent;
begin
  F := TForm.Create(FTheme);
  try
    A := TTextField.Create(F, 'a');
    B := TTextField.Create(F, 'b');
    F.Arrange(Rc(0, 0, 40, 12));
    AssertTrue('a starts focused', A.Focused);
    E := Default(TInputEvent);
    E.Kind := ikMouse;
    E.Mouse.Button := mbLeft;
    E.Mouse.Action := maPress;
    { The control row of the second field. }
    E.Mouse.X := B.Bounds.X + 1;
    E.Mouse.Y := B.Bounds.Y + 1;
    F.HandleEvent(E);
    { The form used to drop every mouse event, so clicking a text field did
      nothing at all. }
    AssertTrue('the click focused b', B.Focused);
    AssertFalse('and unfocused a', A.Focused);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestClickingACtasLabelRowFocusesIt;
var
  F: TForm;
  A: TFormAction;
  E: TInputEvent;
begin
  F := TForm.Create(FTheme);
  try
    TTextField.Create(F, 'name');
    A := TFormAction.Create(F, 'save', 'save');
    F.Arrange(Rc(0, 0, 40, 12));
    E := Default(TInputEvent);
    E.Kind := ikMouse;
    E.Mouse.Button := mbLeft;
    E.Mouse.Action := maPress;
    { ANYWHERE in the field's bounds, label row included - a field is one target,
      not two. }
    E.Mouse.X := A.Bounds.X;
    E.Mouse.Y := A.Bounds.Y;
    F.HandleEvent(E);
    AssertTrue('clicking the CTA focuses it', A.Focused);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestAnActionIsTheWidthOfItsCaption;
var
  F: TForm;
  A: TFormAction;
  T: TTextField;
  R: TRect;
begin
  { The CTA used to be ARRANGED at the form's full width while Measure said
    caption-sized, so RenderField's FillRect painted a highlight band across the
    whole dialog with the label stranded at its left edge. A button is the size
    of its caption. }
  F := TForm.Create(FTheme);
  try
    T := TTextField.Create(F, 'name');
    T.SetValue('x');
    A := TFormAction.Create(F, 'save', 'save');
    R := Rc(0, 0, 60, 20);
    F.Arrange(R);
    AssertEquals('the action is caption-sized, not form-wide',
      StringWidth('[ save ]'), A.Bounds.W);
    AssertTrue('and still starts at the padded form edge', A.Bounds.X = 1);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestReturnInATextFieldSubmitsTheForm;
var
  F: TForm;
  T: TTextField;
begin
  { TPromptLine CONSUMES Enter and calls its own Submit - which clears the
    field. A TTextField that does not tell the form therefore swallows the key:
    the operator types a name and presses Return and NOTHING IS SUBMITTED. }
  F := TForm.Create(FTheme);
  try
    F.OnSubmit := OnInit;
    T := TTextField.Create(F, 'name');
    T.SetValue('hildi-local');
    T.Focused := True;
    F.HandleEvent(EnterKey);
    AssertEquals('return submitted the form', 1, FSubmitted);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestReturnInATextFieldDoesNotEatTheValue;
var
  F: TForm;
  T: TTextField;
begin
  { The other half of the same bug: TPromptLine.Submit CLEARS its text. If the
    field lets that through, the value the operator just typed is gone by the
    time the form validates. }
  F := TForm.Create(FTheme);
  try
    F.OnSubmit := OnInit;
    T := TTextField.Create(F, 'name');
    T.SetValue('hildi-local');
    T.Focused := True;
    F.HandleEvent(EnterKey);
    AssertEquals('the value survives Return', 'hildi-local', T.Value);
  finally
    F.Free;
  end;
end;

{ --- Parsing helpers --- }

procedure TFormTest.TestParseOptFloatAbsentAndPresent;
var
  V: Double;
  Has: Boolean;
begin
  { Absent is not an error. }
  AssertTrue('empty parses', ParseOptFloat('', V, Has));
  AssertFalse('and is absent', Has);
  AssertTrue('whitespace parses', ParseOptFloat('   ', V, Has));
  AssertFalse('and is absent', Has);
  AssertTrue('a number parses', ParseOptFloat('0.25', V, Has));
  AssertTrue('and is present', Has);
  AssertEquals('with its value', 0.25, V, 0.0001);
  AssertFalse('junk does not parse', ParseOptFloat('abc', V, Has));
end;

procedure TFormTest.TestParseOptIntRejectsAFraction;
var
  V: Integer;
  Has: Boolean;
begin
  AssertFalse('a fraction is not an int', ParseOptInt('1.5', V, Has));
  AssertFalse('so it has no value', Has);
  AssertTrue('a whole number parses', ParseOptInt('42', V, Has));
  AssertEquals('with its value', 42, V);
end;

procedure TFormTest.TestTabSkipsReadOnlyFields;
var
  F: TForm;
  A, RO, C: TTextField;
begin
  F := TForm.Create(FTheme);
  try
    A := TTextField.Create(F, 'a');
    RO := TTextField.Create(F, 'ro');
    RO.ReadOnly := True;
    C := TTextField.Create(F, 'c');
    AssertTrue('starts on a', F.FocusedField = A);
    F.HandleEvent(TabKey);
    { The read-only field is a value to read, not an editable stop: a cursor
      that types nothing is worse than no cursor. }
    AssertTrue('tab skips the read-only field', F.FocusedField = C);
    F.HandleEvent(TabKey);
    { Non-wrapping at the end (the modal's ring takes over there); what matters
      here is that the read-only field is NEVER a landing spot. }
    AssertTrue('and the read-only field is never focused',
      F.FocusedField <> RO);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestShiftTabSkipsReadOnlyFields;
var
  F: TForm;
  A, RO, C: TTextField;
  E: TInputEvent;
begin
  F := TForm.Create(FTheme);
  try
    A := TTextField.Create(F, 'a');
    RO := TTextField.Create(F, 'ro');
    RO.ReadOnly := True;
    C := TTextField.Create(F, 'c');
    F.FocusNext;            { a -> c }
    AssertTrue('on c', F.FocusedField = C);
    E := Default(TInputEvent);
    E.Kind := ikKey;
    E.Key.Kind := kkTab;
    E.Key.Mods := [moShift];
    F.HandleEvent(E);
    AssertTrue('shift-tab skips back over the read-only field to a',
      F.FocusedField = A);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestFocusSeedSkipsALeadingReadOnlyField;
var
  F: TForm;
  RO, B: TTextField;
begin
  F := TForm.Create(FTheme);
  try
    RO := TTextField.Create(F, 'ro');
    RO.ReadOnly := True;
    B := TTextField.Create(F, 'b');
    F.Arrange(Rc(0, 0, 40, 10));
    { The provider form's first field is a pick, but a form whose first field
      were read-only must still seed focus on the first EDITABLE one. }
    AssertTrue('the seed skips the read-only first field', F.FocusedField = B);
    AssertTrue('and b carries the focus', B.Focused);
  finally
    F.Free;
  end;
end;

procedure TFormTest.TestActionsRemainTabStopsBesideReadOnlyFields;
var
  F: TForm;
  RO, T: TTextField;
  A: TFormAction;
begin
  F := TForm.Create(FTheme);
  try
    RO := TTextField.Create(F, 'ro');
    RO.ReadOnly := True;
    T := TTextField.Create(F, 'name');
    A := TFormAction.Create(F, 'save', 'save');
    { Arrange first: the focus seed happens at layout time (see
      TestFocusSeedSkipsALeadingReadOnlyField). Before it, FFocused is just 0. }
    F.Arrange(Rc(0, 0, 40, 10));
    { The read-only skip must not swallow the buttons: the tab order is the
      editable fields plus the actions, in registration order. }
    AssertTrue('starts on the editable field (not the read-only one)',
      F.FocusedField = T);
    F.FocusNext;
    AssertTrue('tab reaches the action', F.FocusedField = A);
    F.FocusNext;
    AssertTrue('and wraps back to the editable field', F.FocusedField = T);
  finally
    F.Free;
  end;
end;

initialization
  RegisterTest(TFormTest);
end.
