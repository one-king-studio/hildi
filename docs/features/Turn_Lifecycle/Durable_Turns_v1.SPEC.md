# Component Specification: Durable Turns v1

**Related Feature:** [FEATURE.md](FEATURE.md)

## Purpose

Make the turn durable **at response boundaries** instead of at turn end, so that:

- a client can render from the database alone (`messages` + the turn's status),
- cancelling discards only the response in flight, never the whole turn,
- a queued message closes the current turn instead of waiting for a tool round.

One component, `HildiAgent`'s `DoSend`, plus the app's cancel handling.

**Explicitly not in scope:** streamed chunk persistence, undo/redo, incremental
message rows. A long reasoning response that is cancelled is **discarded
whole** — that is the operator's stated preference, not a limitation.

## Problem

The loop holds an entire turn's response in memory (`TPendingResponse`) and
persists nothing until a proper stop. Two consequences follow, and they share
one cause:

1. **Cancel wipes the turn.** With no durable state since the turn opened,
   cancel's only available action is `FStore.DropTurnMessages(TurnId)` — rolling
   back to *before the turn*, including responses that were already complete and
   paid for.
2. **There is no durable floor for a reader.** A client cannot render anything
   until the turn ends, so a long turn is invisible on disk until it finishes.

The existing `Committed` flag, `FLastTurnDropped`, `teError.Dropped`,
`RollBackEarlyCancel` and `RollBackPendingResponse` all exist to manage this
buffer. They are the cost of it.

## Decision

### The definition of a persistable turn

**A turn becomes live — and is persisted — as soon as EITHER of these exists:**

- **(a)** an assistant message (a committed response, continuation-merged, or a
  `tool_calls` message), **or**
- **(b)** a tool call together with its results.

**Before either, the turn is not a turn.** It exists only in memory, so a cancel
discards it entirely: no turn row, no user message, nothing a reader could see.
The prompt goes back to the composer.

This is not a new mechanism — it is what `Committed` already tracks. The flag
flips precisely where condition (a) first becomes true (`HildiAgent.pas`, after
`CommitResponse`). The change is to name it for what it means (`Persistable`)
and to make the cancel path obey it: **persistable turns are never dropped;
non-persistable turns leave no trace.** The current code does the opposite of the
first half — it calls `DropTurnMessages` whenever `not Committed`, which is right
— but keeps the turn row around, so a cancelled no-op turn is still visible.

Consequence worth stating plainly: a long reasoning response the operator cancels
is discarded **whole**, and if it was the only thing in the turn, the turn leaves
no record at all. That is the operator's stated preference.

### The unit within a turn

**The unit of durability is the response, not the turn.**

A *response* is everything produced for one assistant turn of the conversation,
however many provider requests it takes: a `frLength` continuation appends to it
until a proper stop, and the result is persisted as **one** assistant message.
That rule is unchanged from `Response_Continuation_v1`.

What changes is *when* that message is persisted: at the end of **each response**,
not at the end of the turn.

## Requirements

### Persistence

- [ ] When a response reaches a terminal state for **this request cycle** —
      `stop`, `tool_calls`, an error, or a cancel — the response accumulated so
      far is persisted as one assistant message (plus its reasoning), and any
      turn-level flush is not required for it to be visible.
- [ ] A `frLength` continuation still merges into **one** message: the pending
      content from earlier requests in the same response is not written
      separately. A response spanning N continuation requests yields exactly one
      assistant row.
- [ ] A response that is cancelled **in flight** is discarded entirely: no
      assistant row, no reasoning row. Partial text the operator watched stream
      past is not persisted (recorded as deliberate, not a defect).
- [ ] Messages persisted by earlier, completed responses in the same turn are
      **never** removed by a later cancel. `DropTurnMessages` is not called on a
      turn that has any persisted response.

### The ledger stays provider-valid

- [ ] An assistant message that carries `tool_calls` is always followed by one
      `crTool` result per call before the turn closes. If the turn is cancelled
      after such a message is persisted but before its results exist, the loop
      appends a paired `cancelled` result for each unanswered call.
- [ ] No request is ever built from a history that leaves a `tool_calls` message
      unanswered (a provider rejects that with 400, which would wedge the
      session).

### Cancel

- [ ] Cancel is honoured at every request boundary, and between tool calls
      within a batch.
- [ ] A cancel during a running tool call is **graceful**: the tool is asked to
   `Cancel`, its existing grace period applies (`TerminateGraceMs`), and the
   turn closes once it returns. Instant is not required; bounded is.
- [ ] The closing status is `tsCancelled`; the error block is not persisted (a
      user interrupt is not an error), matching current behaviour.
- [ ] Everything persisted before the cancel point remains, and the next request
      is built from it.

### Queue

- [ ] A queued message **closes the current turn** and opens a new one carrying
      the queued text, rather than being injected mid-turn.
- [ ] The boundary is a **request boundary**: the queue is checked before the
      next request, not only when a response happens to stop.
- [ ] A tool batch in flight completes (or is cancelled) before the turn closes.
      A batch is never broken part-way.
- [ ] Turn status distinguishes a turn closed this way from one that completed
      naturally, so the UI can decide how to present it later.

### Deletions (the point of the refactor)

- [ ] `Committed` no longer gates whether a cancel may flush.
- [ ] `DropTurnMessages` is not called from the loop's cancel paths.
- [ ] `teError.Dropped` and the app's `RollBackEarlyCancel` lose their reason to
      exist once cancel no longer wipes the prompt.
- [ ] `RollBackPendingResponse` is removed or reduced: the loop no longer holds
      a response it might throw away, because it writes each one out.

## Contracts

No new public type is required to express the boundary, and **no new status is
needed**.

An earlier draft proposed `tsSuperseded` for a turn closed by a queued message.
It is dropped: the existing `TTurnStatus = (tsRunning, tsCompleted, tsFailed,
tsCancelled, tsUndone)` (`HildiSession.pas:43`) covers it.

- A queued message closes a live turn exactly as a stop does — `tsCompleted`,
  with its work intact. The UI's gates on `tsCompleted` (the turn divider, the
  changes summary, `/undo` selectability) are all *correct* for such a turn.
