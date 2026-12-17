unit HildiAgentForm;
{ The add/edit form for an agent, built on the shared form widgets.

  THIS UNIT USED TO HAND-ROLL EVERYTHING: nine TPromptLines in a TContainer, an
  index-based focus cycle with a wrap, validation in the widget, a SetError/
  SetBusy pair. That was ~450 lines duplicating what TUIWidgetsForm provides - and
  it was the THIRD copy, which is what made the shared component inevitable.

  What is left is only what is genuinely agent-specific: the field list, the
  cross-field rule (a model needs a provider), and the two host-facing callbacks
  (error and busy). Focus, submission, validation and error rendering belong to
  TForm and its fields.

  The fields are the provider's PLUS the agent-specific ones, minus the secret:

    name, provider, model          the identity fields
    behaviour                      the system prompt - what makes an agent an agent
    reasoning effort, tier         tuning that is not discoverable from any
                                   catalogue, so it can only be operator-set
    temperature, top_p, max_tokens optional sampling, tri-state

  NO API KEY FIELD. A secret belongs to the connection, not to a behaviour - two
  agents can share one provider, and one key. That is why the provider row owns
  it and this form does not.

  The PUBLIC CONTRACT IS UNCHANGED so the host keeps compiling: Create,
  LoadFrom, Result_, OnNextProvider, SetError, SetBusy, OnAction. }

{$mode delphi}{$H+}

interface

uses
  Classes, SysUtils,
  TUIBase, TUIInput, TUISurface, TUIWidget, TUITheme,
  TUIWidgetsModal, TUIWidgetsForm,
  HildiStore;

type
  { 'add' | 'save' | 'remove' | 'cancel' }
  TAgentFormAction = procedure(const AAction: string) of object;

  { What the form hands back on save. The host turns this into a TAgentRow. }
  TAgentFormResult = record
    Name: string;
    ProviderName: string;
    Model: string;
    SystemPrompt: string;
    ReasoningEffort: string;
    Tier: string;
    { Each optional parameter carries its own Has flag because an unset parameter
      is NOT zero: a temperature of 0 is a real, very different setting. An empty
      box means "omit the key from the request", and that survives to the wire. }
    Temperature: Double;  HasTemperature: Boolean;
    TopP: Double;         HasTopP: Boolean;
    MaxTokens: Integer;   HasMaxTokens: Boolean;
  end;

  { A MODEL IS ONLY MEANINGFUL WITH A PROVIDER. 'openai/gpt-4o' names a model in
    OpenRouter's namespace; the same id means something else - or nothing -
    under another provider. So the two are a PAIR: either both are given, or
    neither is. Half a pair is refused rather than saved, because it would
    resolve to whatever the other half happened to be at prompt time.

    This reads its sibling through ValueOf, which is the reason a field keeps a
    form link at all. NEITHER given is fine: the agent then inherits the active
    selection, which is the common case - most agents name no model. }
  TAgentModelField = class(TTextField)
  protected
    function FieldValid: Boolean; override;
  public
    function ErrorText: string; override;
  end;

  TAgentForm = class(TModal)
  private
    FForm: TForm;
    FName, FModel, FPrompt: TTextField;
    FEffort, FTier: TTextField;
    FProvider: TPickField;
    FTemp, FTopP, FMaxTok: TNumberField;
    FEditing: Boolean;
    FError: string;
    FBusy: Boolean;
    FProviders: TStringArray;
    FOnAction: TAgentFormAction;
    procedure RefreshFooter;
    procedure OnFormSubmit(const AValues: TFieldValueArray);
    procedure OnFormInvalid;
  public
    { AProviders is the list of configured provider names the form may offer. }
    constructor Create(const ATheme: TTheme; const AProviders: TStringArray;
      AEditing: Boolean);
    destructor Destroy; override;
    { Fill the fields for an edit. Ignored for an add. }
    procedure LoadFrom(const ARow: TAgentRow);
    function Result_: TAgentFormResult;
    { ctrl+p cycles to the next configured provider. A PICK rather than free
      text: a provider name that does not exist is a broken agent, and the list
      is short enough to cycle. }
    function OnNextProvider: Boolean;
    procedure SetError(const AText: string);
    procedure SetBusy(AValue: Boolean);
    property Error_: string read FError;
    property OnAction: TAgentFormAction read FOnAction write FOnAction;
    function HandleEvent(const E: TInputEvent): Boolean; override;
  protected
    procedure RenderContent(const S: ISurface); override;
    procedure FooterClicked(const AKey: string); override;
  end;

