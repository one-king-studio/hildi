unit TestLLM;
{ fpcunit tests for LLMClient, driven entirely by a fake transport
  that replays canned SSE chunks. No network access. }

{$mode delphi}{$H+}

interface

uses
  Classes, SysUtils, ctypes, fpcunit, testregistry, fpjson, jsonparser,
  LLMClient, LLMProvider, LLMProviders, LLMFakes;

type
  TTextCollector = class
  private
    FText: string;
    FSawText: Boolean;
    FChunkCount: Integer;
    FSawTextAfterFirstChunk: Boolean;
  public
    procedure OnText(const AText: string);
    procedure AfterChunk(Sender: TObject);
    property Text: string read FText;
    property SawText: Boolean read FSawText;
    property SawTextAfterFirstChunk: Boolean read FSawTextAfterFirstChunk;
  end;

  { Sleeps once, after the first chunk, so a timing test can measure a
    non-zero time-to-first-token deterministically. }
  TDelayAfterFirstChunk = class
  private
    FMs: Integer;
    FSlept: Boolean;
  public
    constructor Create(AMs: Integer);
    procedure AfterChunk(Sender: TObject);
  end;

  { Stands in for the domain's resolver. Records what it was asked to resolve,
    and fails on demand, so a test can drive both the hydrated path and the
    placeholder path without a database. }
  TFakeResolver = class(TInterfacedObject, IImageResolver)
  private
    FUrl: string;
    FReason: string;
    FFail: Boolean;
  public
    ResolveCount: Integer;
    LastRef: string;
    LastDetail: string;
    constructor Create(const AUrl: string);
    class function Failing(const AReason: string): IImageResolver;
    function Resolve(const AAttachment: TAttachment;
      out AUrl, AReason: string): Boolean;
  end;

  TLLMClientTest = class(TTestCase)
  private
    function MakeClient(out AFake: TFakeTransport;
      const AModel, AKey: string): TLLMClient;
    function UserRequest(const AText: string): TChatRequest;
    { The fixed conversation the golden pins: a system turn, a user turn, an
      assistant tool call and its tool result. The last two are the shapes a
      naive rewrite of content into parts breaks first. }
    function GoldenConversation: TChatRequest;
    function SendGolden(out ABody: string): Boolean;
    { Phase 2 helpers: build a one-message request carrying attachments, send
      it through the fake transport, and pull `content` back out of the body. }
    function RequestWith(const AText: string;
      const AAtts: array of TAttachment;
      AResolver: IImageResolver): TChatRequest;
    function SendRequest(const AReq: TChatRequest;
      out ABody: string): Boolean;
    function ContentOf(const ABody: string): TJSONData;
    function GoldenPath: string;
    function GoldenExpected: string;
  protected
    procedure TearDown; override;
  published
    procedure TestConfigResolutionPrefersExplicit;
    procedure TestConfigResolutionReadsEnvironment;
    { Phase 0 of Attachments: the text-only request body is pinned byte for
      byte, so every later phase has to prove it paid nothing. }
    procedure TestTextOnlyRequestBodyMatchesGolden;
    procedure TestGoldenGoesRedOnAReorderedKey;
    procedure TestGoldenGoesRedOnAnAddedField;
    { Phase 1 of Attachments: `Content` keeps its exact meaning. An attachment
      must never decorate it - no placeholder, no digest, no machine noise -
      because `Content` is exactly what the serializer sends. }
    procedure TestAMessageWithNoAttachmentsHasNone;
    procedure TestAnAttachmentNeverAltersContent;
    procedure TestContentIsNeverDecoratedWithAPlaceholder;
    procedure TestAttachmentsSurviveRecordAssignment;
    { Phase 2: the wire format. `content` is a STRING with no attachments and an
      ARRAY when there are some, always text-part-first. }
    procedure TestNoAttachmentsSerializesContentAsAString;
    procedure TestOneAttachmentSerializesAsAnArray;
    procedure TestTheArrayLeadsWithTheTextPart;
    procedure TestDetailIsOmittedWhenEmpty;
    procedure TestAFailedResolveBecomesAPlaceholder;
    procedure TestANilResolverBecomesAPlaceholder;
    procedure TestTwoAttachmentsKeepTheirOrder;
    { Request parameters: absent means omitted, never a sentinel. }
    procedure TestNoParameterKeysByDefault;
    procedure TestTemperatureZeroIsSent;
    procedure TestReasoningEffortFromEnv;
    procedure TestReasoningEffortUnsetIsOmitted;
    procedure TestEachNumericParameterIsSerialised;
    procedure TestStopBecomesAnArray;
    procedure TestEmptyStopIsOmitted;
    procedure TestUnparseableValueIsAConfigError;
    procedure TestOutOfRangeValueIsRejectedNotClamped;
    procedure TestLegacyEnvSpellingIsHonoured;
    procedure TestNewEnvSpellingWins;
    procedure TestExplicitConfigIsNotOverwrittenByTheEnvironment;
    { The provider seam, actually wired: an unknown key must fail before any I/O,
      and a real vendor must see the body and the chunks. }
    procedure TestUnknownProviderKeyIsAConfigError;
    procedure TestOpenRouterErrorInsideAStreamBecomesAProviderError;
    procedure TestOpenAIFunctionCallFinishReasonBecomesToolCalls;
    procedure TestProviderCanAddItsOwnHeaders;
    procedure TestMissingApiKeyFailsBeforeRequest;
    procedure TestRequestSerializationIncludesModelMessagesAndTools;
    procedure TestRequestSerializationIncludesToolCallsAndToolResults;
    procedure TestParsesTextDeltasIncrementally;
    procedure TestEmitsTextBeforeStreamEnds;
    procedure TestHandlesFramesSplitAcrossChunks;
    procedure TestIgnoresCommentsAndBlankLines;
    procedure TestStopsOnDoneSentinel;
    procedure TestAccumulatesFragmentedToolCallArguments;
    procedure TestAccumulatesToolCallNameSplitAcrossFrames;
    procedure TestAccumulatesMultipleToolCalls;
    procedure TestMapsStopFinishReason;
    procedure TestMapsToolCallsFinishReason;
    procedure TestMapsUnknownFinishReason;
    procedure TestErrorCodeOrdinalsStable;
    procedure TestHttpErrorStatusMapsToError;
    procedure TestAuthStatusMapsToAuthError;
    procedure TestRateLimitMapsToRateLimitError;
    procedure TestProviderErrorObjectMapsToProviderError;
    procedure TestMalformedStreamMapsToMalformedError;
    procedure TestApiKeyNeverAppearsInError;
    procedure TestEmitsReasoningDeltasSeparately;
    procedure TestReasoningAccumulatedInResult;
    procedure TestReasoningNotInMessageContent;
    procedure TestReasoningContentPreferredOverReasoning;
    procedure TestV1CompleteOverloadStillWorks;
    procedure TestParsesOpenAIUsage;
    procedure TestParsesDeepSeekUsage;
    procedure TestParsesAnthropicUsageSpellings;
    procedure TestUsageAbsentIsZero;
    procedure TestFirstTokenMsSetOnFirstDelta;
    procedure TestFirstTokenMsZeroWithoutContent;
    procedure TestRequestAsksForUsage;
    procedure TestClientExposesResolvedModel;
    procedure TestErrorText;
    procedure TestIsRetryable;
    procedure TestOperatorPhrase;
    { The UTF-8 guard at the JSON boundary: a tool result is UNTRUSTED BYTES,
      and one bad byte used to wedge a whole session with
      'Invalid JSON: invalid unicode code point'. }
    procedure TestSanitizeLeavesValidUtf8Alone;
    procedure TestSanitizeReplacesALoneContinuationByte;
    procedure TestSanitizeReplacesATruncatedSequence;
    procedure TestSanitizeReplacesAnOverlongEncoding;
    procedure TestARequestBodyWithABadToolResultStaysValidJson;
  end;

implementation

{$ifdef unix}
function c_setenv(name, value: PAnsiChar; overwrite: cint): cint; cdecl;
  external 'c' name 'setenv';
