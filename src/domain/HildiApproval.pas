unit HildiApproval;
{ Generic, durable approval whitelist for tool calls.

  A call is described by a ref (tool identity) and an ordered params token list.
  A rule matches when the ref is equal and the params are either exactly equal or
  a prefix (when AnyParams is set, a terminal wildcard). Rules carry an effect
  (allow/deny) and a scope (global/workspace/session). Any matching deny wins;
  otherwise a matching allow at session, workspace, or global scope allows the
  call; otherwise it is asked.

  Tools own their granularity: a tool reports the asks for a call (subject,
  summary, and the options it offers). The harness supplies the store and the
  prompt, and the service persists the chosen option. }

{$mode delphi}{$H+}

interface

uses
  SysUtils, SyncObjs;

type
  TApprovalScope = (asGlobal, asWorkspace, asSession);
  TApprovalEffect = (aeAllow, aeDeny);
  TApprovalDecision = (adAllow, adAsk, adDeny);

  { A coarse-grained EFFECT class, so one grant can cover a whole kind of work
    instead of one binary at a time. Derived from the same classification the
    shell's effect table uses, so a bucket can never disagree with what the tier
    thinks a command does.

    abPure is deliberately NOT a bucket option: a pure command has no effects, so
    it never asks and a grant for it would be meaningless.

    TWO TIERS, and the distinction is what a grant promises:

      abRead/abWrite/abReadWrite           confined to the WORKSPACE. A grant
                                           says "the agent may change things
                                           here", never "anywhere".
      abReadAll/abWriteAll/abReadWriteAll  the same classes with NO location
                                           limit - the YOLO tier. A subject is
                                           only covered by these when it is
                                           genuinely unconfined.

    Appended last: the bucket is persisted as an INTEGER, so stored ordinals
    must not shift. }
  TApprovalBucket = (abNone, abRead, abWrite, abReadWrite, abOpaque, abAny,
    abReadAll, abWriteAll, abReadWriteAll);

  TApprovalParams = array of string;

  TApprovalRule = record
    Effect: TApprovalEffect;
    Scope: TApprovalScope;
    WorkspaceId: Integer;   // 0 for global
    SessionId: string;      // '' unless session scope
    Ref: string;            // 'run_command:cat', 'browser:navigate_to_url'
    Params: TApprovalParams;
    AnyParams: Boolean;
    { Path-shaped scoping (Approval Path Scoping v1). A rule with either set is a
      path grant: its params are empty with AnyParams set, and it matches only a
      subject that carries a Path. Directory is workspace-relative,
      subtree-inclusive; Extension is normalised (no leading dot, lower-case).
      '' = any. }
    Directory: string;
    Extension: string;
    { When True, Directory matches that directory ONLY, not its subtree. Default
      False keeps the v1 meaning (subtree-inclusive), so every stored rule and
      every existing grant behaves exactly as before. }
    ExactDirectory: Boolean;
    { A coarse effect-class grant. abNone = an ordinary rule (v1 behaviour). A
      bucket rule ignores Ref/Params and matches ANY subject whose Bucket is
      covered by this one, so one grant can authorise a class of work. }
    Bucket: TApprovalBucket;
  end;

  TApprovalRuleArray = array of TApprovalRule;

  TApprovalSubject = record
    Ref: string;
    Params: TApprovalParams;
    { The operation's path, in the coordinate space the declaring tool owns: a
      workspace-relative path for the file tools, an absolute path (outside the
      root) for the command tool. '' = none (never matches a path rule). }
    Path: string;
    { The coarse effect class of the operation, for bucket matching. abNone when
      the producer does not know - and abNone is NEVER covered by a bucket grant,
      so an unknown effect can never be silently authorised by a broad one. }
    Bucket: TApprovalBucket;
    { True when ANY effect of this operation lands outside the workspace root.
      The confined buckets (abRead/abWrite/abReadWrite) refuse such a subject;
      only the *All buckets cover it. The producer computes it (the command tool
      from its AST, with cd simulated) because only it knows where effects land.
      A producer that cannot tell MUST set this True - fail closed. }
    Outside: Boolean;
  end;

  TApprovalOption = record
    Key: string;            // 'once', 'exact', 'any', 'prefix'
    Caption: string;
    Persists: Boolean;
    Rule: TApprovalRule;
  end;

  TApprovalOptionArray = array of TApprovalOption;

  TApprovalAsk = record
    Summary: string;
    { The whole command the ask came from, and the span within it that this ask
      is about (1-based bytes; FocusLen 0 = no focus). The dialog renders the
      script, scrolled to the focus, and marks it. '' = an older producer, so
      the dialog falls back to Summary. }
    Script: string;
    FocusStart: Integer;
    FocusLen: Integer;
    { Asks that belong to ONE command share a batch id, so the UI can keep one
      dialog open while the batch is answered instead of closing and re-opening
      for each ask. Stamped by TApprovalService.Resolve - the only place that
      knows which asks belong together. Never persisted; presentation only.
      0 = not part of a batch (a hand-built ask), which behaves as before. }
    BatchId: Int64;
    { The model's stated reason for the call, shown in the dialog. '' when the
      tool could not read one; the dialog then shows a placeholder. }
    Reason: string;
    { The effective working directory for this ask, when the command changes it
      with cd/pushd. '' means "unchanged" and the dialog shows nothing.

      Shown because `cd /tmp && touch test.txt` writes somewhere the operator
      cannot infer from the command text alone, and approving a write without
      knowing WHERE is approving blind. }
    WorkDir: string;
    Subject: TApprovalSubject;
    Options: TApprovalOptionArray;
    { A subject this ask is REDUNDANT with when it is already allowed by an
      exact-params rule (Approval Path Scoping). The command boundary uses it: a
      path ask carries the segment's command subject, so an EXACT command grant
      suppresses the path ask (the operator already said yes to this precise
      command). A WILDCARD grant does not suppress it: "any arguments" is not
      "any location". }
    Covers: TApprovalSubject;
    HasCovers: Boolean;
  end;

  TApprovalAskArray = array of TApprovalAsk;

  { A tool participates by reporting the approval asks for one call. }
  IApprovableTool = interface
    function ApprovalAsks(const AArgumentsJson: string): TApprovalAskArray;
  end;

  TApprovalContext = record
    WorkspaceId: Integer;
    SessionId: string;
  end;

  IApprovalStore = interface
    function Load(const AContext: TApprovalContext;
      out ARules: TApprovalRuleArray; out AError: string): Boolean;
    function Save(const ARule: TApprovalRule; out AError: string): Boolean;
    function Remove(const ARule: TApprovalRule; out AError: string): Boolean;
  end;

  TApprovalChoice = record
    Allowed: Boolean;
    { True when the choice is a timeout, not an operator decision, so the
      denial can be reported as a timeout rather than a denial. }
    TimedOut: Boolean;
    OptionKey: string;      // '' when denied
    Scope: TApprovalScope;
  end;

  TApprovalPrompt = function(const AAsk: TApprovalAsk): TApprovalChoice
    of object;

  TApprovalBatchResult = record
    Allowed: Boolean;
    Denied: Boolean;
    Reason: string;
  end;

  IApprovalService = interface
    function Resolve(const AAsks: TApprovalAskArray;
      out AResult: TApprovalBatchResult): Boolean;
  end;

