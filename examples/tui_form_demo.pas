program tui_form_demo;
{ A runnable playground for the form widgets, so their behaviour can be SEEN
  rather than read off a test name.

  What it shows, and what to try:

    - a TForm inside a TModal: the frame, the title and the fixed CTA footer all
      belong to TModal, so this dialog is the form and nothing else
    - TAB / Up / Down move between fields
    - typing edits the focused field; LEFT / RIGHT cycle a pick
    - empty a required field and press ENTER: the field draws its own error and
      the form refuses to submit
    - the secret field masks what you type; ctrl+x clears it
    - the number field reflects ABSENT when empty and a value when you type 0 -
      the distinction the tri-state rules exist for
    - a successful submit prints the name/value mapping in the box behind, in
      registration order

  Run with `make form-demo`. It builds against src/tui/** alone, no app unit, so
  it is also an isolation check. }

{$mode delphi}{$H+}{$codepage utf8}

uses
  {$ifdef unix}cthreads, cwstring,{$endif}
  SysUtils, Classes,
  TUIBase, TUIInput, TUISurface, TUITheme, TUIWidget, TUIApp,
  TUISurfaceVideo, TUIInputTerminal,
  TUIWidgetsPanel, TUIWidgetsText, TUIWidgetsModal, TUIWidgetsForm;

function Rc(AX, AY, AW, AH: Integer): TRect;
begin
  Result := Default(TRect);
  Result.X := AX;
  Result.Y := AY;
  Result.W := AW;
  Result.H := AH;
end;

function KeyName(const E: TInputEvent): string;
begin
  if E.Kind <> ikKey then
    Exit('?');
  case E.Key.Kind of
    kkChar:
      if E.Key.Ch = ' ' then
        Result := 'space'
      else
        Result := '"' + string(UTF8Encode(E.Key.Ch)) + '"';
    kkEnter: Result := 'enter';
    kkTab: Result := 'tab';
    kkEscape: Result := 'esc';
    kkUp: Result := 'up';
    kkDown: Result := 'down';
    kkLeft: Result := 'left';
    kkRight: Result := 'right';
    kkBackspace: Result := 'backspace';
  else
    Result := 'key';
  end;
end;

type
  { The dialog: a TModal whose content is a TForm. That split is the whole point
    of the design - the frame is not the form's business. }
  TFormDemoModal = class(TModal)
  private
    FForm: TForm;
    FStatus: string;
    { A rolling log of what actually fired, newest last. Without it the demo
      shows the RESULT of an action but not that the action happened - and
      "did my click register?" is the first question anyone asks of a demo. }
    FEvents: TStringList;
    FCloseRequested: Boolean;
    procedure Log(const AText: string);
    procedure Build;
    procedure HandleSubmit(const AValues: TFieldValueArray);
    procedure HandleInvalid;
    procedure HandleSave;
    procedure HandleCancel;
  protected
    procedure ContentWidthChanged(AWidth: Integer); override;
    procedure ArrangeContent(const AInner: TRect); override;
    procedure RenderContent(const S: ISurface); override;
    procedure FooterClicked(const AKey: string); override;
  public
    { PUBLIC: TModal's is public, and a protected override would narrow it. }
    function HandleEvent(const E: TInputEvent): Boolean; override;
    constructor Create(const ATheme: TTheme);
    function Form: TForm;
    property Status: string read FStatus write FStatus;
    property CloseRequested: Boolean read FCloseRequested;
  end;

constructor TFormDemoModal.Create(const ATheme: TTheme);
begin
  inherited Create(ATheme, nil, False);
  FEvents := TStringList.Create;
  { Seeded, not blank: an empty status panel is indistinguishable from a broken
    one, and "press enter to save" is the first useful thing to say. }
  FStatus := 'tab moves, enter saves, space activates a button, esc quits';
  SetTitle(' Provider ');
  Build;
  SetFooter('enter save   esc quit');
end;

procedure TFormDemoModal.Build;
var
  T: TTextField;
  P: TPickField;
  S: TSecretField;
  N: TNumberField;
  Save, Cancel: TFormAction;
begin
  FForm := TForm.Create(Theme);
  FForm.OnSubmit := HandleSubmit;
  FForm.OnInvalid := HandleInvalid;

  T := TTextField.Create(FForm, 'name');
  T.LabelText := 'name';
  T.Required := True;

  P := TPickField.Create(FForm, 'provider');
  P.LabelText := 'provider';
  P.SetItems(['fireworks', 'openrouter', 'openai']);

  S := TSecretField.Create(FForm, 'key');
  S.LabelText := 'key';
  S.SetValue('sk-do-not-share-this');

  T := TTextField.Create(FForm, 'model');
  T.LabelText := 'model';

  N := TNumberField.Create(FForm, 'temperature');
  N.LabelText := 'temperature';
  N.SetMin(0);
  N.SetMax(2);

  { REAL CTAs, registered with the form. Without these the form had no actions
    at all - so there was nothing to tab onto, nothing to highlight and nothing
    for SPACE to activate, which is exactly what the demo looked like. }
  Save := TFormAction.Create(FForm, 'save', 'save');
  Save.IsDefault := True;
  Save.OnActivate := HandleSave;
  Cancel := TFormAction.Create(FForm, 'cancel', 'cancel');
  Cancel.OnActivate := HandleCancel;

  { A textarea: the same field shape, three rows of word-wrapped text. }
  with TTextAreaField.Create(FForm, 'notes') do
  begin
    LabelText := 'notes';
    Rows := 3;
    SetValue('Line one wraps when it is long enough to reach the edge of the '
      + 'control, which is the point of a textarea.');
  end;
end;

procedure TFormDemoModal.Log(const AText: string);
begin
  FEvents.Add(AText);
  { Keep the last few: the point is to see the most recent event, not to build a
    transcript. }
  while FEvents.Count > 4 do
    FEvents.Delete(0);
end;

procedure TFormDemoModal.HandleSubmit(const AValues: TFieldValueArray);
var
  I: Integer;
  Rep: string;
begin
  Rep := 'saved:' + LineEnding;
  for I := 0 to High(AValues) do
    Rep := Rep + '  ' + AValues[I].Name + ' = "' + AValues[I].Value + '"'
      + LineEnding;
  FStatus := Rep;
  Log('submit -> ' + IntToStr(Length(AValues)) + ' values');
end;

procedure TFormDemoModal.HandleSave;
begin
  Log('click/space: save');
  FForm.Submit;
end;

procedure TFormDemoModal.HandleCancel;
begin
  Log('click/space: cancel -> quit');
  FCloseRequested := True;
end;

procedure TFormDemoModal.HandleInvalid;
begin
  FStatus := 'not saved - a field is invalid; see the reason beside it';
  Log('submit refused (invalid)');
end;

function TFormDemoModal.HandleEvent(const E: TInputEvent): Boolean;
begin
  { THE REASON THE DEMO WAS STATIC. TModal forwards to its content, and this
    dialog passes nil - it draws the form itself. So the form never saw a key:
    no caret, no typing, nothing. Forwarding here is the fix, and it is also the
    documented way to use TModal with content you paint yourself. }
  if E.Kind = ikKey then
  begin
    { ESC has to EXIT THE PROGRAM, not just hide the dialog: hiding it leaves a
      blank screen and a loop with nothing to stop it, which is the worst of both
      worlds. The main loop watches CloseRequested. }
    if E.Key.Kind = kkEscape then
    begin
      Log('esc -> quit');
      FCloseRequested := True;
      Exit(True);
    end;
    Log('key ' + KeyName(E));
  end;
  Result := FForm <> nil;
  if Result then
    Result := FForm.HandleEvent(E);
end;

procedure TFormDemoModal.ContentWidthChanged(AWidth: Integer);
begin
  if FForm <> nil then
    FForm.Arrange(InnerRect);
end;

procedure TFormDemoModal.ArrangeContent(const AInner: TRect);
begin
  { The form takes the whole inner area. The status is drawn ON THE FRAME, so it
    costs the form no rows - which is the whole point of moving it out. }
  if FForm <> nil then
    FForm.Arrange(AInner);
end;

procedure TFormDemoModal.RenderContent(const S: ISurface);
var
  Inner: TRect;
  T: string;
  I, X: Integer;
  C: TCell;
begin
  Inner := InnerRect;
  if (Inner.W <= 0) or (Inner.H <= 0) then
    Exit;

  if FForm <> nil then
    FForm.Render(S);

  { STATUS ON THE FRAME, not in the form's space. Drawn on the TOP BORDER row, so
    it cannot push the fields down and cannot be clipped by them - the two things
    that made it invisible when it lived inside the inner area.

    Full TEXT brightness, not Muted: at 74/31 palette indices a dim role is
    unreadable against the dialog's raised background, which is the other reason
    it could not be seen. }
  if FEvents.Count > 0 then
    T := FEvents[FEvents.Count - 1]
  else
    T := FStatus;
  T := ' ' + T + ' ';
  X := Inner.X + Inner.W - Length(T);
  if X < Inner.X + 2 then
    X := Inner.X + 2;
  C := Default(TCell);
  C.Attr := Theme.Text;
  for I := 1 to Length(T) do
  begin
    if X + I - 1 >= Inner.X + Inner.W then
      Break;
    C.Ch := UnicodeString(T[I]);
    S.Put(X + I - 1, Inner.Y - 1, C);
  end;

end;

procedure TFormDemoModal.FooterClicked(const AKey: string);
begin
  if AKey = 'enter' then
    FForm.Submit
  else if AKey = 'esc' then
    Visible := False;
end;

function TFormDemoModal.Form: TForm;
begin
  Result := FForm;
end;

{ --- app ---------------------------------------------------------------- }

var
  Theme: TTheme;
  Surface: TSurfaceVideo;
  Input: TInputSourceTerminal;
  App: TTuiApp;
  Base: TContainer;
  Dlg: TFormDemoModal;
  Wrap: TContainer;
  Bounds: TRect;
  Avail: TSize;

begin
  Theme := DarkTheme;
  Surface := TSurfaceVideo.Create;
  Input := TInputSourceTerminal.Create;

  Dlg := TFormDemoModal.Create(Theme);
  Dlg.Visible := True;

  { A BLANK base: this demo is the dialog, and a dimmed empty page behind it is
    what shows the plane actually working. }
  Base := TContainer.Create([Fill(1)], [Fill(1)]);

  { Centre the dialog in a 3x3 fill grid, so it sits in the middle whatever the
    terminal size. The modal measures itself to 80% of the height; the Wrap cell
    is Auto so it gets exactly that. }
  Wrap := TContainer.Create([Fill(1), Auto, Fill(1)], [Fill(1), Auto, Fill(1)]);
  Wrap.Add(Dlg, 1, 1);

  App := TTuiApp.Create(Surface, Input, Base, 16);
  try
    { A modal PLANE, not a child of the base tree: that is what dims the page
      behind it and traps input. The plane's root is arranged by the caller. }
    App.PushPlane(TPlane.Create(Wrap, True, True));

    Bounds := Default(TRect);
    Bounds.W := 62;
    { Size to the CONTENT, not to TModal's 80% cap. Measure applies the cap and
      knows nothing about the form's height, so a capped dialog is a big box with
      a small form stuck at the top - which is exactly what looked wrong. }
    Avail := Default(TSize);
    Avail.W := Bounds.W - 4;
    Avail.H := Surface.Height;
    { The form's own height, plus the frame's chrome and the CTA footer. }
    { The form plus the frame's chrome (top and bottom border) and the CTA
      footer. The status lives on the frame now, so it costs nothing. }
    Bounds.H := Dlg.Form.Measure(Avail).H + 5;
    if Bounds.H > Surface.Height then
      Bounds.H := Surface.Height;
    Wrap.Arrange(Bounds);

    { Step until the app stops OR the dialog asked to quit. ESC in the dialog
      sets the flag; without this check the program could not be exited at all. }
    while App.Step and (not Dlg.CloseRequested) do
      ;
    App.Stop;
  finally
    App.Free;
    Input := nil;
    Surface := nil;
  end;
end.
