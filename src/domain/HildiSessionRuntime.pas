unit HildiSessionRuntime;
{ The per-session headless runtime.

  The runtime owns one session's agent loop and serves the wire protocol over an
  AF_UNIX socket: `bind` is the acquisition (a live socket is the liveness
  proof), the ledger is the durable truth, and the wire carries the live turn
  only. It runs turns on TTurnWorker and bridges approvals through
  TApprovalGate, exactly as the TUI does in-process.

  The wire client (TSessionClient) and the transport primitives live in
  HildiSessionClient and .socket, so a UI client can link the
  client half without the loop or this server.

  Single-threaded runtime loop: one select over the listen socket and the
  attached clients, with the worker's queue drained each pass. No callback
  crosses threads on the server side. }

{$mode delphi}{$H+}

interface

uses
  Classes, Contnrs, SysUtils, SyncObjs,
  {$ifdef unix}BaseUnix, Sockets,{$endif}
  LLMClient, HildiAgent, HildiApproval, HildiMCPConfig, HildiMCPClient,
  HildiStore, HildiSession,
  HildiSessionProtocol, HildiSessionSocket,
  HildiSessionClient,
  HildiHarnessSession, HildiHarnessView,
  HildiSkills,
  HildiHarnessTurn,
  HildiHarnessTurnWorker,
  HildiReplyMeta,
  HildiSubagent, HildiSubagentSupervisor;

