# Component Specification: Batched Approval Dialogs v1

**Related Feature:** [FEATURE.md](FEATURE.md), [Approval_Dialog_Scenarios.md](Approval_Dialog_Scenarios.md)

## Purpose

One command can raise several approvals — a `grep` that reads three files, a
`cd` outside plus the command, a redirect plus an operand. Today each ask is a
separate modal: the window closes, re-opens, re-sizes, re-lays-out, and the
operator's eye has to re-find the option list every time.

This makes **one stable dialog per command**. The operator answers a sequence
inside a frame that does not move.

## Semantics (decided)

- **Deny denies the whole command.** One refusal ends it. The remaining asks are
  not shown, and the tool call is refused.
- **Approve steps to the next ask** until every ask for the command is answered.
- **An earlier answer still suppresses a later ask.** Answering "always in
  `src/`" on the first file means the second file is never asked about. This is
  why the service cannot simply hand the whole batch to the UI once: the batch
  that REMAINS shrinks as answers arrive.

## Design

### Batch identity

`TApprovalService.Resolve` is the only place that knows a set of asks belong to
one command. It stamps every ask it prompts for with a **batch id** — a value
unique to that `Resolve` call.

```pascal
TApprovalAsk = record
  ...
  { Asks that belong to one command share a batch id. The UI uses it to keep ONE
    dialog open while the batch is being answered, instead of closing and
    re-opening for each ask. 0 = not part of a batch (a hand-built ask). }
  BatchId: Int64;
end;
```

The id is not persisted and not part of any rule; it is presentation only.

### The dialog stays open

```
ask 1 arrives (batch B)  ->  open the dialog, show ask 1
operator approves        ->  keep the dialog OPEN, show "preparing the next…"
ask 2 arrives (batch B)  ->  swap the content, same window, same position
operator approves        ->  keep open
... no further ask       ->  close
```

Three rules keep this from becoming a timing hack:

- **Deny closes immediately.** A refusal ends the command; there is no next step,
  so the dialog closes in the same frame as the refusal.
- **The last ask closes on the batch's end.** The loop knows it is done when
  `Resolve` returns, so the service emits a batch-complete signal rather than the
  UI guessing from a timeout.
- **A different batch id closes the old dialog first.** Parallel tool calls can
  interleave batches; a mismatch means the previous command finished or was
  denied, so the modal is replaced normally.

### Where the signal comes from

The service already has the loop. It emits two UI-facing events, carried the same
way `teApprovalAsk` is:

| Event | Meaning |
| --- | --- |
| `teApprovalBatchDone` | no more asks will be prompted for this batch id |

The app closes the remaining dialog on that event, and on a batch-id mismatch.
An error or cancellation ends the batch too, so `Resolve` emits it on every exit
path.

## Requirements

- [ ] Every ask prompted inside one `Resolve` call shares a batch id.
- [ ] Deny refuses the whole command: later asks are neither prompted nor shown.
- [ ] Approve advances to the next ask, and an answer that covers a later ask
      suppresses it (unchanged).
- [ ] With one batch, the dialog is opened once and closed once.
- [ ] A batch id of 0 (a hand-built ask) behaves exactly as today: open, answer,
      close.
- [ ] An error, timeout or cancellation inside a batch still closes the dialog.

## Testing strategy

- **Domain (testable without a UI):** two asks in one `Resolve` share a batch id;
  asks from two calls differ; a deny on the first leaves the second unprompted.
- **Suppression still holds:** grant `dir` on ask 1 and assert ask 2 never
  prompts — the property that forbids pre-collecting the batch.
- **App:** a fake presenter records open/close counts; one two-ask batch must
  produce exactly one open and one close.

## Out of scope

- Visual design of the "next" state. It should read as the same dialog; how is a
  UI concern.
- Batching across *tool calls*. One command is the unit; two tool calls are two
  commands and two dialogs.
- Rewriting the modal's rendering. The content swaps; the frame does not.

## Open questions

1. **Should the dialog show "1 of 3"?** It would tell the operator a sequence is
   coming, at the cost of implying a count that may shrink as answers suppress
   later asks. Leaning to no.
2. **What does the frame show between asks?** A short-lived state, but visible if
   the next ask is slow to arrive. Suggests keeping the previous ask's content
   greying out rather than blanking.
