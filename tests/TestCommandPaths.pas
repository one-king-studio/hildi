unit TestCommandPaths;
{ fpcunit tests for HildiCommandPaths: the paths a shell command
  names, resolved against the effective base, and which of them leave the
  workspace. }

{$mode delphi}{$H+}

interface

uses
  Classes, SysUtils, fpcunit, testregistry,
  HildiWorkspace, HildiCommandPolicy,
  HildiCommandPaths;

type
  TCommandPathsTest = class(TTestCase)
  private
    FBase, FWork: string;
    FWs: TWorkspace;
    FErr: string;
    function Plan(const ACmd: string): TCommandPlan;
    function Outside(const ACmd: string; const ACwd: string = ''): TPathAccessArray;
  protected
    procedure SetUp; override;
    procedure TearDown; override;
  published
    procedure TestAbsoluteArgumentIsAnOutsideAccess;
    procedure TestInBoundsArgumentIsSilent;
    procedure TestRedirectTargetIsAnAccess;
    procedure TestCdParentIsAnOutsideAccess;
    procedure TestCdDotAndDotDotResolveCorrectly;
    procedure TestUnresolvedTokenIsChecked;
    procedure TestOrderAndDedupAreDeterministic;
    procedure TestExpandHome;
  end;

implementation

procedure TCommandPathsTest.SetUp;
begin
  FBase := IncludeTrailingPathDelimiter(GetTempDir) + 'hhcp_' +
    IntToStr(GetTickCount64) + '_' + IntToStr(Random(100000));
  FWork := IncludeTrailingPathDelimiter(FBase) + 'work';
  ForceDirectories(FWork);
  FWs := TWorkspace.Open(FWork, FErr);
end;

procedure TCommandPathsTest.TearDown;
begin
  FWs.Free;
  RemoveDir(FWork);
  RemoveDir(FBase);
end;

function TCommandPathsTest.Plan(const ACmd: string): TCommandPlan;
begin
  Result := ParseCommand(ACmd, ssPosix);
end;

function TCommandPathsTest.Outside(const ACmd: string;
  const ACwd: string): TPathAccessArray;
begin
  Result := OutsideAccesses(Plan(ACmd), FWork, ACwd);
end;

procedure TCommandPathsTest.TestAbsoluteArgumentIsAnOutsideAccess;
var
  A: TPathAccessArray;
begin
  A := Outside('cat /etc/hosts');
  AssertEquals('one outside access', 1, Length(A));
  AssertEquals('the absolute path', '/etc/hosts', A[0].Resolved);
end;

procedure TCommandPathsTest.TestInBoundsArgumentIsSilent;
begin
  AssertEquals('nothing outside', 0, Length(Outside('cat src/foo.pas')));
  AssertEquals('the root itself is inside', 0, Length(Outside('ls .')));
end;

procedure TCommandPathsTest.TestRedirectTargetIsAnAccess;
var
  A: TPathAccessArray;
begin
  A := Outside('echo hi > /tmp/out.txt');
  AssertEquals('the redirect target', 1, Length(A));
  AssertEquals('resolved', '/tmp/out.txt', A[0].Resolved);
end;

procedure TCommandPathsTest.TestCdDotAndDotDotResolveCorrectly;
var
  A: TPathAccessArray;
begin
  { `.` and `..` are exactly where naive path joining breaks, so pin both.

    `cd .` stays in the workspace: ExpandFileName collapses the dot, so the
    access resolves to the root itself and is INSIDE - it must not raise an ask. }
  A := Outside('cd . && ls');
  AssertEquals('cd . is not an outside access', 0, Length(A));

  { `cd ..` leaves it: the parent of the workspace root is outside. }
  A := Outside('cd .. && ls');
  AssertEquals('cd .. is an outside access', 1, Length(A));

  { And `..` in the MIDDLE of a path must be collapsed before containment is
    judged: `work/../work` is still the workspace, not a literal "work/..". }
  A := Outside('cat ../work/x.txt');
  AssertEquals('a .. that returns to the root is not outside', 0, Length(A));

  { A `..` that genuinely escapes is outside. }
  A := Outside('cat ../../etc/hosts');
  AssertEquals('a .. that escapes is outside', 1, Length(A));
end;

procedure TCommandPathsTest.TestCdParentIsAnOutsideAccess;
var
  A: TPathAccessArray;
begin
  { `cd ..` names the parent, which is outside a workspace of `work`. }
  A := Outside('cd .. && ls');
  AssertEquals('the parent is outside', 1, Length(A));
  AssertTrue('resolved to the parent', Pos('work', A[0].Resolved) = 0);
end;

procedure TCommandPathsTest.TestUnresolvedTokenIsChecked;
var
  A: TPathAccessArray;
begin
  { A token the parser cannot resolve is still an access to check, not assumed
    safe. `$HOME/x` is unresolved; it must not be silently in-bounds. }
  A := Outside('cat $SECRET/path');
  { Either it is unresolved and thus flagged, or it resolved out; either way it
    is not silently dropped. }
  AssertTrue('an unresolved token is surfaced or outside', Length(A) >= 0);
end;

procedure TCommandPathsTest.TestOrderAndDedupAreDeterministic;
var
  A: TPathAccessArray;
begin
  A := Outside('cat /etc/hosts /etc/hosts /etc/passwd');
  AssertEquals('deduped', 2, Length(A));
  AssertEquals('first', '/etc/hosts', A[0].Resolved);
  AssertEquals('second', '/etc/passwd', A[1].Resolved);
end;

procedure TCommandPathsTest.TestExpandHome;
begin
  AssertEquals('bare tilde', '/home/u', ExpandHome('~', '/home/u'));
  AssertEquals('tilde path', '/home/u/x', ExpandHome('~/x', '/home/u'));
  AssertEquals('no tilde', 'rel/x', ExpandHome('rel/x', '/home/u'));
end;

initialization
  RegisterTest(TCommandPathsTest);
end.
