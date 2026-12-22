unit HildiProviderForm;
{ The add/edit form for a provider, built on the shared form widgets.

  THE PROVIDER TYPE COMES FIRST. It is the one choice that decides the rest:
  Fireworks.ai and OpenRouter are FIXED connections - their name and base URL
  are facts, so the form fills them in and shows them read-only, leaving only
  the API key to type. OpenAI Compatible is pointed at an endpoint of the
  operator's own, so its name and base URL are editable.

  There is NO MODEL FIELD: a model belongs to an agent (the behaviour), not to
  the connection, and is configured in the agent form.

  Labels and the title are Title Case, like the rest of the dialogs.

  What is left here is only what is genuinely provider-specific: the field list,
  the cross-field rules, and the two host-facing callbacks (error and busy).
  Focus, submission, validation and error rendering belong to TForm. }

{$mode delphi}{$H+}

interface

uses
  Classes, SysUtils,
  TUIBase, TUIInput, TUISurface, TUIWidget, TUITheme,
  TUIWidgetsModal, TUIWidgetsForm,
  HildiStore;

type
  { 'add' | 'save' | 'remove' | 'cancel' }
  TProviderFormAction = procedure(const AAction: string) of object;

  { What the form hands back on save. The host turns this into a row. }
  TProviderFormResult = record
    Name: string;
    Key: string;
    Endpoint: string;
    { Preserved from the row on an edit: the form no longer shows a model (it
      belongs to an agent), so an edit must not erase what is stored. }
    Model: string;
    Secret: string;
    { True when the operator typed a key. False leaves any stored key alone. }
    SecretSet: Boolean;
    { True when the operator asked to REMOVE the stored key. }
    SecretClear: Boolean;
  end;

  TProviderForm = class(TModal)
  private
    FForm: TForm;
    FKey: TPickField;
    FName: TTextField;
    FEndpoint: TTextField;
    FSecret: TSecretField;
    FModelValue: string;
    { The provider key whose defaults were last applied, so a change of pick
      is noticed once and switching away from a fixed vendor can clear the
      values it filled in. }
    FAppliedKey: string;
    FEditing: Boolean;
    FError: string;
    FBusy: Boolean;
    FOnAction: TProviderFormAction;
    procedure RefreshFooter;
    procedure OnFormSubmit(const AValues: TFieldValueArray);
    procedure OnFormInvalid;
    procedure OnFormDirty;
    procedure ApplyProviderDefaults;
  public
    { AKeys is the list of registered provider slugs the form may offer. }
    constructor Create(const ATheme: TTheme; const AKeys: TStringArray;
      AEditing: Boolean);
    destructor Destroy; override;
    procedure LoadFrom(const ARow: TProviderRow);
    function Result_: TProviderFormResult;
    { The host reports a failed connection check here. The form does no I/O.
      A BUSY state holds the modal open and disables submission while a check is
      in flight, so the operator cannot double-submit. }
    procedure SetError(const AText: string);
    procedure SetBusy(AValue: Boolean);
    property Error_: string read FError;
    property Form: TForm read FForm;
    property OnAction: TProviderFormAction read FOnAction write FOnAction;
    function HandleEvent(const E: TInputEvent): Boolean; override;
  protected
    procedure RenderContent(const S: ISurface); override;
    procedure FooterClicked(const AKey: string); override;
  end;

{ The provider slugs this build can speak, in registration order. Exported so
  the host can offer them and so a test can assert the pick offers exactly the
  registered providers - a slug that no adapter resolves is how an unusable row
  gets created. }
function RegisteredProviderKeys: TStringArray;

implementation

uses
  LLMProvider, LLMProviders;

function RegisteredProviderKeys: TStringArray;
var
  Reg: TProviderModelRegistry;
  I: Integer;
begin
  Result := nil;
  Reg := RegisteredProviders;
  for I := 0 to Reg.Count - 1 do
  begin
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Reg[I].Key;
  end;
end;

constructor TProviderForm.Create(const ATheme: TTheme;
  const AKeys: TStringArray; AEditing: Boolean);
var
  Labels: TStringArray;
  I: Integer;
  P: TLLMProvider;