type
  TSessionRuntimeConfig = record
    SessionId: string;          // '' => create a new session
    WorkspacePath: string;      // '' => env / cwd
    StorePath: string;          // required (the runtime is store-backed)
    IdleExitMs: Integer;        // 0 => DefaultIdleExitMs
    { How long a finished-but-undrained turn may sit before it is failed. 0 =>
      DefaultTurnStallGraceMs. Exposed so a test can use a short grace. }
    StallGraceMs: Integer;
    { Exit this long after the last client disconnects (ms). 0 => the default;
      negative => never (a runtime outlives its clients). }
    ClientExitGraceMs: Integer;
    Model: string;              // '' => resolved from env/.env
    Endpoint: string;
    { The lineage root whose approval scope this session resolves against (a
      subagent sets this to its parent). '' => the session's own id. }
    ApprovalRootSessionId: string;
    { YOLO mode: no approval prompts. Set from --dangerously-skip-approvals=yes,
      which the TUI must FORWARD when it spawns this runtime - approvals are
      resolved HERE, in the runtime process, so a flag that stops at the TUI
      never reaches the code that decides. Process-scoped: never persisted. }
    SkipApprovals: Boolean;
    { Most turn events the replay buffer retains for a late-attaching client.
      0 or negative => DefaultMaxReplayEvents. There is no "unbounded": the
      ceiling is the point. }
    MaxReplayEvents: Integer;
    Transport: TLLMTransport;   // test seam
  end;

  { One attached client connection. Owned by the runtime's list. }
  TClientConn = class
  public
    Fd: Integer;
    Id: string;
    Role: TSessionRole;
    InBuf: AnsiString;
    OutBuf: AnsiString;
    LastSentSeq: Int64;
    Closing: Boolean;           // close once OutBuf drains
    destructor Destroy; override;
  end;

  TSessionRuntime = class
  private
    FConfig: TSessionRuntimeConfig;
    FSession: THarnessSession;
    FSessionId: string;
    FLoopId: string;
    FSocketPath: string;
    FIdleExitMs: Integer;
    FStallGraceMs: Integer;
    FClientExitGraceMs: Integer;
    FLastClientCount: Integer;
    FListenFd: Integer;
    FClients: TObjectList;
    FStop: Boolean;
    FSignalStop: Boolean;
    FExitReason: string;
    FSeq: Int64;
    FTurnActive: Boolean;
    FWorker: TTurnWorker;
    { When the turn was first seen active with its worker already finished. The
      worker can end without its terminal event being drained; without this the
      turn stays open forever. See CheckTurnStall. }
    FStallSince: Int64;
    { The turn in flight is a checkpoint turn: on completion the runtime records a
      checkpoint at the boundary from the assistant's reply. }
    FCheckpointTurn: Boolean;
    FDriver: string;
    FPendingDriver: string;
    FPendingSince: Int64;
    FNextClientId: Integer;
    FIdleDeadline: Int64;
    { When the runtime row was last re-stamped. See HeartbeatMinMs. }
    FHeartbeatAt: Int64;
    FLoopStarted: TSessionEvent;
    FReplay: array of TSessionEvent;
    FReplayLen: Integer;      { live entries, <= FReplayCap }
    FReplayCap: Integer;      { allocated slots; the resolved event cap }
    FReplayHead: Integer;     { ring index of the oldest live entry }
    FReplayFirstSeq: Int64;   { seq of the oldest live entry; 0 when empty }
    FReadSet, FWriteSet: TFDSet;
    FMaxFd: Integer;
    { Subagents: the supervisor (nil when this session may not delegate), its
      delegation tools, and the in-flight child ask awaiting an operator.
      FSubagentsKeep is the owning interface reference (the supervisor is a
      TInterfacedObject; the tools hold a second ref, so it must not be freed
      twice). }
    FSubagents: TSubagentSupervisor;
    FSubagentsKeep: ISubagentService;
    FSubagentTools: TSubagentToolSet;
    FPendingChildAsk: string;
    function Bind: Boolean;
    function Hwm: Int64;
    procedure RegisterRow;
    { Re-stamp the runtime row's updated_at. RegisterRuntime is an upsert, so
      re-registering IS the heartbeat - no separate store method. Called from the
      tick, unconditionally in every coordination mode: an unrenewed claim would
      otherwise be stolen the moment a peer joins. }
    procedure Heartbeat;
    { Finalize any tsRunning turn for this session (a loop that is gone). }
    procedure RecoverInterruptedTurns;
    procedure UnregisterRow;
    procedure EmitLoopStarted;
    function EmitEvent(AKind: TSessionEventKind): TSessionEvent;
    procedure Broadcast(const AEvent: TSessionEvent);
    procedure ReplayReset;
    procedure ReplayPush(const AEvent: TSessionEvent);
    procedure ReplyTo(AClient: TClientConn; const AId: string; AOk: Boolean;
      const AErrorCode: string);
    procedure QueueLine(AClient: TClientConn; const ALine: string);
    procedure FlushConn(AClient: TClientConn);
    procedure DropSlow(AClient: TClientConn);
    procedure SendHello(AClient: TClientConn);
    procedure SendError(AClient: TClientConn; const ACode, AMessage,
      ADetail: string);
    procedure ReplayTo(AClient: TClientConn; AFromSeq: Int64);
    function FindClient(const AId: string): TClientConn;
    procedure BuildSets;
    function NextTimeout: Integer;
    procedure AcceptClient;
    procedure HandleClients;
    procedure ReadClient(AClient: TClientConn);
    procedure HandleLine(AClient: TClientConn; const ALine: string);
    procedure HandleAttach(AClient: TClientConn;
      const ACommand: TSessionCommand);
    procedure HandleCommand(AClient: TClientConn;
      const ACommand: TSessionCommand);
    { Context checkpoint: draft a summary, then commit it as a checkpoint. }
    procedure HandleCheckpoint(AClient: TClientConn;
      const ACommand: TSessionCommand);
    { Undo a turn: revert its files and rewind its transcript. Lives here because
      the runtime owns the workspace - the client only asks, exactly as with a
      checkpoint. TurnId 0 means the newest completed turn. }
    procedure HandleUndo(AClient: TClientConn;
      const ACommand: TSessionCommand);
    { Redo what an undo took away: re-apply the turns from ACommand.TurnId
      forward, oldest first. TurnId 0 means the oldest undone turn. Driver-only,
      and refused while a turn is running for the same reason undo is. }
    procedure HandleRedo(AClient: TClientConn;
      const ACommand: TSessionCommand);
    procedure HandlePrompt(AClient: TClientConn;
      const ACommand: TSessionCommand);
    procedure HandleApprove(AClient: TClientConn;
      const ACommand: TSessionCommand);
    procedure HandleInterrupt(AClient: TClientConn;
      const ACommand: TSessionCommand);
    procedure HandleClaim(AClient: TClientConn;
      const ACommand: TSessionCommand);
    procedure HandleRelease(AClient: TClientConn;
      const ACommand: TSessionCommand);
    procedure HandleAbortSubagent(AClient: TClientConn;
      const ACommand: TSessionCommand);
    procedure HandleReleaseSubagent(AClient: TClientConn;
      const ACommand: TSessionCommand);
    { Skills. The runtime owns the registry, so it is the party that loads; the
      client only asks. A refusal (unknown key, denied approval) comes back as a
      typed error rather than a silent no-op. }
    procedure HandleLoadSkill(AClient: TClientConn;
      const ACommand: TSessionCommand);
    procedure HandleListSkills(AClient: TClientConn;
      const ACommand: TSessionCommand);
    { Answer scSkillDetail: one skill's full detail, sent only to the asking
      client. Fetch-on-demand rather than in the catalogue, so a multi-KB body
      crosses the wire only when a dialog actually opens. }
    procedure HandleSkillDetail(AClient: TClientConn;
      const ACommand: TSessionCommand);
    { Answer scMcpList: every server with BOTH status columns. Connection is
      mcUnknown here — only a probe answers it, and a list must not invent one.
      Active comes from TMcpProvider.OpenNames, which reads FOpen. }
    procedure HandleMcpList(AClient: TClientConn;
      const ACommand: TSessionCommand);
    { Answer scMcpProbe: probe every server through the manager and report the
      connection state. This is the ONLY thing that may set a connection to
      connected or disconnected; a list never guesses. }
    procedure HandleMcpProbe(AClient: TClientConn;
      const ACommand: TSessionCommand);
    { Answer scMcpReconnect: drop one server's transport and open it again, which
      refreshes auth through the existing OAuth path. Activation is deliberately
      untouched - reconnecting a transport is not loading a capability. }
    procedure HandleMcpReconnect(AClient: TClientConn;
      const ACommand: TSessionCommand);
    { Answer scMcpAdd: validate and save ONE record. Never connects - see SPEC
      7.1 - and re-answers with the list so the dialog updates in place. }
    procedure HandleMcpAdd(AClient: TClientConn;
      const ACommand: TSessionCommand);
    { Answer a reconnect that never reached the provider. Emits the SAME terminal
      event a real attempt does, because that event is what clears the app's
      busy state - a bare reply leaves the dialog permanently busy. }
    procedure EmitMcpReconnectFailed(AClient: TClientConn; const AKey,
      AReason: string);
    { Build the row for one stored server, given the active set. Delegates to the
      shared McpRowOf in HildiMCPConfig, so the runtime and the local driver
      cannot assemble the same row two different ways. }
    function McpRowFor(const ARow: TMcpServerRow;
      const AActiveSet: TStringArray;
      AConnection: TMcpConnection): TMcpRowStatus;
    { One server's connection, read from the manager's live runtime set. }
    function McpConnectionOf(const AName: string): TMcpConnection;
    { Push the current catalogue to every client, after a change. }
    procedure BroadcastSkills;
    { Drain child events for the runtime loop; relay them as events. }
    procedure DrainSubagents;
    { Test seam accessor: the session's loop. }
    function GetLoop: TAgentLoop;
    procedure StartAmbientTurn;
    { Record a checkpoint for a completed checkpoint turn (the assistant's reply)
      at the current message boundary. }
    procedure CommitCheckpoint(const ADocument: string);
    { Extract a reply's frontmatter (title + keywords) at the completed-turn
      boundary: set the session title (honouring an override) and the reply's
      keyword set. The raw reply is already stored verbatim. }
    procedure CommitReplyMetadata(const AReply: string);
    procedure StartTurn(const AText: string);
    procedure FinishTurn;
    procedure DrainTurn;
    { Fail a turn whose worker has finished but whose terminal event was never
      drained, so it cannot sit open forever. Never touches a running turn. }
    procedure CheckTurnStall;
    procedure HandleTurnEvent(const AEvent: TTurnEvent);
    procedure ReapClosing;
    procedure PromoteIfPending;
    procedure Shutdown;
  public
    { Resolves the workspace, opens the store, and builds the loop as
      THarnessSession does. Returns nil with AError on failure. }
    class function Open(const AConfig: TSessionRuntimeConfig;
      out AError: string): TSessionRuntime;
    destructor Destroy; override;
    { Bind, then accept and serve until stopped or idle-exit. Blocking. Returns
      the process exit code: 0 on idle-exit or "another runtime is live". }
    function Serve: Integer;
    procedure Stop;
    property SessionId: string read FSessionId;
    property SocketPath: string read FSocketPath;
    { Test seam: the listening descriptor, so a test can assert that it is
      close-on-exec. -1 before Serve binds. }
    property ListenFd: Integer read FListenFd;
    { Replay-ring observability (Runtime Replay Budget): the live event count,
      the allocated ceiling, and the seq of the oldest retained event (0 when
      empty). A runtime's replay memory is bounded by MaxReplayEvents. }
    property ReplayCount: Integer read FReplayLen;
    property ReplayCapacity: Integer read FReplayCap;
    property ReplayFirstSeq: Int64 read FReplayFirstSeq;
    { Test seam: the session's loop, so a test can queue an ambient item (a
      subagent result) at a controlled moment and assert the runtime starts the
      turn that delivers it. Not for production callers. }
    property ForTestLoop: TAgentLoop read GetLoop;
    property ForTestTurnActive: Boolean read FTurnActive;
  end;

const
  DefaultIdleExitMs = 300000;
  { Exit this long after the last client disconnects. Short so a quit TUI does
    not strand a runtime, but long enough to cancel on a quick reattach. }
  DefaultClientExitGraceMs = 2000;
  DefaultDriveRequestMs = 30000;
  { How long a turn may sit with its worker already finished, before the runtime
    treats it as stalled. This is NOT a turn timeout: a turn whose worker is
    still running is never touched, however long it takes. It only catches the
    case where the worker ended and its terminal event was never drained, which
    would otherwise leave the turn open forever. }
  DefaultTurnStallGraceMs = 5000;
  { Per-client outbound ceiling; a slower observer is dropped with a gap. }
  DefaultMaxOutBytes = 262144;
  { The runtime row's updated_at is a liveness stamp, and a row is only judged
    dead after DefaultRuntimeExpirySec = 90 s of silence (HildiTasks). Re-stamping
    on every loop tick therefore bought nothing and cost a SQLite write per tick -
    measured as ~3.6 MB of idle writes per 10 s, plus a WAL checkpoint every few
    seconds. Once a second is far inside the 90 s window and cuts the write rate
    by two orders of magnitude. }
  HeartbeatMinMs = 1000;
  { Most turn events the replay buffer retains for a late-attaching client. The
    buffer is a ring: past this it drops the oldest, so a runtime's replay memory
    is bounded by this rather than by its longest turn. A client whose FromSeq
    predates the window is told with an ekGap. Generous by default so a normal
    turn replays whole. }
  DefaultMaxReplayEvents = 65536;

{ Resolve the subagent knobs from the environment (defaults when unset). }
function ResolveSubagentMax: Integer;
function ResolveSubagentDepth: Integer;
function ResolveSubagentAutoDenyMs: Int64;

{ Parse `--session-runtime` argv and run the runtime. Returns the exit code. }
function RunSessionRuntime(const AArgs: array of string): Integer;

{ The runtime's own usage. Deliberately NOT HildiCLI.UsageText: that is the
  client's surface (`-p`, `--attach`, `--tail`, ...) and the runtime implements
  none of it. A help screen that lists options the program ignores is worse than
  no help screen. }
function RuntimeUsageText: string;

{ The select timeout (ms) for the runtime loop. 0 means "poll without blocking",
  which is only correct when the loop is about to exit; any other value blocks
  (bounded), so an idle runtime does not spin. A client attached keeps the
  runtime up regardless of the idle deadline, so it must block there too. }
function RuntimeSelectTimeout(ATurnActive: Boolean; AClientCount: Integer;
  ARemainingMs: Int64): Integer;

{ Decide whether a turn should be failed as stalled.

  The signal is precise, NOT a timeout: a turn whose worker is still running is
  never stalled, however long its tool call takes. Only a turn whose worker has
  already FINISHED -- and whose terminal event was therefore never drained -- can
  stall, and that turn would otherwise stay open forever.

  AStallSince is the observation clock (0 = not observed yet); the function
  updates it, so the caller stores whatever it leaves behind. }
function TurnIsStalled(ATurnActive, AWorkerFinished: Boolean; ANowMs: Int64;
  var AStallSince: Int64; AGraceMs: Integer): Boolean;

implementation

const
  TurnPollMs = 10;
  IdlePollMs = 200;
  SocketBacklog = 16;

function ResolveSubagentMax: Integer;
begin
  Result := HildiSubagent.ResolveSubagentMax(
    GetEnvironmentVariable('HILDI_SUBAGENT_MAX'));
end;

function ResolveSubagentDepth: Integer;
begin
  Result := HildiSubagent.ResolveSubagentDepth(
    GetEnvironmentVariable('HILDI_SUBAGENT_DEPTH'));
end;

function ResolveSubagentAutoDenyMs: Int64;
begin
  Result := HildiSubagent.ResolveSubagentAutoDenyMs(
    GetEnvironmentVariable('HILDI_SUBAGENT_AUTO_DENY_MS'));
end;

{ --- TClientConn -------------------------------------------------------- }

destructor TClientConn.Destroy;
begin
  {$ifdef unix}
  if Fd >= 0 then
    CloseSocket(Fd);
  {$endif}
  inherited Destroy;
end;

{ --- TSessionRuntime ---------------------------------------------------- }

class function TSessionRuntime.Open(const AConfig: TSessionRuntimeConfig;
  out AError: string): TSessionRuntime;
var
  Runtime: TSessionRuntime;
  HConfig: THarnessSessionConfig;
  SubCfg: TSubagentSupervisorConfig;
begin
  Result := nil;
  AError := '';
  if AConfig.StorePath = '' then
  begin
    AError := 'runtime requires a store path';
    Exit;
  end;
  Runtime := TSessionRuntime.Create;
  try
    Runtime.FConfig := AConfig;
    Runtime.FSessionId := AConfig.SessionId;
    Runtime.FIdleExitMs := AConfig.IdleExitMs;
    if Runtime.FIdleExitMs <= 0 then
      Runtime.FIdleExitMs := DefaultIdleExitMs;
    Runtime.FStallGraceMs := AConfig.StallGraceMs;
    if Runtime.FStallGraceMs <= 0 then
      Runtime.FStallGraceMs := DefaultTurnStallGraceMs;
    Runtime.FClientExitGraceMs := AConfig.ClientExitGraceMs;
    if Runtime.FClientExitGraceMs = 0 then
      Runtime.FClientExitGraceMs := DefaultClientExitGraceMs;
    Runtime.FClients := TObjectList.Create(True);
    Runtime.FListenFd := -1;
    Runtime.FSeq := 0;
    Runtime.FNextClientId := 0;
    { The replay ring: allocate once to the resolved cap, so the buffer never
      grows past it. }
    Runtime.FReplayCap := AConfig.MaxReplayEvents;
    if Runtime.FReplayCap <= 0 then
      Runtime.FReplayCap := DefaultMaxReplayEvents;
    SetLength(Runtime.FReplay, Runtime.FReplayCap);
    Runtime.FReplayLen := 0;
    Runtime.FReplayHead := 0;
    Runtime.FReplayFirstSeq := 0;

    HConfig := Default(THarnessSessionConfig);
    { Headless until a client attaches: auto-deny so an unattended run does not
      block forever. A connected client owns the timeout (see AcceptClient). }
    HConfig.ApprovalTimeoutMs := DefaultApprovalTimeoutMs;
    HConfig.WorkspacePath := AConfig.WorkspacePath;
    HConfig.StorePath := AConfig.StorePath;
    HConfig.SessionId := AConfig.SessionId;
    HConfig.Model := AConfig.Model;
    HConfig.Endpoint := AConfig.Endpoint;
    HConfig.ApprovalRootSessionId := AConfig.ApprovalRootSessionId;
    HConfig.SkipApprovals := AConfig.SkipApprovals;
    HConfig.Transport := AConfig.Transport;
    Runtime.FSession := THarnessSession.Open(HConfig, AError);
    if Runtime.FSession = nil then
    begin
      Runtime.Free;
      Exit(nil);
    end;
    Runtime.FSessionId := Runtime.FSession.View.SessionId;
    Runtime.FSocketPath := SocketPathFor(Runtime.FSessionId);
    Runtime.FLoopId := NewSessionId;

    { Subagents: the parent's runtime supervises its children. Created only when
      this session may delegate (below the depth cap) and it has a store; a
      session at the cap neither supervises nor advertises the tools. }
    if Runtime.FSession.View.Store <> nil then
    begin
      SubCfg := Default(TSubagentSupervisorConfig);
      SubCfg.WorkspacePath := AConfig.WorkspacePath;
      SubCfg.StorePath := AConfig.StorePath;
      SubCfg.RuntimeCommand := GetEnvironmentVariable('HILDI_RUNTIME_BIN');
      if SubCfg.RuntimeCommand = '' then
        SubCfg.RuntimeCommand := ResolveRuntimeBinary('', ParamStr(0));
      SubCfg.ParentSessionId := Runtime.FSessionId;
      SubCfg.ParentWorkspaceId := Runtime.FSession.View.WorkspaceId;
      SubCfg.ParentDepth := 0;
      SubCfg.MaxChildren := ResolveSubagentMax;
      SubCfg.MaxDepth := ResolveSubagentDepth;
      SubCfg.IdleExitMs := AConfig.IdleExitMs;
      SubCfg.AutoDenyMs := ResolveSubagentAutoDenyMs;
      { The child's approval root is this session's lineage root: itself for a
        root session, or the inherited root for a child. }
      if AConfig.ApprovalRootSessionId <> '' then
        SubCfg.ParentApprovalRoot := AConfig.ApprovalRootSessionId
      else
        SubCfg.ParentApprovalRoot := Runtime.FSessionId;
      Runtime.FSubagents := TSubagentSupervisor.Create(SubCfg,
        Runtime.FSession.View.Store);
      Runtime.FSubagentsKeep := Runtime.FSubagents;   // owning ref
      { Advertise the delegation tools only when this session may delegate. }
      if Runtime.FSubagents.CanDelegate then
      begin
        Runtime.FSubagentTools := TSubagentToolSet.Create(Runtime.FSubagents,
          Runtime.FSession.ApprovalService);
        Runtime.FSubagentTools.Register(Runtime.FSession.Tools);
      end;
    end;
  except
    on E: Exception do
    begin
      Runtime.Free;
      AError := E.Message;
      Exit(nil);
    end;
  end;
  Result := Runtime;
end;

destructor TSessionRuntime.Destroy;
begin
  Stop;
  if FWorker <> nil then
  begin
    FWorker.WaitFor;
    FWorker.Free;
    FWorker := nil;
  end;
  FSubagentTools.Free;
  FSubagentTools := nil;
  { Freeing the tools dropped their ref; releasing our own owning ref frees the
    supervisor exactly once. }
  FSubagentsKeep := nil;
  FSubagents := nil;
  FClients.Free;
  FSession.Free;
  inherited Destroy;
end;

procedure TSessionRuntime.Stop;
begin
  FStop := True;
end;

function TSessionRuntime.Hwm: Int64;
var
  Err: TStoreError;
begin
  Result := 0;
  if not FSession.View.Store.MessageHighWaterMark(FSessionId, Result, Err) then
    Result := 0;
end;

procedure TSessionRuntime.RecoverInterruptedTurns;
var
  Count: Integer;
  Err: TStoreError;
begin
  { The socket is bound, so this process owns the session; any turn still
    marked running belongs to a loop that is gone. Close them so the session
    never resumes mid-turn. }
  if (FSession = nil) or (FSession.View = nil) or (FSession.View.Store = nil) then
    Exit;
  if FSession.View.Store.FinalizeRunningTurns(FSessionId, 'recovered_on_start',
    Count, Err) and (Count > 0) then
    WriteLn(StdErr, 'session runtime: recovered ', Count,
      ' interrupted turn(s)');
end;

procedure TSessionRuntime.RegisterRow;
var
  Row: TSessionRuntimeRow;
  Err: TStoreError;
begin
  Row := Default(TSessionRuntimeRow);
  Row.SessionId := FSessionId;
  {$ifdef unix}
  Row.Pid := fpGetPid;
  {$else}
  Row.Pid := 0;
  {$endif}
  Row.SocketPath := FSocketPath;
  Row.Status := rsRunning;
  Row.StartedAt := NowMs;
  Row.UpdatedAt := NowMs;
  FSession.View.Store.RegisterRuntime(Row, Err);
end;

procedure TSessionRuntime.UnregisterRow;
var
  Err: TStoreError;
begin
  { Best effort: a clean exit deregisters, a crash cannot, so expiry is the
    backstop. Correctness must not depend on a graceful shutdown. }
  FSession.View.Store.ClearRuntime(FSessionId, Err);
end;

procedure TSessionRuntime.Heartbeat;
var
  Row: TSessionRuntimeRow;
  Err: TStoreError;
  Now: Int64;
begin
  { Presence, and nothing else. RegisterRuntime upserts, so this only moves
    updated_at - which is exactly what "I am still here" means.

    Unconditional in every mode on purpose. If renewal were conditional on
    multi-mode, a solo session's claims would go unrenewed, a peer would join, and
    the first reclaim would steal live work - with the mode-change notice arriving
    AFTER the damage. Notices are conditional; liveness is not.

    Rate-limited in TIME, not in mode - that distinction is the above property.
    The loop ticks at ~10 ms when a turn is active and ~200 ms when idle, and this
    used to write on every tick: a full SQLite upsert plus WAL traffic, measured
    at ~3.6 MB per 10 s of idle. Nothing reads the stamp more finely than
    DefaultRuntimeExpirySec = 90 s, so once a second is both safe and a hundredfold
    cheaper. The first call always writes, so a newly bound runtime is visible
    immediately. }
  Now := NowMs;
  if (FHeartbeatAt <> 0) and (Now - FHeartbeatAt < HeartbeatMinMs) then
    Exit;
  FHeartbeatAt := Now;

  Row := Default(TSessionRuntimeRow);
  Row.SessionId := FSessionId;
  {$ifdef unix}
  Row.Pid := fpGetPid;
  {$else}
  Row.Pid := 0;
  {$endif}
  Row.SocketPath := FSocketPath;
  Row.Status := rsRunning;
  Row.StartedAt := Now;   // re-stamped; the row is the live process, not history
  Row.UpdatedAt := Now;
  FSession.View.Store.RegisterRuntime(Row, Err);
end;

procedure TSessionRuntime.EmitLoopStarted;
begin
  FLoopStarted := Default(TSessionEvent);
  Inc(FSeq);
  FLoopStarted.Seq := FSeq;
  FLoopStarted.Ts := NowMs;
  FLoopStarted.Kind := ekLoopStarted;
  FLoopStarted.LoopId := FLoopId;
  FLoopStarted.SessionId := FSessionId;
  ReplayReset;
  ReplayPush(FLoopStarted);
end;

function TSessionRuntime.EmitEvent(AKind: TSessionEventKind): TSessionEvent;
begin
  Inc(FSeq);
  Result := Default(TSessionEvent);
  Result.Seq := FSeq;
  Result.Ts := NowMs;
  Result.Kind := AKind;
end;

procedure TSessionRuntime.ReplayReset;
var
  I, Idx: Integer;
begin
  { Release the previous turn's event strings (Text/Detail/ToolArguments/
    ToolReason are refcounted heap allocations) rather than pinning them until a
    later turn overwrites the slots. Only the live window can hold strings from
    this turn, so clear just it — O(len), not O(cap). Keep the allocation. }
  for I := 0 to FReplayLen - 1 do
  begin
    Idx := (FReplayHead + I) mod FReplayCap;
    FReplay[Idx] := Default(TSessionEvent);
  end;
  FReplayLen := 0;
  FReplayHead := 0;
  FReplayFirstSeq := 0;
end;

procedure TSessionRuntime.ReplayPush(const AEvent: TSessionEvent);
var
  Idx: Integer;
begin
  { A ring: once full, overwrite the oldest slot and advance the head. O(1), and
    the buffer never grows past the cap, so a runtime's replay memory is bounded
    by the cap rather than by its longest turn. }
  if FReplayCap <= 0 then
    Exit;
  if FReplayLen < FReplayCap then
  begin
    Idx := (FReplayHead + FReplayLen) mod FReplayCap;
    FReplay[Idx] := AEvent;
    if FReplayLen = 0 then
      FReplayFirstSeq := AEvent.Seq;
    Inc(FReplayLen);
  end
  else
  begin
    FReplay[FReplayHead] := AEvent;
    FReplayHead := (FReplayHead + 1) mod FReplayCap;
    { The oldest live entry is now the one after the head; its seq is the
      event's seq less the (Cap - 1) still ahead of it. }
    FReplayFirstSeq := AEvent.Seq - (FReplayCap - 1);
  end;
end;

procedure TSessionRuntime.Broadcast(const AEvent: TSessionEvent);
var
  I: Integer;
  M: TSessionMessage;
  Line: string;
  C: TClientConn;
begin
  if AEvent.Kind <> ekGap then
    ReplayPush(AEvent);
  M := Default(TSessionMessage);
  M.Kind := mkEvent;
  M.Event := AEvent;
  Line := TSessionCodec.Encode(M);
  for I := 0 to FClients.Count - 1 do
  begin
    C := TClientConn(FClients[I]);
    if C.Closing then
      Continue;
    C.LastSentSeq := AEvent.Seq;
    QueueLine(C, Line);
  end;
end;

procedure TSessionRuntime.ReplyTo(AClient: TClientConn; const AId: string;
  AOk: Boolean; const AErrorCode: string);
var
  M: TSessionMessage;
begin
  M := Default(TSessionMessage);
  M.Kind := mkReply;
  M.ReplyId := AId;
  M.Ok := AOk;
  M.ErrorCode := AErrorCode;
  QueueLine(AClient, TSessionCodec.Encode(M));
end;

procedure TSessionRuntime.QueueLine(AClient: TClientConn;
  const ALine: string);
begin
  if AClient.Closing then
    Exit;
  AClient.OutBuf := AClient.OutBuf + AnsiString(ALine);
  FlushConn(AClient);
  if Length(AClient.OutBuf) > DefaultMaxOutBytes then
    DropSlow(AClient);
end;

procedure TSessionRuntime.FlushConn(AClient: TClientConn);
var
  N: Integer;
begin
  while AClient.OutBuf <> '' do
  begin
    N := fpSend(AClient.Fd, @AClient.OutBuf[1], Length(AClient.OutBuf),
      SendFlags);
    if N > 0 then
      Delete(AClient.OutBuf, 1, N)
    else if (N < 0) and (fpGetErrno = ESysEINTR) then
      Continue
    else if (N < 0) and ((fpGetErrno = ESysEAGAIN) or
      (fpGetErrno = ESysEWOULDBLOCK)) then
      Break
    else
    begin
      { A hard send error means the peer is gone; drop the backlog so the
        connection is reaped instead of lingering forever. }
      AClient.OutBuf := '';
      AClient.Closing := True;
      Break;
    end;
  end;
end;

procedure TSessionRuntime.DropSlow(AClient: TClientConn);
var
  M: TSessionMessage;
begin
  AClient.OutBuf := '';
  M := Default(TSessionMessage);
  M.Kind := mkEvent;
  M.Event := Default(TSessionEvent);
  M.Event.Seq := FSeq;
  M.Event.Ts := NowMs;
  M.Event.Kind := ekGap;
  M.Event.FromSeq := AClient.LastSentSeq + 1;
  M.Event.ToSeq := AClient.LastSentSeq;
  AClient.OutBuf := AClient.OutBuf + AnsiString(TSessionCodec.Encode(M));
  M := Default(TSessionMessage);
  M.Kind := mkDetached;
  M.Reason := 'slow observer';
  AClient.OutBuf := AClient.OutBuf + AnsiString(TSessionCodec.Encode(M));
  AClient.Closing := True;
  FlushConn(AClient);
end;

procedure TSessionRuntime.SendHello(AClient: TClientConn);
var
  M: TSessionMessage;
begin
  M := Default(TSessionMessage);
  M.Kind := mkHello;
  M.Hello.Protocol := SessionProtocolName;
  M.Hello.Version := SessionProtocolVersion;
  M.Hello.SessionId := FSessionId;
  M.Hello.LoopId := FLoopId;
  M.Hello.Caps := [srObserve, srDrive];
  QueueLine(AClient, TSessionCodec.Encode(M));
end;

procedure TSessionRuntime.SendError(AClient: TClientConn; const ACode,
  AMessage, ADetail: string);
var
  M: TSessionMessage;
begin
  M := Default(TSessionMessage);
  M.Kind := mkError;
  M.ErrorCode := ACode;
  M.ErrorMessage := AMessage;
  M.Detail := ADetail;
  QueueLine(AClient, TSessionCodec.Encode(M));
end;

procedure TSessionRuntime.ReplayTo(AClient: TClientConn; AFromSeq: Int64);
var
  I, Idx: Integer;
  M: TSessionMessage;
  E: TSessionEvent;
  Start: Int64;
  Resolved: TStringList;
begin
  if FReplayLen = 0 then
    Exit;
  Start := AFromSeq;

  { Which asks have been ANSWERED, collected first so ordering inside the ring
    cannot matter (a resolution always follows its request, but the pre-pass
    makes that an assumption we do not rely on).

    Without this, a reattach with FromSeq = 0 - "the whole live turn" -
    re-delivered every approval request the turn had already had, including ones
    the operator had answered. They arrived indistinguishable from new asks, so
    the client re-showed each dialog and re-sent each choice. That is the same
    bug as switching subagents, one layer down: the spy and a session rejoin both
    go through here. }
  Resolved := TStringList.Create;
  try
    Resolved.Sorted := True;
    Resolved.Duplicates := dupIgnore;
    for I := 0 to FReplayLen - 1 do
    begin
      Idx := (FReplayHead + I) mod FReplayCap;
      if (FReplay[Idx].Seq >= Start) and
        (FReplay[Idx].Kind = ekApprovalResolved) and
        (FReplay[Idx].AskId <> '') then
        Resolved.Add(FReplay[Idx].AskId);
    end;

    if (Start > 0) and (Start < FReplayFirstSeq) then
    begin
      M := Default(TSessionMessage);
      M.Kind := mkEvent;
      M.Event := Default(TSessionEvent);
      M.Event.Seq := FSeq;
      M.Event.Ts := NowMs;
      M.Event.Kind := ekGap;
      M.Event.FromSeq := Start;
      M.Event.ToSeq := FReplayFirstSeq - 1;
      QueueLine(AClient, TSessionCodec.Encode(M));
      Start := FReplayFirstSeq;
    end;
    for I := 0 to FReplayLen - 1 do
    begin
      Idx := (FReplayHead + I) mod FReplayCap;
      if FReplay[Idx].Seq < Start then
        Continue;
      { A request whose ask is already resolved is HISTORY, not a live demand:
        replaying it asks the operator to answer something they answered. }
      if (FReplay[Idx].Kind = ekApprovalRequest) and
        (FReplay[Idx].AskId <> '') and
        (Resolved.IndexOf(FReplay[Idx].AskId) >= 0) then
        Continue;
      M := Default(TSessionMessage);
      M.Kind := mkEvent;
      M.Event := FReplay[Idx];
      AClient.LastSentSeq := FReplay[Idx].Seq;
      QueueLine(AClient, TSessionCodec.Encode(M));
    end;
  finally
    Resolved.Free;
  end;
end;

function TSessionRuntime.FindClient(const AId: string): TClientConn;
var
  I: Integer;
begin
  Result := nil;
  for I := 0 to FClients.Count - 1 do
    if TClientConn(FClients[I]).Id = AId then
      Exit(TClientConn(FClients[I]));
end;

function TSessionRuntime.Bind: Boolean;
var
  Addr: TUnixSockAddr;
  Len: TSockLen;
begin
  Result := False;
  {$ifdef unix}
  ForceDirectories(RuntimeDir);
  fpChmod(RuntimeDir, &700);
  if FileExists(FSocketPath) then
  begin
    if ConnectProbe(FSocketPath) then
      Exit(False);                       // another runtime is live
    fpUnlink(PAnsiChar(AnsiString(FSocketPath)));
  end;
  FListenFd := fpSocket(AF_UNIX, SOCK_STREAM, 0);
  if FListenFd < 0 then
    raise Exception.Create('could not create runtime socket');
  SetNoSigPipe(FListenFd);
  { The listening socket must not leak into children. A long-lived child (an MCP
    stdio server, a detached subagent runtime) that inherits it keeps the socket
    file alive after this runtime exits, and the NEXT connect() then succeeds
    against a backlog nobody accepts -- which surfaces to the operator as
    "runtime did not greet" rather than "no runtime". Closing on exec is what
    makes the socket's lifetime equal this process's. }
  SetCloseOnExec(FListenFd);
  if not MakeUnixAddr(FSocketPath, Addr, Len) then
    raise Exception.Create('runtime socket path is too long: ' + FSocketPath);
  if fpBind(FListenFd, PSockAddr(@Addr), Len) <> 0 then
  begin
    if ConnectProbe(FSocketPath) then
      Exit(False);                       // lost a race; another is live
    raise Exception.Create('could not bind runtime socket: ' + FSocketPath);
  end;
  if fpListen(FListenFd, SocketBacklog) <> 0 then
    raise Exception.Create('could not listen on runtime socket');
  SetNonBlocking(FListenFd);
  Result := True;
  {$else}
  raise Exception.Create('session runtimes require Unix sockets');
  {$endif}
end;

procedure TSessionRuntime.BuildSets;
var
  I: Integer;
  C: TClientConn;
begin
  fpFD_ZERO(FReadSet);
  fpFD_ZERO(FWriteSet);
  FMaxFd := FListenFd;
  fpFD_SET(FListenFd, FReadSet);
  for I := 0 to FClients.Count - 1 do
  begin
    C := TClientConn(FClients[I]);
    if C.Fd > FMaxFd then
      FMaxFd := C.Fd;
    if not C.Closing then
      fpFD_SET(C.Fd, FReadSet);
    if C.OutBuf <> '' then
      fpFD_SET(C.Fd, FWriteSet);
  end;
end;

function TurnIsStalled(ATurnActive, AWorkerFinished: Boolean; ANowMs: Int64;
  var AStallSince: Int64; AGraceMs: Integer): Boolean;
begin
  Result := False;
  { No turn in flight: nothing can stall, and any prior observation is stale. }
  if not ATurnActive then
  begin
    AStallSince := 0;
    Exit;
  end;
  { A worker still running IS progress. This is why the check is not a timeout:
    a long tool call must never be mistaken for a stall. }
  if not AWorkerFinished then
  begin
    AStallSince := 0;
    Exit;
  end;
  { First observation of a finished-but-undrained turn: start the clock. }
  if AStallSince = 0 then
  begin
    AStallSince := ANowMs;
    Exit;
  end;
  if ANowMs - AStallSince < AGraceMs then
    Exit;
  Result := True;
end;

function RuntimeSelectTimeout(ATurnActive: Boolean; AClientCount: Integer;
  ARemainingMs: Int64): Integer;
begin
  if ATurnActive then
    Exit(TurnPollMs);
  { A client keeps the runtime up, so the idle deadline is irrelevant: block on
    select rather than poll. Returning 0 here (the old behaviour) spun the loop
    at 100% CPU once the deadline passed with a client attached. }
  if AClientCount > 0 then
    Exit(IdlePollMs);
  if ARemainingMs <= 0 then
    Exit(0);
  if ARemainingMs > IdlePollMs then
    Result := IdlePollMs
  else
    Result := ARemainingMs;
end;

function TSessionRuntime.GetLoop: TAgentLoop;
begin
  Result := FSession.Loop;
end;

function TSessionRuntime.NextTimeout: Integer;
begin
  Result := RuntimeSelectTimeout(FTurnActive, FClients.Count,
    FIdleDeadline - NowMs);
end;

{ The signal handler for SIGTERM/SIGINT: async-signal-safe, it only sets a
  flag. The serve loop observes it like FStop. }
var
  GSignalStop: Boolean = False;

procedure RuntimeSignalHandler(ASig: cint); cdecl;
begin
  GSignalStop := True;
end;

procedure InstallRuntimeSignals;
var
  Act: SigActionRec;
begin
  {$ifdef unix}
  FillChar(Act, SizeOf(Act), 0);
  Act.sa_handler := SigActionHandler(@RuntimeSignalHandler);
  fpSigAction(SIGTERM, @Act, nil);
  fpSigAction(SIGINT, @Act, nil);
  {$endif}
end;

procedure TSessionRuntime.AcceptClient;
var
  Addr: TUnixSockAddr;
  Len: TSockLen;
  Fd: Integer;
  C: TClientConn;
begin
  {$ifdef unix}
  Len := SizeOf(Addr);
  Fd := fpAccept(FListenFd, PSockAddr(@Addr), @Len);
  if Fd < 0 then
    Exit;
  SetNoSigPipe(Fd);
  SetNonBlocking(Fd);
  C := TClientConn.Create;
  C.Fd := Fd;
  Inc(FNextClientId);
  C.Id := 'c' + IntToStr(FNextClientId);
  FClients.Add(C);
  { A connected client owns the approval timeout: wait indefinitely. }
  FSession.Gate.SetTimeoutMs(0);
  SendHello(C);
  {$endif}
end;

procedure TSessionRuntime.ReadClient(AClient: TClientConn);
var
  Tmp: array[0..4095] of Byte;
  N: Integer;
  Line: string;
begin
  {$ifdef unix}
  while True do
  begin
    N := fpRecv(AClient.Fd, @Tmp, SizeOf(Tmp), 0);
    if N > 0 then
    begin
      SetLength(AClient.InBuf, Length(AClient.InBuf) + N);
      Move(Tmp, AClient.InBuf[Length(AClient.InBuf) - N + 1], N);
    end
    else if (N < 0) and (fpGetErrno = ESysEINTR) then
      Continue
    else if (N < 0) and ((fpGetErrno = ESysEAGAIN) or
      (fpGetErrno = ESysEWOULDBLOCK)) then
      Break
    else
    begin
      AClient.Closing := True;
      Break;
    end;
  end;
  while ExtractLine(AClient.InBuf, Line) do
    HandleLine(AClient, Line);
  {$endif}
end;

procedure TSessionRuntime.HandleClients;
var
  I: Integer;
  C: TClientConn;
begin
  for I := FClients.Count - 1 downto 0 do
  begin
    C := TClientConn(FClients[I]);
    if (not C.Closing) and (fpFD_ISSET(C.Fd, FReadSet) <> 0) then
      ReadClient(C);
    if C.OutBuf <> '' then
      FlushConn(C);
  end;
end;

procedure TSessionRuntime.HandleLine(AClient: TClientConn; const ALine: string);
var
  M: TSessionMessage;
begin
  if not TSessionCodec.Decode(ALine, M) then
  begin
    SendError(AClient, 'bad_message', 'could not parse message', '');
    AClient.Closing := True;
    Exit;
  end;
  case M.Kind of
    mkAttach:
      HandleAttach(AClient, M.Command);
    mkDetach:
      AClient.Closing := True;
    mkCmd:
      HandleCommand(AClient, M.Command);
    mkPing:
      begin
        M := Default(TSessionMessage);
        M.Kind := mkPong;
        QueueLine(AClient, TSessionCodec.Encode(M));
      end;
  else
    SendError(AClient, 'bad_message', 'unexpected message', '');
  end;
end;

procedure TSessionRuntime.HandleAttach(AClient: TClientConn;
  const ACommand: TSessionCommand);
var
  Granted: TSessionRole;
  M: TSessionMessage;
begin
  if ACommand.FromSeq < 0 then
  begin
    SendError(AClient, 'bad_message', 'from_seq must be >= 0', '');
    AClient.Closing := True;
    Exit;
  end;

  Granted := srObserve;
  if ACommand.Role = srDrive then
    if (FDriver = '') or (FDriver = AClient.Id) then
    begin
      FDriver := AClient.Id;
      Granted := srDrive;
    end;
  AClient.Role := Granted;

  M := Default(TSessionMessage);
  M.Kind := mkAttached;
  M.Attached.Role := Granted;
  M.Attached.Driver := FDriver;
  M.Attached.LastSeq := FSeq;
  M.Attached.StoreHwm := Hwm;
  QueueLine(AClient, TSessionCodec.Encode(M));
  ReplayTo(AClient, ACommand.FromSeq);
  { The skill catalogue is STATE, not a stream of changes: a client that attaches
    now has missed every previous ekSkills broadcast, and without this its cache
    stays empty - so the palette reports "no skills available" on a session that
    has skills. Sent to THIS client only and not through Broadcast: it is not an
    event that happened, it is the current picture, and pushing it into the
    replay buffer would duplicate it for every later attach. }
  if FSession.Skills <> nil then
  begin
    M := Default(TSessionMessage);
    M.Kind := mkEvent;
    M.Event := EmitEvent(ekSkills);
    M.Event.SkillKeys := FSession.Skills.Keys;
    M.Event.SkillLoadedKeys := FSession.Skills.LoadedKeys;
    QueueLine(AClient, TSessionCodec.Encode(M));
  end;
end;

procedure TSessionRuntime.HandleCommand(AClient: TClientConn;
  const ACommand: TSessionCommand);
begin
  case ACommand.Kind of
    scPrompt:
      HandlePrompt(AClient, ACommand);
    scApprove:
      HandleApprove(AClient, ACommand);
    scInterrupt:
      HandleInterrupt(AClient, ACommand);
    scClaimDrive:
      HandleClaim(AClient, ACommand);
    scReleaseDrive:
      HandleRelease(AClient, ACommand);
    scPing:
      ReplyTo(AClient, ACommand.Id, True, '');
    scUndo:
      HandleUndo(AClient, ACommand);
    scRedo:
      HandleRedo(AClient, ACommand);
    scCheckpoint:
      HandleCheckpoint(AClient, ACommand);
    scShutdown:
      begin
        if AClient.Role <> srDrive then
        begin
          ReplyTo(AClient, ACommand.Id, False, 'not_driver');
          Exit;
        end;
        ReplyTo(AClient, ACommand.Id, True, '');
        FExitReason := 'shutdown_command';
        FStop := True;
      end;
    scAttach, scDetach:
      SendError(AClient, 'unknown_cmd', 'unknown command', '');
    scAbortSubagent:
      HandleAbortSubagent(AClient, ACommand);
    scReleaseSubagent:
      HandleReleaseSubagent(AClient, ACommand);
    scLoadSkill:
      HandleLoadSkill(AClient, ACommand);
    scSkills:
      HandleListSkills(AClient, ACommand);
    scSkillDetail:
      HandleSkillDetail(AClient, ACommand);
    scMcpList:
      HandleMcpList(AClient, ACommand);
    scMcpProbe:
      HandleMcpProbe(AClient, ACommand);
    scMcpReconnect:
      HandleMcpReconnect(AClient, ACommand);
    scMcpAdd:
      HandleMcpAdd(AClient, ACommand);
  end;
end;

procedure TSessionRuntime.HandleCheckpoint(AClient: TClientConn;
  const ACommand: TSessionCommand);
begin
  if AClient.Role <> srDrive then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'not_driver');
    Exit;
  end;
  if FWorker <> nil then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'busy');
    Exit;
  end;
  ReplyTo(AClient, ACommand.Id, True, '');
  { The checkpoint is an ordinary turn. Queue the summarization instruction as an
    ambient message and run an ambient turn: it streams like any turn, the
    assistant's reply is the document, and the ledger records it. The checkpoint
    itself is committed when the turn completes (see HandleTurnEvent, teDone). }
  FSession.Loop.PromptQueue.PushAmbient(CheckpointInstruction, '',
    'checkpoint', 'checkpoint', 'running', 0);
  FCheckpointTurn := True;
  StartAmbientTurn;
end;

procedure TSessionRuntime.CommitCheckpoint(const ADocument: string);
var
  Seq: Int64;
  StoreErr: TStoreError;
  E: TSessionEvent;
begin
  if Trim(ADocument) = '' then
  begin
    E := EmitEvent(ekError);
    E.Text := 'checkpoint produced no document';
    Broadcast(E);
    Exit;
  end;
  if (FSession.View.Store = nil) or
    not FSession.View.Store.SaveCheckpoint(FSessionId, ADocument, Seq, StoreErr) then
  begin
    E := EmitEvent(ekError);
    E.Text := 'checkpoint failed';
    E.Detail := StoreErr.Message;
    Broadcast(E);
    Exit;
  end;
  E := EmitEvent(ekCheckpointCommitted);
  E.TurnSeq := Seq;
  E.Text := 'checkpoint committed';
  Broadcast(E);
end;

procedure TSessionRuntime.CommitReplyMetadata(const AReply: string);
var
  Meta: TReplyMeta;
  MsgId: Int64;
  StoreErr: TStoreError;
  Store: TSqliteStore;
begin
  if (FSession.View.Store = nil) or (AReply = '') then
    Exit;
  Meta := ExtractReplyMeta(AReply);
  if not Meta.HasMeta then
    Exit;   { a non-substantive reply: leave the title and keywords unchanged }
  Store := FSession.View.Store;
  { The session title (the store ignores it when an override is set). }
  if Meta.Title <> '' then
    Store.SetSessionTitle(FSessionId, Meta.Title, StoreErr);
  { The reply's keywords, attached to its assistant message. }
  if Length(Meta.Keywords) > 0 then
    if Store.LastAssistantMessageId(FSessionId, MsgId, StoreErr) and (MsgId > 0)
    then
      Store.SetReplyKeywords(MsgId, Meta.Keywords, StoreErr);
end;

procedure TSessionRuntime.HandleUndo(AClient: TClientConn;
  const ACommand: TSessionCommand);
var
  TurnId: Int64;
  Detail: string;
  E: TSessionEvent;
begin
  { The runtime owns the workspace, so this is the only party that may move it -
    the client only asks, exactly as with a checkpoint. }
  if AClient.Role <> srDrive then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'not_driver');
    Exit;
  end;
  { Refused while a turn runs: the loop holds the workspace, so a revert
    underneath it has no correct resolution. }
  if FWorker <> nil then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'busy');
    Exit;
  end;
  TurnId := ACommand.TurnId;
  if TurnId <= 0 then
  begin
    { 0 means "the newest one the operator could mean": the latest COMPLETED
      turn. A running turn is refused above, a failed one changed nothing worth
      undoing. }
    if FSession.View.LastTurn.Status = tsCompleted then
      TurnId := FSession.View.LastTurn.Id;
  end;
  if TurnId <= 0 then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'no turn to undo');
    Exit;
  end;
  { UndoTurn moves the files AND the transcript together, or neither. Its refusal
    reason is the operator's explanation, so it goes back verbatim. }
  if FSession.UndoTurn(TurnId, Detail) then
  begin
    ReplyTo(AClient, ACommand.Id, True, '');
    { Tell every client the transcript moved, so the app can rebuild it and hand
      the turn's prompt back to the composer. Without this the operator sees no
      change at all even though the undo succeeded. }
    E := EmitEvent(ekUndone);
    E.TurnSeq := TurnId;   { the wire field is named turn_id; it carries the ID }
    Broadcast(E);
  end
  else
    ReplyTo(AClient, ACommand.Id, False, Detail);
end;

procedure TSessionRuntime.HandleRedo(AClient: TClientConn;
  const ACommand: TSessionCommand);
var
  TurnId: Int64;
  Detail: string;
begin
  { The mirror of HandleUndo, with the same two refusals for the same reasons. }
  if AClient.Role <> srDrive then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'not_driver');
    Exit;
  end;
  if FWorker <> nil then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'busy');
    Exit;
  end;
  TurnId := ACommand.TurnId;
  if TurnId <= 0 then
    { 0 means "the oldest one the operator could mean": the earliest turn that
      is currently REDOABLE - undone and above the redo floor a later prompt
      raised. Using the oldest undone turn instead would select one the operator
      abandoned, and then refuse even when a later turn is genuinely redoable. }
    TurnId := FSession.OldestRedoableTurn;
  if TurnId <= 0 then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'nothing to redo');
    Exit;
  end;
  if FSession.RedoTurn(TurnId, Detail) then
    ReplyTo(AClient, ACommand.Id, True, '')
  else
    ReplyTo(AClient, ACommand.Id, False, Detail);