function ApprovalMatches(const ARule: TApprovalRule;
  const ASubject: TApprovalSubject): Boolean;
function Decide(const ARules: TApprovalRuleArray;
  const ASubject: TApprovalSubject): TApprovalDecision;
{ Normalise a directory (strip a trailing '/', a leading './'; '.' → ''). }
function NormalizeDirectory(const ADirectory: string): string;
{ Normalise an extension (strip a leading '.'; lower-case). }
function NormalizeExtension(const AExtension: string): string;
{ True when APath is ADirectory or below it, component-wise. '' dir = any.
  ASubtree False means the directory itself only, not its contents. }
function PathInDirectory(const APath, ADirectory: string;
  ASubtree: Boolean = True): Boolean;
{ True when APath's final component ends in '.' + AExtension. '' ext = any. }
function PathHasExtension(const APath, AExtension: string): Boolean;
function DefaultApprovalRule(const AEffect: TApprovalEffect): TApprovalRule;
{ Risk rank of an approval option: LOWER sorts first. The order is a security
  signal - `once` is the narrowest answer, so it leads; class-wide buckets are
  the broadest, so they trail. Lives here rather than in one tool so EVERY ask
  producer gets the same order. }
function ApprovalOptionRank(const AKey: string): Integer;
{ Stable-sort an ask's options by risk rank. Callers that build options by hand
  call this last, so the list never depends on the accident of append order. }
procedure SortOptionsByRisk(var AAsk: TApprovalAsk);
function FindOption(const AAsk: TApprovalAsk; const AKey: string;
  out AOption: TApprovalOption): Boolean;

{ --- SHARED OPTION VOCABULARY ------------------------------------------
  Every ask producer used to hand-roll its own option list, which is how one set
  of concepts drifted into five vocabularies whose captions disagree ("allow
  once" / "allow this once" / "allow this operation"). These builders are the ONE
  place an option is constructed, so a key, a caption and the rule it persists
  are decided once and cannot drift apart again.
  See docs/features/Tool_Approvals/Approval_Dialog_Scenarios.md. }

{ `just once` - the narrowest answer, never persisted. Every ask offers it, but a
  producer does not have to add it: EnsureOnceOption does so centrally. }
procedure AddOnceOption(var AAsk: TApprovalAsk);
{ Guarantee a `just once` option is present (idempotent). Called by the service
  before every prompt, so no producer can offer an ask with no narrow escape. }
procedure EnsureOnceOption(var AAsk: TApprovalAsk);
{ The plain pair for a ref with no path semantics: `exact` (these params) and
  `any` (any params). For tools whose granularity is the call itself. }
procedure AddAllowOptions(var AAsk: TApprovalAsk; const ARef: string;
  const AParams: TApprovalParams);
{ A path-shaped grant: empty params with AnyParams, plus directory/extension.
  ASubtree False makes it that directory only. }
procedure AddPathOption(var AAsk: TApprovalAsk; const AKey, ACaption,
  ARef, ADir, AExt: string; ASubtree: Boolean = True);
{ The confined class-wide grant for one direction - "in workspace". }
procedure AddConfinedBucketOption(var AAsk: TApprovalAsk; AWrite: Boolean);
{ The unconfined (YOLO-tier) grant for an outside subject. }
procedure AddAllBucketOption(var AAsk: TApprovalAsk; ABucket: TApprovalBucket);
{ The whole outside-access list: once / exact "only" / dir "under" / any. One
  shape wherever the question "may I work out there?" is asked. }
procedure AddOutsideAccessOptions(var AAsk: TApprovalAsk; const ARef,
  APath: string);

type
  { In-memory store for tests and the no-database fallback. }
  TMemoryApprovalStore = class(TInterfacedObject, IApprovalStore)
  private
    FRules: TApprovalRuleArray;
  public
    function Load(const AContext: TApprovalContext;
      out ARules: TApprovalRuleArray; out AError: string): Boolean;
    function Save(const ARule: TApprovalRule; out AError: string): Boolean;
    function Remove(const ARule: TApprovalRule; out AError: string): Boolean;
  end;

  { Orchestrates matching, prompting, and persistence.

    Safe for concurrent calls (a parallel tool batch). The rule set is a shared
    snapshot guarded briefly by FDecisionLock; a caller whose subject is already
    allowed reads the snapshot and returns without ever touching FPromptLock, so
    it is not blocked by a sibling that is prompting. Prompts are serialized by
    FPromptLock (one dialog at a time), and each prompter re-checks the snapshot
    first, so a rule granted by one call is seen by the next and the operator is
    not asked twice for it. }
  TApprovalService = class(TInterfacedObject, IApprovalService)
  private
    FStore: IApprovalStore;
    FPrompt: TApprovalPrompt;
    FContext: TApprovalContext;
    { YOLO mode: resolve every subject adAllow without reading rules, writing
      rules, or prompting. Fixed at construction, so a running service can never
      drift into or out of it. A DENY rule still wins: bypass skips ASKING, not
      refusing. }
    FSkipApprovals: Boolean;
    FDecisionLock: TCriticalSection;
    { A monotonic counter behind BatchId. Incremented once per Resolve, so every
      ask prompted in one call shares an id and a parallel call gets a different
      one. Not atomic-guarded on purpose: a collision under a race would only
      merge two dialogs, and the UI treats a mismatch as "replace" anyway. }
    FNextBatchId: Int64;
    FPromptLock: TCriticalSection;
    { The rule snapshot. Guarded by FDecisionLock for every read and write; a
      prompter never holds FDecisionLock while the prompt is up. }
    FRules: TApprovalRuleArray;
    function ApplyChoice(const ARule: TApprovalRule;
      const AChoice: TApprovalChoice; out AApplied: TApprovalRule;
      out AError: string): Boolean;
    { Decide ASubject against the current snapshot. FDecisionLock must be held. }
    function DecideLocked(const ASubject: TApprovalSubject): TApprovalDecision;
    { True when ASubject is allowed by a rule with AnyParams = False (an exact
      grant) - the condition that suppresses a covering path ask. Assumes
      FDecisionLock is held. }
    function CoversExactlyAllowedLocked(
      const ASubject: TApprovalSubject): Boolean;
  public
    constructor Create(AStore: IApprovalStore; APrompt: TApprovalPrompt;
      const AContext: TApprovalContext; ASkipApprovals: Boolean = False);
    destructor Destroy; override;
    function Resolve(const AAsks: TApprovalAskArray;
      out AResult: TApprovalBatchResult): Boolean;
  end;

implementation

function ParamsEqual(const A, B: TApprovalParams): Boolean;
var
  I: Integer;
begin
  Result := Length(A) = Length(B);
  if Result then
    for I := 0 to High(A) do
      if A[I] <> B[I] then
        Exit(False);
end;

function IsPrefix(const APrefix, AFull: TApprovalParams): Boolean;
var
  I: Integer;
begin
  if Length(APrefix) > Length(AFull) then
    Exit(False);
  for I := 0 to High(APrefix) do
    if APrefix[I] <> AFull[I] then
      Exit(False);
  Result := True;
end;

{ The confined grant for a class, or abNone when the class has no confined
  form (abOpaque, abAny). Hoisted to module level: this unit compiles in delphi
  mode, which has no nested subprograms, so this cannot live inside BucketCovers. }
function ConfinedForm(ABucket: TApprovalBucket): TApprovalBucket;
begin
  case ABucket of
    abReadAll: Result := abRead;
    abWriteAll: Result := abWrite;
    abReadWriteAll: Result := abReadWrite;
  else
    Result := ABucket;
  end;
end;

function BucketCovers(AGrant, ASubject: TApprovalBucket;
  ASubjectOutside: Boolean): Boolean;
begin
  { abNone on the SUBJECT means the producer does not know the effect class -
    which must NEVER be covered, or an unknown operation would be silently
    authorised by a broad grant. }
  if ASubject = abNone then
    Exit(False);
  if AGrant = abNone then
    Exit(False);

  { THE LOCATION RULE. abRead/abWrite/abReadWrite are WORKSPACE-CONFINED: they
    cover a subject only when every effect it has lands inside the root. The
    *All forms are the same classes with no location limit - the YOLO tier - and
    cover the subject wherever it reaches. A grant whose class does not match is
    not rescued by the location rule either way. }
  if AGrant = ASubject then
  begin
    { A confined grant, or the *All form of the same class. A confined grant
      never covers an escaping subject; the *All form always does. }
    if (AGrant = abRead) or (AGrant = abWrite) or (AGrant = abReadWrite) then
      Exit(not ASubjectOutside);
    Result := True;
    Exit;
  end;

  { An *All grant also covers its own confined class - the classes are the same,
    the location promise is merely stronger. }
  if ConfinedForm(AGrant) = ASubject then
    Exit(True);

  { abAny is the legacy "everything" bucket. No UI produces it; it is kept so a
    stored rule keeps its meaning, and it covers any known class confined OR
    not. }
  Result := AGrant = abAny;
end;

function ApprovalMatches(const ARule: TApprovalRule;
  const ASubject: TApprovalSubject): Boolean;
begin
  { A bucket rule is coarse by design: it ignores Ref and Params and matches on
    the effect class alone, so one grant covers a whole kind of work. }
  if ARule.Bucket <> abNone then
    Exit(BucketCovers(ARule.Bucket, ASubject.Bucket, ASubject.Outside));
  if (ARule.Ref = '') or (ARule.Ref <> ASubject.Ref) then
    Exit(False);
  if ARule.AnyParams then
    Result := IsPrefix(ARule.Params, ASubject.Params)
  else
    Result := ParamsEqual(ARule.Params, ASubject.Params);
  if not Result then
    Exit;
  { Path-shaped scoping: when the rule carries a directory/extension, the
    subject must carry a path that satisfies them. A rule with neither behaves
    exactly as v1. A pathless subject never matches a path rule. }
  if (ARule.Directory <> '') or (ARule.Extension <> '') then
  begin
    if ASubject.Path = '' then
      Exit(False);
    if (ARule.Directory <> '') and
      (not PathInDirectory(ASubject.Path, ARule.Directory,
        not ARule.ExactDirectory)) then
      Exit(False);
    if (ARule.Extension <> '') and
      (not PathHasExtension(ASubject.Path, ARule.Extension)) then
      Exit(False);
  end;
end;

function NormalizeDirectory(const ADirectory: string): string;
begin
  Result := Trim(ADirectory);
  { Strip a leading './' (repeatedly) and a trailing '/'. '.' alone is the root,
    i.e. the empty directory. Backslashes are not a path separator here. }
  while (Length(Result) >= 2) and (Result[1] = '.') and (Result[2] = '/') do
    Result := Copy(Result, 3, MaxInt);
  while (Length(Result) > 1) and (Result[Length(Result)] = '/') do
    SetLength(Result, Length(Result) - 1);
  if Result = '.' then
    Result := '';
end;

function NormalizeExtension(const AExtension: string): string;
begin
  Result := Trim(AExtension);
  while (Length(Result) >= 1) and (Result[1] = '.') do
    Result := Copy(Result, 2, MaxInt);
  Result := LowerCase(Result);
end;

function PathInDirectory(const APath, ADirectory: string;
  ASubtree: Boolean): Boolean;
var
  Dir, P: string;
begin
  if ADirectory = '' then
    Exit(True);
  Dir := NormalizeDirectory(ADirectory);
  if Dir = '' then
    Exit(True);
  P := Trim(APath);
  while (Length(P) >= 2) and (P[1] = '.') and (P[2] = '/') do
    P := Copy(P, 3, MaxInt);
  { Component-wise: the path equals the directory, or (when the grant covers the
    subtree) continues with '/'. A directory-only grant must not authorise what
    lives inside it. }
  Result := (P = Dir);
  if (not Result) and ASubtree then
    Result := (Length(P) > Length(Dir)) and (Copy(P, 1, Length(Dir)) = Dir) and
      (P[Length(Dir) + 1] = '/');
end;

function PathHasExtension(const APath, AExtension: string): Boolean;
var
  P, Ext: string;
  Slash, Dot: Integer;
begin
  if AExtension = '' then
    Exit(True);
  Ext := NormalizeExtension(AExtension);
  P := Trim(APath);
  Slash := LastDelimiter('/', P);
  Dot := LastDelimiter('.', P);
  { The dot must be in the final component (after the last '/'), and the suffix
    must equal the extension, case-insensitively. }
  Result := (Dot > Slash) and (Dot > 0) and
    (LowerCase(Copy(P, Dot + 1, MaxInt)) = Ext);
end;

function Decide(const ARules: TApprovalRuleArray;
  const ASubject: TApprovalSubject): TApprovalDecision;
var
  I: Integer;
  Scope: TApprovalScope;

  function AllowInScope(AScope: TApprovalScope): Boolean;
  var
    J: Integer;
  begin
    for J := 0 to High(ARules) do
      if (ARules[J].Effect = aeAllow) and (ARules[J].Scope = AScope) and
        ApprovalMatches(ARules[J], ASubject) then
        Exit(True);
    Result := False;
  end;

begin
  { Any matching deny wins. }
  for I := 0 to High(ARules) do
    if (ARules[I].Effect = aeDeny) and ApprovalMatches(ARules[I], ASubject) then
      Exit(adDeny);

  { Allow, most specific scope first. }
  for Scope := asSession downto asGlobal do
    if AllowInScope(Scope) then
      Exit(adAllow);

  Result := adAsk;
end;

function ApprovalOptionRank(const AKey: string): Integer;
begin
  { LOWER sorts first. `once` is narrowest; class-wide buckets are broadest. }
  if AKey = 'once' then Result := 0
  else if AKey = 'exact' then Result := 10
  else if AKey = 'prefix' then Result := 20
  else if AKey = 'any_file' then Result := 30
  else if AKey = 'ext' then Result := 31
  else if AKey = 'dir' then Result := 32
  else if AKey = 'dir_ext' then Result := 33
  else if AKey = 'any' then Result := 40
  else if AKey = 'bucket_read' then Result := 50
  else if AKey = 'bucket_write' then Result := 51
  else if AKey = 'bucket_rw' then Result := 52
  else Result := 60;                 // unrecognised sorts last, never first
end;

procedure SortOptionsByRisk(var AAsk: TApprovalAsk);
var
  I, J: Integer;
  Tmp: TApprovalOption;
begin
  { Insertion sort: stable, so equal ranks keep their order. }
  for I := 1 to High(AAsk.Options) do
  begin
    J := I;
    Tmp := AAsk.Options[I];
    while (J > 0) and
      (ApprovalOptionRank(AAsk.Options[J - 1].Key) > ApprovalOptionRank(Tmp.Key))
    do
    begin
      AAsk.Options[J] := AAsk.Options[J - 1];
      Dec(J);
    end;
    AAsk.Options[J] := Tmp;
  end;
end;

function DefaultApprovalRule(const AEffect: TApprovalEffect): TApprovalRule;
begin
  Result := Default(TApprovalRule);
  Result.Effect := AEffect;
  Result.Scope := asGlobal;
end;

function FindOption(const AAsk: TApprovalAsk; const AKey: string;
  out AOption: TApprovalOption): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(AAsk.Options) do
    if AAsk.Options[I].Key = AKey then
    begin
      AOption := AAsk.Options[I];
      Exit(True);
    end;
  AOption := Default(TApprovalOption);
  Result := False;
end;

{ --- shared option builders --------------------------------------------- }

{ Append an option. The single construction site; every builder below funnels
  through it, so key/caption/rule wiring is written once. }
procedure AppendOption(var AAsk: TApprovalAsk; const AKey, ACaption: string;
  APersists: Boolean; const ARule: TApprovalRule);
var
  Opt: TApprovalOption;
begin
  Opt := Default(TApprovalOption);
  Opt.Key := AKey;
  Opt.Caption := ACaption;
  Opt.Persists := APersists;
  Opt.Rule := ARule;
  SetLength(AAsk.Options, Length(AAsk.Options) + 1);
  AAsk.Options[High(AAsk.Options)] := Opt;
end;

function AllowRule(const ARef: string; AAny: Boolean): TApprovalRule;
begin
  Result := DefaultApprovalRule(aeAllow);
  Result.Ref := ARef;
  Result.AnyParams := AAny;
end;

procedure AddOnceOption(var AAsk: TApprovalAsk);
begin
  { Never persisted: one call, no record. The narrowest answer, so it leads.

    Producers no longer need to call this: EnsureOnceOption adds it centrally for
    every ask that reaches a prompt, so `just once` is always available and can
    never be forgotten or captioned differently. Kept exported for a producer
    that builds an ask outside the service (a test, or a pre-flight preview). }
  AppendOption(AAsk, 'once', 'just once', False, DefaultApprovalRule(aeAllow));
end;

{ GUARANTEE THE ESCAPE HATCH. Every approval offers `just once`, whether or not
  its producer remembered to add it - so there is always a way to say yes to this
  one call and nothing more. Called centrally before the prompt, which is the
  only place that can promise it for every producer at once.

  Idempotent: an ask that already carries a `once` option (whatever its caption)
  is left alone rather than given a second one. }
procedure EnsureOnceOption(var AAsk: TApprovalAsk);
var
  I: Integer;
begin
  for I := 0 to High(AAsk.Options) do
    if AAsk.Options[I].Key = 'once' then
      Exit;
  AddOnceOption(AAsk);
end;

procedure AddAllowOptions(var AAsk: TApprovalAsk; const ARef: string;
  const AParams: TApprovalParams);
var
  R: TApprovalRule;
begin
  { ENSURE, not ADD. This builder used to append a `once` unconditionally, so a
    producer that had already called AddOnceOption (HildiShellTier.FileAsk and
    HildiFiles.Approve both did) got TWO `once` options. Both rank 0 in
    SortOptionsByRisk, so the stable sort kept them adjacent at the top and the
    dialog read "just once / just once / ..." - reported from a live `ls .`. }
  EnsureOnceOption(AAsk);
  R := AllowRule(ARef, False);
  R.Params := AParams;
  { The caption names the OPERATION, not the ref: "always this operation" reads
    the same on a subagent, an MCP tool and a board write, which is the point. }
  AppendOption(AAsk, 'exact', 'always this operation', True, R);
  AppendOption(AAsk, 'any', 'always ' + ARef, True, AllowRule(ARef, True));
end;

procedure AddPathOption(var AAsk: TApprovalAsk; const AKey, ACaption,
  ARef, ADir, AExt: string; ASubtree: Boolean);
var
  R: TApprovalRule;
begin
  R := AllowRule(ARef, True);
  R.Directory := ADir;
  R.Extension := AExt;
  R.ExactDirectory := not ASubtree;
  AppendOption(AAsk, AKey, ACaption, True, R);
end;

procedure AddConfinedBucketOption(var AAsk: TApprovalAsk; AWrite: Boolean);
var
  R: TApprovalRule;
begin
  R := DefaultApprovalRule(aeAllow);
  R.Ref := '';
  if AWrite then
  begin
    R.Bucket := abWrite;
    AppendOption(AAsk, 'bucket_write',
      'always allow writes in workspace', True, R);
  end
  else
  begin
    R.Bucket := abRead;
    AppendOption(AAsk, 'bucket_read',
      'always allow reads in workspace', True, R);
  end;
end;

procedure AddAllBucketOption(var AAsk: TApprovalAsk; ABucket: TApprovalBucket);
var
  R: TApprovalRule;
  Key, Caption: string;
begin
  R := DefaultApprovalRule(aeAllow);
  R.Ref := '';
  R.Bucket := ABucket;
  case ABucket of
    abReadAll:
      begin
        Key := 'bucket_read_all';
        Caption := 'always reads anywhere (any command that only reads)';
      end;
    abWriteAll:
      begin
        Key := 'bucket_write_all';
        Caption := 'always writes anywhere (any command that writes)';
      end;
    abReadWriteAll:
      begin
        Key := 'bucket_rw_all';
        Caption := 'always reads and writes anywhere';
      end;
  else
    Exit;                       { not an *All bucket: nothing to offer }
  end;
  AppendOption(AAsk, Key, Caption, True, R);
end;

procedure AddOutsideAccessOptions(var AAsk: TApprovalAsk; const ARef,
  APath: string);
var
  R: TApprovalRule;
begin
  { Vocabulary B. The SAME list whether the outside access came from an operand,
    a redirect target or a cd target, so the question never changes shape. }
  AddOnceOption(AAsk);
  R := AllowRule(ARef, False);
  SetLength(R.Params, 1);
  R.Params[0] := APath;
  AppendOption(AAsk, 'exact', 'always allow ' + APath + ' only', True, R);
  AddPathOption(AAsk, 'dir', 'always allow paths under ' +
    ExtractFileDir(APath), ARef, ExtractFileDir(APath), '', True);
  { Widen one level upward. `cd /tmp/scratch` usually means "let me work in
    /tmp", so the parent's subtree is often the answer the operator wants - and
    it keeps the grant a PATH grant rather than a special case. }
  if ExtractFileDir(ExtractFileDir(APath)) <> ExtractFileDir(APath) then
    AddPathOption(AAsk, 'dir_parent', 'always allow paths under ' +
      ExtractFileDir(ExtractFileDir(APath)), ARef,
      ExtractFileDir(ExtractFileDir(APath)), '', True);
  AppendOption(AAsk, 'any', 'always allow any path outside the workspace',
    True, AllowRule(ARef, True));
end;

{ --- TMemoryApprovalStore ----------------------------------------------- }

function RuleKey(const ARule: TApprovalRule): string;
var
  I: Integer;
begin
  Result := IntToStr(Ord(ARule.Effect)) + '|' + IntToStr(Ord(ARule.Scope)) +
    '|' + IntToStr(ARule.WorkspaceId) + '|' + ARule.SessionId + '|' +
    ARule.Ref + '|' + BoolToStr(ARule.AnyParams, True);
  for I := 0 to High(ARule.Params) do
    Result := Result + '|' + ARule.Params[I];
end;

function TMemoryApprovalStore.Load(const AContext: TApprovalContext;
  out ARules: TApprovalRuleArray; out AError: string): Boolean;
var
  I, N: Integer;
begin
  ARules := nil;
  AError := '';
  N := 0;
  SetLength(ARules, Length(FRules));
  for I := 0 to High(FRules) do
  begin
    if (FRules[I].Scope = asGlobal) or
      ((FRules[I].Scope = asWorkspace) and
        (FRules[I].WorkspaceId = AContext.WorkspaceId)) or
      ((FRules[I].Scope = asSession) and
        (FRules[I].SessionId = AContext.SessionId) and
        (AContext.SessionId <> '')) then
    begin
      ARules[N] := FRules[I];
      Inc(N);
    end;
  end;
  SetLength(ARules, N);
  Result := True;
end;

function TMemoryApprovalStore.Save(const ARule: TApprovalRule;
  out AError: string): Boolean;
var
  I: Integer;
  Key: string;
begin
  AError := '';
  Key := RuleKey(ARule);
  for I := 0 to High(FRules) do
    if RuleKey(FRules[I]) = Key then
      Exit(True);
  SetLength(FRules, Length(FRules) + 1);
  FRules[High(FRules)] := ARule;
  Result := True;
end;

function TMemoryApprovalStore.Remove(const ARule: TApprovalRule;
  out AError: string): Boolean;
var
  I, N: Integer;
  Key: string;
begin
  AError := '';
  Key := RuleKey(ARule);
  N := 0;
  for I := 0 to High(FRules) do
    if RuleKey(FRules[I]) <> Key then
    begin
      FRules[N] := FRules[I];
      Inc(N);
    end;
  SetLength(FRules, N);
  Result := True;
end;

{ --- TApprovalService ---------------------------------------------------- }

constructor TApprovalService.Create(AStore: IApprovalStore;
  APrompt: TApprovalPrompt; const AContext: TApprovalContext;
  ASkipApprovals: Boolean);
begin
  inherited Create;
  FStore := AStore;
  FPrompt := APrompt;
  FContext := AContext;
  FSkipApprovals := ASkipApprovals;
  FDecisionLock := TCriticalSection.Create;
  FPromptLock := TCriticalSection.Create;
  FNextBatchId := 0;
  FRules := nil;
end;

destructor TApprovalService.Destroy;
begin
  FPromptLock.Free;
  FDecisionLock.Free;
  inherited Destroy;
end;

function TApprovalService.DecideLocked(
  const ASubject: TApprovalSubject): TApprovalDecision;
begin
  Result := Decide(FRules, ASubject);
end;

function TApprovalService.CoversExactlyAllowedLocked(
  const ASubject: TApprovalSubject): Boolean;
var
  I: Integer;
begin
  Result := False;
  for I := 0 to High(FRules) do
    { An EXACT grant: an allow rule whose params are not a wildcard, and which
      matches the covered subject. A wildcard allow (AnyParams) does NOT
      suppress - "any arguments" is not "any location". }
    if (FRules[I].Effect = aeAllow) and (not FRules[I].AnyParams) and
      ApprovalMatches(FRules[I], ASubject) then
      Exit(True);
end;

function TApprovalService.Resolve(const AAsks: TApprovalAskArray;
  out AResult: TApprovalBatchResult): Boolean;
var
  LoadErr, SaveErr: string;
  I: Integer;
  Decision: TApprovalDecision;
  Choice: TApprovalChoice;
  Option: TApprovalOption;
  Applied: TApprovalRule;
  Sorted: TApprovalAsk;
  BatchId: Int64;
begin
  AResult := Default(TApprovalBatchResult);
  { ONE id for this call, so every ask prompted below belongs to the same
    command and the UI can hold one dialog open across them. }
  Inc(FNextBatchId);
  BatchId := FNextBatchId;

  { YOLO MODE. Allow everything without reading the store, writing a rule, or
    prompting. Deliberately BEFORE the nil-store check: with approvals skipped
    there is nothing to consult, so a store-less session works too.

    A DENY rule still wins - but that needs the rules, so the deny scan below is
    the one thing this mode does not skip. Bypass skips ASKING, not REFUSING: an
    operator who explicitly denied something earlier did not un-deny it by
    turning prompts off. }
  if FSkipApprovals and (AAsks <> nil) then
  begin
    FDecisionLock.Acquire;
    try
      FStore.Load(FContext, FRules, LoadErr);
    finally
      FDecisionLock.Release;
    end;
    for I := 0 to High(AAsks) do
      if Decide(FRules, AAsks[I].Subject) = adDeny then
      begin
        AResult.Denied := True;
        AResult.Reason := 'denied by policy: ' + AAsks[I].Summary;
        Exit(True);
      end;
    AResult.Allowed := True;
    Exit(True);
  end;

  if FStore = nil then
  begin
    AResult.Denied := True;
    AResult.Reason := 'no approval store';
    Exit(False);
  end;

  { Load the rule set (the store is the source of truth) and deny-first scan it.
    The lock is held only for the load + scan, never across a prompt. }
  FDecisionLock.Acquire;
  try
    if not FStore.Load(FContext, FRules, LoadErr) then
    begin
      AResult.Denied := True;
      AResult.Reason := 'approval store error: ' + LoadErr;
      Exit(False);
    end;
    for I := 0 to High(AAsks) do
      if DecideLocked(AAsks[I].Subject) = adDeny then
      begin
        AResult.Denied := True;
        AResult.Reason := 'denied by policy: ' + AAsks[I].Summary;
        Exit(True);
      end;
  finally
    FDecisionLock.Release;
  end;

  for I := 0 to High(AAsks) do
  begin
    { A fast path: an already-allowed subject returns without touching
      FPromptLock, so it is not blocked behind a sibling that is prompting. }
    FDecisionLock.Acquire;
    try
      Decision := DecideLocked(AAsks[I].Subject);
      { Suppression: an ask that COVERS a subject already allowed by an EXACT
        (non-wildcard) rule is redundant - skip it. A wildcard grant does not
        suppress (any-args is not any-location). }
      if (Decision <> adAllow) and AAsks[I].HasCovers and
        CoversExactlyAllowedLocked(AAsks[I].Covers) then
        Decision := adAllow;
    finally
      FDecisionLock.Release;
    end;

    if Decision = adAllow then
      Continue;

    { This call must prompt. Serialize prompts so one dialog is up at a time. }
    FPromptLock.Acquire;
    try
      { Re-check against a fresh load: a sibling may have just granted a rule
        covering this subject, in which case the operator is not asked again. }
      FDecisionLock.Acquire;
      try
        FStore.Load(FContext, FRules, LoadErr);
        Decision := DecideLocked(AAsks[I].Subject);
      finally
        FDecisionLock.Release;
      end;

      if Decision = adAllow then
        Continue;

      Choice := Default(TApprovalChoice);
      if not Assigned(FPrompt) then
      begin
        AResult.Denied := True;
        AResult.Reason := 'denied: no approver available for ' +
          AAsks[I].Summary;
        Exit(True);
      end;
      { Sorted HERE, centrally, so every ask producer gets the same risk order
        without having to remember. The narrowest grant leads, so a hurried press
        lands on the tight option - and a producer that appends by accident
        cannot put a broad grant above a narrow one. }
      Sorted := AAsks[I];
      EnsureOnceOption(Sorted);
      SortOptionsByRisk(Sorted);
      { Presentation only: these asks belong to one command, so the UI holds one
        dialog open across them instead of closing and re-opening per ask. }
      Sorted.BatchId := BatchId;
      Choice := FPrompt(Sorted);
      if not Choice.Allowed then
      begin
        AResult.Denied := True;
        { A timeout is not an operator decision: say so, so the operator is not
          blamed for a call no one answered. }
        if Choice.TimedOut then
          AResult.Reason := 'approval timed out (no operator response): ' +
            AAsks[I].Summary
        else
          AResult.Reason := 'denied by operator: ' + AAsks[I].Summary;
        Exit(True);
      end;

      { Look the option up in the ask the OPERATOR was shown. EnsureOnceOption
        may have injected `just once` into Sorted, so searching AAsks[I] would
        reject a choice the dialog legitimately offered. }
      if not FindOption(Sorted, Choice.OptionKey, Option) then
      begin
        AResult.Denied := True;
        AResult.Reason := 'invalid approval option: ' + Choice.OptionKey;
        Exit(False);
      end;
      { Persist and publish the grant atomically under the decision lock, so a
        concurrent sibling's Load/Decide cannot race the store write. The lock
        is NOT held during the prompt above, so a no-prompt sibling still runs
        freely; only this brief section is serialized. }
      if Option.Persists then
      begin
        FDecisionLock.Acquire;
        try
          if not ApplyChoice(Option.Rule, Choice, Applied, SaveErr) then
          begin
            AResult.Denied := True;
            AResult.Reason := 'could not persist approval: ' + SaveErr;
            Exit(False);
          end;
          SetLength(FRules, Length(FRules) + 1);
          FRules[High(FRules)] := Applied;
        finally
          FDecisionLock.Release;
        end;
      end;
    finally
      FPromptLock.Release;
    end;
  end;

  AResult.Allowed := True;
  Result := True;
end;

function TApprovalService.ApplyChoice(const ARule: TApprovalRule;
  const AChoice: TApprovalChoice; out AApplied: TApprovalRule;
  out AError: string): Boolean;
begin
  AApplied := ARule;
  AApplied.Scope := AChoice.Scope;
  AApplied.WorkspaceId := FContext.WorkspaceId;
  AApplied.SessionId := '';
  if (AApplied.Scope = asSession) and (FContext.SessionId = '') then
    AApplied.Scope := asWorkspace;   // no session: fall back to the workspace
  if AApplied.Scope = asGlobal then
    AApplied.WorkspaceId := 0;
  if AApplied.Scope = asSession then
    AApplied.SessionId := FContext.SessionId;
  Result := FStore.Save(AApplied, AError);
end;

end.
