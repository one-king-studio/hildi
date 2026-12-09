unit HildiModalHost;
{ One host for the ONE modal that is open, replacing the nine copies of the same
  three-part ritual that grew up in HildiHarnessApp: a typed field, a
  deferred-close Boolean, and a Sync* method that ran once per frame.

  WHY THIS EXISTS. Every dialog in the app needs the same five steps:

    1. wrap the widget in a 1x1-grid container and push a modal plane
    2. remember it, so a later frame can find it
    3. let the widget ask to be closed from INSIDE its own HandleEvent, where a
       pop is illegal
    4. on the next frame, pop the plane and forget it
    5. notice when the app popped the plane itself (an unhandled Escape), so the
       app's own state does not lie about what is on screen

  Written out nine times, steps 3-5 produced nine subtly different versions of
  the same deferred-close flag, and the fourth copy was added even after the
  duplication was obvious. That is the signature of a missing abstraction, not
  of carelessness: the right thing had nowhere to go.

  WHAT VARIES, and is therefore NOT here: what to do when the modal closes. The
  approval dialog restores a turn state; the others return to Ready. That is the
  app's business, so it arrives as OnClosed. }

{$mode delphi}{$H+}

interface

uses
  Classes, SysUtils,
  TUIBase, TUIWidget, TUIApp;

type
  TModalHostClosed = procedure of object;

  { Owns the lifecycle of at most one modal plane.

    Ownership: Open takes the widget and OWNS it for as long as it is open - the
    plane's container frees it. Close does not free anything; it pops the plane,
    which is what frees the widget. A caller must therefore not free a widget it
    has handed to Open.

    STACKING, and the one assumption this host makes. A dialog may open over
    another - an add/edit form over the list it belongs to - so several hosts can
    be active at once and there is one host per dialog kind. Popping is LIFO:
    DoClose pops the TOP plane, which is only this host's widget if the dialogs
    are closed in the reverse order they were opened. That holds for every
    current caller (a form closes before its list), but it is an assumption, not
    a guarantee - the alternative needs a top-plane accessor on TTuiApp, which
    does not exist today. Moving a close out of LIFO order would pop someone
    else's dialog, so keep open/close paired per dialog kind. }
  TModalHost = class
  private
    FApp: TTuiApp;
    FWidget: TWidget;
    FCloseRequested: Boolean;
    FOnClosed: TModalHostClosed;
    procedure DoClose;
  public
    constructor Create(const AApp: TTuiApp);
    { Push AWidget as a centred modal over the whole app surface. AWidget is owned
      by the plane from here. ASize is the surface size the plane is arranged in.
      Refuses to stack: a second Open while one is active raises, because two
      modal planes over one app is always a bug in the caller. }
    procedure Open(const AWidget: TWidget; const ASize: TSize);
    { Ask for a close. SAFE TO CALL FROM INSIDE the widget's own HandleEvent -
      that is the whole reason the close is deferred. }
    procedure RequestClose;
    { Once per frame, after input. Performs a requested close, and adopts the
      widget hiding itself or the app popping the plane without telling us. }
    procedure Sync;
    { True while this host has a modal on screen. }
    function Active: Boolean;
    { True while ANY modal is on screen - this host's or another's. A form
      stacked over a list is the reason this is not the same question. }
    function AnyModalActive: Boolean;
    { The open widget, or nil. Typed accessors live on the app; this is the
      untyped door for code that only needs to know something is up. }
    property Widget: TWidget read FWidget;
    { Called once, after the plane is gone. The app restores whatever state the
      modal interrupted. }
    property OnClosed: TModalHostClosed read FOnClosed write FOnClosed;
  end;

implementation

constructor TModalHost.Create(const AApp: TTuiApp);
begin
  inherited Create;
  FApp := AApp;
  FWidget := nil;
  FCloseRequested := False;
end;

function TModalHost.Active: Boolean;
begin
  Result := (FWidget <> nil) and FApp.ModalActive;
end;

function TModalHost.AnyModalActive: Boolean;
begin
  Result := FApp.ModalActive;
end;

procedure TModalHost.Open(const AWidget: TWidget; const ASize: TSize);
var
  Wrap: TContainer;
  R: TRect;
begin
  if FWidget <> nil then
    raise Exception.Create(
      'TModalHost.Open: a modal is already open; close it first');
  if AWidget = nil then
    Exit;
  FWidget := AWidget;
  FCloseRequested := False;
  { The house wrap: the widget takes the centre cell of a 1x1 grid, so it is
    centred at whatever size it measured and the dimmed backdrop shows around
    it. Every dialog in the app uses exactly this shape. }
  Wrap := TContainer.Create([Fill(1), Auto, Fill(1)], [Fill(1), Auto, Fill(1)]);
  Wrap.Add(AWidget, 1, 1);
  R := Default(TRect);
  R.W := ASize.W;
  R.H := ASize.H;
  Wrap.Arrange(R);
  FApp.PushPlane(TPlane.Create(Wrap, True, True));
end;

procedure TModalHost.RequestClose;
begin
  { FLAG ONLY. A plane cannot be popped while its own widget is dispatching this
    call - the widget would be freed underneath its own event handler. Sync
    performs the pop on a later frame. }
  if FWidget <> nil then
    FCloseRequested := True;
end;

procedure TModalHost.DoClose;
begin
  if FApp.ModalActive then
    FApp.PopPlane;
  { The plane owned the wrap, which owned the widget: both are gone. }
  FWidget := nil;
  FCloseRequested := False;
  if Assigned(FOnClosed) then
    FOnClosed();
end;

procedure TModalHost.Sync;
begin
  if FWidget = nil then
    Exit;
  if FCloseRequested then
  begin
    DoClose;
    Exit;
  end;
  { A dialog that hides itself (Visible := False) has not told us anything, and
    the plane would otherwise stay over the transcript as an empty shell. }
  if not FWidget.Visible then
  begin
    DoClose;
    Exit;
  end;
  { An unhandled Escape pops the plane inside TTuiApp without telling us. The
    plane - and the widget with it - is already freed, so the app's typed
    accessor is a DANGLING POINTER until someone nils it.

    So OnClosed HAS to fire here, and this host got it wrong at first: it nilled
    only its own FWidget and returned, leaving the app holding a pointer to freed
    memory that later frames read (`if FMcpModal <> nil then SetBusy(...)`). The
    app's OnClosed callbacks nil the typed accessor, which is the whole reason
    they exist. Firing them is not "guessing on top of an unknown state" as an
    earlier comment claimed - it is the only thing keeping the pointer safe. }
  if not FApp.ModalActive then
    DoClose;
end;

end.
