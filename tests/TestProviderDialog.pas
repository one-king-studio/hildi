unit TestProviderDialog;
{ Tests for the /provider list assembly. Pure: no dialog, no store, no network.

  These pin the three facts most likely to be wrong and least likely to be
  noticed: which provider is active, whether a row's slug resolves, and that a
  row which CANNOT resolve is still shown rather than silently dropped. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, fpcunit, testregistry, HildiStore, HildiProviderDialog,
  TUIBase, TUIInput, TUITheme, TUIWidgetsForm, HildiProviderForm;

type
  TProviderDialogTest = class(TTestCase)
  private
    function MakeRow(const AName, AKey, AModel: string): TProviderRow;
    function ItemsOf(const ARows: TProviderRowArray): TProviderListItemArray;
  published
    procedure TestSummaryNamesSlugAndModel;
    
    procedure TestAProviderWithNoAdapterIsShownUnusable;
    procedure TestAnEmptyKeyIsUnusable;
    procedure TestTheActiveProviderIsMarked;
    procedure TestAnUnnamedRowIsSkipped;
    procedure TestAnEmptyStoreGivesNoItems;
    procedure TestASecretNeverAppearsInASummary;
    { THE ONE THAT WAS MISSING. Nothing constructed the form, so a crash at
      construction - the five duplicate AddField calls - could sit on main with
      a green gate. Constructing it is the whole test. }
    procedure TestTheFormCanBeConstructed;
    { The provider TYPE comes first and decides the rest: a fixed vendor fills
      in its name and base URL read-only; OpenAI Compatible leaves them to the
      operator. }
    procedure TestProviderTypeIsTheFirstField;
    procedure TestAFixedProviderLocksNameAndBaseUrl;
    procedure TestOpenAICompatibleLeavesNameAndBaseUrlEditable;
    procedure TestTheFormHasNoModelField;
    procedure TestFormLabelsAndTitleAreTitleCase;
  end;

implementation

{ Every slug resolves except the ones a test deliberately denies. }
function AnyAdapter(const AKey: string): Boolean;
begin
  Result := (AKey = 'fireworks') or (AKey = 'openrouter') or (AKey = 'openai');
end;

function NoAdapter(const AKey: string): Boolean;
begin
  Result := False;
end;

function TProviderDialogTest.MakeRow(const AName, AKey, AModel: string): TProviderRow;
begin
  Result := Default(TProviderRow);
  Result.Name := AName;
  Result.Key := AKey;
  Result.Model := AModel;
end;

function TProviderDialogTest.ItemsOf(
  const ARows: TProviderRowArray): TProviderListItemArray;
begin
  Result := ProviderListItems(ARows, AnyAdapter);
end;

{ A ctrl+<char> key event, the chord the provider form uses to cycle its pick. }
function CtrlKey(const ACh: string): TInputEvent;
begin
  Result := Default(TInputEvent);
  Result.Kind := ikKey;
  Result.Key.Kind := kkChar;
  Result.Key.Ch := UnicodeString(ACh);
  Result.Key.Mods := [moCtrl];
end;

procedure TProviderDialogTest.TestSummaryNamesSlugAndModel;
var
  R: TProviderRow;
begin
  { A provider is a CONNECTION: slug and model. Sampling parameters are not part
    of it - they belong to an agent - so the summary deliberately stops here. }
  R := MakeRow('work', 'openrouter', 'openai/gpt-4o');
  AssertEquals('slug and model',
    'openrouter - openai/gpt-4o', ProviderSummary(R));
end;

procedure TProviderDialogTest.TestAProviderWithNoAdapterIsShownUnusable;
var
  Rows: TProviderRowArray;
  Items: TProviderListItemArray;
begin
  { THE regression that matters. A row naming a slug with no adapter cannot be
    spoken to. Hiding it would make a broken configuration invisible; showing it
    as unusable is what lets the operator fix it. }
  SetLength(Rows, 1);
  Rows[0] := MakeRow('stale', 'not-a-real-provider', 'm');
  Items := ItemsOf(Rows);
  AssertEquals('still listed', 1, Length(Items));
  AssertFalse('and marked unusable', Items[0].Usable);
  AssertEquals('with the reason, not a summary', NoAdapterReason,
    Items[0].Summary);
end;

procedure TProviderDialogTest.TestAnEmptyKeyIsUnusable;
var
  Rows: TProviderRowArray;
  Items: TProviderListItemArray;
begin
  { A row with no Key predates the Name/Key split, or was written by hand. It is
    not a provider we can speak to, and guessing a slug for it would be worse. }
  SetLength(Rows, 1);
  Rows[0] := MakeRow('legacy', '', 'm');
  Items := ProviderListItems(Rows, AnyAdapter);
  AssertEquals('listed', 1, Length(Items));
  AssertFalse('unusable', Items[0].Usable);
end;

procedure TProviderDialogTest.TestTheActiveProviderIsMarked;
var
  Rows: TProviderRowArray;
  Items: TProviderListItemArray;
begin
  SetLength(Rows, 2);
  Rows[0] := MakeRow('a', 'fireworks', 'm1');
  Rows[0].Active := False;
  Rows[1] := MakeRow('b', 'openrouter', 'm2');
  Rows[1].Active := True;
  Items := ItemsOf(Rows);
  AssertFalse('first is not active', Items[0].Active);
  AssertTrue('second is', Items[1].Active);
end;

procedure TProviderDialogTest.TestAnUnnamedRowIsSkipped;
var
  Rows: TProviderRowArray;
  Items: TProviderListItemArray;
begin
  { Activation and deletion are BY NAME, so an unnamed row is something the
    operator cannot act on. Shown, it would be a dead entry. }
  SetLength(Rows, 2);
  Rows[0] := MakeRow('', 'fireworks', 'm');
  Rows[1] := MakeRow('real', 'fireworks', 'm');
  Items := ItemsOf(Rows);
  AssertEquals('only the named one', 1, Length(Items));
  AssertEquals('and it is the real one', 'real', Items[0].Name);
end;

procedure TProviderDialogTest.TestAnEmptyStoreGivesNoItems;
var
  Items: TProviderListItemArray;
begin
  Items := ProviderListItems(nil, AnyAdapter);
  AssertEquals('no items', 0, Length(Items));
end;

procedure TProviderDialogTest.TestASecretNeverAppearsInASummary;
var
  R: TProviderRow;
  S: string;
begin
  { The summary is built from the row, and the row has no secret field - the key
    lives in `settings` (Stage 2). This test exists so that stays true if anyone
    later adds a convenient field. }
  R := MakeRow('work', 'openrouter', 'openai/gpt-4o');
  S := ProviderSummary(R);
  AssertTrue('no bearer', Pos('Bearer', S) = 0);
  AssertTrue('no sk- prefix', Pos('sk-', S) = 0);
end;

procedure TProviderDialogTest.TestTheFormCanBeConstructed;
var
  Form: TProviderForm;
  Keys: TStringArray;
begin
  { TFormField.Create registers the field with its form, and TForm.AddField
    RAISES on a duplicate name. The form used to call AddField after every
    Create, so it died the moment the dialog opened - and no test noticed,
    because no test ever constructed it. }
  SetLength(Keys, 2);
  Keys[0] := 'fireworks';
  Keys[1] := 'openrouter';
  Form := nil;
  try
    Form := TProviderForm.Create(DarkTheme, Keys, False);
    AssertTrue('constructed without raising', Form <> nil);
  finally
    Form.Free;
  end;
end;

procedure TProviderDialogTest.TestProviderTypeIsTheFirstField;
var
  Form: TProviderForm;
  Keys: TStringArray;
begin
  SetLength(Keys, 3);
  Keys[0] := 'fireworks';
  Keys[1] := 'openrouter';
  Keys[2] := 'openai';
  Form := TProviderForm.Create(DarkTheme, Keys, False);
  try
    { The pick is registered first, so it is the first field the operator sees
      and the first tab stop. Everything below depends on what it holds. }
    AssertTrue('the type pick is field 0',
      Form.Form.FieldAt(0) is TPickField);
    AssertEquals('the pick is keyed by the slug', 'provider',
      Form.Form.FieldAt(0).FieldName);
    AssertEquals('three provider types offered', 3,
      TPickField(Form.Form.FieldAt(0)).ItemCount);
    AssertEquals('the pick shows a display name, not the slug',
      'Fireworks.ai', TPickField(Form.Form.FieldAt(0)).SelectedLabel);
    AssertEquals('while the value is the slug', 'fireworks',
      TPickField(Form.Form.FieldAt(0)).Value);
  finally
    Form.Free;
  end;
end;

procedure TProviderDialogTest.TestAFixedProviderLocksNameAndBaseUrl;
var
  Form: TProviderForm;
  Keys: TStringArray;
begin
  SetLength(Keys, 2);
  Keys[0] := 'fireworks';
  Keys[1] := 'openrouter';
  Form := TProviderForm.Create(DarkTheme, Keys, False);
  try
    { Fireworks is a fixed connection: its name and base URL are facts, filled
      in and read-only, leaving only the API key to type. }
    AssertTrue('name is filled from the provider',
      Pos('Fireworks', Form.Form.ValueOf('name')) > 0);
    AssertTrue('name is read-only', Form.Form.FieldNamed('name').ReadOnly);
    AssertTrue('base URL is read-only',
      Form.Form.FieldNamed('endpoint').ReadOnly);
    AssertTrue('base URL is the vendor default',
      Pos('api.fireworks.ai', Form.Form.ValueOf('endpoint')) > 0);
    AssertFalse('the API key is editable',
      Form.Form.FieldNamed('secret').ReadOnly);

    { Switching the pick with ctrl+r refills the known fields: OpenRouter's own
      name and endpoint, still read-only. }
    Form.HandleEvent(CtrlKey('r'));
    AssertEquals('the pick changed', 'openrouter',
      Form.Form.FieldNamed('provider').Value);
    AssertEquals('name follows the vendor', 'OpenRouter',
      Form.Form.ValueOf('name'));
    AssertTrue('its base URL too',
      Pos('openrouter.ai', Form.Form.ValueOf('endpoint')) > 0);
    AssertTrue('and both stay read-only', Form.Form.FieldNamed('name').ReadOnly
      and Form.Form.FieldNamed('endpoint').ReadOnly);
  finally
    Form.Free;
  end;
end;

procedure TProviderDialogTest.TestOpenAICompatibleLeavesNameAndBaseUrlEditable;
var
  Form: TProviderForm;
  Keys: TStringArray;
begin
  SetLength(Keys, 2);
  Keys[0] := 'fireworks';
  Keys[1] := 'openai';
  Form := TProviderForm.Create(DarkTheme, Keys, False);
  try
    { OpenAI Compatible is the operator's own endpoint: the pick unlocks the
      name and base URL, and clears the Fireworks values it had filled in. }
    Form.HandleEvent(CtrlKey('r'));
    AssertEquals('the pick is the compatible type', 'openai',
      Form.Form.FieldNamed('provider').Value);
    AssertFalse('name is editable', Form.Form.FieldNamed('name').ReadOnly);
    AssertFalse('base URL is editable',
      Form.Form.FieldNamed('endpoint').ReadOnly);
    AssertEquals('the previous vendor name was cleared', '',
      Form.Form.ValueOf('name'));
    AssertEquals('and its base URL too', '', Form.Form.ValueOf('endpoint'));
  finally
    Form.Free;
  end;
end;

procedure TProviderDialogTest.TestTheFormHasNoModelField;
var
  Form: TProviderForm;
  Keys: TStringArray;
begin
  SetLength(Keys, 1);
  Keys[0] := 'fireworks';
  Form := TProviderForm.Create(DarkTheme, Keys, False);
  try
    { A model belongs to an agent, not to a connection - so there is NO model
      field on the provider form. }
    AssertTrue('no model field', Form.Form.FieldNamed('model') = nil);
    AssertEquals('the four fields are provider, name, endpoint, secret', 4,
      Form.Form.FieldCount);
  finally
    Form.Free;
  end;
end;

procedure TProviderDialogTest.TestFormLabelsAndTitleAreTitleCase;
var
  Form: TProviderForm;
  Keys: TStringArray;
begin
  SetLength(Keys, 1);
  Keys[0] := 'fireworks';
  Form := TProviderForm.Create(DarkTheme, Keys, False);
  try
    AssertEquals('Title Case title', 'Add Provider', Form.Title);
    AssertEquals('Title Case name label', 'Name',
      Form.Form.FieldNamed('name').LabelText);
    AssertEquals('base URL label', 'Base URL',
      Form.Form.FieldNamed('endpoint').LabelText);
    AssertTrue('API Key label starts uppercase',
      Pos('API Key', Form.Form.FieldNamed('secret').LabelText) = 1);
    AssertTrue('Provider label starts uppercase',
      Pos('Provider', Form.Form.FieldNamed('provider').LabelText) = 1);
  finally
    Form.Free;
  end;
end;

initialization
  RegisterTest(TProviderDialogTest);
end.
