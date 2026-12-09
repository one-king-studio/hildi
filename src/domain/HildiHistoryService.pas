unit HildiHistoryService;
{ Transcript history and checkpoints, as operations the TUI can call without
  knowing the store's shape.

  Fourth and last of the five services (docs/design/modularity.md §8). The app
  called six history store methods directly and named TMessageRecordArray and
  TCheckpointArray in a presentation file.

  NAMING: class is THistoryService, not HildiHistoryService (the unit/class
  collision that cost a compile round on the provider service).

  NOT FUSED: "history as of the latest checkpoint" is two store calls, and the
  app decides when to make them - startup, a checkpoint commit, a redo floor
  read. Operations here, sequencing there.

  TYPES: TMessageRecord / TCheckpointRecord live in HildiSession, not
  HildiStore. The store returns them but does not declare them. }

{$mode delphi}{$H+}

interface

uses
  SysUtils,
  HildiSession,
  HildiStore;

type
  THistoryService = class
  public
    { The active window's tail: the last ALimit messages after the latest
      checkpoint. For the first frame, so it does not read a whole session. }
    class function Tail(AStore: TSqliteStore; const ASessionId: string;
      ALimit: Integer; out AMessages: TMessageRecordArray;
      out AError: string): Boolean;
    { Messages before a seq, newest-last. The history pager walks backwards
      with this. }
    class function Before(AStore: TSqliteStore; const ASessionId: string;
      ABeforeSeq: Int64; ALimit: Integer; out AMessages: TMessageRecordArray;
      out AError: string): Boolean;
    { The newest checkpoint, or False when the session has none. }
    class function LatestCheckpoint(AStore: TSqliteStore;
      const ASessionId: string; out ASnap: TCheckpointRecord;
      out AError: string): Boolean;
    { Every checkpoint, oldest first. }
    class function Checkpoints(AStore: TSqliteStore; const ASessionId: string;
      out ASnaps: TCheckpointArray; out AError: string): Boolean;
    { The redo floor: the newest seq a prompt has closed off. Redo cannot go
      behind it. }
    class function RedoFloor(AStore: TSqliteStore; const ASessionId: string;
      out AFloor: Int64; out AError: string): Boolean;
  end;

implementation

class function THistoryService.Tail(AStore: TSqliteStore;
  const ASessionId: string; ALimit: Integer;
  out AMessages: TMessageRecordArray; out AError: string): Boolean;
var
  E: TStoreError;
begin
  AMessages := nil;
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.QueryActiveMessagesTail(ASessionId, ALimit, AMessages, E);
  if not Result then
    AError := E.Message;
end;

class function THistoryService.Before(AStore: TSqliteStore;
  const ASessionId: string; ABeforeSeq: Int64; ALimit: Integer;
  out AMessages: TMessageRecordArray; out AError: string): Boolean;
var
  E: TStoreError;
begin
  AMessages := nil;
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.QueryMessagesBefore(ASessionId, ABeforeSeq, ALimit,
    AMessages, E);
  if not Result then
    AError := E.Message;
end;

class function THistoryService.LatestCheckpoint(AStore: TSqliteStore;
  const ASessionId: string; out ASnap: TCheckpointRecord;
  out AError: string): Boolean;
var
  E: TStoreError;
begin
  ASnap := Default(TCheckpointRecord);
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.LatestCheckpoint(ASessionId, ASnap, E);
  { A session with no checkpoint is a normal state, not a failure: the caller
    reads the active window as "everything" in that case. An error is only an
    error when the store could not be asked. }
  if not Result and (E.Code <> seNotFound) then
    AError := E.Message;
end;

class function THistoryService.Checkpoints(AStore: TSqliteStore;
  const ASessionId: string; out ASnaps: TCheckpointArray;
  out AError: string): Boolean;
var
  E: TStoreError;
begin
  ASnaps := nil;
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.ListCheckpoints(ASessionId, ASnaps, E);
  if not Result then
    AError := E.Message;
end;

class function THistoryService.RedoFloor(AStore: TSqliteStore;
  const ASessionId: string; out AFloor: Int64; out AError: string): Boolean;
var
  E: TStoreError;
begin
  AFloor := 0;
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.RedoFloor(ASessionId, AFloor, E);
  if not Result then
    AError := E.Message;
end;

end.