end;

procedure TSessionRuntime.HandlePrompt(AClient: TClientConn;
  const ACommand: TSessionCommand);
begin
  if AClient.Role <> srDrive then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'not_driver');
    Exit;
  end;
  if FWorker <> nil then
    FWorker.QueuePrompt(ACommand.Text)
  else
    StartTurn(ACommand.Text);
  ReplyTo(AClient, ACommand.Id, True, '');
end;

procedure TSessionRuntime.HandleLoadSkill(AClient: TClientConn;
  const ACommand: TSessionCommand);
var
  Detail: string;
begin
  { The runtime owns the registry, so it loads. A model-initiated load asks; an
    operator-typed one records the session approval first and does not. This path
    is the operator's, so it uses LoadSkillByName. }
  if AClient.Role <> srDrive then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'not_driver');
    Exit;
  end;
  Detail := '';
  if not FSession.LoadSkillByName(ACommand.SkillKey, Detail) then
  begin
    ReplyTo(AClient, ACommand.Id, False, Detail);
    Exit;
  end;
  ReplyTo(AClient, ACommand.Id, True, '');
  BroadcastSkills;
end;

procedure TSessionRuntime.HandleListSkills(AClient: TClientConn;
  const ACommand: TSessionCommand);
begin
  ReplyTo(AClient, ACommand.Id, True, '');
  BroadcastSkills;