function c_unsetenv(name: PAnsiChar): cint; cdecl; external 'c' name 'unsetenv';
{$endif}

{ FPC has no cross-platform environment setter; tests set/clear via libc. }
procedure SetEnv(const AName, AValue: string);
begin
  {$ifdef unix}
  if AValue = '' then
    c_unsetenv(PAnsiChar(AnsiString(AName)))
  else
    c_setenv(PAnsiChar(AnsiString(AName)), PAnsiChar(AnsiString(AValue)), 1);
  {$endif}
end;

{ TTextCollector }

procedure TTextCollector.OnText(const AText: string);
begin
  FText := FText + AText;
  FSawText := True;
end;

procedure TTextCollector.AfterChunk(Sender: TObject);
begin
  Inc(FChunkCount);
  if FChunkCount = 1 then
    FSawTextAfterFirstChunk := FSawText;
end;

{ TDelayAfterFirstChunk }

constructor TDelayAfterFirstChunk.Create(AMs: Integer);
begin
  inherited Create;
  FMs := AMs;
  FSlept := False;
end;

procedure TDelayAfterFirstChunk.AfterChunk(Sender: TObject);
begin
  if not FSlept then
  begin
    FSlept := True;
    Sleep(FMs);
  end;
end;

{ TFakeResolver }

constructor TFakeResolver.Create(const AUrl: string);
begin
  inherited Create;
  FUrl := AUrl;
  FReason := '';
  FFail := False;
  ResolveCount := 0;
  LastRef := '';
  LastDetail := '';
end;

class function TFakeResolver.Failing(const AReason: string): IImageResolver;
var
  R: TFakeResolver;
begin
  R := TFakeResolver.Create('');
  R.FFail := True;
  R.FReason := AReason;
  Result := R;
end;

function TFakeResolver.Resolve(const AAttachment: TAttachment;
  out AUrl, AReason: string): Boolean;
begin
  Inc(ResolveCount);
  LastRef := AAttachment.Ref;
  LastDetail := AAttachment.Detail;
  AUrl := '';
  AReason := '';
  if FFail then
  begin
    AReason := FReason;
    Exit(False);
  end;
  AUrl := FUrl;
  Result := True;
end;

{ TLLMClientTest }

procedure TLLMClientTest.TearDown;
begin
  SetEnv('HILDI_LLM_API_KEY', '');
  SetEnv('HILDI_LLM_MODEL', '');
  { The request-parameter tests set these, and the environment outlives a test
    method: one test's 5.0 temperature was reaching the next one and turning it
    into a range error. Clear every variable the suite touches. }
  SetEnv('HILDI_LLM_TEMPERATURE', '');
  SetEnv('HILDI_LLM_TOP_P', '');
  SetEnv('HILDI_LLM_MAX_TOKENS', '');
  SetEnv('HILDI_LLM_STOP', '');
  SetEnv('HILDI_LLM_FREQUENCY_PENALTY', '');
  SetEnv('HILDI_LLM_PRESENCE_PENALTY', '');
  SetEnv('HILDI_LLM_SEED', '');
  SetEnv('HILDI_LLM_REASONING_EFFORT', '');
  SetEnv('HILDEGARD_LLM_TEMPERATURE', '');
end;

function TLLMClientTest.MakeClient(out AFake: TFakeTransport;
  const AModel, AKey: string): TLLMClient;
var
  Cfg: TLLMConfig;
begin
  { FPC does not zero-initialise managed locals, and TLLMConfig now holds seven
    tri-state records: a garbage Set_ reads as "the caller chose this", so
    ResolveLLMParams skips the environment and the test asserts against junk.
    This bit twice - a phantom `temperature` in the default-path test, and 0
    instead of 0.25 in the numeric one. }
  Cfg := Default(TLLMConfig);
  Cfg.Endpoint := 'https://example.test/v1/chat/completions';
  Cfg.Model := AModel;
  Cfg.ApiKey := AKey;
  Cfg.ConnectTimeoutMs := 1000;
  Cfg.ReadTimeoutMs := 5000;
  AFake := TFakeTransport.Create;
  Result := TLLMClient.Create(Cfg, AFake);
end;

function TLLMClientTest.UserRequest(const AText: string): TChatRequest;
var
  M: TChatMessage;
begin
  Result := Default(TChatRequest);
  Result.Messages := nil;
  M := Default(TChatMessage);
  M.Role := crUser;
  M.Content := AText;
  SetLength(Result.Messages, 1);
  Result.Messages[0] := M;
end;

procedure TLLMClientTest.TestConfigResolutionPrefersExplicit;
var
  Cfg, R: TLLMConfig;
begin
  Cfg.Endpoint := 'https://explicit';
  Cfg.Model := 'explicit-model';
  Cfg.ApiKey := 'explicit-key';
  Cfg.ConnectTimeoutMs := 0;
  Cfg.ReadTimeoutMs := 0;
  R := ResolveLLMConfig(Cfg);
  AssertEquals('endpoint', 'https://explicit', R.Endpoint);
  AssertEquals('model', 'explicit-model', R.Model);
  AssertEquals('key', 'explicit-key', R.ApiKey);
  AssertTrue('connect default', R.ConnectTimeoutMs > 0);
  AssertTrue('read default', R.ReadTimeoutMs > 0);
end;

procedure TLLMClientTest.TestConfigResolutionReadsEnvironment;
var
  Cfg, R: TLLMConfig;
begin
  SetEnv('HILDI_LLM_MODEL', 'env-model');
  SetEnv('HILDI_LLM_API_KEY', 'env-key');
  Cfg := Default(TLLMConfig);
  R := ResolveLLMConfig(Cfg);
  AssertEquals('model from env', 'env-model', R.Model);
  AssertEquals('key from env', 'env-key', R.ApiKey);
  AssertEquals('default endpoint', DefaultLLMEndpoint, R.Endpoint);
end;

{ --- Phase 0: the text-only request body is pinned ----------------------- }

function TLLMClientTest.GoldenConversation: TChatRequest;
var
  M: TChatMessage;
begin
  Result := Default(TChatRequest);
  SetLength(Result.Messages, 4);

  M := Default(TChatMessage);
  M.Role := crSystem;
  M.Content := 'You are a careful coding agent.';
  Result.Messages[0] := M;

  M := Default(TChatMessage);
  M.Role := crUser;
  M.Content := 'What is in the widget snapshot?';
  Result.Messages[1] := M;

  M := Default(TChatMessage);
  M.Role := crAssistant;
  M.Content := '';
  SetLength(M.ToolCalls, 1);
  M.ToolCalls[0].Id := 'call_abc123';
  M.ToolCalls[0].Name := 'shell';
  M.ToolCalls[0].Arguments := '{"command":"ls"}';
  Result.Messages[2] := M;

  { Populated on purpose: ToolName/ToolOk/DurationMs are display/audit metadata
    that must NEVER reach the provider. Leaving them zero would make the golden
    blind to exactly the leak it should catch. }
  M := Default(TChatMessage);
  M.Role := crTool;
  M.Content := 'README.md';
  M.ToolCallId := 'call_abc123';
  M.ToolName := 'shell';
  M.ToolOk := True;
  M.DurationMs := 1234;
  Result.Messages[3] := M;
end;

function TLLMClientTest.SendGolden(out ABody: string): Boolean;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Fake := nil;
  Client := MakeClient(Fake,
    'accounts/fireworks/models/llama-v3p1-8b-instruct', 'k');
  try
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    Result := Client.Complete(GoldenConversation, nil, Res, Err);
    ABody := Fake.LastBody;
  finally
    Client.Free;
    Fake.Free;
  end;
end;

function TLLMClientTest.GoldenPath: string;
begin
  { The suite runs from the repo root (the shell corpus fixtures rely on the
    same thing), so a repo-relative path is correct and keeps the test hermetic
    - no locating the executable, no env var.

    REGENERATING THIS FIXTURE: do not hand-edit it, and do not generate it from
    this test. The golden is only worth anything if it was produced by code that
    is not the code under test. Build a throwaway program that constructs
    GoldenConversation, sends it through a TFakeTransport with
    HILDI_LLM_* cleared from the environment, and writes Fake.LastBody with no
    trailing newline. Then read the diff before accepting it: a changed golden
    means the wire format moved, which is exactly what this test exists to
    forbid. }
  Result := 'tests/data/llm_request_textonly.json';