begin
  FEditing := AEditing;
  FModelValue := '';
  FAppliedKey := '';
  FForm := TForm.Create(ATheme);

  { FIRST: the provider type. A PICK, not a text box - the slug must be one
    this build can speak. The VALUES are the slugs; the LABELS are the vendors'
    display names ("Fireworks.ai", "OpenRouter", "OpenAI Compatible"). }
  SetLength(Labels, Length(AKeys));
  for I := 0 to High(AKeys) do
  begin
    P := ProviderByKey(AKeys[I]);
    if P <> nil then
      Labels[I] := P.DisplayName
    else
      Labels[I] := AKeys[I];
  end;
  FKey := TPickField.Create(FForm, 'provider');
  FKey.LabelText := 'Provider (ctrl+r)';
  FKey.SetLabelledItems(AKeys, Labels);

  FName := TTextField.Create(FForm, 'name');
  FName.LabelText := 'Name';
  FName.Required := True;

  FEndpoint := TTextField.Create(FForm, 'endpoint');
  FEndpoint.LabelText := 'Base URL';

  { Masked by the field itself; Clear() exists because '' cannot mean both
    "leave it" and "delete it". }
  FSecret := TSecretField.Create(FForm, 'secret');
  FSecret.LabelText := 'API Key (ctrl+x to clear)';

  { NO AddField here. Each field registered itself in its own Create (TFormField.
    Create calls AForm.AddField(Self)), and AddField RAISES on a duplicate name -
    so explicit AddField calls made the dialog die the moment it opened. }
  FForm.OnSubmit := OnFormSubmit;
  FForm.OnInvalid := OnFormInvalid;
  FForm.OnDirty := OnFormDirty;

  { SCROLLABLE: a form taller than the dialog scrolls instead of clip-
    ping. The bar only appears on overflow (smAuto) and sits on the right
    border with its track hidden, so only the thick thumb shows - the
    chat scrollbar's look. }
  inherited Create(ATheme, FForm, True);
  SetMaxWidth(FormMaxWidth);
  if AEditing then
    SetTitle('Edit Provider')
  else
    SetTitle('Add Provider');
  RefreshFooter;
  { The first selection decides the rest of the form. }
  ApplyProviderDefaults;
end;

destructor TProviderForm.Destroy;
begin
  { FForm owns its fields, and the modal owns FForm - see TModal's constructor,
    which takes ownership of the content widget. }
  inherited Destroy;
end;

procedure TProviderForm.RefreshFooter;
begin
  if FEditing then
    SetFooter('ctrl+x clear key   ctrl+d remove   enter save   esc cancel')
  else
    SetFooter('enter add   esc cancel');
end;

{ Fill the KNOWN fields from the selected provider and lock them, or unlock
  them for a provider the operator has to configure (OpenAI Compatible). }
procedure TProviderForm.ApplyProviderDefaults;
var
  Key: string;
  P, Prev: TLLMProvider;
begin
  Key := FKey.Value;
  if Key = FAppliedKey then
    Exit;
  P := ProviderByKey(Key);
  if (P <> nil) and P.FixedConnection then
  begin
    { A known vendor: the name and base URL are facts, filled in and locked. }
    FName.SetValue(P.DisplayName);
    FEndpoint.SetValue(P.DefaultEndpoint);
    FName.ReadOnly := True;
    FEndpoint.ReadOnly := True;
  end
  else
  begin
    FName.ReadOnly := False;
    FEndpoint.ReadOnly := False;
    { Switching away from a fixed vendor: do not leave its name and URL in
      fields the operator can now edit. Clear them - but only when they still
      hold the old vendor's values, so nothing typed is lost. }
    Prev := nil;
    if FAppliedKey <> '' then
      Prev := ProviderByKey(FAppliedKey);
    if (Prev <> nil) and Prev.FixedConnection then
    begin
      if FName.Value = Prev.DisplayName then
        FName.SetValue('');
      if FEndpoint.Value = Prev.DefaultEndpoint then
        FEndpoint.SetValue('');
    end;
  end;
  FAppliedKey := Key;
end;

procedure TProviderForm.OnFormDirty;
begin
  { Any field changed. The only thing this form reacts to is the provider
    pick: it decides the known fields. }
  ApplyProviderDefaults;
end;

procedure TProviderForm.LoadFrom(const ARow: TProviderRow);
begin
  { SetValue, not typed text: the field's job is to hold a string, and a form
    seeding a field is not the same operation as the operator typing into it. }
  FModelValue := ARow.Model;
  FKey.SetValue(ARow.Key);
  if (ARow.Key <> '') and (FKey.Value <> ARow.Key) then
  begin
    { A key this build does not register (an unusable row): keep it selectable
      so an edit does not silently turn the row into some other provider. }
    FKey.AppendItem(ARow.Key, ARow.Key);
    FKey.SetValue(ARow.Key);
  end;
  { Re-apply for the loaded key: a fixed vendor gets its known fields, an
    editable one gets the row's own values. }
  FAppliedKey := '';
  ApplyProviderDefaults;
  if not FName.ReadOnly then
    FName.SetValue(ARow.Name);
  if not FEndpoint.ReadOnly then
    FEndpoint.SetValue(ARow.Endpoint);
end;

procedure TProviderForm.SetError(const AText: string);
begin
  FError := AText;
end;

procedure TProviderForm.SetBusy(AValue: Boolean);
begin
  FBusy := AValue;
end;

function TProviderForm.Result_: TProviderFormResult;
begin
  Result := Default(TProviderFormResult);
  Result.Name := Trim(FName.Value);
  Result.Key := Trim(FKey.Value);
  Result.Endpoint := Trim(FEndpoint.Value);
  Result.Model := FModelValue;
  Result.Secret := FSecret.Value;
  Result.SecretSet := Result.Secret <> '';
  Result.SecretClear := FSecret.WantsClear;
end;

{ The form validated everything already; this is the emission path. }
procedure TProviderForm.OnFormSubmit(const AValues: TFieldValueArray);
begin
  if FBusy then
    Exit;
  FError := '';
  if Assigned(FOnAction) then
  begin
    if FEditing then
      FOnAction('save')
    else
      FOnAction('add');
  end;
end;

procedure TProviderForm.OnFormInvalid;
var
  First: TFormField;
begin
  { Focus the first bad field rather than only colouring it: the operator should
    not have to hunt for what the form is complaining about. }
  First := FForm.FirstInvalid;
  if First <> nil then
    FForm.FocusNext;
end;

function TProviderForm.HandleEvent(const E: TInputEvent): Boolean;
begin
  if E.Kind = ikKey then
  begin
    if (E.Key.Kind = kkChar) and (moCtrl in E.Key.Mods) then
    begin
      if (E.Key.Ch = 'd') or (E.Key.Ch = 'D') then
      begin
        if FEditing and Assigned(FOnAction) then
          FOnAction('remove');
        Exit(True);
      end;
      if (E.Key.Ch = 'r') or (E.Key.Ch = 'R') then
      begin
        FKey.Cycle(1);
        { Cycle does not notify the form, so apply the pick's defaults here. }
        ApplyProviderDefaults;
        Exit(True);
      end;
      if FEditing and ((E.Key.Ch = 'x') or (E.Key.Ch = 'X')) then
      begin
        { Loud on purpose: a chord that silently arms a destructive change is
          worse than one that says so. }
        FSecret.Clear;
        FError := 'the stored key will be removed on save';
        Exit(True);
      end;
    end;
    if E.Key.Kind = kkEscape then
    begin
      if Assigned(FOnAction) then
        FOnAction('cancel');
      Exit(True);
    end;
  end;
  { Everything else - Tab, arrows, typing, Enter - belongs to the form, which
    routes it to the focused field and calls Submit on Enter. That is the whole
    point of the shared component: this unit no longer knows how focus works. }
  Result := inherited HandleEvent(E);
end;

procedure TProviderForm.RenderContent(const S: ISurface);
var
  Inner: TRect;
  Y: Integer;
  MsgAttr: TAttr;
begin
  inherited RenderContent(S);
  { A message the FORM cannot know: the host's connection check. Field-level
    errors are painted by the fields themselves. }
  Inner := InnerRect;
  Y := FForm.Bounds.Y + FForm.Bounds.H;
  if Y < Inner.Y + Inner.H then
  begin
    MsgAttr := OnBg(Theme.Accent, Theme.Bg);
    if FBusy then
      PutText(S, Inner.X, Y, 'checking connection...', MsgAttr)
    else if FError <> '' then
      PutText(S, Inner.X, Y, UnicodeString(FError), MsgAttr);
  end;
end;

procedure TProviderForm.FooterClicked(const AKey: string);
begin
  if (AKey = 'ctrl+x') and FEditing then
  begin
    FSecret.Clear;
    FError := 'the stored key will be removed on save';
  end
  else if AKey = 'ctrl+d' then
  begin
    if FEditing and Assigned(FOnAction) then
      FOnAction('remove');
  end
  else if AKey = 'enter' then
    FForm.Submit
  else if AKey = 'esc' then
  begin
    if Assigned(FOnAction) then
      FOnAction('cancel');
  end
  else
    inherited FooterClicked(AKey);
end;

end.