end;

procedure TSessionRuntime.HandleSkillDetail(AClient: TClientConn;
  const ACommand: TSessionCommand);
var
  E: TSessionEvent;
  S: TSkill;
  M: TSessionMessage;
begin
  { Answer to the ASKING client only, and not through Broadcast: this is a
    request/response, not a state change every client needs. Putting it in the
    replay buffer would replay the body to every later attach. }
  if (FSession.Skills = nil) or (ACommand.SkillKey = '') then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'no such skill: ' + ACommand.SkillKey);
    Exit;
  end;
  S := FSession.Skills.SkillOf(ACommand.SkillKey);
  if S.Key = '' then
  begin
    ReplyTo(AClient, ACommand.Id, False,
      'no such skill: ' + ACommand.SkillKey);
    Exit;
  end;
  ReplyTo(AClient, ACommand.Id, True, '');
  E := Default(TSessionEvent);
  E := EmitEvent(ekSkillDetail);
  E.SkillDetailKey := S.Key;
  E.SkillName := S.Name;
  E.SkillDescription := S.Description;
  E.SkillLicense := S.License;
  E.SkillCompatibility := S.Compatibility;
  E.SkillAllowedTools := S.AllowedTools;
  E.SkillLocation := S.Location;
  E.SkillResources := S.Resources;
  E.SkillBody := S.Instructions;
  E.SkillIsLoaded := FSession.Skills.StateOf(S.Key) = ssLoaded;
  M := Default(TSessionMessage);
  M.Kind := mkEvent;
  M.Event := E;
  QueueLine(AClient, TSessionCodec.Encode(M));