end;

function TLLMClientTest.GoldenExpected: string;
var
  F: TStringList;
begin
  AssertTrue('golden fixture exists: ' + GoldenPath, FileExists(GoldenPath));
  F := TStringList.Create;
  try
    F.LoadFromFile(GoldenPath);
    { The fixture is one line with no trailing newline; TStringList adds one
      back on read, so trim to recover the exact bytes. }
    Result := Trim(F.Text);
  finally
    F.Free;
  end;
end;

procedure TLLMClientTest.TestTextOnlyRequestBodyMatchesGolden;
var
  Body: string;
begin
  AssertTrue('request sent', SendGolden(Body));
  { Byte-for-byte, not JSON-equivalent: a reordered key or an added field is a
    real change to what the provider receives, and json-equality hides it. }
  AssertEquals('text-only request body is unchanged',
    GoldenExpected, Trim(Body));
end;

procedure TLLMClientTest.TestGoldenGoesRedOnAReorderedKey;
var
  Body, Expected, Mutated: string;
  P, Q: Integer;
begin
  { Guard the guard. The comparison above only proves something if a reordering
    actually fails it. Mutate a real key order and assert the equality breaks. }
  AssertTrue('request sent', SendGolden(Body));
  Expected := GoldenExpected;

  P := Pos('"model"', Body);
  AssertTrue('body contains model', P > 0);
  { Move "stream" ahead of "model" by rewriting the prefix. }
  Mutated := Copy(Body, 1, P - 1) + '"stream" : true, "model"' +
    Copy(Body, P + Length('"model"'), MaxInt);
  Q := Pos('"model"', Mutated);
  AssertTrue('mutation applied', Copy(Mutated, 1, Q - 1)
    <> Copy(Expected, 1, P - 1));
  AssertFalse('a reordered key must fail the golden comparison',
    Mutated = Expected);
end;

procedure TLLMClientTest.TestGoldenGoesRedOnAnAddedField;
var
  Body, Expected, Mutated: string;
begin
  { The mutation Attachments will actually attempt: an extra key inside a
    message. It must break the comparison, so Phase 1-2 cannot land one
    silently. }
  AssertTrue('request sent', SendGolden(Body));
  Expected := GoldenExpected;

  AssertTrue('the user turn is pinned as a bare role+content pair',
    Pos('{ "role" : "user", "content" : "What is in the widget snapshot?" }',
      Body) > 0);
  AssertTrue('no parts key in a text-only message', Pos('"parts"', Body) = 0);

  Mutated := StringReplace(Body,
    '"content" : "What is in the widget snapshot?"',
    '"content" : "What is in the widget snapshot?", "parts" : []', []);
  AssertTrue('mutation applied', Mutated <> Body);
  AssertFalse('an added message field must fail the golden comparison',
    Mutated = Expected);
end;

{ --- Phase 1: Content keeps its meaning ---------------------------------- }

procedure TLLMClientTest.TestAMessageWithNoAttachmentsHasNone;
var
  M: TChatMessage;
begin
  { The common case. A message built the way every existing caller builds one
    must have no attachments, so the "did anyone attach something?" test costs
    a single array-length check and can never be true by accident. }
  M := Default(TChatMessage);
  AssertEquals('no attachments by default', 0, Length(M.Attachments));
end;

procedure TLLMClientTest.TestAnAttachmentNeverAltersContent;
var
  M: TChatMessage;
begin
  M := Default(TChatMessage);
  M.Role := crUser;
  M.Content := 'What is in this screenshot?';
  SetLength(M.Attachments, 1);
  M.Attachments[0].Source := asBlob;
  M.Attachments[0].Ref := 'ab12cd34';
  M.Attachments[0].MimeType := 'image/png';
  M.Attachments[0].Width := 1600;
  M.Attachments[0].Height := 1000;

  { Attaching is additive. If this ever fails, the design has drifted back to
    "Content is derived from parts", which is what Amendment 1 removed. }
  AssertEquals('content untouched by attaching',
    'What is in this screenshot?', M.Content);
  AssertEquals('one attachment', 1, Length(M.Attachments));
end;

procedure TLLMClientTest.TestContentIsNeverDecoratedWithAPlaceholder;
var
  M: TChatMessage;
begin
  { The defect Amendment 1 documents: an earlier draft wrote
    '[image image/png 1600x1000 sha256:ab12…]' INTO Content. Content is exactly
    what the serializer sends, and nothing stripped it, so the model would have
    received machine noise as the operator's own text on every turn - re-billed
    each time. This asserts the placeholder never returns.

    A placeholder belongs on the WIRE, for an attachment that failed to
    resolve, and only in the array form. }
  M := Default(TChatMessage);
  M.Role := crUser;
  M.Content := 'describe this';
  SetLength(M.Attachments, 1);
  M.Attachments[0].Source := asBlob;
  M.Attachments[0].Ref := 'ab12cd34';
  M.Attachments[0].MimeType := 'image/png';

  AssertEquals('no image marker', 0, Pos('[image', M.Content));
  AssertEquals('no digest in content', 0, Pos('ab12cd34', M.Content));
  AssertEquals('no sha256 marker', 0, Pos('sha256', M.Content));
  AssertEquals('content is exactly the operator text', 'describe this', M.Content);
end;

{ --- Phase 2: the wire format -------------------------------------------- }

function TLLMClientTest.RequestWith(const AText: string;
  const AAtts: array of TAttachment;
  AResolver: IImageResolver): TChatRequest;
var
  M: TChatMessage;
  I: Integer;
begin
  Result := Default(TChatRequest);
  M := Default(TChatMessage);
  M.Role := crUser;
  M.Content := AText;
  SetLength(M.Attachments, Length(AAtts));
  for I := 0 to High(AAtts) do
    M.Attachments[I] := AAtts[I];
  SetLength(Result.Messages, 1);
  Result.Messages[0] := M;
  Result.ImageResolver := AResolver;
end;

function TLLMClientTest.SendRequest(const AReq: TChatRequest;
  out ABody: string): Boolean;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Fake := nil;
  Client := MakeClient(Fake,
    'accounts/fireworks/models/llama-v3p1-8b-instruct', 'k');
  try
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    Result := Client.Complete(AReq, nil, Res, Err);
    ABody := Fake.LastBody;
  finally
    Client.Free;
    Fake.Free;
  end;
end;

function TLLMClientTest.ContentOf(const ABody: string): TJSONData;
var
  Root: TJSONObject;
  Msgs: TJSONArray;
begin
  Root := TJSONObject(GetJSON(ABody));
  try
    Msgs := TJSONArray(Root.Find('messages'));
    Result := Msgs.Objects[0].Find('content');
    if Result <> nil then
      Result := Result.Clone;
  finally
    Root.Free;
  end;
end;

procedure TLLMClientTest.TestNoAttachmentsSerializesContentAsAString;
var
  Body: string;
  Data: TJSONData;
begin
  { The compatibility baseline: no attachments means a JSON string, which every
    OpenAI-compatible endpoint accepts. An array here would be a wire change for
    every text-only session. }
  AssertTrue('sent', SendRequest(UserRequest('hello'), Body));
  Data := ContentOf(Body);
  try
    AssertTrue('content is a JSON string, not an array',
      Data is TJSONString);
    AssertEquals('the text', 'hello', Data.AsString);
  finally
    Data.Free;
  end;
end;

procedure TLLMClientTest.TestOneAttachmentSerializesAsAnArray;
var
  Body: string;
  Data: TJSONData;
  A: TAttachment;
  R: TFakeResolver;
