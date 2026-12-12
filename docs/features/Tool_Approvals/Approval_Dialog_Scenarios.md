# Approval Dialog: Target Options

**Status:** Target state, after the operator's decisions. Captions are the
proposed wording — edit any you dislike and I'll implement to match.

**Principle: one shape for file effects.** Scenarios 1–4 differ only in noun
(read/write) and in which scopes are *literally identical* to another entry. No
scenario gets its own bespoke list.

---

## The two vocabularies

### Vocabulary A — file effect INSIDE the workspace

Scenarios 1–4 and 10.

| # | Key | Read caption | Write caption | Rule |
| --- | --- | --- | --- | --- |
| 1 | `once` | just once | just once | none — one call |
| 2 | `exact` | always this exact operation | always this exact operation | this ref, these params |
| 3 | `dir` | always in `<dir>`/ | always in `<dir>`/ | this file tool, that directory |
| 4 | `ext` | always `.pas` files | always `.md` files | this file tool, that extension |
| 5 | `dir_ext` | always `.pas` files in `<dir>/` | always `.md` files in `<dir>/` | this file tool, both |
| 6 | `bucket` | **always allow reads in workspace** | **always allow writes in workspace** | **whole class, any tool, inside the workspace** |

Option 6 is a **real bucket** (`abRead` / `abWrite`), not a file-tool rule. It
covers any tool's effect of that class inside the workspace — so approving it on
a `touch` stops `rm` asking too. That is deliberate: the caption says "writes in
workspace", and it is the same grant scenarios 5 and 6 already offer.

The old `any` option is **retired**. It was `file:<read|write>` with any params,
which inside the workspace means "all writes by this file tool" — narrower than
the bucket and redundant beside it. Retiring it also removes a duplication that
exists today: at the workspace root, `dir` and `any` build the identical rule.

### Vocabulary B — access OUTSIDE the workspace

Scenarios 7 and 8.

| # | Key | Caption | Rule |
| --- | --- | --- | --- |
| 1 | `once` | just once | none |
| 2 | `exact` | always allow `<path>` only | that path, not below it |
| 3 | `dir` | always allow paths under `<dir>` | subtree |
| 4 | `dir_parent` | always allow paths under `<parent>` | the parent's subtree |
| 5 | `any` | always allow any path outside the workspace | every outside path |

Option 4 widens one level upward, which is often what the operator wants: `cd
/tmp/scratch` usually means "let me work in `/tmp`", not "in this one leaf". It
grants the PARENT's subtree, so it is strictly wider than 3 and still narrower
than 5.

---

## Scenario 1 — read a file inside the workspace

```
read src/main.pas
```

**Ask:** file effect (read). Vocabulary A.

| # | Caption |
| --- | --- |
| 1 | just once |
| 2 | always this exact operation |
| 3 | always in `src/` |
| 4 | always `.pas` files |
| 5 | always `.pas` files in `src/` |
| 6 | always allow reads in workspace |

*Changed:* gains 4 and 5 — extension scopes were write-only; 6 is new.

---

## Scenario 2 — write a file inside the workspace

```
touch src/notes.md
```

**Ask:** file effect (write). Vocabulary A.

| # | Caption |
| --- | --- |
| 1 | just once |
| 2 | always this exact operation |
| 3 | always in `src/` |
| 4 | always `.md` files |
| 5 | always `.md` files in `src/` |
| 6 | always allow writes in workspace |

*Changed:* 6 is new; `any` retired. Same shape as Scenario 1.

---

## Scenario 3 — write a file at the workspace root

```
touch README.txt
```

**Ask:** file effect (write). Vocabulary A, with **one** entry omitted.

| # | Caption |
| --- | --- |
| 1 | just once |
| 2 | always this exact operation |
| 3 | always in the workspace |
| 4 | always `.txt` files |
| 6 | always allow writes in workspace |

- **`dir_ext` (5) omitted.** At the root it resolves to this file tool + `.txt`,
  which is byte-for-byte option 4. Two buttons, one rule.
- **`dir` (3) stays.** It now means "this file tool, any path it may write" —
  narrower than the class-wide bucket at 6, so it is a genuine choice.

*Changed:* from the previous draft this keeps `dir` (it only looked redundant
because `any` still existed) and still drops `dir_ext`. Same shape as 1 and 2
minus one duplicate.

---

## Scenario 4 — a group of files at once

```
grep -l TODO src/*.pas
```

**Ask:** ONE grouped file-effect ask (read). Vocabulary A, conditioned on the
group:

| # | Caption | Offered when |
| --- | --- | --- |
| 1 | just once | always |
| 2 | always these exact files | always |
| 3 | always in `src/` | every path shares the directory |
| 4 | always `.pas` files | every path shares the extension |
| 5 | always `.pas` files in `src/` | both hold |
| 6 | always allow reads in workspace | always |

*Changed:* gains 6; `any` retired. The conditional rule is unchanged and is the
same principle Scenario 3 uses — no entry that covers nothing extra.

---

## Scenario 5 — a plain command inside the workspace

```
make check
```

**Ask:** command.

| # | Caption |
| --- | --- |
| 1 | just once |
| 2 | always this exact command |
| 3 | always `make check ...` *(only when the first operand is not a flag)* |
| 4 | always `make` with any arguments |
| 5 | always allow reads and writes *(only for a read+write command)* |