end;

function TSessionRuntime.McpRowFor(const ARow: TMcpServerRow;
  const AActiveSet: TStringArray;
  AConnection: TMcpConnection): TMcpRowStatus;
begin
  { One implementation, in HildiMCPConfig: the local driver builds the same row
    for the in-process path, and two copies of this assembly would drift the
    first time a field was added. }
  Result := McpRowOf(ARow, AActiveSet, AConnection);
end;

procedure TSessionRuntime.HandleMcpList(AClient: TClientConn;
  const ACommand: TSessionCommand);
var
  Rows: TMcpServerRowArray;
  Err: TStoreError;
  Live: TStringArray;
  E: TSessionEvent;
  M: TSessionMessage;
  I: Integer;
begin
  if (FSession = nil) or (FSession.View = nil) or
    (FSession.View.Store = nil) then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'no store');
    Exit;
  end;
  Rows := nil;
  if not FSession.View.Store.ListMcpServers(Rows, Err) then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'could not list mcp servers');
    Exit;
  end;
  { The active set comes from the provider, which owns FOpen. A nil provider
    means no MCP is in play, which is honestly "nothing active". }
  Live := nil;
  if FSession.McpProvider <> nil then
    Live := FSession.McpProvider.OpenNames;
  E := EmitEvent(ekMcpList);
  SetLength(E.McpRows, Length(Rows));
  for I := 0 to High(Rows) do
    E.McpRows[I] := McpRowFor(Rows[I], Live, mcUnknown);
  ReplyTo(AClient, ACommand.Id, True, '');
  { Answer the ASKING client only: this is a request/response, and replaying it
    into the ring would hand a later attach a snapshot that may be minutes
    stale, presented as current. }
  M := Default(TSessionMessage);
  M.Kind := mkEvent;
  M.Event := E;
  QueueLine(AClient, TSessionCodec.Encode(M));
