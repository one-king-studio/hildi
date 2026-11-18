# Component Specification: Tool Call Budget v1

**Related Feature:** [FEATURE.md](FEATURE.md)

## Purpose

Make the turn's tool-call budget count the thing it is a budget *of* — **tool
calls**, not tool rounds — and turn the absolute ceiling into a **threshold the
model crosses** instead of a wall it hits without warning. A threshold that
opens before it closes gives the model one batch to conclude in, which is the
outcome the ceiling exists to produce; a wall produces a failed turn instead.

One component, `HildiAgent.pas`, plus the tests in `TestAgent.pas`.

## Problem

`Rounds` counts assistant tool rounds, while `ToolSoftNotice` tells the model
*"`%d` tool calls have been made this turn"*. One round can fan out to many
parallel calls, so the number the model is given is false in the only channel
whose job is to let it correct itself. The budget also under-counts fan-out
(the default soft limit of 30 admits hundreds of calls).

Separately, `HardToolLimit` currently has two behaviours at one value: the round
whose start reaches it is **intercepted** (its calls never run), and the round
after it ends the turn. A model that was one call short of finishing therefore
gets a failed turn rather than a result.

## Counting

- The budget counts **calls**: every `TChatToolCall` in every round of the turn,
  summed — `Inc(ToolCalls, Length(ChatResult.Message.ToolCalls))` at the start
  of the round, before any decision, so the count is true whichever decision
  follows. A round that is NOT run still counts, because the model made it.
- **Every notice names the call count.** The advisory format stays as it is
  (it is the true count now that `ARound` is a call count, so no message text
  changes and no test that greps for a notice breaks).
- A notice is delivered **once per round**, and only with a round that runs —
  consistent with "advisories live in the loop and are not persisted".

## The three phases

Let `S` = `SoftToolLimit`, `C` = `HardToolLimit`, `n` = calls made *before* the
current round, `k` = calls in the current round.

| Phase | Condition | The round | What the model gets |
| --- | --- | --- | --- |
| **Advisory** | `n >= S` and `k = 0` (`(n - S) mod ToolNoticeStep = 0`) | runs | the advisory beside the last tool result |
| **Threshold** | `n < C` and `n + k >= C` | **runs** | `ToolHardNotice` beside the last tool result |
| **Blocked** | `n >= C` | **does not run** | paired notice results (`ok = false`), turn fails `leLoop` |

1. **Crossing the threshold does not block the batch.** The calls run; the
   notice rides the response the model actually reads (the last tool result),
   so it sees "finish now" *with* the evidence it just fetched.
2. **The grace is one batch, not one call.** The gate is the round's *start*.
   A single batch that jumps from just under the ceiling to far over it still
   runs whole — a batch is never broken part-way, so a call and its result stay
   paired.
3. **Blocking happens on the next round**, i.e. the first round that *starts*
   at or past the ceiling: no handler runs, every call still gets a paired
   `crTool` result carrying the notice, and the turn fails with `leLoop`
   (`'tool call loop'`).
4. **A round that is superseded does not count against the turn.** When a queued
   prompt pre-empts the round, its calls were neither run nor answered, so its
   count is given back. Cancellation ends the turn regardless.
5. **Truncated rounds are unchanged.** Their calls are always intercepted (they
   cannot be continued), and the intercept notice wins over the threshold notice.

## Interactions

- **Queued prompts** keep their existing precedence: the queued prompt is
  injected and the round's calls are dropped, so the model reconsiders with the
  new context. With one difference — queued injection is no longer gated on the
  hard limit, because the hard limit no longer blocks anything by itself. The
  existing behaviour at `Rounds = HardToolLimit` (where the gate used to fall
  through to the intercept) is preserved.
- **Truncation notices** (`TruncatedToolNotice`) take precedence over both budget
  notices: a cut-off call is answered as cut off, which is the actionable fact.
- **Persistence** is untouched: advisories and threshold notices ride the
  request tail (`<advisory>`) exactly as they do today and are never stored;
  blocked calls persist their paired `crTool` error result, as every intercepted
  call already does.

## Contracts

No new public type. The mode is an implementation detail of `TAgentLoop.DoSend`:

```pascal
{ Per turn: the call count, and an index into the last round's results (so a
  notice can ride the last one). }
var
  ToolCalls, ResultsSoFar, FirstNewResult: Integer;
  BudgetMode: (bmNone, bmThreshold, bmBlock);
```

The names keep their meaning (`SoftToolLimit` = nudge at, `HardToolLimit` =
ceiling); only the unit changes, so no config, wire, or session field moves. The
constants' comments (`DefaultSoftToolLimit`, `DefaultHardToolLimit`) must say
*calls*, since a reader who assumes rounds reintroduces the bug.

## Testing strategy

- **Counting**: a batch of two calls counts as two — the notice names the call
  count, not 1.
- **Threshold**: a batch that crosses `C` **runs** (its handler is observed) and
  the ceiling notice is delivered beside the last result in it.
- **Grace is per batch**: crossing by more than one call in a single batch still
  runs.
- **Blocked**: the next round does not run, gets a paired `ok = false` result,
  and the turn fails `leLoop`.
- **Advisory** still runs the call and is still loop-only (never stored).
- **Superseded rounds** give their count back: a queued prompt pre-empting a
  round does not spend the budget.
- The existing three limit tests must still pass, with `TestHardLimitLocksDownTheCall`
  asserting the new order (runs at the ceiling, blocked after it).

## Out of scope

- Dropping the ceiling, or bounding by wall-clock/progress instead of count.
- Tool-signature doom-loop detection (`Doom_Loop_Detection`'s cheap sibling);
  it fires on a different signal and is a separate card.
- Naming the true count in the *blocked* notice, which keeps its current text.
