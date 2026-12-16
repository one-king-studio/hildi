unit HildiStoreMigrations;
{ The schema, as data: every migration this store applies, in order.

  SQUASHED (2026-12-12). This was 26 migrations; it is now ONE. The project has
  no production installs and a single consumer, so the compatibility cost of a
  reset was zero and the cost of carrying 26 historical steps - and their 34
  ALTER TABLE statements - forever was not.

  The consolidated schema was NOT hand-transcribed. `build/v26_schema.sql` was
  captured from a real v26 database with `sqlite3 store.db .schema`, and
  `build/gen_squash.py` emitted these statements from it, failing loudly if the
  column set of any table changed. Transcription by hand is how a squash
  silently drops the columns that only ever arrived via ALTER TABLE - and the
  loss is invisible on a fresh database, appearing only when a backup is
  restored.

  Columns are ordered for readability: id, then foreign keys, then payload,
  then timestamps last. This is safe here because NOTHING in this codebase
  reads columns positionally from a table definition: there is not one
  `SELECT *` in src/, and every query names its columns, so SQLite returns them
  in query order. The 242 `ColInt(N)`/`ColText(N)` reads are indexed against
  the SELECT list, not the table.

  A note for whoever revisits this file: the migration list is a SHARED MUTABLE
  RESOURCE. Two lanes appending to one array have collided twice, and a
  collision is SILENT - a database already at version N skips a second migration
  numbered N with no error and no failing test. TestMigrationVersionsAreUnique-
  AndContiguous pins the numbering.
}

{$mode delphi}{$H+}

interface

type
  TMigration = record
    Version: Integer;
    Name: string;
    Statements: array of string;
  end;

  TMigrationArray = array of TMigration;

const
  { The highest version any pre-squash database can report. A store at or below
    this is one of ours and is archived and reset on open; a store ABOVE it was
    written by a newer build and is refused. Without this constant there is no
    way to tell the two apart: both are simply "version > 1". }
  LastPreSquashVersion = 26;

{ Every migration. Versions must be unique and contiguous from 1: a gap means a
  database can never reach a later version, and a duplicate means one migration
  is skipped forever. TestMigrationVersionsAreUniqueAndContiguous pins both. }
function DefaultMigrations: TMigrationArray;

implementation

