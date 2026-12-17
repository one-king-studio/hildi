unit HildiSessionStore;
{ SQLite-backed IConversationStore. Persists the loop's chat messages as history
  blocks (user, assistant, reasoning, tool call, tool, error), tracks the
  current turn/request so each block is linked, and recomposes the conversation
  for the provider on read (reasoning and errors are never sent). }

{$mode delphi}{$H+}

interface

uses
  SysUtils, HildiAgent, LLMClient,
  HildiStore, HildiSession,
  HildiRecallTool, HildiAmbient,
  HildiWrap, HildiHandoff;

type
  TSqliteConversationStore = class(TInterfacedObject, IConversationStore)
  private
    FStore: TSqliteStore;
    FSessionId: string;
    FMaxMessages: Integer;   // 0 = all
    FToolResultCap: Integer; // 0 = no cap
    FCurrentTurnId: Int64;
    FCurrentRequestId: Int64;
    procedure Write(const ARole: TMessageRole; const AContent,
      AToolCallId, AToolName, AToolArguments, AToolReason: string;
      AToolOk: Boolean; ADurationMs: Int64;
      const AAttachments: TAttachmentArray);
    function CapToolResult(const ARec: TMessageRecord): string;
    function Compose: TChatMessageArray;
  public
    { AMaxMessages > 0 keeps only the most recent AMaxMessages messages (after
      the system prompt), dropping leading orphaned tool results. }
    constructor Create(AStore: TSqliteStore; const ASessionId: string;
      AMaxMessages: Integer = 0);
    procedure Append(const AMessage: TChatMessage);
    function Messages: TChatMessageArray;
    { The history is durable; clearing it here would defeat restore. The loop
      never calls Clear; this is a no-op by design. }
    procedure Clear;
    procedure AppendReasoning(const AText: string; ADurationMs: Int64);
    procedure AppendError(const AMessage, ADetail: string);
    procedure AppendAmbient(const AText, ARefSessionId, ALabel, ASource,
      AStatus: string; AElapsedMs: Int64);
    procedure AppendSkill(const ASkillKey, AText: string);
    { The skill keys whose bodies are in the ACTIVE WINDOW - see the
      implementation for why the checkpoint boundary matters. }
    function LoadedSkillKeys: TStringArray;
    function BeginTurn: Int64;
    function BeginRequest(ATurnId: Int64; const AModel: string;
      AMessageCount: Integer; const AProvider: string = '';
      const AParameters: string = ''; const AAgentName: string = ''): Int64;
    procedure FinishRequest(ARequestId: Int64; const AOutcome: TRequestOutcome);
    procedure FinishTurn(ATurnId: Int64; const AOutcome: TTurnOutcome);
    procedure DiscardTurn(ATurnId: Int64);
    { Bytes a tool result may contribute to the prompt; over the cap the prompt
      carries a head plus a marker naming the artifact and the recall tool. 0
      (or less) leaves tool results uncapped. Storage is never affected. }
    property ToolResultCap: Integer read FToolResultCap write FToolResultCap;
  end;

implementation

procedure AddMessage(var AList: TChatMessageArray;
  const AMessage: TChatMessage);
begin
  SetLength(AList, Length(AList) + 1);
  AList[High(AList)] := AMessage;
end;

constructor TSqliteConversationStore.Create(AStore: TSqliteStore;
  const ASessionId: string; AMaxMessages: Integer);
begin
  inherited Create;
  FStore := AStore;
  FSessionId := ASessionId;
  FMaxMessages := AMaxMessages;
  FToolResultCap := 0;
  FCurrentTurnId := 0;
  FCurrentRequestId := 0;
end;

function TSqliteConversationStore.CapToolResult(
  const ARec: TMessageRecord): string;
var
  Cut: Integer;
