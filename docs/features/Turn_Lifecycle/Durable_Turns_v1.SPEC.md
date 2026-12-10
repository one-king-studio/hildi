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

No new public type is required to express the boundary, but the turn outcome
needs to say why it closed:

```pascal
TTurnStatus = (
  tsCompleted,      // a proper stop
  tsCancelled,      // the operator interrupted
  tsFailed,         // an error ended it
  tsSuperseded      // a queued message closed it; a new turn follows
);
```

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
- A queued message closes the turn as `tsSuperseded` and opens a new one whose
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

1. **A reasoning-only cancellation.** The operator discards the message. Should
   the turn record anything at all (a `tsCancelled` turn with no assistant row),
   so a reader can tell "cancelled" from "never ran"?
2. **`tsSuperseded` vs `tsCompleted`.** Superseding a turn is a normal operator
   action, not a failure. One status or two? This spec assumes two, because the
   UI will likely want to draw them differently later.
3. **Does a cancelled in-flight response cost the operator anything?** The tokens
   were billed; the text is discarded. Accepted, but worth recording so it is a
   decision rather than an accident.
