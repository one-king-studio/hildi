# The Store Schema

**Source of truth:** `src/domain/HildiStoreMigrations.pas`.
**Latest version:** 1 migration, 24 tables, 3 full-text indexes.
**Diagram status:** reflects the squashed schema (v1). If you change a migration, change this file.

This is a reference for the shape of the database: what tables exist, how they
relate, and why the hierarchy is what it is. It is not a guide to the migration
system itself — for that, read `HildiStoreMigrations.pas` and
`docs/design/modularity.md` §7.

---

## The core hierarchy

```
workspace ──▶ session ──▶ turn ──▶ request ──▶ message
```

Each level exists for a reason, and they are not interchangeable:

| Level | Is | Why it exists |
| --- | --- | --- |
| **workspace** | a directory on disk | approvals and file changes are scoped to it |
| **session** | one resumed conversation | the unit you close and reopen |
| **turn** | one user-to-assistant round trip | aggregates tokens, finish reason, the summary |
| **request** | one LLM call | a turn makes several when tools are involved |
| **message** | one wire message | a system/user/assistant/tool entry |

The distinction that trips people up is **turn vs request**. A turn is what the
operator sees; a request is what the model was actually sent. A turn with three
tool calls contains four requests, and only the turn carries the human-facing
summary.

## Entity relationships

```mermaid
erDiagram
    workspaces ||--o{ sessions : "workspace_id"
    workspaces ||--o{ file_changes : "workspace_id"
    workspaces ||--o{ file_keyframes : "workspace_id"
    workspaces ||--o{ board_entries : "workspace_id"
    workspaces ||--o{ task_cards : "workspace_id"

    sessions ||--o{ turns : "session_id"
    sessions ||--o| session_runtimes : "session_id"
    sessions ||--o{ session_checkpoints : "session_id"

    turns ||--o{ requests : "turn_id"
    turns ||--o{ messages : "turn_id"
    requests ||--o{ messages : "request_id"
    sessions ||--o{ messages : "session_id"

    messages ||--o{ reply_keywords : "message_id"
```

Every child link is `ON DELETE CASCADE`, so deleting a workspace removes its
sessions, their turns, requests and messages in one statement.

`messages.turn_id` and `messages.request_id` are **nullable on purpose**: the
system prompt is appended to a session before any turn exists.

---

## Table reference

### `workspaces`

| Column | Type | Notes |
| --- | --- | --- |
| `id` | INTEGER PK | |
| `path` | TEXT NOT NULL UNIQUE | absolute directory path |
| `created_at` | INTEGER NOT NULL | |

### `sessions`

| Column | Type | Notes |
| --- | --- | --- |
| `id` | TEXT PK | a string id, not an integer |
| `workspace_id` | INTEGER FK | `workspaces(id)` |
| `created_at`, `updated_at` | INTEGER | |

### `turns`

| Column | Type | Notes |
| --- | --- | --- |
| `id` | INTEGER PK | |
| `session_id` | TEXT FK | |
| `seq` | INTEGER | unique per session |
| `status`, `finish_reason` | INTEGER / TEXT | |
| `error_code`, `error_message`, `error_detail` | | a failed turn is still a turn |
| `request_count`, `message_count` | INTEGER | |
| `prompt_/completion_/total_/cached_/reasoning_tokens` | INTEGER | `Int64` in code |
| `created_at`, `finished_at`, `duration_ms` | INTEGER | |

Token counters are `Int64` in the Pascal record: a long session crossed `MaxInt`
and raised `ERangeError` at 2,149,321,552 tokens.

### `requests`

| Column | Type | Notes |
| --- | --- | --- |
| `id` | INTEGER PK | |
| `turn_id` | INTEGER FK | NOT NULL |
| `seq` | INTEGER | unique per turn |
| `model` | TEXT | which model was asked |
| `message_count` | INTEGER | |
| `ok`, `error_code`, `error_message`, `error_detail` | | |
| `prompt_/completion_/total_/cached_/reasoning_tokens` | INTEGER | |
| `first_token_ms`, `duration_ms` | INTEGER | |

### `messages`

The table attachments will touch.