begin
  Result := ARec.Content;
  if (FToolResultCap <= 0) or (Length(Result) <= FToolResultCap) then
    Exit;

  { SNAP TO A CODEPOINT BOUNDARY. `Copy` counts BYTES, so a cap that lands
    inside a multi-byte character leaves a lone continuation byte - invalid
    UTF-8 - and that byte used to reach the provider verbatim, which rejected
    the whole request with 'Invalid JSON: invalid unicode code point' and
    wedged the session permanently. SanitizeUtf8 now catches it on the way out,
    but a cut that never splits a character is strictly better than one that
    has to be repaired.

    Walk back while the byte AFTER the cut is a continuation byte (10xxxxxx):
    that byte belongs to the sequence the cut just split. A malformed tail is
    left alone - SanitizeUtf8 is the backstop. }
  Cut := FToolResultCap;
  if Cut > Length(Result) then
    Cut := Length(Result);
  while (Cut > 0) and (Cut < Length(Result)) and
        ((Byte(Result[Cut + 1]) and $C0) = $80) do
    Dec(Cut);
  { Never cut to nothing: a cap smaller than one character still yields the
    marker, which is more use than an empty string. }
  if Cut <= 0 then
    Cut := FToolResultCap;

  Result := Copy(Result, 1, Cut) + LineEnding +
    ToolResultTruncationMarker(ARec.Id, Length(ARec.Content));
end;

procedure TSqliteConversationStore.Write(const ARole: TMessageRole;
  const AContent, AToolCallId, AToolName, AToolArguments, AToolReason: string;
  AToolOk: Boolean; ADurationMs: Int64;
  const AAttachments: TAttachmentArray);
var
  Rec: TMessageRecord;
  Err: TStoreError;
begin
  Rec := Default(TMessageRecord);
  Rec.SessionId := FSessionId;
  Rec.TurnId := FCurrentTurnId;
  Rec.RequestId := FCurrentRequestId;
  Rec.Role := ARole;
  Rec.Content := AContent;
  Rec.ToolCallId := AToolCallId;
  Rec.ToolName := AToolName;
  Rec.ToolArguments := AToolArguments;
  Rec.ToolReason := AToolReason;
  Rec.ToolOk := AToolOk;
  Rec.DurationMs := ADurationMs;
  { The attachment REFERENCES, never bytes. Without this the blob is stored and
    orphaned: the bytes are on disk but nothing points at them, so after a reload
    the model silently stops seeing the image. }
  Rec.Attachments := AAttachments;
  { IConversationStore has no error channel; a failed append is dropped rather
    than raised into the loop. }
  FStore.AppendMessage(Rec, Err);
end;

procedure TSqliteConversationStore.Append(const AMessage: TChatMessage);
var
  I: Integer;
  Reason, ReasonError: string;
begin
  case AMessage.Role of
    crSystem:
      Write(mrSystem, AMessage.Content, '', '', '', '', False, 0, nil);
    crUser:
      Write(mrUser, AMessage.Content, '', '', '', '', False, 0,
        AMessage.Attachments);
    crAssistant:
      begin
        { An assistant message that only carried tool calls has no content, so
          it is not persisted as an empty row; Compose synthesises it on read
          from the tool calls that follow. }
        if AMessage.Content <> '' then
          Write(mrAssistant, AMessage.Content, '', '', '', '', False,
            AMessage.DurationMs, nil);
        for I := 0 to High(AMessage.ToolCalls) do
        begin
          Reason := '';
          ExtractToolReason(AMessage.ToolCalls[I].Arguments, Reason,
            ReasonError);
          Write(mrToolCall, '', AMessage.ToolCalls[I].Id,
            AMessage.ToolCalls[I].Name, AMessage.ToolCalls[I].Arguments,
            Reason, False, 0, nil);
        end;
      end;
    crTool:
      Write(mrTool, AMessage.Content, AMessage.ToolCallId, AMessage.ToolName,
        '', '', AMessage.ToolOk, AMessage.DurationMs, nil);
  end;
end;

procedure TSqliteConversationStore.AppendReasoning(const AText: string;
  ADurationMs: Int64);
begin
  if AText <> '' then
    Write(mrReasoning, AText, '', '', '', '', False, ADurationMs, nil);
end;

procedure TSqliteConversationStore.AppendError(const AMessage,
  ADetail: string);
