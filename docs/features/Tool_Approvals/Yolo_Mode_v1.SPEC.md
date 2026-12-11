# Component Specification: YOLO Mode v1

**Related Feature:** [FEATURE.md](FEATURE.md)

## Purpose

Let an operator run with **no approval prompts at all**, deliberately, once, per
process — without weakening the default, and without a shorthand that can be hit
by accident.

One component each in `HildiCLI` (the flag), `HildiApproval` (the mode) and
`HildiHarnessSession` (wiring).

## The safety properties, stated first

These are the requirements that matter. Everything else is plumbing.

1. **No short form.** Only `--dangerously-skip-approvals=yes`. There is no `-y`,
   no `--yolo`, no abbreviation. An operator cannot enable this by muscle memory.
2. **The value is a literal `yes`, not a boolean.** `--dangerously-skip-approvals`
   alone, `=true`, `=1`, `=YES`, `=y` are all **errors**, not silent enables. The
   operator types the word that means consent.
3. **Process-scoped only.** It is a command-line flag, never an environment
   variable and never a stored setting. It cannot be inherited by a subagent
   without being passed, and it cannot persist into the next run.
4. **It never writes an approval rule.** YOLO mode decides `adAllow`; it does not
   fabricate grants, so turning it off restores the previous whitelist exactly.
5. **It says so, loudly, at startup.** A banner, because the operator may have
   left it in a shell script.

## Requirements

### The flag

- [ ] `--dangerously-skip-approvals=yes` enables the mode.
- [ ] Any other value is an `ECLIError` naming the accepted value:
      `--dangerously-skip-approvals requires literally "yes"`.
- [ ] A bare `--dangerously-skip-approvals` is the same error.
- [ ] `--help` lists it last, in its own paragraph, under a heading that says it
      disables a safety mechanism.

### The mode

- [ ] `TApprovalService` gains a bypass: every subject resolves `adAllow`
      without consulting rules, the store, or the prompt.
- [ ] **A deny rule still wins.** An explicit deny is an operator decision
      recorded earlier; bypass skips *asking*, not *refusing*. (Open question 1.)
- [ ] The mode is immutable for the life of the service.
- [ ] No rule is saved, no prompt is called, and the store is never read.

### Reporting

- [ ] The session surfaces the mode so the UI can show it persistently — a run
      with approvals off must not look like a normal run.
- [ ] Startup prints one line naming the mode and that it disables approvals.

## Contracts

```pascal
{ HildiApproval }
TApprovalService.Create(AStore: IApprovalStore; APrompt: TApprovalPrompt;
  const AContext: TApprovalContext; ASkipApprovals: Boolean = False);
```

The default keeps every existing call site behaviourally identical, so this
change cannot silently enable the mode anywhere.

## Testing strategy

- The literal `yes` enables it; `true`, `1`, `YES`, `y`, and a bare flag all
  raise an error naming the accepted value.
- With bypass on, a subject that would prompt resolves `adAllow` and the prompt
  is never called.
- With bypass on, an existing **deny** rule still denies.
- With bypass on, the store is never written.
- With bypass off (the default), every existing approval test is unchanged.

## Out of scope

- A per-tool or per-tier bypass. YOLO is all-or-nothing.
- Persisting the mode.
- Any UI toggle inside the running session — the decision is made at launch.

## Open questions

1. **Does a deny survive YOLO?** The spec says yes: a deny is an explicit earlier
   decision, and "skip asking" is not "ignore refusals". The alternative — YOLO
   means *nothing* blocks — is defensible but makes the safest recorded decision
   the one thing YOLO overrides. Leaning to keep deny winning.
2. **Does the banner go to stderr or stdout?** stderr, so `--once` output stays
   pipeable.