| Column | Type | Notes |
| --- | --- | --- |
| `id` | INTEGER PK | |
| `session_id` | TEXT FK | NOT NULL |
| `turn_id`, `request_id` | INTEGER FK | nullable |
| `seq` | INTEGER | unique per session |
| `role` | INTEGER | ordinal into `TMessageRole` |
| `content` | TEXT | the message text — **and, later, an image placeholder** |
| `tool_call_id`, `tool_name`, `tool_arguments`, `tool_reason` | TEXT | |
| `tool_ok` | INTEGER | |
| `created_at`, `duration_ms` | INTEGER | |
| `ref_session_id` | TEXT | v4 — ambient message's producing task |
| `label`, `source` | TEXT | v5 — that task's identity |
| `status` | TEXT | v6 — that task's outcome |

The last four were added by `ALTER TABLE` for *ambient* messages: a record of a
subagent or external task reporting back into a session. They are `''` for every
ordinary message.

### `session_runtimes`

The discovery row for a live runtime: `session_id` PK, `pid`, `socket_path`,
`status`, `started_at`, `updated_at`. One per session at most.

### `session_checkpoints`

`(session_id, seq)` composite PK, `summary`, `created_at`. The compaction
points of a long conversation.

### `reply_keywords`

`(message_id, keyword)` composite PK. Keywords a message declared it replies to;
drives the board-style reply graph.

### `approvals`

| Column | Type | Notes |
| --- | --- | --- |
| `effect`, `scope` | INTEGER | |
| `workspace_id`, `session_id` | | scope narrowing |
| `ref` | TEXT | the command or target |
| `params`, `any_params` | | argument matching |
| `directory`, `extension` | TEXT | added by v25/v26 |
| `created_at` | INTEGER | |

The `approvals_new` table appears three times in the migrations: each is a
rename-rebuild, because SQLite cannot alter a `UNIQUE` constraint in place.

### `file_changes` and `file_keyframes`

`file_changes` records every edit: `path`, `kind`, before/after hashes, an
optional capped patch, sizes, and the `source`. `file_keyframes` stores full
content at a `hash`, so a revert has a base. Both are workspace-scoped, which is
what makes revert a workspace concept rather than a session one.

### `board_entries`, `board_reads`, `board_lock`

The board. Entries are immutable — a correction is a new entry with
`supersedes`. `deleted_at`/`deleted_by` are soft deletes. `board_reads` is a
per-session cursor; `board_lock` is keyed `(workspace_id, topic)`.

### `task_cards`

Mutable, by contrast with the board: `status` changes and the change is the
point. `claimed_by`/`claimed_at` are the claim, `parent` nests one level,
`blocked_on_id`/`blocked_on_kind` reference a card or a board question.

### `providers` and `agents`

`providers`: `name` UNIQUE, the provider slug, endpoint, model, `active`.

`agents`: `name` UNIQUE, `provider_name`, model, `system_prompt`,
`reasoning_effort`, `tier`, and — notably — **every optional LLM request
parameter as a nullable column**: `temperature`, `top_p`, `max_tokens`,
`frequency_penalty`, `presence_penalty`, `seed`, `stop`.

Nothing reads those parameter columns yet. They are where board question #114's
"option C" would land if per-agent sampling were adopted.

### `mcp_servers`, `mcp_oauth_tokens`

`mcp_servers` is keyed `(scope, workspace_id, agent_id, name)` with `enabled`,
`list_timeout_ms` and `call_timeout_ms`. `mcp_oauth_tokens` is keyed
`(scope, workspace_id, server_name)` and holds the token set.

Note the three-way distinction the MCP lane settled on — *connection* (probed,
never stored), *enabled* (this row), *active* (in `TMcpProvider.OpenNames`) —
means `enabled` in the schema is only ever the middle fact.

### `settings`, `credentials`

`settings` is a plain `key`/`value` store. `credentials` is a **singleton**,
enforced by `CHECK (id = 1)`.

---

## Full-text indexes

Three FTS5 virtual tables, all `tokenize='unicode61'`:

| Index | Columns | Indexes |
| --- | --- | --- |
| `messages_fts` | `content`, `tool_reason`, `tool_name`, `tool_arguments`, `label` | conversation text |
| `turns_fts` | `summary_title`, `summary_keywords` | turn summaries |
| `board_fts` | `title`, `body`, `topic` | board entries |

Each carries `session_id` and its row id as `UNINDEXED` columns, which is how a
search result is mapped back to its row without a join.