begin
  A := Default(TAttachment);
  A.Source := asBlob;
  A.Ref := 'ab12cd34';
  A.MimeType := 'image/png';
  A.Detail := 'high';
  R := TFakeResolver.Create('data:image/png;base64,AAAA');

  AssertTrue('sent', SendRequest(RequestWith('what is this?', [A], R), Body));
  AssertEquals('resolver was consulted once', 1, R.ResolveCount);

  Data := ContentOf(Body);
  try
    AssertTrue('content is an array', Data is TJSONArray);
    AssertEquals('two parts: text + image', 2, TJSONArray(Data).Count);
  finally
    Data.Free;
  end;
end;

procedure TLLMClientTest.TestTheArrayLeadsWithTheTextPart;
var
  Body: string;
  Data: TJSONData;
  Arr: TJSONArray;
  A: TAttachment;
begin
  A := Default(TAttachment);
  A.Source := asBlob;
  A.Ref := 'ab12';
  A.MimeType := 'image/png';

  AssertTrue('sent', SendRequest(
    RequestWith('describe', [A], TFakeResolver.Create('data:image/png;base64,AA')),
    Body));
  Data := ContentOf(Body);
  try
    Arr := TJSONArray(Data);
    AssertEquals('first part is text', 'text',
      Arr.Objects[0].Get('type', ''));
    AssertEquals('and carries the message text', 'describe',
      Arr.Objects[0].Get('text', ''));
    AssertEquals('second part is an image', 'image_url',
      Arr.Objects[1].Get('type', ''));
  finally
    Data.Free;
  end;
end;

procedure TLLMClientTest.TestDetailIsOmittedWhenEmpty;
var
  Body: string;
  Data: TJSONData;
  Arr: TJSONArray;
  A: TAttachment;
  ImgObj: TJSONObject;
begin
  A := Default(TAttachment);
  A.Source := asBlob;
  A.Ref := 'ab12';
  A.Detail := '';          // omitted, so the provider applies its own default

  AssertTrue('sent', SendRequest(
    RequestWith('x', [A], TFakeResolver.Create('data:image/png;base64,AA')), Body));
  Data := ContentOf(Body);
  try
    Arr := TJSONArray(Data);
    ImgObj := Arr.Objects[1].Get('image_url', TJSONObject(nil));
    AssertTrue('image_url object present', ImgObj <> nil);
    AssertTrue('detail is absent, not empty', ImgObj.Find('detail') = nil);
  finally
    Data.Free;
  end;
end;

procedure TLLMClientTest.TestAFailedResolveBecomesAPlaceholder;
var
  Body: string;
  Data: TJSONData;
  Arr: TJSONArray;
  A: TAttachment;
begin
  { Never a dropped attachment and never a failed request: the model is told the
    image is missing, and can say so. }
  A := Default(TAttachment);
  A.Source := asBlob;
  A.Ref := 'deadbeef';

  AssertTrue('request still succeeds', SendRequest(
    RequestWith('look', [A], TFakeResolver.Failing('blob not found')), Body));
  Data := ContentOf(Body);
  try
    Arr := TJSONArray(Data);
    AssertEquals('still two parts, none dropped', 2, Arr.Count);
    AssertEquals('placeholder is a text part', 'text',
      Arr.Objects[1].Get('type', ''));
    AssertTrue('placeholder names the reason',
      Pos('blob not found', Arr.Objects[1].Get('text', '')) > 0);
  finally
    Data.Free;
  end;
end;

procedure TLLMClientTest.TestANilResolverBecomesAPlaceholder;
var
  Body: string;
  Data: TJSONData;
  Arr: TJSONArray;
  A: TAttachment;
begin
  { nil is the default and must never raise: a caller that has not wired a
    resolver produces a readable placeholder rather than an exception. }
  A := Default(TAttachment);
  A.Source := asBlob;
  A.Ref := 'deadbeef';

  AssertTrue('request still succeeds', SendRequest(RequestWith('look', [A], nil), Body));
  Data := ContentOf(Body);
  try
    Arr := TJSONArray(Data);
    AssertEquals('two parts', 2, Arr.Count);
    AssertTrue('placeholder present',
      Pos('[image unavailable', Arr.Objects[1].Get('text', '')) > 0);
  finally
    Data.Free;
  end;
end;

procedure TLLMClientTest.TestTwoAttachmentsKeepTheirOrder;
var
  Body: string;
  Data: TJSONData;
  Arr: TJSONArray;
  A, B: TAttachment;
  R: TFakeResolver;
begin
  A := Default(TAttachment);
  A.Source := asBlob;
  A.Ref := 'first';
  B := Default(TAttachment);
  B.Source := asUrl;
  B.Ref := 'https://example.test/second.png';
  R := TFakeResolver.Create('data:image/png;base64,AA');

  AssertTrue('sent', SendRequest(RequestWith('two', [A, B], R), Body));
  AssertEquals('resolver asked twice', 2, R.ResolveCount);
  AssertEquals('last ref was the second attachment',
    'https://example.test/second.png', R.LastRef);

  Data := ContentOf(Body);
  try
    Arr := TJSONArray(Data);
    { text + 2 images: models are sensitive to order. }
    AssertEquals('text plus two images', 3, Arr.Count);
    AssertEquals('first is text', 'text', Arr.Objects[0].Get('type', ''));
    AssertEquals('then an image', 'image_url', Arr.Objects[1].Get('type', ''));
    AssertEquals('then another', 'image_url', Arr.Objects[2].Get('type', ''));
  finally
    Data.Free;
  end;
end;

procedure TLLMClientTest.TestAttachmentsSurviveRecordAssignment;
var
  A, B: TChatMessage;
begin
  { TChatMessage is a record copied by value all over the agent loop. A dynamic
    array copies the reference, so an attachment list must survive the copy -
    and an empty one must stay empty rather than becoming a dangling nil that a
    reader treats as "one unknown attachment". }
  A := Default(TChatMessage);
  A.Role := crUser;
  A.Content := 'x';
  SetLength(A.Attachments, 2);
  A.Attachments[0].Ref := 'first';
  A.Attachments[1].Ref := 'second';

  B := A;
  AssertEquals('both survive the copy', 2, Length(B.Attachments));
  AssertEquals('order preserved', 'first', B.Attachments[0].Ref);
  AssertEquals('second preserved', 'second', B.Attachments[1].Ref);

  A := Default(TChatMessage);
  B := A;
  AssertEquals('empty stays empty across a copy', 0, Length(B.Attachments));
end;

{ --- request parameters -------------------------------------------------- }

procedure TLLMClientTest.TestNoParameterKeysByDefault;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
  Root: TJSONObject;
  Keys: array[0..6] of string = ('temperature', 'top_p', 'max_tokens', 'stop',
    'frequency_penalty', 'presence_penalty', 'seed');
  I: Integer;
begin
  { The default path must not drift. With nothing configured the body is what it
    always was - this is the test that fails if a sentinel zero ever creeps in. }
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    Root := TJSONObject(GetJSON(Fake.LastBody));
    try
      for I := 0 to High(Keys) do
        AssertTrue('absent: ' + Keys[I], Root.Find(Keys[I]) = nil);
    finally
      Root.Free;
    end;
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestTemperatureZeroIsSent;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
  Root: TJSONObject;
  V: TJSONData;
begin
  { A zero temperature is a real, very different request from an unset one.
    Tri-state, not a sentinel - a design using Value: Double with 0 meaning
    "unset" would fail exactly here. }
  SetEnv('HILDI_LLM_TEMPERATURE', '0');
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    Root := TJSONObject(GetJSON(Fake.LastBody));
    try
      V := Root.Find('temperature');
      AssertTrue('present', V <> nil);
      AssertEquals('a number', Ord(jtNumber), Ord(V.JSONType));
      AssertEquals('zero', 0.0, V.AsFloat);
    finally
      Root.Free;
    end;
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestReasoningEffortFromEnv;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
  Root: TJSONObject;
  V: TJSONData;
begin
  { reasoning_effort was agent-only: the store column and the /agent form were
    the sole sources, so it could not be set from .env or the shell at all. }
  SetEnv('HILDI_LLM_REASONING_EFFORT', 'medium');
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    Root := TJSONObject(GetJSON(Fake.LastBody));
    try
      V := Root.Find('reasoning_effort');
      AssertTrue('present', V <> nil);
      AssertEquals('as a string', Ord(jtString), Ord(V.JSONType));
      AssertEquals('the value from the environment', 'medium', V.AsString);
    finally
      Root.Free;
    end;
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestReasoningEffortUnsetIsOmitted;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
  Root: TJSONObject;
