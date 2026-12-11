unit TestCLI;
{ fpcunit tests for HildiCLI (pure argument parsing). }

{$mode delphi}{$H+}

interface

uses
  Classes, SysUtils, fpcunit, testregistry, HildiCLI;

type
  TCLITest = class(TTestCase)
  private
    function Raises(const AArgs: array of string): Boolean;
  published
    procedure TestDefaultsToInteractive;
    procedure TestPromptImpliesOnce;
    procedure TestPositionalPrompt;
    procedure TestDashPromptReadsStdin;
    procedure TestNoReasoningAndNoToolsFlags;
    procedure TestMaxTpsFlag;
    procedure TestColorFlagsSetTriState;
    procedure TestModelSystemEndpointFlags;
    procedure TestWorkspaceFlag;
    procedure TestSessionFlag;
    procedure TestContinueFlag;
    procedure TestTailFlag;
    procedure TestAttachFlag;
    procedure TestDriveFlag;
    procedure TestListSessionsSubcommand;
    procedure TestLongFlagsWithEquals;
    procedure TestHelpFlag;
    procedure TestUnknownOptionRaises;
    procedure TestSkipApprovalsRequiresLiteralYes;
    procedure TestSkipApprovalsAcceptsLiteralYes;
    procedure TestMissingValueRaises;
  end;

implementation

function TCLITest.Raises(const AArgs: array of string): Boolean;
begin
  try
    ParseCLIOptions(AArgs);
    Result := False;
  except
    on E: ECLIError do
      Result := True;
  end;
end;

procedure TCLITest.TestDefaultsToInteractive;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions([]);
  AssertEquals('interactive', Ord(cmInteractive), Ord(O.Mode));
  AssertTrue('show user', O.ShowUser);
  AssertTrue('show tools', O.ShowTools);
  AssertEquals('reasoning default', Ord(tsDefault), Ord(O.Reasoning));
  AssertEquals('color default', Ord(tsDefault), Ord(O.ColorMode));
  AssertEquals('no rate limit', 0, O.MaxTokensPerSecond);
end;

procedure TCLITest.TestPromptImpliesOnce;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions(['-p', 'what time is it']);
  AssertEquals('once', Ord(cmOnce), Ord(O.Mode));
  AssertEquals('prompt', 'what time is it', O.Prompt);
  AssertFalse('not from stdin', O.PromptFromStdin);
end;

procedure TCLITest.TestPositionalPrompt;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions(['do a thing']);
  AssertEquals('once', Ord(cmOnce), Ord(O.Mode));
  AssertEquals('prompt', 'do a thing', O.Prompt);
end;

procedure TCLITest.TestDashPromptReadsStdin;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions(['-p', '-']);
  AssertEquals('once', Ord(cmOnce), Ord(O.Mode));
  AssertTrue('from stdin', O.PromptFromStdin);
  AssertEquals('empty prompt', '', O.Prompt);
end;

procedure TCLITest.TestNoReasoningAndNoToolsFlags;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions(['--no-reasoning', '--no-tools']);
  AssertEquals('reasoning off', Ord(tsOff), Ord(O.Reasoning));
  AssertFalse('tools off', O.ShowTools);
end;

procedure TCLITest.TestMaxTpsFlag;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions(['--max-tps', '25']);
  AssertEquals('space form', 25, O.MaxTokensPerSecond);
  O := ParseCLIOptions(['--max-tps=50']);
  AssertEquals('equals form', 50, O.MaxTokensPerSecond);
  AssertTrue('negative rejected', Raises(['--max-tps', '-1']));
end;

procedure TCLITest.TestColorFlagsSetTriState;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions(['--color']);
  AssertEquals('on', Ord(tsOn), Ord(O.ColorMode));
  O := ParseCLIOptions(['--no-color']);
  AssertEquals('off', Ord(tsOff), Ord(O.ColorMode));
end;

procedure TCLITest.TestModelSystemEndpointFlags;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions(['-m', 'model-x', '-s', 'be terse', '--endpoint',
    'https://e/x']);
  AssertEquals('model', 'model-x', O.Model);
  AssertEquals('system', 'be terse', O.SystemPrompt);
  AssertEquals('endpoint', 'https://e/x', O.Endpoint);
end;

