# Component Specification: Directory Access Tier v1

**Related Feature:** [FEATURE.md](FEATURE.md)

## Purpose

Make **where a command runs and what it touches** part of the approval decision,
so that:

- broad effect-class grants (buckets) are confined to the workspace,
- working *outside* the workspace is its own grant, asked once, and
- a command that names an already-whitelisted directory skips the access ask and
  is left with only its file-effect ask.

One component, `HildiCommandTool`'s ask generation, plus a confinement rule in
`HildiApproval`'s matcher.

## The model

**Broadest to narrowest.** An approval is granted at one of these tiers, and a
broader tier never substitutes for a narrower one where the narrower tier is what
is actually needed:

| Tier | Grant | Answers |
| --- | --- | --- |
| 1. **Bucket** | `abRead` / `abWrite` / `abReadWrite` | "allow this CLASS of work" — **workspace-confined** |
| 2. **Directory access** | a directory subtree | "may I work in this directory at all?" |
| 3. **File effect** | `dir`, `ext`, `dir_ext`, `any_file` | "may I read/write these files?" |
| 4. **Command** | `once`, `exact`, `prefix`, `any` | "may I run this command?" |

### Buckets are workspace-confined

A bucket grant authorises work **only when every effect lands inside the
workspace root**. It never authorises a command that reaches outside, whatever
its effect class: `abWrite` must not cover `touch /etc/x` or `cd /tmp && rm x`.

- **Writes outside ⇒ no bucket.** A write that escapes the workspace always needs
  a directory-access grant and a file-effect grant.
- **Reads outside do not defeat the bucket.** Reading `/etc/hosts` is covered by
  an `abRead` grant; the confinement rule is about *effects*, and a read is not
  one. (A read-only command with an outside operand still needs directory access
  only if it WRITES; see `cd` below.)

This asymmetry is deliberate: it is the difference between "the agent may look
anywhere" and "the agent may change things anywhere".

### Directory access is its own ask

A command whose **working directory** lands outside the workspace — `cd /tmp`,
`pushd /var/log` — invokes a **directory access** ask with exactly three options:

| Option | Rule |
| --- | --- |
| **this directory only** | `Directory = <dir>`, subtree **not** included |
| **this directory and below** | `Directory = <dir>`, subtree included |
| **its parent and below** | `Directory = <parent>`, subtree included |

Once granted, **any command whose effects fall in that directory skips the access
ask**. `touch /approved/dir/f.txt` then asks only for the file write — one
dialog, not two.

### `cd` is gated; other outside paths are too

- `cd <inside the workspace>` — **never asks**. It is a no-op for approval.
- `cd <outside>` — raises the directory access ask above.
- Any other path outside (a redirect target, an operand the command's grammar
  says is a path) — raises a file-effect ask, and directory access if it is a
  write to an un-whitelisted directory.

## Requirements

### Effect location (the new primitive)

- [ ] A pure function reports, for a parsed command, **whether any effect lands
      outside the workspace root**, tracking the working directory through
      `cd`/`pushd` across segments.
- [ ] It distinguishes **read** effects from **write** effects, because the
      bucket confinement rule treats them differently.
- [ ] `cd` is simulated through the segment list, so `cd /tmp && touch x` knows
      the write lands in `/tmp`, not the workspace.
- [ ] An unresolvable `cd` target is treated as **outside** (fail closed): the
      operator must grant access rather than the command slipping through.

### Matcher

- [ ] A bucket rule matches a subject only when the subject carries **no
      outside write effect**.
- [ ] A directory rule matches a subject by path, subtree-inclusive or exact.
- [ ] Deny still wins at every tier, and an allow at any scope still suffices
      once its own tier's requirements are met.

### Asks

- [ ] `cd <inside>` produces no ask.
- [ ] `cd <outside>` produces a directory-access ask with the three options,
      broadest last.
- [ ] A command naming a path inside an **already-whitelisted** directory
      produces its file-effect ask only — no access ask.
- [ ] A command naming a path outside, in a directory not whitelisted, produces
      both asks (access first, then effect), in one dialog batch.

### Ordering

- [ ] Options are ordered broadest-to-narrowest within a tier and tiers are
      presented narrowest-need-first, so a hurried `Enter` lands on the tight
      grant (`ApprovalOptionRank` extends to the new keys).

## Contracts

No new public type. Two additions:

```pascal
{ Does this plan write anywhere outside ARoot? Reads are reported separately
  because a bucket grant covers reads anywhere but writes nowhere outside. }
function WritesOutsideWorkspace(const APlan: TShellPlan; const ARoot, ACwd: string): Boolean;

{ The directory a command's effects land in, after simulating cd/pushd. }
function EffectiveDirectory(const APlan: TShellPlan; const ARoot, ACwd: string): string;
```

The three directory options are ordinary `TApprovalOption`s with distinct keys
(`dir_only`, `dir_tree`, `dir_parent`), so persistence needs no schema change:
`directory` already exists and the subtree flag rides the rule's `AnyParams`
convention.

## Testing strategy

- `cd` inside the workspace asks nothing; `cd /tmp` asks once.
- `cd /tmp && touch x` reports an outside **write**; `cat /etc/hosts` reports an
  outside **read** and is covered by `abRead`.
- An `abWrite` grant does **not** cover `touch /outside/x`.
- After granting `/approved` subtree access, `touch /approved/f.txt` asks only.
- A deny at any scope still wins over an allow at every tier.
- An unresolvable `cd` fails closed.

## Out of scope

- Symlink resolution beyond what the existing resolver does.
- Re-asking for a directory the operator has already granted at a *different*
  tier (the higher tier simply suffices).
- Presenting the tier hierarchy in the UI beyond option ordering.

## Open questions

1. **Where the "already-whitelisted" check happens.** In ask generation (skip
   building the access ask) or in the matcher (build it, decide allow, never
   prompt)? The former is cheaper and avoids a redundant round trip; the latter
   keeps one decision path. Leaning to ask generation, because the ask is what
   would otherwise be shown.
2. **`pushd` with no argument** swaps to a remembered directory; that needs the
   directory stack, which the parser does not model. Treat as outside until it
   is.