begin
  { Whitespace is unset, not a value: the key must be absent from the body so
    the provider applies its own default. A blank effort string sent verbatim
    would be a malformed request on a provider that validates the field. }
  SetEnv('HILDI_LLM_REASONING_EFFORT', '   ');
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    Root := TJSONObject(GetJSON(Fake.LastBody));
    try
      AssertTrue('no key when unset', Root.Find('reasoning_effort') = nil);
    finally
      Root.Free;
    end;
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestEachNumericParameterIsSerialised;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
  Root: TJSONObject;
begin
  SetEnv('HILDI_LLM_TEMPERATURE', '0.25');
  SetEnv('HILDI_LLM_TOP_P', '0.9');
  SetEnv('HILDI_LLM_MAX_TOKENS', '4096');
  SetEnv('HILDI_LLM_FREQUENCY_PENALTY', '0.5');
  SetEnv('HILDI_LLM_PRESENCE_PENALTY', '-0.5');
  SetEnv('HILDI_LLM_SEED', '42');
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    Root := TJSONObject(GetJSON(Fake.LastBody));
    try
      AssertEquals('temperature', 0.25, Root.Find('temperature').AsFloat);
      AssertEquals('top_p', 0.9, Root.Find('top_p').AsFloat);
      { An integer on the wire, not 4096.0: some providers reject a float where
        the schema says integer. }
      AssertEquals('max_tokens', 4096, Root.Find('max_tokens').AsInteger);
      AssertEquals('frequency_penalty', 0.5,
        Root.Find('frequency_penalty').AsFloat);
      AssertEquals('presence_penalty', -0.5,
        Root.Find('presence_penalty').AsFloat);
      AssertEquals('seed', 42, Root.Find('seed').AsInteger);
    finally
      Root.Free;
    end;
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestStopBecomesAnArray;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
  Root: TJSONObject;
  Arr: TJSONArray;
begin
  { Always an array, never a bare string: every OpenAI-compatible endpoint
    accepts both, and an array avoids the ambiguity of one stop containing a
    comma. }
  SetEnv('HILDI_LLM_STOP', 'STOP,</answer>');
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    Root := TJSONObject(GetJSON(Fake.LastBody));
    try
      AssertTrue('is an array', Root.Find('stop') is TJSONArray);
      Arr := TJSONArray(Root.Find('stop'));
      AssertEquals('two entries', 2, Arr.Count);
      AssertEquals('first', 'STOP', Arr.Strings[0]);
      AssertEquals('second', '</answer>', Arr.Strings[1]);
    finally
      Root.Free;
    end;
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestEmptyStopIsOmitted;
var
  Cfg, R: TLLMConfig;
  E: string;
  Ok: Boolean;
begin
  { A stop list that yields no entries is the same as unset, not an empty
    array. Empty segments are dropped rather than sent as "". }
  SetEnv('HILDI_LLM_STOP', ' , ,');
  E := '';
  Cfg := Default(TLLMConfig);
  Ok := ResolveLLMParams(Cfg, E);
  AssertTrue('resolution succeeds: ' + E, Ok);
  R := Cfg;
  AssertEquals('no stop entries', 0, Length(R.Stop));
end;

procedure TLLMClientTest.TestUnparseableValueIsAConfigError;
var
  Cfg: TLLMConfig;
  E: string;
begin
  E := '';
  { Reported, never coerced: a value the operator did not ask for is a silent
    behaviour change. The variable is named so it can be fixed without guessing. }
  SetEnv('HILDI_LLM_TEMPERATURE', 'warm');
  Cfg := Default(TLLMConfig);
  AssertFalse('rejected', ResolveLLMParams(Cfg, E));
  AssertTrue('names the variable: ' + E, Pos('HILDI_LLM_TEMPERATURE', E) > 0);
  AssertTrue('carries the offending text: ' + E, Pos('warm', E) > 0);
end;

procedure TLLMClientTest.TestOutOfRangeValueIsRejectedNotClamped;
var
  Cfg: TLLMConfig;
  E: string;
begin
  E := '';
  { Clamping would substitute a value the operator did not choose. 5.0 is not a
    temperature; say so. }
  SetEnv('HILDI_LLM_TEMPERATURE', '5.0');
  Cfg := Default(TLLMConfig);
  AssertFalse('rejected', ResolveLLMParams(Cfg, E));
  AssertTrue('names the variable: ' + E, Pos('HILDI_LLM_TEMPERATURE', E) > 0);
end;

procedure TLLMClientTest.TestLegacyEnvSpellingIsHonoured;
var
  Cfg: TLLMConfig;
  E: string;
begin
  E := '';
  { Same rename tolerance as HILDI_LLM_MODEL: an existing install's .env keeps
    working after the rename. }
  SetEnv('HILDEGARD_LLM_TEMPERATURE', '0.3');
  Cfg := Default(TLLMConfig);
  AssertTrue('resolved: ' + E, ResolveLLMParams(Cfg, E));
  AssertTrue('set from the legacy spelling', Cfg.Temperature.Set_);
  AssertEquals('value', 0.3, Cfg.Temperature.Value);
end;

procedure TLLMClientTest.TestNewEnvSpellingWins;
var
  Cfg: TLLMConfig;
  E: string;
begin
  E := '';
  SetEnv('HILDEGARD_LLM_TEMPERATURE', '0.3');
  SetEnv('HILDI_LLM_TEMPERATURE', '0.7');
  Cfg := Default(TLLMConfig);
  AssertTrue('resolved: ' + E, ResolveLLMParams(Cfg, E));
  AssertEquals('the new name wins', 0.7, Cfg.Temperature.Value);
end;

procedure TLLMClientTest.TestExplicitConfigIsNotOverwrittenByTheEnvironment;
var
  Cfg: TLLMConfig;
  E: string;
begin
  E := '';
  { An explicit config is a decision; the environment is a default. The decision
    wins, which is the same precedence model and key already follow. }
  SetEnv('HILDI_LLM_TEMPERATURE', '1.5');
  Cfg := Default(TLLMConfig);
  Cfg.Temperature.Set_ := True;
  Cfg.Temperature.Value := 0.2;
  AssertTrue('resolved: ' + E, ResolveLLMParams(Cfg, E));
  AssertEquals('explicit value kept', 0.2, Cfg.Temperature.Value);
end;

procedure TLLMClientTest.TestUnknownProviderKeyIsAConfigError;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Cfg: TLLMConfig;
  Res: TChatResult;
  Err: TLLMError;
