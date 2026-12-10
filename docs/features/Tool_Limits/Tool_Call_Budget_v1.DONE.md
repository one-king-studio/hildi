# Implementation Record: Tool Call Budget v1

**Status:** Done. `make check` green (146 suites, both passes, both isolation
checks).

## What shipped

`src/domain/HildiAgent.pas`, `TAgentLoop.DoSend`:

- The budget is counted in **calls**: `BatchCalls := Length(ToolCalls)`,
  `PriorCalls := ToolCalls`, `Inc(ToolCalls, BatchCalls)` at the top of the tool
  round, before any decision. `Rounds` is gone; no separate round counter was
  needed (the queued-prompt supersede is the only place a round was referenced,
  and it now uses `FPromptQueue.Pending` alone).
- The gate is the **round's start**: `PriorCalls >= HardToolLimit` blocks. The
  batch that crosses the ceiling in the middle of a round has already been
  judged, so it runs.
- The ceiling notice (`ToolHardNotice`) now takes the call count and the ceiling
  (`'tool call limit reached (%d of %d)'`) and rides the last result of the
  crossing batch, exactly as the soft nudge rides the last result.
- `ToolSoftNotice` keeps its wording; only the variable it formats changed from a
  round number to a true call count.
- Queued-prompt injection is no longer gated on the hard limit (the ceiling no
  longer blocks by itself), and a superseded round **gives its calls back**:
  those calls were neither run nor answered.
- `TAgentConfig`'s field comment now says *calls*, and the two constant comments
  say the same. No field was renamed, so no config, wire, or session code moved.

## Tests (`tests/TestAgent.pas`)

Replaced `TestHardLimitLocksDownTheCall` with five:

| Test | Pins |
| --- | --- |
| `TestCeilingRunsTheBatchAndWarns` | the crossing batch runs; the notice is in the next request |
| `TestCeilingNoticeNamesTheCallCount` | 1 + 2 calls reads as **3**, which only a call count gives |
| `TestCeilingGraceCoversAnOvershootBatch` | the grace is one batch: 0 → 4 against a ceiling of 2 still runs whole |
| `TestTheRoundAfterTheCeilingIsBlocked` | the next round does not run, gets a paired `ok = false` result, `leLoop` |
| `TestASupersededRoundCostsNoBudget` | a pre-empted round's calls are given back: the post-injection call runs |

`TestSoftLimitRunsAndNudges` and `TestToolCallLoopAbortsAtTheHardLimit` pass
unchanged.

## Drive-by: five uninitialised `TLLMConfig` locals

The leak gate failed on **pristine HEAD** too, with
`TestTextDeltasAreForwarded: Floating point underflow` at
`LLMClient.pas:1107` — `if AConfig.Temperature.Set_ then`. FPC does not
zero-initialise locals, so a garbage `Set_ = True` with a garbage `Value` put
`1e300-odd` into the request body and the FPU traps it under `-gl`/heaptrc. Five
`BuildLoop*` helpers in `tests/TestAgent.pas` set fields without
`Cfg := Default(TLLMConfig)`; they now do, and the failure is gone. Same class of
bug `TestLLM.MakeClient` documents in a comment, so it has now bitten three
times.

## Deliberately not done

- A count in the *blocked* notice (`ToolLoopNotice`): its text is unchanged, so
  the existing assertion in `TestToolCallLoopAbortsAtTheHardLimit` still holds.
  The detail string carries the count instead.
- Doom-loop detection by tool signature (`Doom_Loop_Detection`'s cheap sibling).
  Separate card, different signal.
- `Continuations` being per turn rather than per response, and `Retry-After`.
  Found while reading, unrelated to the budget; recorded for their own change.
