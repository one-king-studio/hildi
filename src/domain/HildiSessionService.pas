unit HildiSessionService;
{ Session list and bookkeeping, as operations the TUI can call without knowing
  the store's shape.

  Third of the five services (docs/design/modularity.md §8). The app called eight
  session store methods across eleven sites and named TSessionViewRowArray in a
  presentation file.

  NAMING: class is TSessionService, not HildiSessionService - a class sharing its
  unit's name makes `HildiSessionService.List` resolve to the UNIT.
  (HildiProviderService taught us that one.)

  NOT FUSED: the app composes pin/archive/label itself, and the sessions modal
  decides what a click means. Operations here, policy there. }

{$mode delphi}{$H+}

interface

uses
  SysUtils,
  { TSessionRow / TSessionRowArray live here, not in HildiStore: the store
    returns them but does not declare them, which is worth knowing before
    writing a service against the store's signatures. }
  HildiSession,
  HildiStore;

type
  TSessionService = class
  public
    { The workspace's sessions, as the STORE returns them. The view projection
      (TSessionViewRowArray) lives in HildiSessionsModal and stays there: a
      service must not depend on a widget unit, and the app already owns
      ToViewRows. AIncludeArchived is the modal's toggle. }
    class function List(AStore: TSqliteStore; AWorkspaceId: Integer;
      AIncludeArchived: Boolean; out ARows: TSessionRowArray;
      out AError: string): Boolean;
    { A new session id, minted by the store. }
    class function Create(AStore: TSqliteStore; AWorkspaceId: Integer;
      out AId: string; out AError: string): Boolean;
    class function Pin(AStore: TSqliteStore; const ASessionId: string;
      APinned: Boolean; out AError: string): Boolean;
    class function Archive(AStore: TSqliteStore; const ASessionId: string;
      AArchived: Boolean; out AError: string): Boolean;
    class function Rename(AStore: TSqliteStore; const ASessionId,
      ALabel: string; out AError: string): Boolean;
    { A session's own title, as the store recorded it. }
    class function Title(AStore: TSqliteStore; const ASessionId: string;
      out ATitle: string; out AError: string): Boolean;
    { A session's lineage: parent, depth and label. The approval root is NOT
      part of this - the store does not return it, and inventing a parameter for
      it would be exactly the guessing this refactor is meant to remove. }
    class function Lineage(AStore: TSqliteStore; const ASessionId: string;
      out AParentId: string; out ADepth: Integer; out ALabel: string;
      out AError: string): Boolean;
    { Detach a child from its parent. Idempotent on a root. }
    class function Detach(AStore: TSqliteStore; const ASessionId: string;
      out AError: string): Boolean;
  end;

implementation

class function TSessionService.List(AStore: TSqliteStore; AWorkspaceId: Integer;
  AIncludeArchived: Boolean; out ARows: TSessionRowArray;
  out AError: string): Boolean;
var
  E: TStoreError;
begin
  ARows := nil;
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.ListSessionRows(AWorkspaceId, AIncludeArchived, ARows, E);
  if not Result then
    AError := E.Message;
end;

class function TSessionService.Create(AStore: TSqliteStore;
  AWorkspaceId: Integer; out AId: string; out AError: string): Boolean;
var
  E: TStoreError;
begin
  AId := '';
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.CreateSession(AWorkspaceId, AId, E);
  if not Result then
    AError := E.Message;
end;

class function TSessionService.Pin(AStore: TSqliteStore;
  const ASessionId: string; APinned: Boolean;
  out AError: string): Boolean;
var
  E: TStoreError;
begin
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.SetSessionPinned(ASessionId, APinned, E);
  if not Result then
    AError := E.Message;
end;

class function TSessionService.Archive(AStore: TSqliteStore;
  const ASessionId: string; AArchived: Boolean;
  out AError: string): Boolean;
var
  E: TStoreError;
begin
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.SetSessionArchived(ASessionId, AArchived, E);
  if not Result then
    AError := E.Message;
end;

class function TSessionService.Rename(AStore: TSqliteStore;
  const ASessionId, ALabel: string; out AError: string): Boolean;
var
  E: TStoreError;
begin
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.SetSessionLabel(ASessionId, ALabel, E);
  if not Result then
    AError := E.Message;
end;

class function TSessionService.Title(AStore: TSqliteStore;
  const ASessionId: string; out ATitle: string; out AError: string): Boolean;
var
  E: TStoreError;
begin
  ATitle := '';
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.SessionTitle(ASessionId, ATitle, E);
  if not Result then
    AError := E.Message;
end;

class function TSessionService.Lineage(AStore: TSqliteStore;
  const ASessionId: string; out AParentId: string; out ADepth: Integer;
  out ALabel: string; out AError: string): Boolean;
var
  E: TStoreError;
begin
  AParentId := '';
  ADepth := 0;
  ALabel := '';
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.SessionLineage(ASessionId, AParentId, ADepth, ALabel, E);
  if not Result then
    AError := E.Message;
end;

class function TSessionService.Detach(AStore: TSqliteStore;
  const ASessionId: string; out AError: string): Boolean;
var
  E: TStoreError;
begin
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.DetachSession(ASessionId, E);
  if not Result then
    AError := E.Message;
end;

end.