begin
  { A typo must not quietly send traffic to the wrong vendor, and it must fail
    before any network I/O. }
  Fake := TFakeTransport.Create;
  Cfg := Default(TLLMConfig);
  Cfg.Endpoint := 'https://example.test/v1/chat/completions';
  Cfg.Model := 'm';
  Cfg.ApiKey := 'k';
  Cfg.Provider := 'no-such-vendor';
  Client := TLLMClient.Create(Cfg, Fake);
  try
    AssertFalse('fails', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('config error', Ord(leConfig), Ord(Err.Code));
    AssertTrue('names the provider: ' + Err.Detail, Pos('no-such-vendor',
      Err.Detail) > 0);
    AssertTrue('no request sent', Fake.LastBody = '');
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestOpenRouterErrorInsideAStreamBecomesAProviderError;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Cfg: TLLMConfig;
  Res: TChatResult;
  Err: TLLMError;
begin
  { OpenRouter can deliver a genuine failure inside an HTTP 200 SSE stream: the
    choice carries an `error` object instead of content. Unhandled, that is a
    clean stop with an empty answer - the worst failure mode, because nothing
    looks wrong. }
  Fake := TFakeTransport.Create;
  Cfg := Default(TLLMConfig);
  Cfg.Endpoint := 'https://openrouter.ai/api/v1/chat/completions';
  Cfg.Model := 'openai/gpt-4o';
  Cfg.ApiKey := 'k';
  Cfg.Provider := 'openrouter';
  Client := TLLMClient.Create(Cfg, Fake);
  try
    Fake.AddChunk('data: {"choices":[{"error":{"message":"upstream exploded"}}]}'
      + SSEBlank);
    AssertFalse('fails', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('provider error', Ord(leProvider), Ord(Err.Code));
    AssertTrue('carries the cause: ' + Err.Detail,
      Pos('upstream exploded', Err.Detail) > 0);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestOpenAIFunctionCallFinishReasonBecomesToolCalls;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Cfg: TLLMConfig;
  Res: TChatResult;
  Err: TLLMError;
begin
  { `function_call` is deprecated but still documented. The neutral parser drops
    it to frUnknown, which reads as "the model just stopped" while a tool call
    was actually requested - so the turn silently ends with no tool run. }
  Fake := TFakeTransport.Create;
  Cfg := Default(TLLMConfig);
  Cfg.Endpoint := 'https://api.openai.com/v1/chat/completions';
  Cfg.Model := 'gpt-4o';
  Cfg.ApiKey := 'k';
  Cfg.Provider := 'openai';
  Client := TLLMClient.Create(Cfg, Fake);
  try
    { Built with the shared frame helpers, like every other streaming test: a
      hand-rolled frame string is what made this fail while 52 neighbours passed
      through the same parser. }
    Fake.AddChunk(SSE('{"choices":[{"delta":{},"finish_reason":"function_call"}]}'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('completes', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('mapped onto the verb that exists', Ord(frToolCalls),
      Ord(Res.FinishReason));
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestProviderCanAddItsOwnHeaders;
var
  P: TLLMProvider;
  Headers: TStringList;
begin
  { The only vendor-specific headers today are OpenRouter's attribution pair.
    They are optional to OpenRouter and must never displace the three required
    ones, which is why they are added after them. }
  Headers := TStringList.Create;
  try
    P := ProviderByKey('openrouter');
    AssertTrue('the provider resolves', P <> nil);
    P.ExtraHeaders(Headers);
    AssertTrue('attribution header present: ' + Headers.Text,
      Pos('X-OpenRouter-Title', Headers.Text) > 0);
    { A vendor with nothing extra adds nothing - not an Authorization. }
    Headers.Clear;
    ProviderByKey('fireworks').ExtraHeaders(Headers);
    AssertEquals('fireworks adds nothing', 0, Headers.Count);
  finally
    Headers.Free;
  end;
end;

procedure TLLMClientTest.TestMissingApiKeyFailsBeforeRequest;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  SetEnv('HILDI_LLM_API_KEY', '');
  SetEnv('FIREWORKS_API_KEY', '');
  Client := MakeClient(Fake, 'a-model', '');
  try
    AssertFalse('fails', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('config error', Ord(leConfig), Ord(Err.Code));
    AssertTrue('no request sent', Fake.LastBody = '');
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestRequestSerializationIncludesModelMessagesAndTools;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Req: TChatRequest;
  Res: TChatResult;
  Err: TLLMError;
  Root: TJSONObject;
  Tools: TJSONArray;
  Spec: TToolSpec;
begin
  Client := MakeClient(Fake, 'my-model', 'key');
  try
    Req := UserRequest('hello');
    Spec.Name := 'get_system_time';
    Spec.Description := 'returns the time';
    Spec.ParametersJson := '{"type":"object","properties":{}}';
    SetLength(Req.Tools, 1);
    Req.Tools[0] := Spec;
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(Req, nil, Res, Err));
    AssertEquals('endpoint used', 'https://example.test/v1/chat/completions',
      Fake.LastURL);

    Root := TJSONObject(GetJSON(Fake.LastBody));
    try
      AssertEquals('model', 'my-model', Root.Get('model', ''));
      AssertTrue('stream', Root.Get('stream', False));
      AssertEquals('one message',
        1, TJSONArray(Root.Find('messages')).Count);
      Tools := TJSONArray(Root.Find('tools'));
      AssertEquals('one tool', 1, Tools.Count);
      AssertEquals('tool name', 'get_system_time',
        TJSONObject(TJSONObject(Tools.Items[0]).Find('function')).Get('name', ''));
    finally
      Root.Free;
    end;
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestRequestSerializationIncludesToolCallsAndToolResults;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Req: TChatRequest;
  Res: TChatResult;
  Err: TLLMError;
  Root: TJSONObject;
  Msgs: TJSONArray;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Req := Default(TChatRequest);
    SetLength(Req.Messages, 2);
    Req.Messages[0].Role := crAssistant;
    SetLength(Req.Messages[0].ToolCalls, 1);
    Req.Messages[0].ToolCalls[0].Id := 'call_1';
    Req.Messages[0].ToolCalls[0].Name := 'get_system_time';
    Req.Messages[0].ToolCalls[0].Arguments := '{}';
    Req.Messages[1].Role := crTool;
    Req.Messages[1].ToolCallId := 'call_1';
    Req.Messages[1].Content := '2026-01-01T00:00:00Z';
    Fake.AddChunk(FinishFrame('stop'));
    AssertTrue('complete', Client.Complete(Req, nil, Res, Err));

    Root := TJSONObject(GetJSON(Fake.LastBody));
    try
      Msgs := TJSONArray(Root.Find('messages'));
      AssertEquals('assistant tool_calls present', 1,
        TJSONArray(TJSONObject(Msgs.Items[0]).Find('tool_calls')).Count);
      AssertEquals('tool_call_id present', 'call_1',
        TJSONObject(Msgs.Items[1]).Get('tool_call_id', ''));
    finally
      Root.Free;
    end;
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestParsesTextDeltasIncrementally;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
  C: TTextCollector;
begin
  Client := MakeClient(Fake, 'm', 'k');
  C := TTextCollector.Create;
  try
    Fake.AddChunk(TextDelta('Hello'));
    Fake.AddChunk(TextDelta(', '));
    Fake.AddChunk(TextDelta('world'));
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), C.OnText, Res, Err));
    AssertEquals('all deltas', 'Hello, world', C.Text);
    AssertEquals('content in result', 'Hello, world', Res.Message.Content);
    AssertEquals('finish stop', Ord(frStop), Ord(Res.FinishReason));
  finally
    C.Free;
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestEmitsTextBeforeStreamEnds;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
  C: TTextCollector;
begin
  Client := MakeClient(Fake, 'm', 'k');
  C := TTextCollector.Create;
  try
    Fake.AddChunk(TextDelta('first'));
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    Fake.AfterChunk := C.AfterChunk;
    AssertTrue('complete', Client.Complete(UserRequest('hi'), C.OnText, Res, Err));
    AssertTrue('text emitted after the first chunk', C.SawTextAfterFirstChunk);
  finally
    C.Free;
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestHandlesFramesSplitAcrossChunks;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
  C: TTextCollector;
  Frame: RawByteString;
begin
  Client := MakeClient(Fake, 'm', 'k');
  C := TTextCollector.Create;
  try
    Frame := TextDelta('split me');
    Fake.AddChunk(Copy(Frame, 1, 12));
    Fake.AddChunk(Copy(Frame, 13, MaxInt));
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), C.OnText, Res, Err));
    AssertEquals('reassembled', 'split me', C.Text);
  finally
    C.Free;
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestIgnoresCommentsAndBlankLines;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
  C: TTextCollector;
begin
  Client := MakeClient(Fake, 'm', 'k');
  C := TTextCollector.Create;
  try
    Fake.AddChunk(': keep-alive' + SSEBlank);
    Fake.AddChunk(TextDelta('ok'));
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), C.OnText, Res, Err));
    AssertEquals('text only', 'ok', C.Text);
  finally
    C.Free;
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestStopsOnDoneSentinel;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
  C: TTextCollector;