procedure TCLITest.TestWorkspaceFlag;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions(['-w', '/tmp/project']);
  AssertEquals('workspace short', '/tmp/project', O.Workspace);
  O := ParseCLIOptions(['--workspace=/tmp/other']);
  AssertEquals('workspace long inline', '/tmp/other', O.Workspace);
  O := ParseCLIOptions([]);
  AssertEquals('workspace default empty', '', O.Workspace);
end;

procedure TCLITest.TestSessionFlag;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions(['--session', 'abc123']);
  AssertEquals('session', 'abc123', O.Session);
  O := ParseCLIOptions([]);
  AssertEquals('session default empty', '', O.Session);
end;

procedure TCLITest.TestContinueFlag;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions(['-c']);
  AssertTrue('short continue', O.ContinueSession);
  O := ParseCLIOptions(['--continue']);
  AssertTrue('long continue', O.ContinueSession);
  O := ParseCLIOptions([]);
  AssertFalse('default not continue', O.ContinueSession);
end;

procedure TCLITest.TestTailFlag;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions([]);
  AssertEquals('tail unset', -1, O.SessionTail);
  O := ParseCLIOptions(['--tail', '5']);
  AssertEquals('tail 5', 5, O.SessionTail);
  O := ParseCLIOptions(['--tail=0']);
  AssertEquals('tail all', 0, O.SessionTail);
  AssertTrue('negative raises', Raises(['--tail', '-1']));
end;

procedure TCLITest.TestAttachFlag;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions(['--attach', 'abc123']);
  AssertEquals('attach mode', Ord(cmAttach), Ord(O.Mode));
  AssertEquals('session id', 'abc123', O.AttachSession);
  AssertFalse('observer by default', O.AttachDrive);
end;

procedure TCLITest.TestDriveFlag;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions(['--attach=abc123', '--drive']);
  AssertEquals('attach mode', Ord(cmAttach), Ord(O.Mode));
  AssertEquals('session id', 'abc123', O.AttachSession);
  AssertTrue('driver', O.AttachDrive);
  AssertTrue('positional after attach raises',
    Raises(['--attach', 'abc123', 'hi']));
end;

procedure TCLITest.TestListSessionsSubcommand;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions(['sessions']);
  AssertEquals('list mode', Ord(cmListSessions), Ord(O.Mode));
  AssertEquals('no prompt', '', O.Prompt);
  AssertTrue('sessions with prompt raises', Raises(['sessions', 'hello']));
end;

procedure TCLITest.TestLongFlagsWithEquals;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions(['--model=x', '--system=y', '--endpoint=z',
    '--prompt=hi']);
  AssertEquals('model', 'x', O.Model);
  AssertEquals('system', 'y', O.SystemPrompt);
  AssertEquals('endpoint', 'z', O.Endpoint);
  AssertEquals('prompt', 'hi', O.Prompt);
end;

procedure TCLITest.TestHelpFlag;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions(['-h']);
  AssertTrue('help', O.Help);
end;

procedure TCLITest.TestSkipApprovalsRequiresLiteralYes;
var
  O: TCLIOptions;
begin
  { THE SAFETY PROPERTIES. Not a boolean: every near-miss must be an error, not
    a silent enable. An operator cannot turn approvals off with `=true`, `=1`,
    `=YES`, `=y`, or a bare flag - they type the word that means consent. }
  AssertTrue('bare flag is an error', Raises(['--dangerously-skip-approvals']));
  AssertTrue('=true is an error', Raises(['--dangerously-skip-approvals=true']));
  AssertTrue('=1 is an error', Raises(['--dangerously-skip-approvals=1']));
  AssertTrue('=YES is an error (case matters)', Raises(['--dangerously-skip-approvals=YES']));
  AssertTrue('=y is an error', Raises(['--dangerously-skip-approvals=y']));
  { And nothing above silently enabled it. }
  O := ParseCLIOptions([]);
  AssertFalse('off by default', O.SkipApprovals);
end;

procedure TCLITest.TestSkipApprovalsAcceptsLiteralYes;
var
  O: TCLIOptions;
begin
  O := ParseCLIOptions(['--dangerously-skip-approvals=yes']);
  AssertTrue('the literal yes enables it', O.SkipApprovals);
end;

procedure TCLITest.TestUnknownOptionRaises;
begin
  AssertTrue('unknown', Raises(['--bogus']));
end;

procedure TCLITest.TestMissingValueRaises;
begin
  AssertTrue('missing value', Raises(['-p']));
end;

initialization
  RegisterTest(TCLITest);
end.