end;

function TSessionRuntime.McpConnectionOf(const AName: string): TMcpConnection;
var
  State: TMcpServerState;
begin
  { Not knowing the server is UNKNOWN, never disconnected: the manager has no
    runtime for a name it was never given, and "we do not hold it" is not the
    same claim as "its transport is down". }
  if (FSession = nil) or (FSession.McpProvider = nil) then
    Exit(mcUnknown);
  if not FSession.McpProvider.TransportStateOf(AName, State) then
    Exit(mcUnknown);
  if State = mssConnected then
    Result := mcConnected
  else
    Result := mcDisconnected;
end;

procedure TSessionRuntime.HandleMcpProbe(AClient: TClientConn;
  const ACommand: TSessionCommand);
var
  Rows: TMcpServerRowArray;
  Err: TStoreError;
  Live: TStringArray;
  E: TSessionEvent;
  M: TSessionMessage;
  I: Integer;
begin
  if (FSession = nil) or (FSession.View = nil) or
    (FSession.View.Store = nil) then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'no store');
    Exit;
  end;
  Rows := nil;
  if not FSession.View.Store.ListMcpServers(Rows, Err) then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'could not list mcp servers');
    Exit;
  end;
  Live := nil;
  if FSession.McpProvider <> nil then
    Live := FSession.McpProvider.OpenNames;
  E := EmitEvent(ekMcpProbeResult);
  SetLength(E.McpRows, Length(Rows));
  for I := 0 to High(Rows) do
    { The manager's live state IS the probe: it is the only thing that knows
      whether a transport is up. An ACTIVE probe would spawn a process per server
      and stall the dialog, which is exactly what opening a dialog must not do. }
    E.McpRows[I] := McpRowFor(Rows[I], Live, McpConnectionOf(Rows[I].Name));
  ReplyTo(AClient, ACommand.Id, True, '');
  M := Default(TSessionMessage);
  M.Kind := mkEvent;
  M.Event := E;
  QueueLine(AClient, TSessionCodec.Encode(M));
end;

procedure TSessionRuntime.EmitMcpReconnectFailed(AClient: TClientConn;
  const AKey, AReason: string);
var
  E: TSessionEvent;
  M: TSessionMessage;
  Row: TMcpRowStatus;
begin
  E := EmitEvent(ekMcpReconnectDone);
  SetLength(E.McpRows, 1);
  Row := Default(TMcpRowStatus);
  Row.Key := AKey;
  Row.Connection := mcUnknown;
  Row.Error := AReason;
  E.McpRows[0] := Row;
  M := Default(TSessionMessage);
  M.Kind := mkEvent;
  M.Event := E;
  QueueLine(AClient, TSessionCodec.Encode(M));
end;

procedure TSessionRuntime.HandleMcpReconnect(AClient: TClientConn;
  const ACommand: TSessionCommand);
var
  Rows: TMcpServerRowArray;
  Err: TStoreError;
  Live: TStringArray;
  E: TSessionEvent;
  M: TSessionMessage;
  I, Found: Integer;
  Key: string;
  ProbeErr: string;
begin
  if (FSession = nil) or (FSession.View = nil) or
    (FSession.View.Store = nil) then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'no store');
    Exit;
  end;
  Key := ACommand.McpKey;
  Rows := nil;
  if not FSession.View.Store.ListMcpServers(Rows, Err) then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'could not list mcp servers');
    Exit;
  end;
  Found := -1;
  for I := 0 to High(Rows) do
    if SameText(Rows[I].Name, Key) then
    begin
      Found := I;
      Break;
    end;
  if Found < 0 then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'unknown mcp server: ' + Key);
    { AND an event. A reply alone is not enough: the app's busy state is cleared
      by teMcpReconnectDone, and mkReply is consumed by the client's request/
      response path, never surfaced to the UI. A refusal that only replied left
      the dialog busy forever - the operator could not even press Escape. }
    EmitMcpReconnectFailed(AClient, Key, 'unknown mcp server: ' + Key);
    Exit;
  end;
  if FSession.McpProvider = nil then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'no mcp provider');
    EmitMcpReconnectFailed(AClient, Key, 'no mcp provider');
    Exit;
  end;
  ProbeErr := '';
  if not Rows[Found].Enabled then
  begin
    { Enabling is a config change, not a reconnect. Say so rather than opening a
      server the operator turned off. }
    ReplyTo(AClient, ACommand.Id, False, 'not enabled');
    EmitMcpReconnectFailed(AClient, Key, 'not enabled: enable it first');
    Exit;
  end;
  FSession.McpProvider.Reconnect(Key, ProbeErr);
  Live := FSession.McpProvider.OpenNames;
  E := EmitEvent(ekMcpReconnectDone);
  SetLength(E.McpRows, 1);
  E.McpRows[0] := McpRowFor(Rows[Found], Live, McpConnectionOf(Key));
  E.McpRows[0].Error := ProbeErr;
  ReplyTo(AClient, ACommand.Id, ProbeErr = '', ProbeErr);
  M := Default(TSessionMessage);
  M.Kind := mkEvent;
  M.Event := E;
  QueueLine(AClient, TSessionCodec.Encode(M));
end;

procedure TSessionRuntime.HandleMcpAdd(AClient: TClientConn;
  const ACommand: TSessionCommand);
var
  Parsed: TMcpServerRowArray;
  Err: string;
  StoreErr: TStoreError;
  Row: TMcpServerRow;
begin
  if AClient.Role <> srDrive then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'not_driver');
    Exit;
  end;
  if (FSession = nil) or (FSession.View = nil) or
    (FSession.View.Store = nil) then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'no store');
    Exit;
  end;
  if ACommand.McpRecordJson = '' then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'missing record');
    Exit;
  end;
  { The wire carries ONE record as an `mcpServers` document, so it is parsed by
    the same function the config file and the CLI use. A second representation
    would drift from those two. }
  if not ParseMcpServersJson(ACommand.McpRecordJson, msWorkspace,
    FSession.View.WorkspaceId, Parsed, Err) then
  begin
    ReplyTo(AClient, ACommand.Id, False, Err);
    Exit;
  end;
  if Length(Parsed) <> 1 then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'exactly one server expected');
    Exit;
  end;
  Row := Parsed[0];
  { Validation is the SHARED one, so the dialog and the CLI cannot disagree
    about what is legal. The message goes back verbatim for the form to show. }
  if not ValidateMcpServerRow(Row, Err) then
  begin
    ReplyTo(AClient, ACommand.Id, False, Err);
    Exit;
  end;
  if not FSession.View.Store.SaveMcpServer(Row, StoreErr) then
  begin
    ReplyTo(AClient, ACommand.Id, False, StoreErr.Message);
    Exit;
  end;
  { Adding NEVER connects: connecting is `r`'s job, and an add that connected
    would block the dialog on a spawn or an OAuth browser flow (SPEC 7.1).

    Nothing is reconciled here either, deliberately. THarnessSession already
    wires ReconcileMcpSkills to FLoop.OnTurnStart, so the new server is declared
    to the manifest at the next turn boundary - which is when the model could
    first use it. Reconciling now would be a second path to the same state, and
    the list below already shows the new row because it reads the store. }
  ReplyTo(AClient, ACommand.Id, True, '');
  { Re-answer with the list, which the event contract already promises after a
    successful add: the dialog updates in place rather than making a second
    round trip. }
  HandleMcpList(AClient, ACommand);
end;


procedure TSessionRuntime.BroadcastSkills;
var
  E: TSessionEvent;
begin
  if FSession.Skills = nil then
    Exit;
  E := EmitEvent(ekSkills);
  E.SkillKeys := FSession.Skills.Keys;
  E.SkillLoadedKeys := FSession.Skills.LoadedKeys;
  Broadcast(E);
end;

procedure TSessionRuntime.HandleApprove(AClient: TClientConn;
  const ACommand: TSessionCommand);
var
  E: TSessionEvent;
begin
  if AClient.Role <> srDrive then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'not_driver');
    Exit;
  end;
  { A namespaced ask id (<child>/<ask>) is a child's approval, relayed down to
    that child; otherwise it is this session's own gate ask. }
  if (FSubagents <> nil) and (Pos('/', ACommand.AskId) > 0) then
  begin
    FSubagents.AnswerChildAsk(Copy(ACommand.AskId, 1,
      Pos('/', ACommand.AskId) - 1),
      Copy(ACommand.AskId, Pos('/', ACommand.AskId) + 1, MaxInt),
      ACommand.Choice);
    FPendingChildAsk := '';
  end
  else
    FSession.Gate.Answer(StrToIntDef(ACommand.AskId, 0), ACommand.Choice);
  E := EmitEvent(ekApprovalResolved);
  E.AskId := ACommand.AskId;
  E.Choice := ACommand.Choice;
  Broadcast(E);
  ReplyTo(AClient, ACommand.Id, True, '');
end;

procedure TSessionRuntime.HandleInterrupt(AClient: TClientConn;
  const ACommand: TSessionCommand);
begin
  if AClient.Role <> srDrive then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'not_driver');
    Exit;
  end;
  if FWorker <> nil then
    FWorker.RequestCancel;
  { Release any tool call blocked in the approval gate, so the interrupt is not
    held up until the (possibly infinite) approval timeout. The loop's cancel
    check then stops the turn at the next boundary; the batch's calls and
    results stay paired. }
  FSession.Gate.Cancel;
  ReplyTo(AClient, ACommand.Id, True, '');
end;

procedure TSessionRuntime.HandleClaim(AClient: TClientConn;
  const ACommand: TSessionCommand);
var
  E: TSessionEvent;
begin
  if FDriver = AClient.Id then
  begin
    ReplyTo(AClient, ACommand.Id, True, '');
    Exit;
  end;
  if FDriver = '' then
  begin
    FDriver := AClient.Id;
    AClient.Role := srDrive;
    FPendingDriver := '';
    E := EmitEvent(ekDriveGranted);
    E.Client := FDriver;
    Broadcast(E);
    ReplyTo(AClient, ACommand.Id, True, '');
    Exit;
  end;
  { Held: ask the driver. A driver is never evicted without consent. }
  FPendingDriver := AClient.Id;
  FPendingSince := NowMs;
  E := EmitEvent(ekDriveRequested);
  E.Client := AClient.Id;
  Broadcast(E);
  ReplyTo(AClient, ACommand.Id, False, 'drive_held');
