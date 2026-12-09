unit HildiAgentService;
{ Agent configuration, as an operation the TUI can call without knowing the
  store's shape.

  Same seam as HildiProviderService and for the same reason: the app called four
  agent store methods directly and named TAgentRow / TAgentRowArray in a
  presentation file. This absorbs that so the dialogs stay pure views.

  NAMING. The class is TAgentService, not HildiAgentService: the provider service
  taught us that a class sharing its unit's name makes `HildiAgentService.List`
  resolve to the UNIT, which has no List, costing a compile round.

  NOT FUSED. There is no "SaveAndActivate": the provider service's first draft
  fused row+secret+activation and had to be withdrawn, because the UI runs a
  check between the steps. An agent has the same shape - the form decides what
  becomes active, and the app owns that decision. Operations here, sequencing
  there. }

{$mode delphi}{$H+}

interface

uses
  SysUtils,
  HildiStore;

type
  { Every agent operation the TUI performs. Free functions taking the store: no
    per-instance state, and a class holding a store handle would outlive a
    session swap and talk to the wrong database. }
  TAgentService = class
  public
    { Every configured agent, in the store's order. }
    class function List(AStore: TSqliteStore;
      out ARows: TAgentRowArray; out AError: string): Boolean;
    { One agent by name, for the edit form to seed from STORED state rather than
      from a list built some frames ago - two edits in a row would otherwise
      resurrect the older values. }
    class function Load(AStore: TSqliteStore; const AName: string;
      out ARow: TAgentRow; out AError: string): Boolean;
    class function Save(AStore: TSqliteStore; const ARow: TAgentRow;
      out AError: string): Boolean;
    class function Remove(AStore: TSqliteStore; const AName: string;
      out AError: string): Boolean;
  end;

implementation

class function TAgentService.List(AStore: TSqliteStore;
  out ARows: TAgentRowArray; out AError: string): Boolean;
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
  Result := AStore.ListAgents(ARows, E);
  if not Result then
    AError := E.Message;
end;

class function TAgentService.Load(AStore: TSqliteStore; const AName: string;
  out ARow: TAgentRow; out AError: string): Boolean;
var
  E: TStoreError;
begin
  ARow := Default(TAgentRow);
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.LoadAgent(AName, ARow, E);
  if not Result then
    AError := E.Message;
end;

class function TAgentService.Save(AStore: TSqliteStore; const ARow: TAgentRow;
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
  Result := AStore.SaveAgent(ARow, E);
  if not Result then
    AError := E.Message;
end;

class function TAgentService.Remove(AStore: TSqliteStore; const AName: string;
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
  Result := AStore.DeleteAgent(AName, E);
  if not Result then
    AError := E.Message;
end;

end.