begin
  Write(mrError, AMessage, '', '', ADetail, '', False, 0, nil);
end;

procedure TSqliteConversationStore.AppendAmbient(const AText, ARefSessionId,
  ALabel, ASource, AStatus: string; AElapsedMs: Int64);
var
  Rec: TMessageRecord;
  Err: TStoreError;
begin
  Rec := Default(TMessageRecord);
  Rec.SessionId := FSessionId;
  Rec.TurnId := FCurrentTurnId;
  Rec.RequestId := FCurrentRequestId;
  Rec.Role := mrAmbient;
  Rec.Content := AText;
  Rec.RefSessionId := ARefSessionId;
  Rec.LabelText := ALabel;
  Rec.Source := ASource;
  Rec.Status := AStatus;
  Rec.DurationMs := AElapsedMs;
  FStore.AppendMessage(Rec, Err);
end;

procedure TSqliteConversationStore.AppendSkill(const ASkillKey, AText: string);
var
  Rec: TMessageRecord;
  Err: TStoreError;
begin
  { The KEY rides in RefSessionId, which is what makes the loaded set derivable
    rather than a second piece of bookkeeping that can disagree with the
    history. TurnId is recorded normally: /undo past a load removing the body is
    intended, and the derived set follows automatically. }
  Rec := Default(TMessageRecord);
  Rec.SessionId := FSessionId;
  Rec.TurnId := FCurrentTurnId;
  Rec.RequestId := FCurrentRequestId;
  Rec.Role := mrSkill;
  Rec.Content := AText;
  Rec.RefSessionId := ASkillKey;
  FStore.AppendMessage(Rec, Err);
end;

function TSqliteConversationStore.LoadedSkillKeys: TStringArray;
var
  Recs: TMessageRecordArray;
  Err: TStoreError;
  I, J: Integer;
  Key: string;
begin
  { THE ACTIVE WINDOW, not the whole history: after a /checkpoint the summary
    stands in for everything at or before the boundary, so a body written earlier
    is no longer in the context and the skill must read as reloadable. Querying
    every row would report it as loaded forever and recall would silently do
    nothing. }
  Result := nil;
  if not FStore.QueryActiveMessages(FSessionId, Recs, Err) then
    Exit;
  for I := 0 to High(Recs) do
  begin
    if Recs[I].Role <> mrSkill then
      Continue;
    Key := Recs[I].RefSessionId;
    if Key = '' then
      Continue;
    { A skill loaded twice in one window is one entry. }
    J := 0;
    while (J <= High(Result)) and (Result[J] <> Key) do
      Inc(J);
    if J > High(Result) then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Key;
    end;
  end;
end;

function TSqliteConversationStore.BeginTurn: Int64;
var
  Err: TStoreError;
begin
  Result := 0;
  if FStore.BeginTurn(FSessionId, Result, Err) then
    FCurrentTurnId := Result
  else
    FCurrentTurnId := 0;
  FCurrentRequestId := 0;
end;

function TSqliteConversationStore.BeginRequest(ATurnId: Int64;
  const AModel: string; AMessageCount: Integer; const AProvider: string;
  const AParameters: string; const AAgentName: string): Int64;
var
  Err: TStoreError;
begin
  Result := 0;
  { The provider and the parameters travel with the request, so the store records
    exactly what was asked of whom - including across a mid-session provider
    switch, where a turn-level column could only tell half the truth. }
  if FStore.BeginRequest(ATurnId, AModel, AMessageCount, Result, Err,
    AProvider, AParameters) then
    FCurrentRequestId := Result
  else
    FCurrentRequestId := 0;
end;

procedure TSqliteConversationStore.FinishRequest(ARequestId: Int64;
  const AOutcome: TRequestOutcome);
var
  Err: TStoreError;
begin
  FStore.FinishRequest(ARequestId, AOutcome.Ok, AOutcome.RawFinishReason,
    Ord(AOutcome.ErrorCode), AOutcome.ErrorMessage, AOutcome.ErrorDetail,
    AOutcome.Usage, AOutcome.DurationMs, AOutcome.FirstTokenMs, Err);