end;

procedure TSessionRuntime.HandleRelease(AClient: TClientConn;
  const ACommand: TSessionCommand);
var
  OldDriver: string;
  E: TSessionEvent;
begin
  if FDriver <> AClient.Id then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'not_driver');
    Exit;
  end;
  OldDriver := FDriver;
  FDriver := '';
  AClient.Role := srObserve;
  if FPendingDriver <> '' then
    PromoteIfPending
  else
  begin
    E := EmitEvent(ekDriveReleased);
    E.Client := OldDriver;
    Broadcast(E);
  end;
  ReplyTo(AClient, ACommand.Id, True, '');
end;

procedure TSessionRuntime.PromoteIfPending;
var
  C: TClientConn;
  E: TSessionEvent;
begin
  if FPendingDriver = '' then
    Exit;
  C := FindClient(FPendingDriver);
  if C = nil then
  begin
    FPendingDriver := '';
    Exit;
  end;
  FDriver := FPendingDriver;
  FPendingDriver := '';
  C.Role := srDrive;
  E := EmitEvent(ekDriveGranted);
  E.Client := FDriver;
  Broadcast(E);
end;

procedure TSessionRuntime.StartTurn(const AText: string);
var
  E: TSessionEvent;
begin
  E := EmitEvent(ekUserMessage);
  E.Text := AText;
  Broadcast(E);
  FTurnActive := True;
  FWorker := TTurnWorker.Create(FSession.Loop, FSession.Queue, AText,
    FSession.TurnPool);
  FWorker.Start;
end;

procedure TSessionRuntime.StartAmbientTurn;
begin
  { The ambient notification is already queued; the turn drains it at its first
    boundary. No user message is emitted (there is no operator prompt). }
  FTurnActive := True;
  FWorker := TTurnWorker.CreateAmbient(FSession.Loop, FSession.Queue,
    FSession.TurnPool);
  FWorker.Start;
end;

procedure TSessionRuntime.HandleAbortSubagent(AClient: TClientConn;
  const ACommand: TSessionCommand);
var
  Err, ChildId: string;
  E: TSessionEvent;
begin
  if AClient.Role <> srDrive then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'not_driver');
    Exit;
  end;
  if FSubagents = nil then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'no_subagents');
    Exit;
  end;
  ChildId := ACommand.SessionId;
  if not FSubagents.Abort(ChildId, Err) then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'abort_failed');
    Exit;
  end;
  E := EmitEvent(ekSubagent);
  E.SubSessionId := ChildId;
  E.SubStatus := 'aborted';
  Broadcast(E);
  ReplyTo(AClient, ACommand.Id, True, '');
end;

procedure TSessionRuntime.HandleReleaseSubagent(AClient: TClientConn;
  const ACommand: TSessionCommand);
var
  Err, ChildId: string;
  E: TSessionEvent;
begin
  if AClient.Role <> srDrive then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'not_driver');
    Exit;
  end;
  if FSubagents = nil then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'no_subagents');
    Exit;
  end;
  ChildId := ACommand.SessionId;
  if not FSubagents.Release(ChildId, Err) then
  begin
    ReplyTo(AClient, ACommand.Id, False, 'release_failed');
    Exit;
  end;
  E := EmitEvent(ekSubagent);
  E.SubSessionId := ChildId;
  E.SubStatus := 'released';
  Broadcast(E);
  ReplyTo(AClient, ACommand.Id, True, '');
end;

procedure TSessionRuntime.DrainSubagents;
var
  Ev: TSubagentEvent;
  E: TSessionEvent;