function DefaultMigrations: TMigrationArray;
begin
  Result := nil;
  SetLength(Result, 3);
  Result[0].Version := 1;
  Result[0].Name := 'consolidated schema (squashed from v26)';
  Result[0].Statements := [
    'CREATE TABLE credentials (id INTEGER PRIMARY KEY CHECK (id = 1), device_id TEXT NOT NULL, account_id TEXT NOT NULL, token TEXT NOT NULL, endpoint TEXT NOT NULL)',
    'CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
    'CREATE TABLE workspaces (id INTEGER PRIMARY KEY AUTOINCREMENT, path TEXT NOT NULL UNIQUE, created_at INTEGER NOT NULL)',
    'CREATE TABLE sessions (id TEXT PRIMARY KEY, workspace_id INTEGER NOT NULL REFERENCES workspaces(id) ON DELETE CASCADE, parent_session_id TEXT NOT NULL DEFAULT '''', depth INTEGER NOT NULL DEFAULT 0, label TEXT NOT NULL DEFAULT '''', title TEXT NOT NULL DEFAULT '''', title_override TEXT NOT NULL DEFAULT '''', pinned INTEGER NOT NULL DEFAULT 0, archived INTEGER NOT NULL DEFAULT 0, redo_floor INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)',
    'CREATE TABLE turns (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE, seq INTEGER NOT NULL, status INTEGER NOT NULL, finish_reason TEXT NOT NULL DEFAULT '''', error_code INTEGER NOT NULL DEFAULT 0, error_message TEXT NOT NULL DEFAULT '''', error_detail TEXT NOT NULL DEFAULT '''', request_count INTEGER NOT NULL DEFAULT 0, message_count INTEGER NOT NULL DEFAULT 0, prompt_tokens INTEGER NOT NULL DEFAULT 0, completion_tokens INTEGER NOT NULL DEFAULT 0, total_tokens INTEGER NOT NULL DEFAULT 0, cached_tokens INTEGER NOT NULL DEFAULT 0, reasoning_tokens INTEGER NOT NULL DEFAULT 0, summary_title TEXT NOT NULL DEFAULT '''', summary_keywords TEXT NOT NULL DEFAULT '''', provider TEXT NOT NULL DEFAULT '''', agent_name TEXT NOT NULL DEFAULT '''', model TEXT NOT NULL DEFAULT '''', created_at INTEGER NOT NULL, finished_at INTEGER NOT NULL DEFAULT 0, duration_ms INTEGER NOT NULL DEFAULT 0, UNIQUE (session_id, seq))',
    'CREATE TABLE requests (id INTEGER PRIMARY KEY AUTOINCREMENT, turn_id INTEGER NOT NULL REFERENCES turns(id) ON DELETE CASCADE, seq INTEGER NOT NULL, model TEXT NOT NULL DEFAULT '''', message_count INTEGER NOT NULL DEFAULT 0, finish_reason TEXT NOT NULL DEFAULT '''', ok INTEGER NOT NULL DEFAULT 0, error_code INTEGER NOT NULL DEFAULT 0, error_message TEXT NOT NULL DEFAULT '''', error_detail TEXT NOT NULL DEFAULT '''', prompt_tokens INTEGER NOT NULL DEFAULT 0, completion_tokens INTEGER NOT NULL DEFAULT 0, total_tokens INTEGER NOT NULL DEFAULT 0, cached_tokens INTEGER NOT NULL DEFAULT 0, reasoning_tokens INTEGER NOT NULL DEFAULT 0, provider TEXT NOT NULL DEFAULT '''', parameters TEXT NOT NULL DEFAULT '''', agent_name TEXT NOT NULL DEFAULT '''', created_at INTEGER NOT NULL, finished_at INTEGER NOT NULL DEFAULT 0, duration_ms INTEGER NOT NULL DEFAULT 0, first_token_ms INTEGER NOT NULL DEFAULT 0, UNIQUE (turn_id, seq))',
    'CREATE TABLE messages (id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE, turn_id INTEGER REFERENCES turns(id) ON DELETE CASCADE, request_id INTEGER REFERENCES requests(id) ON DELETE CASCADE, tool_call_id TEXT NOT NULL DEFAULT '''', ref_session_id TEXT NOT NULL DEFAULT '''', seq INTEGER NOT NULL, role INTEGER NOT NULL, content TEXT NOT NULL DEFAULT '''', tool_name TEXT NOT NULL DEFAULT '''', tool_arguments TEXT NOT NULL DEFAULT '''', tool_reason TEXT NOT NULL DEFAULT '''', tool_ok INTEGER NOT NULL DEFAULT 0, label TEXT NOT NULL DEFAULT '''', source TEXT NOT NULL DEFAULT '''', status TEXT NOT NULL DEFAULT '''', created_at INTEGER NOT NULL, duration_ms INTEGER NOT NULL DEFAULT 0, UNIQUE (session_id, seq))',
    'CREATE TABLE session_runtimes (session_id TEXT PRIMARY KEY REFERENCES sessions(id) ON DELETE CASCADE, pid INTEGER NOT NULL, socket_path TEXT NOT NULL, status INTEGER NOT NULL DEFAULT 0, started_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)',
    'CREATE TABLE mcp_servers (id INTEGER PRIMARY KEY AUTOINCREMENT, workspace_id INTEGER NOT NULL DEFAULT 0, agent_id TEXT NOT NULL DEFAULT '''', scope INTEGER NOT NULL, name TEXT NOT NULL, command TEXT NOT NULL, args TEXT NOT NULL DEFAULT ''[]'', env TEXT NOT NULL DEFAULT ''[]'', cwd TEXT NOT NULL DEFAULT '''', enabled INTEGER NOT NULL DEFAULT 1, transport INTEGER NOT NULL DEFAULT 0, url TEXT NOT NULL DEFAULT '''', headers TEXT NOT NULL DEFAULT ''[]'', label TEXT NOT NULL DEFAULT '''', description TEXT NOT NULL DEFAULT '''', auth INTEGER NOT NULL DEFAULT 0, list_timeout_ms INTEGER NOT NULL DEFAULT 0, call_timeout_ms INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, UNIQUE (scope, workspace_id, agent_id, name))',
    'CREATE TABLE mcp_oauth_tokens (workspace_id INTEGER NOT NULL DEFAULT 0, client_id TEXT NOT NULL DEFAULT '''', scope INTEGER NOT NULL, server_name TEXT NOT NULL, client_secret TEXT NOT NULL DEFAULT '''', access_token TEXT NOT NULL DEFAULT '''', refresh_token TEXT NOT NULL DEFAULT '''', token_scope TEXT NOT NULL DEFAULT '''', expires_at INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL, UNIQUE (scope, workspace_id, server_name))',
    'CREATE TABLE session_checkpoints (session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE, seq INTEGER NOT NULL, summary TEXT NOT NULL, created_at INTEGER NOT NULL, PRIMARY KEY (session_id, seq))',
    'CREATE TABLE reply_keywords (message_id INTEGER NOT NULL REFERENCES messages(id) ON DELETE CASCADE, keyword TEXT NOT NULL, PRIMARY KEY (message_id, keyword))',
    'CREATE TABLE file_changes (id INTEGER PRIMARY KEY AUTOINCREMENT, workspace_id INTEGER NOT NULL, session_id TEXT NOT NULL DEFAULT '''', turn_id INTEGER NOT NULL DEFAULT 0, message_id INTEGER NOT NULL DEFAULT 0, path TEXT NOT NULL, kind INTEGER NOT NULL, before_hash TEXT NOT NULL DEFAULT '''', after_hash TEXT NOT NULL DEFAULT '''', patch TEXT NOT NULL DEFAULT '''', patch_bytes INTEGER NOT NULL DEFAULT 0, capped INTEGER NOT NULL DEFAULT 0, before_size INTEGER NOT NULL DEFAULT 0, after_size INTEGER NOT NULL DEFAULT 0, source INTEGER NOT NULL DEFAULT 0, external_session TEXT NOT NULL DEFAULT '''', is_net INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, reverted_at INTEGER NOT NULL DEFAULT 0)',
    'CREATE TABLE file_keyframes (id INTEGER PRIMARY KEY AUTOINCREMENT, workspace_id INTEGER NOT NULL, through_change_id INTEGER NOT NULL, path TEXT NOT NULL, hash TEXT NOT NULL, content TEXT NOT NULL, created_at INTEGER NOT NULL)',
    'CREATE TABLE board_entries (id INTEGER PRIMARY KEY AUTOINCREMENT, workspace_id INTEGER NOT NULL, from_session TEXT NOT NULL DEFAULT '''', from_label TEXT NOT NULL DEFAULT '''', kind INTEGER NOT NULL, topic TEXT NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL DEFAULT '''', reply_to INTEGER NOT NULL DEFAULT 0, supersedes INTEGER NOT NULL DEFAULT 0, paths TEXT NOT NULL DEFAULT '''', deleted_by TEXT NOT NULL DEFAULT '''', pinned INTEGER NOT NULL DEFAULT 0, deleted_at INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL)',
    'CREATE TABLE board_reads (session_id TEXT PRIMARY KEY, last_id INTEGER NOT NULL DEFAULT 0, last_seen_at INTEGER NOT NULL DEFAULT 0)',
    'CREATE TABLE board_lock (workspace_id INTEGER NOT NULL, topic TEXT NOT NULL, locked_by TEXT NOT NULL, locked_at INTEGER NOT NULL, PRIMARY KEY (workspace_id, topic))',
    'CREATE TABLE task_cards (id INTEGER PRIMARY KEY AUTOINCREMENT, workspace_id INTEGER NOT NULL, blocked_on_id INTEGER NOT NULL DEFAULT 0, title TEXT NOT NULL, body TEXT NOT NULL DEFAULT '''', status INTEGER NOT NULL DEFAULT 0, claimed_by TEXT NOT NULL DEFAULT '''', blocked_on_kind INTEGER NOT NULL DEFAULT 0, parent INTEGER NOT NULL DEFAULT 0, position INTEGER NOT NULL DEFAULT 0, from_session TEXT NOT NULL DEFAULT '''', from_label TEXT NOT NULL DEFAULT '''', done_note TEXT NOT NULL DEFAULT '''', claimed_at INTEGER NOT NULL DEFAULT 0, status_at INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)',
    'CREATE TABLE providers (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE, provider TEXT NOT NULL DEFAULT '''', endpoint TEXT NOT NULL DEFAULT '''', model TEXT NOT NULL DEFAULT '''', active INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, last_used_at INTEGER NOT NULL DEFAULT 0)',
    'CREATE TABLE agents (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL UNIQUE, provider_name TEXT NOT NULL DEFAULT '''', model TEXT NOT NULL DEFAULT '''', system_prompt TEXT NOT NULL DEFAULT '''', reasoning_effort TEXT NOT NULL DEFAULT '''', tier TEXT NOT NULL DEFAULT '''', temperature REAL, top_p REAL, max_tokens INTEGER, frequency_penalty REAL, presence_penalty REAL, seed INTEGER, stop TEXT NOT NULL DEFAULT ''[]'', active INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)',
    'CREATE TABLE approvals (id INTEGER PRIMARY KEY AUTOINCREMENT, workspace_id INTEGER NOT NULL DEFAULT 0, session_id TEXT NOT NULL DEFAULT '''', effect INTEGER NOT NULL, scope INTEGER NOT NULL, ref TEXT NOT NULL, params TEXT NOT NULL DEFAULT ''[]'', any_params INTEGER NOT NULL DEFAULT 0, directory TEXT NOT NULL DEFAULT '''', extension TEXT NOT NULL DEFAULT '''', exact_directory INTEGER NOT NULL DEFAULT 0, bucket INTEGER NOT NULL DEFAULT 0, created_at INTEGER NOT NULL, UNIQUE (effect, scope, workspace_id, session_id, ref, params, any_params, directory, extension, exact_directory, bucket))',
    'CREATE VIRTUAL TABLE messages_fts USING fts5(content, tool_reason, tool_name, tool_arguments, label, session_id UNINDEXED, message_id UNINDEXED, tokenize=''unicode61'')',
    'CREATE VIRTUAL TABLE board_fts USING fts5(title, body, topic, session_id UNINDEXED, entry_id UNINDEXED)',
    'CREATE VIRTUAL TABLE turns_fts USING fts5(summary_title, summary_keywords, session_id UNINDEXED, turn_id UNINDEXED, tokenize=''unicode61'')',
    'CREATE INDEX idx_turns_session ON turns (session_id, seq)',
    'CREATE INDEX idx_requests_turn ON requests (turn_id, seq)',
    'CREATE INDEX idx_messages_session ON messages (session_id, seq)',
    'CREATE INDEX idx_messages_turn ON messages (turn_id, seq)',
    'CREATE INDEX idx_messages_request ON messages (request_id)',
    'CREATE INDEX idx_mcp_servers_scope ON mcp_servers (scope, workspace_id, agent_id)',
    'CREATE INDEX idx_sessions_parent ON sessions (parent_session_id)',
    'CREATE INDEX idx_reply_keywords_keyword ON reply_keywords (keyword)',
    'CREATE INDEX idx_changes_ws_path ON file_changes (workspace_id, path, id)',
    'CREATE INDEX idx_changes_session ON file_changes (session_id, id)',
    'CREATE INDEX idx_changes_message ON file_changes (message_id)',
    'CREATE UNIQUE INDEX idx_keyframe_at ON file_keyframes (workspace_id, path, through_change_id)',
    'CREATE INDEX idx_board_ws_topic ON board_entries (workspace_id, topic, id)',
    'CREATE INDEX idx_board_ws_kind ON board_entries (workspace_id, kind, id)',
    'CREATE INDEX idx_tasks_ws_status ON task_cards (workspace_id, status, position)',
    'CREATE INDEX idx_tasks_ws_parent ON task_cards (workspace_id, parent)',
    'CREATE INDEX idx_tasks_ws_claim ON task_cards (workspace_id, claimed_by)',
    'CREATE INDEX idx_changes_turn ON file_changes (workspace_id, turn_id, is_net)',
    'CREATE INDEX idx_changes_turn_live ON file_changes (turn_id, reverted_at)',
    'CREATE UNIQUE INDEX idx_providers_one_active ON providers (active) WHERE active = 1',
    'CREATE UNIQUE INDEX idx_agents_one_active ON agents (active) WHERE active = 1',
    { The built-in agent arrives ACTIVE: an install with agent rows and none
      active resolves to nothing. This is a SEED, not a schema object, so the
      generator could not carry it - it was recovered by hand from the
      pre-squash migration and the store tests catch its absence. }
    'INSERT INTO agents (name, provider_name, model, system_prompt, active, ' +
      'created_at, updated_at) VALUES (''hildi'', '''', '''', '''', 1, 0, 0)',
    'CREATE INDEX idx_approvals_scope ON approvals (scope, workspace_id, session_id)',
    'CREATE INDEX idx_approvals_bucket ON approvals (bucket)'
  ];

  { v2: attachments (SPEC Amendment 5). Two tables.

    `blobs` holds ONLY the optimized bytes - the original is never stored, so
    `orig_*` columns are facts about a discarded file, never a way to get it
    back. `digest` identifies what is SENT, `orig_digest` what was ATTACHED;
    for an optimized image the two differ, and `ByOriginalDigest` uses the
    latter to skip re-deriving on a repeat attach.

    `metadata` is JSON because `data` is a generic blob: a column per file type
    does not generalise (images have width/height, audio would have
    duration/channels). The CHECK is real validation - the vendored SQLite is
    3.53.4, where json_valid is built in.

    `attachments` is the join and the presentation record: `local_path` answers
    "which file was that?" in a transcript. No mime/dimensions here - for a
    blob they are read from `blobs`, and duplicating them would create two
    homes for one fact.}
  Result[1].Version := 2;
  Result[1].Name := 'attachments: blobs and the message join';
  Result[1].Statements := [
    'CREATE TABLE blobs (' +
      'digest TEXT PRIMARY KEY, ' +
      'mime TEXT NOT NULL, ' +
      'data BLOB NOT NULL, ' +
      'bytes INTEGER NOT NULL, ' +
      'metadata TEXT NOT NULL DEFAULT ''{}'' CHECK (json_valid(metadata)), ' +
      'orig_digest TEXT NOT NULL DEFAULT '''', ' +
      'orig_mime TEXT NOT NULL DEFAULT '''', ' +
      'orig_bytes INTEGER NOT NULL DEFAULT 0, ' +
      'orig_metadata TEXT NOT NULL DEFAULT ''{}'' ' +
      'CHECK (json_valid(orig_metadata)), ' +
      'optimized INTEGER NOT NULL DEFAULT 0, ' +
      'created_at INTEGER NOT NULL)',
    'CREATE INDEX idx_blobs_orig ON blobs (orig_digest)',
    'CREATE TABLE attachments (' +
      'message_id INTEGER NOT NULL REFERENCES messages(id) ON DELETE CASCADE, ' +
      'position INTEGER NOT NULL, ' +
      'source INTEGER NOT NULL, ' +
      'ref TEXT NOT NULL, ' +
      'local_path TEXT NOT NULL DEFAULT '''', ' +
      'detail TEXT NOT NULL DEFAULT '''', ' +
      'created_at INTEGER NOT NULL, ' +
      'PRIMARY KEY (message_id, position))',
    'CREATE INDEX idx_attachments_message ON attachments (message_id, position)'
  ];

  { v3: the attachment carries its own metadata, as JSON.

    The reference needs facts a human can identify the file by - the size above
    all - because the case that matters most is an UNREADABLE blob: a
    placeholder has to name the digest AND the dimensions, and the dimensions
    cannot come from a blob that cannot be read. So they live on the reference.

    WHY JSON AND NOT COLUMNS. `attachments` is a GENERIC file table: an entry
    can be an image, audio, a PDF. width/height are image facts and would be
    0/NULL for every other kind - a column per file type does not generalise,
    which is the same reasoning `blobs.metadata` follows. So this is one JSON
    column with the same shape convention:

        images:  width 1155, height 600   (as JSON keys)
        audio:   duration_ms 42000, channels 2

    Absent keys mean unknown. A URL source has no facts until something fetches
    it, and nothing does in v1.

    CHECK (json_valid(metadata)) is real validation: the vendored SQLite is
    3.53.4, where json_valid is built in. }
  Result[2].Version := 3;
  Result[2].Name := 'attachments carry their own metadata as JSON';
  Result[2].Statements := [
    'ALTER TABLE attachments ADD COLUMN metadata TEXT NOT NULL DEFAULT ''{}'' ' +
      'CHECK (json_valid(metadata))'
  ];
end;

end.
