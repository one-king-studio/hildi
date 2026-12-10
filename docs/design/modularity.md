# Modularity: where the code stands, and what to do about it

**Status:** Live. Measured at `8eb2ebf`, 2026-12-01.
**Audience:** anyone about to add a feature to `src/`, and anyone deciding what to
build next.

This is a critique with numbers, not a wish list. Every figure below was counted
from the tree at the commit above; the method is in
[How to re-measure](#how-to-re-measure) so the next reader can check whether the
trend is still true rather than trusting a stale paragraph.

The short version: **the modularization strategy already works — it was applied
to six modules and then stopped.** The cost of stopping is concentrated in two
files.

---

## 1. What the numbers say

### The extracted modules are genuinely isolated

| Module | Units | Lines | Units reaching app/store/agent |
| --- | --- | --- | --- |
| `tui/core` | 13 | 3,811 | **0** |
| `llm` | 5 | 2,777 | **0** |
| `async` | 11 | 9,102 | **0** |
| `markdown` | 5 | 3,936 | **0** |
| `shell` | 8 | 3,793 | **0** |
| `changes` | 5 | 1,893 | **0** |

Six modules, **eight isolation gates**, zero leakage. That is not a claim in a
document — `make check` builds a standalone binary against each module with
nothing else on the search path, and the gate fails if the module reaches for
anything it should not. This is a stronger guarantee than a lint rule or a
convention.

The pattern works. The problem is that it stops here.

### The domain logic is flat and concentrated

| | |
| --- | --- |
| Units in `src/` root | **97** |
| Lines in `src/` root | **65,460** (65% of the tree) |
| Units in subdirectories | 72 |
| Lines in subdirectories | 35,648 |

The subdirectories hold the *libraries*. The application — every feature domain
that makes this a harness rather than a toolkit — sits flat in the root.

### Two files hold a tenth of the tree

| Unit | Lines | Why it matters |
| --- | --- | --- |
| `HildiStore.pas` | **5,333** | 26 units depend on it; every schema change touches it |
| `HildiHarnessApp.pas` | **5,258** | the most-changed file in the repo |

Together: 10,591 lines, 10.5% of all source, and both are un-modularized.

---

## 2. The dominant problem: `HildiHarnessApp` is a god object

Measured at `8eb2ebf`:

| Property | Value |
| --- | --- |
| Lines | 5,258 |
| Public methods | 148 |
| Units in its `uses` clause | 54 |
| Times changed in the last 300 source commits | **52** (more than any other file) |
| Modal fields | 14 |
| Separate close-flag protocols | 9 |

It is a god object not because it is badly written but because it is **nine
features in one type**. Each domain arrived as a `Show*` + `Sync*` + `Close*`
triple spliced into the same class:

```
SyncCommands  SyncSkillModal  SyncMcpModal  SyncAgentModal  SyncProviderModal
SyncSessionsModal  SyncDiff  SyncHistory  SyncBusy
```

Every one of those nine is a modal or pane that the app owns, reconciles on each
frame, and closes with its own deferred flag. The app is doing the job a host
should do — but it is doing it nine times, inline.

### The evidence that this is the bottleneck

The most recent contribution to this problem was the MCP modal (commit
`a973337`), and it was **the fourth copy of the pattern**. The diagnosis needed
no outside context to reach: grep `FClose` in `HildiHarnessApp.pas` and the same
three-part ritual — typed field, deferred-close flag, `Sync*` method — appears
nine times. The fourth copy was written anyway, because the app has no seam to
plug into.

That is the signature of a missing abstraction: not that people are careless,
but that the right thing has nowhere to go.

### The shape of the fix

Fourteen typed fields and nine close flags are **one `TModalHost`**: it owns the
one open modal, its deferred close, and the plane push/pop. A dialog then becomes
independently testable, because the *host* owns the lifecycle rather than the
5,258-line class.

This deletes a repeated protocol, not a domain — which is why it is the first
recommendation. It shrinks the god object without touching feature logic, so it
cannot break a feature.

---

## 3. The second problem: `HildiStore` is one class for nine tables

- **5,333 lines**, two classes in the file (`TSqliteStore`, `TStmt`)
- **26 units** depend on it
- **24 migrations** in one list, in one file
- Sessions, turns, changes, board, tasks, MCP servers, providers, agents and
  request provenance all live behind one type

It is cohesive in the weak sense — it is all persistence — but it is nine
concerns sharing a namespace. Any schema change opens the same 5,333-line file,
and the migration list is a shared mutable resource that two lanes have already
collided on twice (see the v21/v22 duplicate-version incident recorded in the
`mcp label, description and auth` migration's comment).

**Do this last.** Twenty-six dependents means the mechanical risk is the highest
of any item here, and the payoff is the smallest per unit of risk.

---

## 4. The tests mirror the god object

| | |
| --- | --- |
| Test units | 138 |
| Test lines | 68,918 |
| Test-to-source ratio | **0.68** — healthy |
| Largest test file | `TestHarnessApp.pas`, **4,399 lines** |

The ratio is good, so this is not a coverage problem. It is a **shape** problem:
`TestHarnessApp.pas` is 4,399 lines because the app is the only thing that exists
at that level. There is no smaller unit to test.

Watch what happens when a domain does get extracted: `shell`, `llm` and `async`
each have focused suites that run in milliseconds with no app, no store, no TUI.
That is the payoff, and it is already proven in this tree.

---

## 5. What is good, and must not be broken

Said plainly because a critique that only lists faults invites a rewrite, and a
rewrite is the wrong move here.

1. **The layering direction is respected.** `HildiAgent` imports zero `TUI`
   units. `HildiStore` imports no `TUI`. The vertical seam between the
   agent/store world and the presentation world is real, and it is what makes the
   six extractions possible at all.
2. **The isolation-gate pattern is the best idea in this codebase.** A standalone
   binary that compiles against one module with nothing else on the path is a
   far stronger guarantee than a rule in a document. Extend it; do not weaken it.
3. **Spec-driven docs are current.** `FEATURES.md` tracks verified status per
   feature, and it is honest about what is not built.
4. **Test volume is adequate.** The problem is distribution, not amount.

---

## 6. The uncomfortable part

The reason the tree feels sloppy is not that we lack a plan. It is that **there
is a good plan and it keeps not being followed.**

The record:

- The missing modal host was visible in the code for three dialogs before the
  fourth was written (`a973337`): grep `FClose` in `HildiHarnessApp.pas`.
- `docs/guidelines/tui-rendering.md` documents the composite-forwarding rule, and
  `tests/TestTUIForwarding.pas` names the four composites that each missed a
  method — every one found by an operator in a terminal rather than by a test.
- Three form dialogs (`HildiProviderForm`, `HildiAgentForm`, and the MCP add form
  still unbuilt) were hand-rolled with the same container/focus/validation
  scaffolding before the shared `TForm` widgets were built. `HildiProviderForm`
  has since been migrated onto them.

The fix for that is not more documentation — this document is not exempt from
the pattern it describes. It is to make the right thing **the easy thing**: a
host to plug into, a field widget to compose, a gate that fails when the seam is
crossed. Structure that is enforced by `make check` is followed; structure that
is described in prose is not.

---

## 7. The correction: what this document got wrong

The first version of this critique said `HildiHarnessApp` hosts "nine domain
controllers" and the plan was to extract them. **That was wrong**, and the
measurement that disproved it is worth keeping so nobody re-derives it.

The operator's note did the work: *"Spy is a function of the TUI."*

### What the measurement showed

| | Count |
| --- | --- |
| App → `FPanel` calls | **146** |
| App → `FApp` calls | 51 |
| App → `FDriver` calls | 24 |
| App → `Store` calls | **38** (26 distinct methods) |

And the dialog units make **zero** store calls — `HildiProviderDialog`,
`HildiAgentDialog`, `HildiSessionsModal` and `HildiHistoryModal` each count 0.

So the app does two jobs and only one is a problem:

- **TUI** (146 panel calls): panel, stream, compose, palette, paging, layout,
  keyboard routing, **spy**. Large — but a TUI is legitimately large.
- **Domain** (38 store calls across five areas): the actual leak.

### Three specific errors

**1. Spy was miscounted as a domain.** It has no store calls and no domain
rules: `FSpy`, `FSpyId`, cancel arming, `RenderSpyHistory` feeding the panel.
It is display state and it belongs in the app. Counting its 13 fields and
inferring a domain from their number was a mistake — **size is not a domain**.

**2. "God object" was the wrong diagnosis.** The file is large because it is a
TUI, not because responsibilities are tangled. What is actually wrong is
narrower and more precise: **a presentation file names domain types**
(`TProviderRow`, `TAgentRow`, `TStoreError`, `TSessionViewRow`) and calls 26
distinct store methods directly.

That is a **boundary** problem, not a size problem — and a boundary is fixed by
a gate, not by relocating files.

**3. The order was wrong.** The original plan put gates (Step 4) *after* the
extraction (Step 2). A gate is only useful before code moves, never after: once
the code has moved, the thing it would have prevented has already happened.

### What changed as a result

- #40 was rewritten from "extract nine controllers" to "move store access behind
  five small services" — a much smaller, narrower job.
- #42 moved from fourth to **first**, and grew a *ratchet* rather than a
  hard assertion.
- #41 was re-framed from "one directory per feature" to the measured
  **app/ vs domain/** split.
- Spy was removed from the extraction targets entirely.

### The lesson, which is the same one as §6

This document was measured, and it was still wrong — because the *first*
measurement counted the wrong thing (files and fields per prefix) instead of
asking what the code actually does (panel calls vs store calls). A number is not
evidence until it measures the right quantity.

## 8. Execution plan

Ordered by leverage — relief per unit of risk. Each step ends with `make check`
green and, where it applies, a new isolation gate.

### Step 0 — Do not restructure in bulk

A 5,000-line file split as one commit is unreviewable and conflicts with every
other lane. The tree recently spent a session recovering from a merge of two
lanes; a big-bang refactor would repeat that at larger scale.

**Every step below is one commit. If a step cannot be finished green, revert it
rather than leave it half-done.**

### Step 1 — `TModalHost` (highest leverage, lowest risk)

**Goal:** one class owns the open modal, the deferred close, and the plane.

- Extract the 14 modal fields and 9 close flags into `TModalHost`.
- The host owns: `Open(Widget)`, `RequestClose`, `Sync` (the deferred pop), and
  `Active`.
- Each dialog keeps its own typed accessor, so no callback loses its type.
- Migrate **one** dialog first (the skill modal is the simplest), then the rest.

**Done when:** the app has one close protocol, not nine; `HildiHarnessApp.pas`
is measurably smaller; every existing dialog test still passes unchanged.

**Risk:** low. No feature logic moves.

### Step 2 — Isolation gates first, then the boundary

> **This step reverses the original order, after a measurement.** The plan
> previously said "extract nine domain controllers". That was wrong, and §7
> records why. Read §7 before starting.

**Goal:** enforce the TUI/domain boundary, then move the domain access behind it.

**2a — the gates.** Add in the existing pattern:

- `store-standalone` — `HildiStore.pas` with only sqlite + session types
- `agent-standalone` — `HildiAgent` must never reach the TUI
- `session-standalone` — protocol + runtime without the app
- **a TUI/domain ratchet** — a grep-based `make check` target asserting that
  `HildiHarnessApp` does not *grow* its count of direct store calls and domain
  row-type references. Land it at today's count (38 store calls, 26 distinct
  methods) and only ever lower it.

**2b — the services.** Five small units that own their store access:

| Service | Store methods absorbed |
| --- | --- |
| `HildiProviderService` | Save/List/Delete/Load/SetActive/Secret/Accessors |
| `HildiAgentService` | Save/List/Delete/Load |
| `HildiSessionService` | ListRows/Detach/Pin/Label/Archive/Lineage/Title/Create |
| `HildiHistoryService` | QueryMessagesBefore/QueryActiveMessagesTail/RedoFloor/LatestCheckpoint |
| Skills / MCP | none — no store access, no service |

Dialogs, modals and the `TModalHost` lifecycle **do not move**. They are already
pure views: `HildiProviderDialog`, `HildiAgentDialog`, `HildiSessionsModal` and
`HildiHistoryModal` each make **zero** store calls.

**Done when:** the ratchet is green and has been lowered, and each service is
testable against a store with no app, no panel, no TUI.

**Risk:** medium. Low line-count payoff — this relocates rather than
deduplicates. The win is the boundary.

**Do not** write the ratchet as "zero store calls" on day one. It would fail
immediately and be disabled, which is worse than no gate.

### Step 3 — `src/app/` and `src/domain/`

**After Step 2.** The measurement showed the split that matters is not one
directory per feature, it is **TUI vs domain** — 146 panel calls against 38
store calls.

| Group | Contents | Target |
| --- | --- | --- |
| Application / TUI | `HildiHarness*`, `Hildi*Modal`, `Hildi*Form`, `Hildi*Dialog`, `HildiChat*`, `HildiCompose`, `HildiDashboard*` | `src/app/` |
| Domain | `HildiStore`, `HildiSession*`, `HildiAgent`, `HildiSkills*`, `HildiMCP*`, `HildiBoard*`, `HildiTasks*`, `HildiProvider*` | `src/domain/` |
| Already split | `shell/`, `llm/`, `markdown/`, `async/`, `changes/`, `tui/`, `fileignore/` | unchanged |

**This is a `git mv` plus `uses` path work — no logic changes.** Doing it before
Step 2 would give a boundary-shaped tree with nothing enforcing it.

**Risk:** low mechanically, high for merge conflicts. Coordinate first.

### Step 4 — (absorbed into Step 2)

The original Step 4 was "isolation gates for the domain modules"; it is now 2a,
because a gate is only useful before the code moves, not after.

### Step 5 — Split `HildiStore` by table group

**Last, deliberately.** 26 dependents and a shared migration list make this the
highest-risk item, and the payoff per unit of risk is the smallest.

Split behind the existing facade so callers do not change: sessions/turns,
changes, board/tasks, mcp/providers/agents. Each group gets its own migration
segment.

**Risk:** high. Do not start it while another lane has schema work in flight.

---

## How to re-measure

```bash
# size and concentration
find src -name '*.pas' -exec wc -l {} + | sort -rn | head -20
find src -maxdepth 1 -name '*.pas' | wc -l          # flat root units
find src -maxdepth 1 -name '*.pas' -exec cat {} + | wc -l

# the god object
wc -l src/app/HildiHarnessApp.pas
sed -n '/^uses/,/;/p' src/app/HildiHarnessApp.pas | tr ',' '\n' | grep -cE '^\s*[A-Z]'
grep -cE '^    (procedure|function) ' src/app/HildiHarnessApp.pas

# churn: change-frequency is the real coupling signal
git log --format= --name-only -300 -- src/ | grep -E '^src/.*\.pas$' \
  | sort | uniq -c | sort -rn | head -20

# which modules are actually isolated
for d in shell llm markdown async changes tui/core; do
  echo -n "$d: "
  grep -rl 'HildiStore\|HildiHarnessApp\|HildiAgent' src/$d/*.pas 2>/dev/null | wc -l
done
```

**The numbers that matter, in order:** flat-root unit count (should fall),
`HildiHarnessApp.pas` lines (should fall), count of close-flag protocols (should
become 1), and number of isolation gates (should rise).

---

## Related

- `docs/guidelines/testing.md` — why process isolation is the trustworthy reading
- `docs/guidelines/ponytail.md` — reuse before building; the ladder this document
  is an application of
- `docs/guidelines/tui-rendering.md` — the composite-forwarding rule, and the
  four bugs that did not follow it (`tests/TestTUIForwarding.pas` names them)
- `tests/TestHarnessApp.pas` — 4,399 lines, the shape this document is about