end;

procedure TSqliteConversationStore.FinishTurn(ATurnId: Int64;
  const AOutcome: TTurnOutcome);
var
  Err: TStoreError;
begin
  FStore.FinishTurn(ATurnId, AOutcome.Status, AOutcome.FinishReason,
    Ord(AOutcome.ErrorCode), AOutcome.ErrorMessage, AOutcome.ErrorDetail, Err);
  FCurrentTurnId := 0;
  FCurrentRequestId := 0;
end;

procedure TSqliteConversationStore.DiscardTurn(ATurnId: Int64);
var
  Err: TStoreError;
begin
  if ATurnId > 0 then
    FStore.DeleteTurn(ATurnId, Err);
  FCurrentTurnId := 0;
  FCurrentRequestId := 0;
end;

function TSqliteConversationStore.Compose: TChatMessageArray;
var
  Lead, Tail: TMessageRecordArray;
  Snap: TCheckpointRecord;
  Err: TStoreError;
  Boundary, LastLeadSeq: Int64;
  HasCp: Boolean;
  I, J: Integer;
  Msg: TChatMessage;
  Call: TChatToolCall;
begin
  Result := nil;
  { Resume from the latest checkpoint. The prompt is: the leading system
    message(s) (setup, always kept), then the checkpoint's summary as a context
    block, then every message after the boundary. Messages at or before the
    boundary are archived (not replayed).

    Two windowed queries replace the old "load the whole session, then filter",
    so a resumed long session no longer re-reads (and re-allocates) its archived
    history on every request: the leading system run (never archived) and the
    post-boundary tail. }
  if not FStore.QueryLeadingSystemMessages(FSessionId, Lead, Err) then
    Exit;
  Boundary := 0;
  HasCp := FStore.LatestCheckpoint(FSessionId, Snap, Err);
  if HasCp then
    Boundary := Snap.Seq;

  { Leading system messages, always. Remember where the run ends so the tail
    query below never re-emits them. }
  LastLeadSeq := 0;
  for I := 0 to High(Lead) do
  begin
    Msg := Default(TChatMessage);
    Msg.Role := crSystem;
    Msg.Content := Lead[I].Content;
    AddMessage(Result, Msg);
    LastLeadSeq := Lead[I].Seq;
  end;

  { The checkpoint handoff, after the system prompt and before the tail: the new
    page's first user message. Orientation, not authority - it points the next
    agent at the sources to ground on, and the operator's own turn follows it. }
  if HasCp then
  begin
    Msg := Default(TChatMessage);
    Msg.Role := crUser;
    Msg.Content := FormatHandoff(Snap.Summary, Snap.Seq);
    AddMessage(Result, Msg);
  end;

  { The tail: every message after BOTH the checkpoint boundary and the leading
    system run (i.e. seq > max(Boundary, LastLeadSeq)). Skipping the leading run
    unconditionally avoids re-emitting the system prompt when there is no
    checkpoint; when there is one, the leading run is already below it. }
  if LastLeadSeq > Boundary then
    Boundary := LastLeadSeq;
  if not FStore.QueryMessagesAfter(FSessionId, Boundary, Tail, Err) then
  begin
    Result := nil;
    Exit;
  end;

  I := 0;
  while I <= High(Tail) do
  begin
    case Tail[I].Role of
      mrSystem:
        begin
          Msg := Default(TChatMessage);
          Msg.Role := crSystem;
          Msg.Content := Tail[I].Content;
          AddMessage(Result, Msg);
        end;
      mrUser:
        begin
          Msg := Default(TChatMessage);
          Msg.Role := crUser;
          Msg.Content := Tail[I].Content;
          { The attachment REFERENCES come back from the join table. Without
            this the image is stored and orphaned - present on disk, invisible
            to the model after a reload. They stay references here; the resolver
            turns a digest into a data URI at send time. }
          Msg.Attachments := Tail[I].Attachments;
          AddMessage(Result, Msg);
        end;
      mrAmbient:
        begin
          { Delivered to the provider as a user message wrapped by the ambient
            format; the persisted record stays plain. }
          Msg := Default(TChatMessage);
          Msg.Role := crUser;
          Msg.Content := FormatAmbient(Tail[I].Content,
            Tail[I].RefSessionId, Tail[I].LabelText, Tail[I].Source,
            Tail[I].Status, Tail[I].CreatedAtMs);
          AddMessage(Result, Msg);
        end;
      mrAssistant:
        begin
          Msg := Default(TChatMessage);
          Msg.Role := crAssistant;
          Msg.Content := Tail[I].Content;
          J := I + 1;
          while (J <= High(Tail)) and (Tail[J].Role = mrToolCall) do
          begin
            Call := Default(TChatToolCall);
            Call.Id := Tail[J].ToolCallId;
            Call.Name := Tail[J].ToolName;
            Call.Arguments := Tail[J].ToolArguments;
            SetLength(Msg.ToolCalls, Length(Msg.ToolCalls) + 1);
            Msg.ToolCalls[High(Msg.ToolCalls)] := Call;
            Inc(J);
          end;
          AddMessage(Result, Msg);
          I := J - 1;
        end;
      mrToolCall:
        begin
          { A run of tool calls with no preceding assistant row: the assistant
            message had no content, so it was not persisted. Synthesise it. }
          Msg := Default(TChatMessage);
          Msg.Role := crAssistant;
          J := I;
          while (J <= High(Tail)) and (Tail[J].Role = mrToolCall) do
          begin
            Call := Default(TChatToolCall);
            Call.Id := Tail[J].ToolCallId;
            Call.Name := Tail[J].ToolName;
            Call.Arguments := Tail[J].ToolArguments;
            SetLength(Msg.ToolCalls, Length(Msg.ToolCalls) + 1);
            Msg.ToolCalls[High(Msg.ToolCalls)] := Call;
            Inc(J);
          end;
          AddMessage(Result, Msg);
          I := J - 1;
        end;
      mrTool:
        begin
          Msg := Default(TChatMessage);
          Msg.Role := crTool;
          Msg.Content := CapToolResult(Tail[I]);
          Msg.ToolCallId := Tail[I].ToolCallId;
          Msg.ToolName := Tail[I].ToolName;
          Msg.ToolOk := Tail[I].ToolOk;
          Msg.DurationMs := Tail[I].DurationMs;
          AddMessage(Result, Msg);
        end;
      { Tool calls are consumed with their assistant message above, or
        synthesised when the assistant had no content. }
      { A skill body IS part of the restored conversation: it was injected to
        stay, so a resumed session must still have it. Delivered as a plain
        user message; the body already carries its <skill_content> wrapper, so
        it needs no reformatting here. }
      mrSkill:
        begin
          Msg := Default(TChatMessage);
          Msg.Role := crUser;
          Msg.Content := Tail[I].Content;
          AddMessage(Result, Msg);
        end;
      mrReasoning, mrError:
        ;   // not part of the restored conversation
    end;
    Inc(I);
  end;
end;

function TSqliteConversationStore.Messages: TChatMessageArray;
var
  All: TChatMessageArray;
  I, SysCount, RestCount, Start: Integer;
begin
  All := Compose;
  if (FMaxMessages <= 0) or (Length(All) <= FMaxMessages) then
    Exit(All);

  { Keep every leading system message, then the last FMaxMessages of the rest. }
  I := 0;
  while (I <= High(All)) and (All[I].Role = crSystem) do
    Inc(I);
  SysCount := I;
  RestCount := Length(All) - SysCount;
  if RestCount <= FMaxMessages then
    Exit(All);

  Start := SysCount + (RestCount - FMaxMessages);
  { Starting mid-turn can orphan tool results; drop them. }
  while (Start < Length(All)) and (All[Start].Role = crTool) do
    Inc(Start);

  Result := Copy(All, 0, SysCount);
  for I := Start to High(All) do
    AddMessage(Result, All[I]);
end;

procedure TSqliteConversationStore.Clear;
begin
  // no-op: the history is durable, see the class comment
end;

end.
