unit HildiProviderService;
{ Provider configuration, as an operation the TUI can call without knowing the
  store's shape.

  WHY THIS EXISTS. HildiHarnessApp called 12 provider store methods directly and
  named TProviderRow / TProviderRowArray / TStoreError in a presentation file.
  That is a boundary leak: the TUI was not just displaying providers, it was
  speaking SQL-shaped records. This unit absorbs the store access so the app can
  ask a question about providers instead of assembling one.

  WHAT IT IS NOT. It is not a controller. It holds no widget, no modal, no
  paging and no state that outlives a call - the dialogs stay in the app and
  remain pure views (HildiProviderDialog makes zero store calls today). This is a
  thin seam, and pretending otherwise would be the "relocate and call it
  architecture" move docs/design/modularity.md §7 warns about.

  The store handle is resolved per call rather than held, because the app has the
  session, not this unit: a service that cached a store would outlive a session
  swap and quietly talk to the wrong database. }

{$mode delphi}{$H+}

interface

uses
  SysUtils,
  HildiStore;

type
  { One provider row plus its secret state, as the form needs to seed itself.
    The secret itself is NOT part of this - it is write-only through the store,
    and surfacing it would put a credential in a record the UI holds. }
  TProviderSummary = record
    Row: TProviderRow;
    { True when a secret is stored for this provider. The form shows "a key is
      set" rather than the key. }
    HasSecret: Boolean;
  end;

  TProviderSummaryArray = array of TProviderSummary;

  { Result of a save, so the caller does not have to re-read to learn the name. }
  TProviderSaved = record
    Ok: Boolean;
    Name: string;
    Error: string;
  end;

  { Every provider operation the TUI performs. Free functions taking the store,
    rather than a class holding one: there is no per-instance state, and a class
    would invite caching a store handle across a session swap. }
  TProviderService = class
  public
    { Every configured provider, name-sorted by the store. }
    class function List(AStore: TSqliteStore;
      out ARows: TProviderRowArray; out AError: string): Boolean;
    { True when at least one provider exists. The /provider dialog uses this to
      decide whether to open the list or go straight to the add form. }
    class function Any(AStore: TSqliteStore; out AError: string): Boolean;
    { One provider by name, for the edit form to seed from STORED state rather
      than from a list built some frames ago. }
    class function Load(AStore: TSqliteStore; const AName: string;
      out ARow: TProviderRow; out AError: string): Boolean;
    { Save (insert or update). ANote explains the two-step that follows: see
      SaveWithSecret. }
    class function Save(AStore: TSqliteStore; const ARow: TProviderRow;
      out AError: string): Boolean;
    class function Remove(AStore: TSqliteStore; const AName: string;
      out AError: string): Boolean;
    { Which provider the session uses, if any. Absent is a real state: resolution
      then falls through to the environment. }
    class function Active(AStore: TSqliteStore; out ARow: TProviderRow;
      out AError: string): Boolean;
    class function SetActive(AStore: TSqliteStore; const AName: string;
      out AError: string): Boolean;

    { The two secret operations, kept SEPARATE rather than fused into one save.

      An earlier version of this unit offered a single SaveWithSecret that did
      row + secret + activation in one call. It was withdrawn: the app must run a
      CONNECTION CHECK between writing the row and storing the key, so it can keep
      the form open when the credential is wrong. A fused call would have forced
      the UI to either skip that check or duplicate the write. The service exposes
      the operations; the sequencing that depends on UI feedback stays in the UI,
      where it belongs and where it is visible. }
    class function SetSecret(AStore: TSqliteStore; const AName, ASecret: string;
      out AError: string): Boolean;
    class function ClearSecret(AStore: TSqliteStore; const AName: string;
      out AError: string): Boolean;
  end;

implementation

class function TProviderService.List(AStore: TSqliteStore;
  out ARows: TProviderRowArray; out AError: string): Boolean;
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
  Result := AStore.ListProviders(ARows, E);
  if not Result then
    AError := E.Message;
end;

class function TProviderService.Any(AStore: TSqliteStore;
  out AError: string): Boolean;
var
  Rows: TProviderRowArray;
begin
  Result := List(AStore, Rows, AError) and (Length(Rows) > 0);
end;

class function TProviderService.Load(AStore: TSqliteStore;
  const AName: string; out ARow: TProviderRow; out AError: string): Boolean;
var
  E: TStoreError;
begin
  ARow := Default(TProviderRow);
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.LoadProvider(AName, ARow, E);
  if not Result then
    AError := E.Message;
end;

class function TProviderService.Save(AStore: TSqliteStore;
  const ARow: TProviderRow; out AError: string): Boolean;
var
  E: TStoreError;
begin
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.SaveProvider(ARow, E);
  if not Result then
    AError := E.Message;
end;

class function TProviderService.Remove(AStore: TSqliteStore;
  const AName: string; out AError: string): Boolean;
var
  E: TStoreError;
begin
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.DeleteProvider(AName, E);
  if not Result then
    AError := E.Message;
end;

class function TProviderService.Active(AStore: TSqliteStore;
  out ARow: TProviderRow; out AError: string): Boolean;
var
  E: TStoreError;
begin
  ARow := Default(TProviderRow);
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.ActiveProvider(ARow, E);
  if not Result then
    AError := E.Message;
end;

class function TProviderService.SetActive(AStore: TSqliteStore;
  const AName: string; out AError: string): Boolean;
var
  E: TStoreError;
begin
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.SetActiveProvider(AName, E);
  if not Result then
    AError := E.Message;
end;

class function TProviderService.SetSecret(AStore: TSqliteStore;
  const AName, ASecret: string; out AError: string): Boolean;
var
  E: TStoreError;
begin
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  { An EMPTY secret is refused here rather than stored: the caller distinguishes
    "unchanged" from "clear" itself, so an empty string reaching this point is a
    caller bug, not a request to wipe a key. }
  if ASecret = '' then
  begin
    AError := 'no secret supplied';
    Exit(False);
  end;
  Result := AStore.SetProviderSecret(AName, ASecret, E);
  if not Result then
    AError := E.Message;
end;

class function TProviderService.ClearSecret(AStore: TSqliteStore;
  const AName: string; out AError: string): Boolean;
var
  E: TStoreError;
begin
  AError := '';
  if AStore = nil then
  begin
    AError := 'no store';
    Exit(False);
  end;
  Result := AStore.ClearProviderSecret(AName, E);
  if not Result then
    AError := E.Message;
end;

end.