- A `tsSuperseded` value would either be treated as "not completed" and lose
  those, or have to be added to every `= tsCompleted` test — i.e. `tsCompleted`
  under another name.
- A turn superseded **before** it became live produces no row at all, per the
  persistable-turn rule, so there is nothing to mark.

That which actually differs — a different prompt arriving next — is already
visible in the message sequence.

The persisted shape is unchanged: `sessions -> turns -> messages`, with a turn's
`status` the only thing a reader needs beyond its messages. **A client polls
`messages` for the session and the current turn's `status`; it does not need an
event stream to render correctly** — that is the durability property this
specification buys.

## Testing strategy

- A response truncated twice then stopped yields **one** assistant row, not
  three (`TestContinuationCommitsOneMessage` extends to the per-response write).
- A completed response is on disk **before** the turn ends.
- Cancel after one completed response, during a second: the first survives, the
  second leaves no row, and the turn is `tsCancelled`.
- Cancel mid-batch after an assistant-with-tool-calls is persisted: paired
  `cancelled` results are written, and a follow-up request succeeds (the
  anti-400 test).
- A queued message closes the turn as `tsCompleted` and opens a new one whose
  first request contains the queued text.
- `DropTurnMessages` is never called from a cancel path (assert via a recording
  store).

## Out of scope

- Undo/redo (`/undo`, `/redo`, `/revert`) — tabled by the operator.
- Streamed/partial message persistence.
- The live UI's presentation of a turn boundary that is now more frequent;
  deferred deliberately, to be handled once the loop behaviour is settled.
- Interrupting a tool call faster than `TerminateGraceMs`.

## Open questions

1. **A cancellation before the turn is live.** Settled by the persistable-turn
   definition: no assistant row and no tool call+results means no turn at all, so
   the row is removed along with its messages. There is nothing for a reader to
   see and nothing to mark.
2. **Does a cancelled in-flight response cost the operator anything?** The tokens
   were billed; the text is discarded. Accepted, but recorded so it is a decision
   rather than an accident.
3. **Should a cancelled live turn keep `tsCancelled` or report `tsCompleted`?**
   The spec keeps `tsCancelled` so a reader can tell an interrupted turn from one
   that ran to a stop, and so the UI keeps drawing no turn divider for it.