`turns_fts` is written on every turn boundary and has **no reader** — nothing
queries it (tracked as card #32).

---

## Where attachments go (not yet built)

The Attachments SPEC
(`docs/features/Attachments/Multimodal_Content_v1.SPEC.md`) adds two tables and
touches no existing column.

```mermaid
erDiagram
    messages ||--o{ attachments : "message_id"
    attachments }o--|| blobs : "ref = digest"

    messages {
        int id PK
        text content "unchanged: the text, nothing appended"
    }
    attachments {
        int message_id FK
        int position
        int source "asBlob | asUrl"
        text ref "blob digest or https URL"
        text local_path "the file it came from"
        text detail
        text metadata "JSON, type-specific (v3)"
    }
    blobs {
        text digest PK "sha256 of OPTIMIZED bytes"
        text mime
        blob data "only optimized bytes are stored"
        int bytes
        text metadata "JSON, type-specific: {width,height}"
        text orig_digest "sha256 of the original file"
        text orig_mime
        int orig_bytes "facts only, never bytes"
        text orig_metadata "JSON, same shape"
        int optimized "0 when stored as-is"
        int created_at
    }
```

The design rule worth understanding: **`messages.content` keeps its meaning.**
It holds the text and nothing else — no placeholder, no digest, no machine
noise — so every existing reader keeps working untouched: `History`,
`HistoryTail`, `HistoryPage`, the TUI transcript, and `messages_fts`.

An earlier draft of the SPEC wrote a placeholder line into `content`
(`[image image/png 1600x1000 sha256:ab12…]`). That was a defect: `content` is
exactly what the serializer sends, and nothing stripped the placeholder before
transmission, so the model would have received machine noise as part of the
user's own text on every turn — re-billed each time. The placeholder now exists
only on the wire, only for an attachment that failed to resolve, and only in
the array form where it belongs.

The image bytes live once in `blobs`, keyed by the digest of the **stored**
bytes; `attachments` holds only references. Base64 is created only at send time,
because every turn re-bills the whole context and a 2 MB screenshot inlined into
history would poison a session.

### Two tables, two different digests

| Table | Key | Answers |
| --- | --- | --- |
| `blobs` | `digest` = sha256(**stored** bytes) | what may be sent |
| `attachments` | `(message_id, position)` | which blob belongs to which message |

`blobs.digest` must be the digest of the bytes actually stored and sent, which
for an optimized image differs from the digest of the original file. Both facts
live on the same row: `digest` identifies what is sent, `orig_digest` identifies
what was attached. A blob derives from exactly one original, so this is one fact
with two sides — not two entities needing a join.

An earlier draft split them into a second `blob_sources` table with a
`(source_digest, policy)` key. That was over-engineering: `ByOriginalDigest` is an
indexed lookup on a column that has to exist anyway for provenance. Superseded —
see the SPEC's Amendment 5.

`attachments.local_path` is the operator-facing fact: which file a message
carried, so a transcript can show it. It records intent, not a promise the file
still exists.

### Status: specified but not scheduled

Neither table exists, and the migration ceiling is 26.

The SPEC specifies both plus the `Append`/`Load` reconstruction (data-flow steps
4 and 7, and the acceptance criterion *"a stored message reloaded from the store
reconstructs its attachments"*). The implementation TODO now schedules them:
`blobs` in Phase 3, optimization and the single-table provenance in Phase 3b,
and the reconstruction in **Phase 4b** — which was missing entirely until it was
noticed that the plan never mentioned persistence at all.

**Why that gap mattered.** `TMemoryConversationStore` (`HildiAgent.pas`) holds
live `TChatMessage` values in memory, so attachments survive *within* a session.
The loss appears only on reload: the bytes are still in `blobs` and the text is
still in `content`, but the reference is gone, so the model stops seeing the
image. The association is lost, not the data — recoverable in principle,
invisible in practice. It also contradicts the feature's own Phase 6, "never
silently dropped".

**Reconstruct in all six places.** `HildiStore.pas` decodes message rows at six
independent sites (`Rec.Role := TMessageRole(Stmt.ColInt(5))` — currently lines
2756, 3582, 3657, 3719, 3783 and 3866). Reconstructing `Parts` in one and not the
others gives a session that reloads correctly in the TUI and wrongly in the
agent. Find them with:

```sh
grep -n 'Rec.Role := TMessageRole' src/domain/HildiStore.pas
```

---

## Migration numbers are a shared mutable resource

New migrations take `max(version) + 1`. A duplicate version is skipped
**silently** — no error, no failing test, the change simply never applies.

Two lanes have collided on this twice. Before landing any migration:

```sh
grep -oE 'Version := [0-9]+' src/domain/HildiStoreMigrations.pas \
  | sort -n | tail -1
```

`TestMigrationVersionsAreUniqueAndContiguous` catches a collision, but only if
the new version was added to its expectations.