implementation

{ --- TAgentModelField ---------------------------------------------------- }

function TAgentModelField.FieldValid: Boolean;
var
  Prov: string;
begin
  Result := inherited FieldValid;
  if not Result then
    Exit;
  Prov := Trim(Form.ValueOf('provider'));
  { Exactly one half filled is the broken state. Both filled or both empty pass. }
  if (Trim(Value) <> '') <> (Prov <> '') then
    Exit(False);
  Result := True;
end;

function TAgentModelField.ErrorText: string;
begin
  if FieldValid then
    Exit('');
  if Trim(Value) <> '' then
    Result := 'a model needs a provider'
  else
    Result := 'a provider needs a model';
end;

{ --- TAgentForm --------------------------------------------------------- }

constructor TAgentForm.Create(const ATheme: TTheme;
  const AProviders: TStringArray; AEditing: Boolean);
var
  Items: TStringArray;
  I: Integer;
begin
  FProviders := AProviders;
  FEditing := AEditing;
  FForm := TForm.Create(ATheme);
  { Fields register with the form at construction; a duplicate name is refused
    there rather than discovered at submit. No AddField here - see the provider
    form, where calling both made the dialog die the moment it opened. }

  FName := TTextField.Create(FForm, 'name');
  FName.LabelText := 'name';
  FName.Required := True;

  { A PICK WITH AN EXPLICIT EMPTY FIRST CHOICE. The provider is OPTIONAL - no
    provider means "inherit the active selection" - and a pick that can only
    choose from its items would make that state unreachable. }
  SetLength(Items, Length(AProviders) + 1);
  Items[0] := '';
  for I := 0 to High(AProviders) do
    Items[I + 1] := AProviders[I];
  FProvider := TPickField.Create(FForm, 'provider');
  FProvider.LabelText := 'provider (ctrl+p)';
  FProvider.SetItems(Items);

  FModel := TAgentModelField.Create(FForm, 'model');
  FModel.LabelText := 'model';

  FPrompt := TTextField.Create(FForm, 'behaviour');
  FPrompt.LabelText := 'behaviour';

  FEffort := TTextField.Create(FForm, 'effort');
  FEffort.LabelText := 'reasoning effort';

  FTier := TTextField.Create(FForm, 'tier');
  FTier.LabelText := 'tier';

  { Each optional number says so, because an EMPTY BOX is the honest "not
    configured" - never a zero typed in by default. }
  FTemp := TNumberField.Create(FForm, 'temperature');
  FTemp.LabelText := 'temperature (opt)';
  FTemp.SetMin(0);
  FTemp.SetMax(2);

  FTopP := TNumberField.Create(FForm, 'top_p');
  FTopP.LabelText := 'top_p (opt)';
  FTopP.SetMin(0);
  FTopP.SetMax(1);

  FMaxTok := TNumberField.Create(FForm, 'max_tokens');
  FMaxTok.LabelText := 'max tokens (opt)';
  FMaxTok.Whole := True;
  FMaxTok.SetMin(1);

  FForm.OnSubmit := OnFormSubmit;
  FForm.OnInvalid := OnFormInvalid;

  { SCROLLABLE: a form taller than the dialog scrolls instead of clip-
    ping. The bar only appears on overflow (smAuto) and sits on the right
    border with its track hidden, so only the thick thumb shows - the
    chat scrollbar's look. }
  inherited Create(ATheme, FForm, True);
  SetMaxWidth(FormMaxWidth);
  if AEditing then
    SetTitle('edit agent')
  else
    SetTitle('add agent');
  RefreshFooter;
end;

destructor TAgentForm.Destroy;
begin
  { FForm owns its fields, and the modal owns FForm - see TModal's constructor,
    which takes ownership of the content widget. }
  inherited Destroy;
end;

procedure TAgentForm.RefreshFooter;
begin
  if FEditing then
    SetFooter('ctrl+d remove   enter save   esc cancel')
  else
    SetFooter('enter add   esc cancel');
end;

procedure TAgentForm.LoadFrom(const ARow: TAgentRow);
var
  Items: TStringArray;
  I: Integer;
begin
  { SetValue, not typed text: the field's job is to hold a string, and a form
    seeding a field is not the same operation as the operator typing into it. }
  FName.SetValue(ARow.Name);
  FProvider.SetValue(ARow.ProviderName);
  if (ARow.ProviderName <> '') and (FProvider.Value <> ARow.ProviderName) then
  begin
    { The row names a provider this list does not carry - deleted since, or a
      bad row. Keep the name SELECTABLE, so the operator sees the truth instead
      of a silent "none" that would save the agent with no provider at all. }
    SetLength(Items, Length(FProviders) + 2);
    Items[0] := '';
    for I := 0 to High(FProviders) do
      Items[I + 1] := FProviders[I];
    Items[High(Items)] := ARow.ProviderName;
    FProvider.SetItems(Items);
    FProvider.SetValue(ARow.ProviderName);
  end;
  FModel.SetValue(ARow.Model);
  FPrompt.SetValue(ARow.SystemPrompt);
  FEffort.SetValue(ARow.ReasoningEffort);
  FTier.SetValue(ARow.Tier);
  { An unset parameter loads as an EMPTY BOX, not '0'. Writing '0.0' into an
    unset temperature would turn "not configured" into "deliberately
    deterministic" the moment the operator saved anything else. }
  if ARow.HasTemperature then
    FTemp.SetValue(FloatToStrF(ARow.Temperature, ffGeneral, 6, 0));
  if ARow.HasTopP then
    FTopP.SetValue(FloatToStrF(ARow.TopP, ffGeneral, 6, 0));
  if ARow.HasMaxTokens then
    FMaxTok.SetValue(IntToStr(ARow.MaxTokens));
end;

function TAgentForm.OnNextProvider: Boolean;
begin
  FProvider.Cycle(1);
  Result := True;
end;

procedure TAgentForm.SetError(const AText: string);
begin
  FError := AText;
end;

procedure TAgentForm.SetBusy(AValue: Boolean);
begin
  FBusy := AValue;
end;

function TAgentForm.Result_: TAgentFormResult;
begin
  Result := Default(TAgentFormResult);
  Result.Name := Trim(FName.Value);
  Result.ProviderName := Trim(FProvider.Value);
  Result.Model := Trim(FModel.Value);
  Result.SystemPrompt := FPrompt.Value;
  Result.ReasoningEffort := Trim(FEffort.Value);
  Result.Tier := Trim(FTier.Value);
  { HasValue comes from the FIELD, which committed during submit: an empty box
    is ABSENT and a typed 0 stays a configured zero. Nothing is re-parsed here,
    so "empty is not zero" has one implementation. }
  Result.HasTemperature := FTemp.HasValue;
  Result.Temperature := FTemp.AsFloat;
  Result.HasTopP := FTopP.HasValue;
  Result.TopP := FTopP.AsFloat;
  Result.HasMaxTokens := FMaxTok.HasValue;
  Result.MaxTokens := FMaxTok.AsInteger;
end;

{ The form validated everything already - including the pair rule, which the
  model field decides through ValueOf. This is the emission path. }
procedure TAgentForm.OnFormSubmit(const AValues: TFieldValueArray);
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

procedure TAgentForm.OnFormInvalid;
begin
  { The field paints its own error; nothing to say here. }
end;

function TAgentForm.HandleEvent(const E: TInputEvent): Boolean;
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
      if (E.Key.Ch = 'p') or (E.Key.Ch = 'P') then
        Exit(OnNextProvider);
    end;
    if E.Key.Kind = kkEscape then
    begin
      if Assigned(FOnAction) then
        FOnAction('cancel');
      Exit(True);
    end;
  end;
  { Everything else - Tab, shift-tab, arrows, typing, Enter, the pick's dropdown
    - belongs to the form, which routes it to the focused field and submits on
    Enter. That is the whole point of the shared component: this unit no longer
    knows how focus works. }
  Result := inherited HandleEvent(E);
end;

procedure TAgentForm.RenderContent(const S: ISurface);
var
  Inner: TRect;
  Y: Integer;
  MsgAttr: TAttr;
begin
  inherited RenderContent(S);
  { A message the FORM cannot know: the host's failure. Field-level errors are
    painted by the fields themselves. Below the form's real height, because the
    fields are not all one row tall. }
  Inner := InnerRect;
  Y := FForm.Bounds.Y + FForm.Bounds.H;
  if Y < Inner.Y + Inner.H then
  begin
    MsgAttr := OnBg(Theme.Accent, Theme.Bg);
    if FBusy then
      PutText(S, Inner.X, Y, 'working...', MsgAttr)
    else if FError <> '' then
      PutText(S, Inner.X, Y, UnicodeString(FError), MsgAttr);
  end;
end;

procedure TAgentForm.FooterClicked(const AKey: string);
begin
  if AKey = 'ctrl+d' then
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
