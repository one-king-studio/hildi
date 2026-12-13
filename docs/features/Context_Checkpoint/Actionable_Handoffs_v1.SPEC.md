# Component Specification: Actionable Handoffs v1

**Related Feature:** [FEATURE.md](FEATURE.md)

## Purpose

A checkpoint handoff exists so the next agent can **start work**, not read a
brief. Today it fails at that: it is verbose, it leads with the project's
objectives, and it leaves the next agent to discover by probing what the previous
one already knew.

Two components: `CheckpointInstruction` (the prompt that generates the document,
in `HildiHarnessSession`) and `HandoffInstructions` (`HildiHandoff`, what the
next agent is told to do with it).

## The failure being fixed

Observed: after a handoff, the next agent still spends several tool calls
regrounding — grepping for a function, reading a file to find a line, checking
whether work was committed. Every one of those was already known to the agent
that wrote the handoff.

Three causes:

1. **Order.** The document opens with Objective and Decisions. The reader needs
   the next action first; the rationale can follow, and mostly belongs in the
   code and docs anyway.
2. **No obligation to record specifics.** "Grounding" asks for files to read, not
   for the line, the function, or the command. A path alone still costs a call.
3. **No length discipline.** "Be concise but complete" is not a bound. The result
   is a document that restates context the reader can obtain in one `make check`
   or one `git log`.

## The rule

**If the author needed a tool call to establish a fact, the handoff must state
it.** A handoff that requires the reader to repeat the author's exploration has
not transferred anything.

## Requirements

### The document

- [ ] It opens with **Start here**: the concrete next action, naming the file and
      where in it. Not "continue the refactor" — the command, path, or function.
- [ ] **Where things stand** follows: done, in progress, uncommitted, and the
      branch/commit if it matters.
- [ ] **Grounding** names at most five sources, and for each says what to look
      for in it (`src/domain/HildiApproval.pas:958` — `FindOption` call), not
      merely that it exists.
- [ ] **Watch out** carries only traps that would cost a call or a wrong turn.
- [ ] **Open threads** carries the remaining work, in order.
- [ ] Objective and rationale are **folded in**, not given their own sections:
      one line where the goal is not obvious, and a decision only where the next
      agent might otherwise re-litigate it.
- [ ] A stated length bound: **aim for 300 words, never exceed 600.** Longer is a
      sign the document is restating rather than pointing.

### What the next agent is told

- [ ] It is told to **begin from Start here** rather than to read the documents
      first and form its own view.
- [ ] It is told the handoff is expected to be sufficient to begin; it should
      probe only where the document says it is stale, not to re-verify what it
      states.

Careful: the handoff is still **not authoritative** — a stated fact can be wrong
or stale. The instructions must keep "check before you trust" while removing
"explore before you start". The distinction is *verify when you act on it* versus
*re-derive before acting at all*.

### Not requirements

- Not a machine-parseable schema. Free prose with headings, as today.
- Not a change to the handoff wrapper (`<handoff seq>`), the store, or the
  presentation.

## Testing strategy

- The instruction names the Start-here obligation and the length bound.
- The instruction carries the anti-regrounding rule.
- The handoff instructions tell the reader to begin from Start here while still
  saying the document is not authoritative.
- The existing reply-only clauses survive (the document is the reply, never a
  workspace file — that was a live bug once).

## Open questions

1. **Should `Grounding` allow line numbers?** They go stale the moment the file
   changes. A function or symbol name survives better. Leaning to "name the
   symbol, not the line" — but a line is more actionable when fresh.