*Unchanged.*

---

## Scenario 6 — a read-only command inside the workspace

```
grep -rn TODO .
```

**Ask:** command.

| # | Caption |
| --- | --- |
| 1 | just once |
| 2 | always this exact command |
| 3 | always `grep -rn ...` *(only when the first operand is not a flag)* |
| 4 | always `grep` with any arguments |
| 5 | always allow reads (any command that only reads) |

*Unchanged.* A write-only command shows `always allow writes` instead.

---

## Scenario 7 — access outside the workspace

```
cat /etc/hosts
```

**Ask 1 — the outside access.** Vocabulary B.

| # | Caption |
| --- | --- |
| 1 | just once |
| 2 | always allow `/etc/hosts` only |
| 3 | always allow paths under `/etc` |
| 4 | always allow any path outside the workspace |

**Ask 2 — the command.** As Scenario 6, except the bucket is the `*All` tier:

| Command class | Caption |
| --- | --- |
| reads only | always allow reads anywhere (any command that only reads) |
| writes only | always allow writes anywhere (any command that writes) |
| reads and writes | always allow reads and writes anywhere |

The confined bucket is never offered here — it could not match an outside
subject.

This Vocabulary B list is used for **every** outside access — operand, redirect
target, or `cd` destination — so the question is identical wherever it arises.

---

## Scenario 8 — `cd` to a directory outside the workspace

```
cd /tmp && ls
```

**Ask 1 — the directory access.** Vocabulary B, identical to Scenario 7's first
ask.

| # | Caption |
| --- | --- |
| 1 | just once |
| 2 | always allow `/tmp` only |
| 3 | always allow paths under `/tmp` |
| 4 | always allow paths under `/` |
| 5 | always allow any path outside the workspace |

**Ask 2 — the command.** As Scenario 5.

*Changed:* replaces the three-option set (`this directory only` / `and below` /
`its parent and below`) with Vocabulary B, which carries the same three ideas plus
`any`. Option 2 is the old *only*, 3 the old *and below*, 4 the old *parent and
below* — now expressed as its parent's subtree, so it stays a path grant rather
than a special case.

Once granted, a later command wholly inside that directory **skips** Ask 1 and
shows only its file-effect ask.

---

## Scenario 9 — an opaque command, unknown effects

```
./scripts/deploy.sh
```

**Ask:** command. **No bucket option** — the effect class is unknown, so a coarse
grant would be a guess.

| # | Caption |
| --- | --- |
| 1 | just once |
| 2 | always this exact command |
| 3 | always `./scripts/deploy.sh ...` *(only when the first operand is not a flag)* |
| 4 | always `deploy.sh` with any arguments |

*Unchanged.* The prompt-heaviest case for script work, since nothing coarse can
cover it.

---

## Scenario 10 — a `cd` that changes where later effects land

```
cd build && rm -rf *
```

**Ask:** file effect (write) for the targets, with the resolved directory shown.

| # | Caption |
| --- | --- |
| 1 | just once |
| 2 | always this exact operation |
| 3 | always in `build/` |
| 4 | always `.log` files *(when the targets share an extension)* |
| 5 | always `.log` files in `build/` |
| 6 | always allow writes in workspace |

*Caveat:* `*` is a glob, so the targets may not be statically known. When they
are not, the ask falls back to naming the directory rather than the files — the
important property is that the dialog shows **where** the effects land, and marks
the segment that changed directory.

---

## Code changes this implies

1. **`AppendFileAsk` and `AppendGroupedFileAsk` set `Subject.Bucket`** —
   `abRead` / `abWrite`, `Outside = False`. Without this a file subject is
   `abNone` and no bucket can match it, so option 6 could not work.
2. **`ext` / `dir_ext` for reads too** — drop the `AWrite and` condition.
3. **Retire the `any` option** from both file asks. The bucket subsumes it.
4. **Omit `dir_ext` at the workspace root**, where it equals `ext`.
5. **Vocabulary B for all outside access and `cd`** — already the `dir:` ask for
   `cd`; the outside-path ask needs `dir_only`/`dir_tree` semantics plus the new
   captions.
6. **`dir_parent` retired** unless question 2 says otherwise.

## Decisions — confirmed

1. **Scenario 3 keeps `dir` and drops `dir_ext`.** ✅ As drafted — never offer a
   scope that is identical to another entry.
2. **"Parent and below" returns** to Vocabulary B as a fifth entry. ✅
3. **Option 6's wording:** "always allow reads in workspace" / "always allow
   writes in workspace". ✅
4. **Tone down the shouting.** `READS` / `WRITES` / `ANYWHERE` become plain case
   throughout — see the revised Vocabulary A/B and Scenarios 5–7 above.
5. **Batch a command's asks into ONE dialog**, not one dialog per ask. Rules:
   - **Deny denies the whole command** — one refusal ends it, no prompting for
     the rest.
   - **Approve steps to the next ask** until every ask for the command has been
     approved. So the operator answers a sequence within one stable dialog rather
     than watching it reflow.

Both #2 and #5 are now requirements; the sections above have been updated to
match.

## How to mark this up

Edit in place. Anything left alone I'll treat as agreed.