begin
  Client := MakeClient(Fake, 'm', 'k');
  C := TTextCollector.Create;
  try
    Fake.AddChunk(TextDelta('before'));
    Fake.AddChunk(DoneFrame);
    Fake.AddChunk(TextDelta('after'));
    AssertTrue('complete', Client.Complete(UserRequest('hi'), C.OnText, Res, Err));
    AssertEquals('text after DONE ignored', 'before', C.Text);
  finally
    C.Free;
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestAccumulatesFragmentedToolCallArguments;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(ToolNameFrame(0, 'call_1', 'get_system_time'));
    Fake.AddChunk(ToolArgsFrame(0, '{"tz":'));
    Fake.AddChunk(ToolArgsFrame(0, '"utc"}'));
    Fake.AddChunk(FinishFrame('tool_calls'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('one call', 1, Length(Res.Message.ToolCalls));
    AssertEquals('id', 'call_1', Res.Message.ToolCalls[0].Id);
    AssertEquals('name', 'get_system_time', Res.Message.ToolCalls[0].Name);
    AssertEquals('args', '{"tz":"utc"}', Res.Message.ToolCalls[0].Arguments);
    AssertEquals('finish tool_calls', Ord(frToolCalls), Ord(Res.FinishReason));
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestAccumulatesToolCallNameSplitAcrossFrames;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    { Two frames each carry a tool_calls entry with the same index; the name is
      built by concatenation. A realistic provider sends the full name once, but
      the accumulator must not lose a split name either way. }
    Fake.AddChunk(ToolNameFrame(0, 'call_1', 'get_'));
    Fake.AddChunk(ToolNameFrame(0, '', 'system_time'));
    Fake.AddChunk(FinishFrame('tool_calls'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('name joined', 'get_system_time', Res.Message.ToolCalls[0].Name);
    AssertEquals('id kept', 'call_1', Res.Message.ToolCalls[0].Id);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestAccumulatesMultipleToolCalls;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(ToolNameFrame(0, 'a', 'tool_a'));
    Fake.AddChunk(ToolNameFrame(1, 'b', 'tool_b'));
    Fake.AddChunk(ToolArgsFrame(0, '{"x":1}'));
    Fake.AddChunk(ToolArgsFrame(1, '{"y":2}'));
    Fake.AddChunk(FinishFrame('tool_calls'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('two calls', 2, Length(Res.Message.ToolCalls));
    AssertEquals('first name', 'tool_a', Res.Message.ToolCalls[0].Name);
    AssertEquals('first args', '{"x":1}', Res.Message.ToolCalls[0].Arguments);
    AssertEquals('second name', 'tool_b', Res.Message.ToolCalls[1].Name);
    AssertEquals('second args', '{"y":2}', Res.Message.ToolCalls[1].Arguments);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestMapsStopFinishReason;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(FinishFrame('stop'));
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('stop', Ord(frStop), Ord(Res.FinishReason));
    AssertEquals('raw', 'stop', Res.RawFinishReason);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestMapsToolCallsFinishReason;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(FinishFrame('tool_calls'));
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('tool_calls', Ord(frToolCalls), Ord(Res.FinishReason));
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestMapsUnknownFinishReason;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(FinishFrame('something_new'));
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('unknown', Ord(frUnknown), Ord(Res.FinishReason));
    AssertEquals('raw preserved', 'something_new', Res.RawFinishReason);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestErrorCodeOrdinalsStable;
begin
  { leTruncated is appended last so stored ordinals never shift. }
  AssertEquals('ok', 0, Ord(leOk));
  AssertEquals('provider', 7, Ord(leProvider));
  AssertEquals('cancelled', 8, Ord(leCancelled));
  AssertEquals('loop', 9, Ord(leLoop));
  AssertEquals('truncated is last', Ord(leLoop) + 1, Ord(leTruncated));
end;

procedure TLLMClientTest.TestHttpErrorStatusMapsToError;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.StatusCode := 500;
    AssertFalse('fails', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('http status', Ord(leHttpStatus), Ord(Err.Code));
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestAuthStatusMapsToAuthError;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.StatusCode := 401;
    AssertFalse('fails', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('auth', Ord(leAuth), Ord(Err.Code));
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestRateLimitMapsToRateLimitError;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.StatusCode := 429;
    AssertFalse('fails', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('rate limit', Ord(leRateLimit), Ord(Err.Code));
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestProviderErrorObjectMapsToProviderError;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(ProviderErrorFrame('model overloaded'));
    AssertFalse('fails', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('provider', Ord(leProvider), Ord(Err.Code));
    AssertTrue('detail has message', Pos('overloaded', Err.Detail) > 0);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestMalformedStreamMapsToMalformedError;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(SSE('{not valid json'));
    AssertFalse('fails', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('malformed', Ord(leMalformedStream), Ord(Err.Code));
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestApiKeyNeverAppearsInError;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'super-secret-key');
  try
    Fake.StatusCode := 401;
    AssertFalse('fails', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertTrue('message clean', Pos('super-secret-key', Err.Message) = 0);
    AssertTrue('detail clean', Pos('super-secret-key', Err.Detail) = 0);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestEmitsReasoningDeltasSeparately;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
  TextCol, ReasonCol: TTextCollector;
begin
  Client := MakeClient(Fake, 'm', 'k');
  TextCol := TTextCollector.Create;
  ReasonCol := TTextCollector.Create;
  try
    Fake.AddChunk(ReasoningDelta('think '));
    Fake.AddChunk(ReasoningDelta('more'));
    Fake.AddChunk(TextDelta('answer'));
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), TextCol.OnText,
      ReasonCol.OnText, Res, Err));
    AssertEquals('reasoning streamed', 'think more', ReasonCol.Text);
    AssertEquals('answer streamed', 'answer', TextCol.Text);
  finally
    ReasonCol.Free;
    TextCol.Free;
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestReasoningAccumulatedInResult;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(ReasoningDelta('first '));
    Fake.AddChunk(ReasoningDelta('second'));
    Fake.AddChunk(TextDelta('done'));
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, nil, Res, Err));
    AssertEquals('reasoning accumulated', 'first second', Res.ReasoningContent);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestReasoningNotInMessageContent;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(ReasoningDelta('secret thinking'));
    Fake.AddChunk(TextDelta('visible'));
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('content is answer only', 'visible', Res.Message.Content);
    AssertTrue('reasoning not in content',
      Pos('secret thinking', Res.Message.Content) = 0);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestReasoningContentPreferredOverReasoning;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(SSE('{"choices":[{"delta":{' +
      '"reasoning_content":"primary","reasoning":"secondary"}}]}'));
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('prefers reasoning_content', 'primary', Res.ReasoningContent);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestV1CompleteOverloadStillWorks;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
  C: TTextCollector;
begin
  Client := MakeClient(Fake, 'm', 'k');
  C := TTextCollector.Create;
  try
    Fake.AddChunk(TextDelta('ok'));
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('v1 overload', Client.Complete(UserRequest('hi'), C.OnText,
      Res, Err));
    AssertEquals('answer', 'ok', Res.Message.Content);
  finally
    C.Free;
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestParsesOpenAIUsage;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(TextDelta('hi'));
    Fake.AddChunk(UsageFrame('{"prompt_tokens":10,"completion_tokens":20,' +
      '"total_tokens":30,"prompt_tokens_details":{"cached_tokens":4}}'));
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('prompt', 10, Res.Usage.PromptTokens);
    AssertEquals('completion', 20, Res.Usage.CompletionTokens);
    AssertEquals('total', 30, Res.Usage.TotalTokens);
    AssertEquals('cached', 4, Res.Usage.CachedTokens);
    AssertEquals('no reasoning', 0, Res.Usage.ReasoningTokens);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestParsesDeepSeekUsage;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(UsageFrame('{"prompt_tokens":10,"completion_tokens":20,' +
      '"total_tokens":30,"prompt_cache_hit_tokens":6,' +
      '"completion_tokens_details":{"reasoning_tokens":7}}'));
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('cached from cache hit', 6, Res.Usage.CachedTokens);
    AssertEquals('reasoning tokens', 7, Res.Usage.ReasoningTokens);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestParsesAnthropicUsageSpellings;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(UsageFrame('{"input_tokens":11,"output_tokens":22,' +
      '"cache_read_input_tokens":3,"cache_creation_input_tokens":5}'));
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('prompt from input', 11, Res.Usage.PromptTokens);
    AssertEquals('completion from output', 22, Res.Usage.CompletionTokens);
    AssertEquals('total derived', 33, Res.Usage.TotalTokens);
    AssertEquals('cached from cache read', 3, Res.Usage.CachedTokens);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestUsageAbsentIsZero;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(TextDelta('hi'));
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('prompt zero', 0, Res.Usage.PromptTokens);
    AssertEquals('completion zero', 0, Res.Usage.CompletionTokens);
    AssertEquals('total zero', 0, Res.Usage.TotalTokens);
    AssertEquals('cached zero', 0, Res.Usage.CachedTokens);
    AssertEquals('reasoning zero', 0, Res.Usage.ReasoningTokens);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestFirstTokenMsSetOnFirstDelta;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
  Delay: TDelayAfterFirstChunk;
begin
  Client := MakeClient(Fake, 'm', 'k');
  Delay := TDelayAfterFirstChunk.Create(25);
  try
    { A no-content warm-up chunk, then a delay before the first content. }
    Fake.AddChunk(': keep-alive' + SSEBlank);
    Fake.AddChunk(TextDelta('hi'));
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    Fake.AfterChunk := Delay.AfterChunk;
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertTrue('first token measured after the delay',
      Res.FirstTokenMs >= 20);
  finally
    Delay.Free;
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestFirstTokenMsZeroWithoutContent;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    AssertEquals('no content means no first token', 0, Res.FirstTokenMs);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestRequestAsksForUsage;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
  Root, Opts: TJSONObject;
begin
  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('complete', Client.Complete(UserRequest('hi'), nil, Res, Err));
    Root := TJSONObject(GetJSON(Fake.LastBody));
    try
      Opts := TJSONObject(Root.Find('stream_options'));
      AssertTrue('stream_options present', Opts <> nil);
      AssertTrue('include_usage', Opts.Get('include_usage', False));
    finally
      Root.Free;
    end;
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestClientExposesResolvedModel;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
begin
  Client := MakeClient(Fake, 'the-model', 'k');
  try
    AssertEquals('resolved model exposed', 'the-model', Client.Model);
  finally
    Client.Free;
    Fake.Free;
  end;
end;

procedure TLLMClientTest.TestErrorText;
begin
  { A failure reads the same everywhere: the message, plus the cause when there
    is one. }
  AssertEquals('message alone', 'request failed', ErrorText('request failed', ''));
  AssertEquals('message and cause', 'network error: DNS failed',
    ErrorText('network error', 'DNS failed'));
  AssertEquals('whitespace is no cause', 'boom', ErrorText('boom', '   '));
end;

procedure TLLMClientTest.TestIsRetryable;
var
  E: TLLMError;
begin
  E := Default(TLLMError);
  E.Code := leNetwork;
  AssertTrue('network', IsRetryable(E));
  E.Code := leRateLimit;
  AssertTrue('rate limit', IsRetryable(E));
  E.Code := leHttpStatus;
  E.Status := 500;
  AssertTrue('500', IsRetryable(E));
  E.Status := 503;
  AssertTrue('503', IsRetryable(E));
  E.Status := 599;
  AssertTrue('599', IsRetryable(E));
  E.Status := 400;
  AssertFalse('400', IsRetryable(E));
  E.Status := 404;
  AssertFalse('404', IsRetryable(E));
  E.Code := leAuth;
  AssertFalse('auth', IsRetryable(E));
  E.Code := leConfig;
  AssertFalse('config', IsRetryable(E));
  E.Code := leProvider;
  AssertFalse('provider', IsRetryable(E));
  E.Code := leMalformedStream;
  AssertFalse('malformed', IsRetryable(E));
  E.Code := leCancelled;
  AssertFalse('cancelled', IsRetryable(E));
  E.Code := leLoop;
  AssertFalse('loop', IsRetryable(E));
  E.Code := leTruncated;
  AssertFalse('truncated', IsRetryable(E));
end;

procedure TLLMClientTest.TestOperatorPhrase;
begin
  AssertEquals('network', 'network error', OperatorPhrase(leNetwork));
  AssertEquals('rate limit', 'rate limited', OperatorPhrase(leRateLimit));
  AssertEquals('auth', 'authentication failed', OperatorPhrase(leAuth));
  AssertEquals('provider', 'provider error', OperatorPhrase(leProvider));
end;

procedure TLLMClientTest.TestSanitizeLeavesValidUtf8Alone;
begin
  AssertEquals('ascii untouched', 'hello', SanitizeUtf8('hello'));
  AssertEquals('valid 2-byte', #$C2#$B7, SanitizeUtf8(#$C2#$B7));         // ·
  AssertEquals('valid 3-byte', #$E2#$96#$91, SanitizeUtf8(#$E2#$96#$91)); // ░
  AssertEquals('valid 4-byte', #$F0#$9F#$A6#$8E,
    SanitizeUtf8(#$F0#$9F#$A6#$8E));                                     // 🦎
  AssertEquals('empty', '', SanitizeUtf8(''));
end;

procedure TLLMClientTest.TestSanitizeReplacesALoneContinuationByte;
var
  S: string;
begin
  { The observed defect: half of `\xC2\xB7` - a lone 0xB7. }
  S := SanitizeUtf8('a' + #$B7 + 'b');
  AssertEquals('three bytes in, five out', 5, Length(S));
  AssertEquals('a survives', 'a', S[1]);
  AssertEquals('U+FFFD is EF BF BD', #$EF#$BF#$BD, Copy(S, 2, 3));
  AssertEquals('b survives', 'b', S[5]);
end;

procedure TLLMClientTest.TestSanitizeReplacesATruncatedSequence;
var
  S: string;
begin
  { 0xE2 leads a 3-byte sequence; the continuation bytes are garbage. }
  S := SanitizeUtf8(#$E2 + 'x');
  AssertEquals('one replacement, then the x', 4, Length(S));
  AssertEquals('replacement', #$EF#$BF#$BD, Copy(S, 1, 3));
  AssertEquals('the following byte is not swallowed', 'x', S[4]);
end;

procedure TLLMClientTest.TestSanitizeReplacesAnOverlongEncoding;
var
  S: string;
begin
  { C0 80 is an overlong NUL - a decoder rejects it even though the shape
    looks like a 2-byte sequence. }
  S := SanitizeUtf8(#$C0#$80);
  AssertEquals('two replacements', 6, Length(S));
end;

procedure TLLMClientTest.TestARequestBodyWithABadToolResultStaysValidJson;
var
  Fake: TFakeTransport;
  Client: TLLMClient;
  Res: TChatResult;
  Err: TLLMError;
  Body: string;
  Req: TChatRequest;
  M: TChatMessage;
  Parsed: TJSONData;
begin
  { The whole point: a tool result with invalid UTF-8 must not break the body.
    Before the fix this produced JSON the provider refused outright. }
  Req := Default(TChatRequest);
  M := Default(TChatMessage);
  M.Role := crTool;
  M.ToolCallId := 'call_1';
  M.Content := 'before ' + #$B7 + ' after';
  SetLength(Req.Messages, 1);
  Req.Messages[0] := M;

  Client := MakeClient(Fake, 'm', 'k');
  try
    Fake.AddChunk(FinishFrame('stop'));
    Fake.AddChunk(DoneFrame);
    AssertTrue('request sent', Client.Complete(Req, nil, Res, Err));
    Body := Fake.LastBody;
  finally
    Client.Free;
    Fake.Free;
  end;

  AssertTrue('the body is not empty', Body <> '');
  Parsed := nil;
  try
    try
      Parsed := GetJSON(Body);
    except
      on E: Exception do
        Fail('the body is not valid JSON: ' + E.Message);
    end;
    AssertTrue('parses as an object', Parsed is TJSONObject);
  finally
    Parsed.Free;
  end;
  AssertTrue('the bad byte became a replacement',
    Pos(#$EF#$BF#$BD, Body) > 0);
end;

initialization
  RegisterTest(TLLMClientTest);
end.