begin
  if FSubagents = nil then
    Exit;
  { Auto-deny a headless child's stale ask before draining new events. }
  FSubagents.TickAutoDeny(NowMs);
  while FSubagents.Poll(Ev) do
  begin
    case Ev.Kind of
      sekSpawned:
        begin
          E := EmitEvent(ekSubagent);
          E.SubSessionId := Ev.SessionId;
          E.Text := Ev.LabelText;
          E.SubStatus := 'spawned';
          Broadcast(E);
        end;
      sekResult:
        begin
          E := EmitEvent(ekSubagent);
          E.SubSessionId := Ev.SessionId;
          E.Text := Ev.LabelText;
          E.SubStatus := Ev.Status;
          Broadcast(E);
          { The ambient result, delivered live so the box shows immediately. }
          E := EmitEvent(ekAmbient);
          E.SubSessionId := Ev.SessionId;
          E.Text := Ev.Result;
          E.SubStatus := Ev.Status;
          E.ElapsedMs := Ev.ElapsedMs;
          Broadcast(E);
          { Wake the parent with the result as an ambient notification. }
          FSession.Loop.PromptQueue.PushAmbient(Ev.Result, Ev.SessionId,
            Ev.LabelText, SubagentDelegateTool, Ev.Status, Ev.ElapsedMs);
          if not FTurnActive then
            StartAmbientTurn;
        end;
      sekAborted:
        begin
          E := EmitEvent(ekSubagent);
          E.SubSessionId := Ev.SessionId;
          E.Text := Ev.LabelText;
          E.SubStatus := 'aborted';
          Broadcast(E);
        end;
      sekApprovalAsk:
        begin
          FPendingChildAsk := Ev.SessionId + '/' + Ev.AskId;
          E := EmitEvent(ekSubagentAsk);
          E.SubSessionId := Ev.SessionId;
          E.AskId := FPendingChildAsk;
          E.Ask := Ev.Ask;
          Broadcast(E);
        end;
      sekGone:
        begin
          E := EmitEvent(ekSubagent);
          E.SubSessionId := Ev.SessionId;
          E.Text := Ev.LabelText;
          E.SubStatus := 'gone';
          Broadcast(E);
          { A child that vanished without a result still wakes the parent so it
            is not left waiting. }
          FSession.Loop.PromptQueue.PushAmbient(
            'subagent ' + Ev.SessionId + ' exited before completing',
            Ev.SessionId, Ev.LabelText, SubagentDelegateTool, 'gone', 0);
          if not FTurnActive then
            StartAmbientTurn;
        end;
    end;
  end;
end;

procedure TSessionRuntime.FinishTurn;
begin
  if FWorker <> nil then
  begin
    FWorker.WaitFor;
    FWorker.Free;
    FWorker := nil;
  end;
  FTurnActive := False;
  ReplayReset;
  ReplayPush(FLoopStarted);
  FIdleDeadline := NowMs + FIdleExitMs;
end;

procedure TSessionRuntime.CheckTurnStall;
var
  E: TSessionEvent;
  WorkerDone: Boolean;
begin
  { The signal is precise, not a timeout: a turn whose worker is still RUNNING is
    never touched, however long its tool call takes. Only a turn whose worker has
    already finished -- but whose terminal event was never drained -- is failed.
    Without this, that turn stays open forever and the session looks wedged while
    idle: no BUG, no error, just a session that never finishes its turn.

    Evidence this happens: turn 1149 in session eb3fde56 never closed while all
    six of its requests had finished, and the runtime was 14h49m old. }
  WorkerDone := (FWorker = nil) or FWorker.Finished;
  if not TurnIsStalled(FTurnActive, WorkerDone, NowMs, FStallSince,
    FStallGraceMs) then
    Exit;

  { Grace expired: end the turn the same way an error would, so the transcript
    stays consistent and the client's turn-finished handling runs unchanged. }
  E := EmitEvent(ekError);
  E.ErrorCode := 'turn_stalled';
  E.Text := 'turn stalled: the worker finished but its completion was never ' +
    'delivered, so the turn was closed';
  E.Detail := '';
  E.Dropped := False;
  Broadcast(E);
  E := EmitEvent(ekTurnFinished);
  E.FinishReason := 'error';
  Broadcast(E);
  FStallSince := 0;
  FinishTurn;
end;

procedure TSessionRuntime.DrainTurn;
var
  Ev: TTurnEvent;
begin
  while FSession.Queue.Pop(Ev) do
    HandleTurnEvent(Ev);
end;

procedure TSessionRuntime.HandleTurnEvent(const AEvent: TTurnEvent);
var
  E: TSessionEvent;
  Turn: TTurnRecord;
begin
  case AEvent.Kind of
    teUserMessage, tePromptQueued:
      begin
        E := EmitEvent(ekUserMessage);
        E.Text := AEvent.Text;
        Broadcast(E);
      end;
    teAssistantDelta:
      begin
        E := EmitEvent(ekAssistantDelta);
        E.Text := AEvent.Text;
        Broadcast(E);
      end;
    teReasoningDelta:
      begin
        E := EmitEvent(ekReasoningDelta);
        E.Text := AEvent.Text;
        Broadcast(E);
      end;
    teReasoningDone:
      begin
        E := EmitEvent(ekReasoningDone);
        E.ElapsedMs := AEvent.ElapsedMs;
        Broadcast(E);
      end;
    teToolCall:
      begin
        E := EmitEvent(ekToolCall);
        E.ToolId := AEvent.ToolId;
        E.ToolName := AEvent.ToolName;
        E.ToolArguments := AEvent.ToolArguments;
        E.ToolReason := AEvent.ToolReason;
        Broadcast(E);
      end;
    teToolResult:
      begin
        { The tool has finished, so its changes can now be anchored to the
          message row it just produced. FinishCall appends that row BEFORE
          emitting this event for exactly this reason. Swallowed: an unattributed
          change is a lesser problem than a failed turn. }
        if FSession <> nil then
          FSession.AnchorChanges(AEvent.ToolId);
        E := EmitEvent(ekToolResult);
        E.ToolId := AEvent.ToolId;
        E.ToolName := AEvent.ToolName;
        E.Text := AEvent.Text;
        E.ToolOk := AEvent.ToolOk;
        Broadcast(E);
      end;
    teToolOutput:
      begin
        E := EmitEvent(ekToolOutput);
        E.ToolId := AEvent.ToolId;
        E.ToolName := AEvent.ToolName;
        E.Text := AEvent.Text;
        Broadcast(E);
      end;
    teApprovalAsk:
      begin
        E := EmitEvent(ekApprovalRequest);
        E.AskId := IntToStr(AEvent.RequestId);
        E.Ask := AEvent.Ask;
        Broadcast(E);
      end;
    teDone:
      begin
        E := EmitEvent(ekTurnFinished);
        Turn := FSession.View.LastTurn;
        E.FinishReason := Turn.FinishReason;
        if E.FinishReason = '' then
          E.FinishReason := 'stop';
        E.Usage := Turn.Usage;
        E.ElapsedMs := AEvent.ElapsedMs;
        Broadcast(E);
        if FCheckpointTurn then
        begin
          FCheckpointTurn := False;
          CommitCheckpoint(AEvent.Answer);
        end
        else
          { Extract the reply's frontmatter (title + keywords); the raw reply is
            already in the ledger. Skipped on a checkpoint turn (the document is
            not a normal reply). }
          CommitReplyMetadata(AEvent.Answer);
        FinishTurn;
      end;
    teError:
      begin
        FCheckpointTurn := False;
        E := EmitEvent(ekError);
        E.ErrorCode := SessionErrorCodeToWire(AEvent.ErrorCode);
        E.Text := AEvent.Text;
        E.Detail := AEvent.Detail;
        E.Dropped := AEvent.Dropped;
        Broadcast(E);
        E := EmitEvent(ekTurnFinished);
        E.FinishReason := 'error';
        E.ElapsedMs := AEvent.ElapsedMs;
        Broadcast(E);
        FinishTurn;
      end;
  else
    { teSubagent/teSubagentAsk/teAmbient are driver-side: they arrive from the
      client's mapping of subagent wire events, never from the turn queue. }
    ;
  end;
end;

procedure TSessionRuntime.ReapClosing;
var
  I: Integer;
  C: TClientConn;
  Reaped: Boolean;
begin
  Reaped := False;
  for I := FClients.Count - 1 downto 0 do
  begin
    C := TClientConn(FClients[I]);
    if C.Closing and (C.OutBuf = '') then
    begin
      if C.Id = FDriver then
      begin
        FDriver := '';
        FClients.Delete(I);
        PromoteIfPending;
        Reaped := True;
        Continue;
      end;
      FClients.Delete(I);
      Reaped := True;
    end;
  end;
  { The idle clock runs from when the runtime becomes idle, not from startup or
    the last turn: start it when the last client leaves, so a reconnect within
    the timeout reuses this runtime. }
  if Reaped and (FClients.Count = 0) then
  begin
    { The last client left: resolve any ask it was going to answer as a timeout
      (the session's cleanup presides, not a dead client), and revert to the
      headless auto-deny. }
    FSession.Gate.CancelAsTimeout;
    FSession.Gate.SetTimeoutMs(DefaultApprovalTimeoutMs);
    FIdleDeadline := NowMs + FIdleExitMs;
  end;
end;

procedure TSessionRuntime.Shutdown;
var
  I: Integer;
  C: TClientConn;
  M: TSessionMessage;
  E: TSessionEvent;
  Line: string;
  Deadline: Int64;
  Drained: Boolean;
begin
  { Cancel and finalize any in-flight turn before exiting, so a shutdown never
    leaves a running turn behind. }
  if FTurnActive and (FWorker <> nil) then
  begin
    FWorker.RequestCancel;
    FWorker.WaitFor;
  end;
  DrainTurn;

  E := EmitEvent(ekLoopExited);
  if FExitReason <> '' then
    E.Reason := FExitReason
  else if FStop then
    E.Reason := 'stopped'
  else
    E.Reason := 'idle';
  Broadcast(E);

  { Children are terminated with the parent, whatever the exit reason. }
  if FSubagents <> nil then
    FSubagents.TerminateAll;

  M := Default(TSessionMessage);
  M.Kind := mkDetached;
  M.Reason := 'loop exited';
  Line := TSessionCodec.Encode(M);
  for I := 0 to FClients.Count - 1 do
    TClientConn(FClients[I]).OutBuf := TClientConn(FClients[I]).OutBuf +
      AnsiString(Line);

  Deadline := NowMs + 500;
  repeat
    Drained := True;
    for I := 0 to FClients.Count - 1 do
    begin
      C := TClientConn(FClients[I]);
      FlushConn(C);
      if C.OutBuf <> '' then
        Drained := False;
    end;
  until Drained or (NowMs >= Deadline);

  FClients.Clear;
  {$ifdef unix}
  if FListenFd >= 0 then
  begin
    CloseSocket(FListenFd);
    FListenFd := -1;
  end;
  fpUnlink(PAnsiChar(AnsiString(FSocketPath)));
  {$endif}
  UnregisterRow;
end;

function TSessionRuntime.Serve: Integer;
var
  N: Integer;
begin
  Result := 0;
  try
    if not Bind then
      Exit(0);                          // another runtime is live
  except
    on E: Exception do
    begin
      WriteLn(StdErr, 'session runtime: ' + E.Message);
      Exit(1);
    end;
  end;
  RegisterRow;
  EmitLoopStarted;
  InstallRuntimeSignals;
  RecoverInterruptedTurns;
  try
    FIdleDeadline := NowMs + FIdleExitMs;
    FLastClientCount := 0;
    while not FStop do
    begin
      if GSignalStop then
      begin
        FExitReason := 'signal';
        Break;
      end;
      BuildSets;
      N := fpSelect(FMaxFd + 1, @FReadSet, @FWriteSet, nil, NextTimeout);
      if N < 0 then
      begin
        if fpGetErrno = ESysEINTR then
          Continue;
        Break;
      end;
      if N > 0 then
      begin
        if fpFD_ISSET(FListenFd, FReadSet) <> 0 then
          AcceptClient;
        HandleClients;
      end;
      DrainTurn;
      { A turn whose worker finished without its terminal event being drained
        must not stay open forever. Precise signal: never fires on a running
        turn, so a long tool call is not mistaken for a stall. }
      CheckTurnStall;
      { Presence: re-stamp this runtime's row. Unconditional - see Heartbeat. }
      Heartbeat;
      { A peer's board post becomes ONE transient notice. Coalesced per tick, so
        a busy board costs O(ticks) rather than O(entries). }
      if FSession <> nil then
        FSession.NoticeBoard;
      if FSubagents <> nil then
      begin
        { Auto-deny applies only when no interactive client is attached. }
        FSubagents.HasClient := FClients.Count > 0;
        DrainSubagents;
      end;
      ReapClosing;
      if FStop then
        Break;
      { No-clients exit: the last client left and no turn is active; exit after
        the grace (a reattach resets the deadline; a negative grace disables). }
      if (FClients.Count <> FLastClientCount) then
      begin
        FLastClientCount := FClients.Count;
        if (FClients.Count = 0) and (FClientExitGraceMs > 0) then
        begin
          FIdleDeadline := NowMs + FClientExitGraceMs;
          FExitReason := 'no_clients';
        end
        else if FClients.Count > 0 then
        begin
          FIdleDeadline := NowMs + FIdleExitMs;
          FExitReason := '';   { a live client cancels a pending reason }
        end;
      end;
      if (not FTurnActive) and (FClients.Count = 0) and
        (NowMs >= FIdleDeadline) then
        Break;
      if (FPendingDriver <> '') and
        (NowMs - FPendingSince > DefaultDriveRequestMs) then
        FPendingDriver := '';
    end;
  finally
    Shutdown;
  end;
end;

{ --- RunSessionRuntime -------------------------------------------------- }

function RuntimeUsageText: string;
begin
  Result :=
    'hildi-agent - the headless session runtime. A client (the TUI or the CLI)' +
    LineEnding +
    'spawns it detached and attaches over the session''s Unix socket. It has no' +
    LineEnding +
    'terminal, so running it by hand only makes sense to diagnose a spawn.' +
    LineEnding + LineEnding +
    'Usage:' + LineEnding +
    '  hildi-agent --session-runtime <id> --store <path> [options]' +
    LineEnding + LineEnding +
    'Options:' + LineEnding +
    '  --session-runtime ID  serve this session id' + LineEnding +
    '  --workspace PATH      the directory the session operates in' +
    LineEnding +
    '  --store PATH          session database (required)' + LineEnding +
    '  --model NAME          model identifier (overrides environment)' +
    LineEnding +
    '  --endpoint URL        provider endpoint (overrides environment)' +
    LineEnding +
    '  --idle-ms N           exit after N ms with no client' + LineEnding +
    '  --approval-root ID    root session whose approvals this session inherits' +
    LineEnding +
    '  -h, --help            show this help' + LineEnding + LineEnding +
    'Configuration also comes from the environment and ./.env.';
end;

function RunSessionRuntime(const AArgs: array of string): Integer;
var
  I: Integer;
  SessionId, Workspace, Store, Model, Endpoint, ApprovalRoot: string;
  IdleMs: Integer;
  SkipApprovals: Boolean;
  Cfg: TSessionRuntimeConfig;
  Runtime: TSessionRuntime;
  Err: string;
begin
  SessionId := '';
  Workspace := '';
  Store := '';
  Model := '';
  Endpoint := '';
  ApprovalRoot := '';
  IdleMs := 0;
  { EXPLICIT, not left to chance. A local Boolean in FPC starts as whatever the
    stack held (verified: a probe printed 128 with no assignment). The flag is
    only ever set to True below, so an uninitialised byte that happens to be
    nonzero would silently put the runtime into YOLO mode - no prompt, no
    dialog, tool calls just run. }
  SkipApprovals := False;
  I := 0;
  while I <= High(AArgs) do
  begin
    if (AArgs[I] = '-h') or (AArgs[I] = '--help') then
    begin
      WriteLn(RuntimeUsageText);
      Exit(0);
    end
    else if AArgs[I] = '--session-runtime' then
    begin
      Inc(I);
      if I <= High(AArgs) then
        SessionId := AArgs[I];
    end
    else if AArgs[I] = '--workspace' then
    begin
      Inc(I);
      if I <= High(AArgs) then
        Workspace := AArgs[I];
    end
    else if AArgs[I] = '--store' then
    begin
      Inc(I);
      if I <= High(AArgs) then
        Store := AArgs[I];
    end
    else if AArgs[I] = '--dangerously-skip-approvals' then
    begin
      { FORWARDED by the TUI, not chosen here. Approvals are resolved in THIS
        process, so the flag must cross the spawn boundary or it does nothing.
        The literal-value rule is enforced by the TUI's parser; here the presence
        of the flag is the whole signal. A bare '--flag=yes' form is also
        accepted so the forwarded form is unambiguous. }
      SkipApprovals := True;
    end
    else if AArgs[I] = '--model' then
    begin
      Inc(I);
      if I <= High(AArgs) then
        Model := AArgs[I];
    end
    else if AArgs[I] = '--endpoint' then
    begin
      Inc(I);
      if I <= High(AArgs) then
        Endpoint := AArgs[I];
    end
    else if AArgs[I] = '--idle-ms' then
    begin
      Inc(I);
      if I <= High(AArgs) then
        IdleMs := StrToIntDef(AArgs[I], 0);
    end
    else if AArgs[I] = '--approval-root' then
    begin
      Inc(I);
      if I <= High(AArgs) then
        ApprovalRoot := AArgs[I];
    end;
    Inc(I);
  end;

  { Tidy the runtime directory: remove files left by sessions that were killed
    rather than idle-exiting (a clean exit unlinks its own socket). Best effort;
    a live socket is never touched. }
  SweepRuntimeDir(RuntimeDir, SocketSweepGraceMs, LogSweepKeepMs);

  Cfg := Default(TSessionRuntimeConfig);
  Cfg.SessionId := SessionId;
  Cfg.WorkspacePath := Workspace;
  Cfg.StorePath := Store;
  Cfg.Model := Model;
  Cfg.Endpoint := Endpoint;
  Cfg.IdleExitMs := IdleMs;
  Cfg.ApprovalRootSessionId := ApprovalRoot;
  Cfg.SkipApprovals := SkipApprovals;
  if Cfg.IdleExitMs <= 0 then
    Cfg.IdleExitMs := StrToIntDef(
      GetEnvironmentVariable('HILDI_RUNTIME_IDLE_MS'), 0);
  Runtime := TSessionRuntime.Open(Cfg, Err);
  if Runtime = nil then
  begin
    WriteLn(StdErr, 'session runtime: ' + Err);
    Exit(1);
  end;
  try
    Result := Runtime.Serve;
  finally
    Runtime.Free;
  end;
end;

end.
