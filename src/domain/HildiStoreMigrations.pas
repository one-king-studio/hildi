unit HildiStoreMigrations;
{ The schema, as data: every migration this store applies, in order.

  EXTRACTED FROM HildiStore (card #43) for one specific reason. The migration
  list is a SHARED MUTABLE RESOURCE: two lanes appending to one array in one
  file have already collided twice, and a collision is SILENT - a database
  already at version N skips a second migration numbered N with no error and no
  failing test. Keeping the schema in its own unit means a schema change touches
  a 570-line data file rather than competing for position in a 5,333-line class,
  and it makes the numbering checkable by a test that reads only this unit.

  NOT a split of TSqliteStore. The class still owns every query; this is the
  schema half, which is the part that was actually causing damage.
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

{ Every migration, oldest first. Versions must be unique and contiguous from 1:
  a gap means a database can never reach a later version, and a duplicate means
  one migration is skipped forever. TestMigrationVersionsAreUniqueAndContiguous
  pins both. }
function DefaultMigrations: TMigrationArray;

implementation

function DefaultMigrations: TMigrationArray;
begin
  Result := nil;
  SetLength(Result, 26);
  Result[0].Version := 1;
  Result[0].Name := 'session history';
  Result[0].Statements := [
    'CREATE TABLE credentials (' +
      'id INTEGER PRIMARY KEY CHECK (id = 1), ' +
      'device_id TEXT NOT NULL, ' +
      'token TEXT NOT NULL, ' +
      'endpoint TEXT NOT NULL, ' +
      'account_id TEXT NOT NULL)',
    'CREATE TABLE settings (' +
      'key TEXT PRIMARY KEY, ' +
      'value TEXT NOT NULL)',
    'CREATE TABLE workspaces (' +
      'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
      'path TEXT NOT NULL UNIQUE, ' +
      'created_at INTEGER NOT NULL)',
    'CREATE TABLE approvals (' +
      'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
      'effect INTEGER NOT NULL, ' +
      'scope INTEGER NOT NULL, ' +
      'workspace_id INTEGER NOT NULL DEFAULT 0, ' +
      'session_id TEXT NOT NULL DEFAULT '''', ' +
      'ref TEXT NOT NULL, ' +
      'params TEXT NOT NULL DEFAULT ''[]'', ' +
      'any_params INTEGER NOT NULL DEFAULT 0, ' +
      'created_at INTEGER NOT NULL, ' +
      'UNIQUE (effect, scope, workspace_id, session_id, ref, params, ' +
      'any_params))',
    'CREATE INDEX idx_approvals_scope ON approvals (scope, workspace_id, ' +
      'session_id)',
    'CREATE TABLE sessions (' +
      'id TEXT PRIMARY KEY, ' +
      'workspace_id INTEGER NOT NULL REFERENCES workspaces(id) ' +
      'ON DELETE CASCADE, ' +
      'created_at INTEGER NOT NULL, ' +
      'updated_at INTEGER NOT NULL)',
    'CREATE TABLE turns (' +
      'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
      'session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE, ' +
      'seq INTEGER NOT NULL, ' +
      'status INTEGER NOT NULL, ' +
      'finish_reason TEXT NOT NULL DEFAULT '''', ' +
      'error_code INTEGER NOT NULL DEFAULT 0, ' +
      'error_message TEXT NOT NULL DEFAULT '''', ' +
      'error_detail TEXT NOT NULL DEFAULT '''', ' +
      'request_count INTEGER NOT NULL DEFAULT 0, ' +
      'message_count INTEGER NOT NULL DEFAULT 0, ' +
      'prompt_tokens INTEGER NOT NULL DEFAULT 0, ' +
      'completion_tokens INTEGER NOT NULL DEFAULT 0, ' +
      'total_tokens INTEGER NOT NULL DEFAULT 0, ' +
      'cached_tokens INTEGER NOT NULL DEFAULT 0, ' +
      'reasoning_tokens INTEGER NOT NULL DEFAULT 0, ' +
      'created_at INTEGER NOT NULL, ' +
      'finished_at INTEGER NOT NULL DEFAULT 0, ' +
      'duration_ms INTEGER NOT NULL DEFAULT 0, ' +
      'UNIQUE (session_id, seq))',
    'CREATE INDEX idx_turns_session ON turns (session_id, seq)',
    'CREATE TABLE requests (' +
      'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
      'turn_id INTEGER NOT NULL REFERENCES turns(id) ON DELETE CASCADE, ' +
      'seq INTEGER NOT NULL, ' +
      'model TEXT NOT NULL DEFAULT '''', ' +
      'message_count INTEGER NOT NULL DEFAULT 0, ' +
      'finish_reason TEXT NOT NULL DEFAULT '''', ' +
      'ok INTEGER NOT NULL DEFAULT 0, ' +
      'error_code INTEGER NOT NULL DEFAULT 0, ' +
      'error_message TEXT NOT NULL DEFAULT '''', ' +
      'error_detail TEXT NOT NULL DEFAULT '''', ' +
      'prompt_tokens INTEGER NOT NULL DEFAULT 0, ' +
      'completion_tokens INTEGER NOT NULL DEFAULT 0, ' +
      'total_tokens INTEGER NOT NULL DEFAULT 0, ' +
      'cached_tokens INTEGER NOT NULL DEFAULT 0, ' +
      'reasoning_tokens INTEGER NOT NULL DEFAULT 0, ' +
      'created_at INTEGER NOT NULL, ' +
      'finished_at INTEGER NOT NULL DEFAULT 0, ' +
      'duration_ms INTEGER NOT NULL DEFAULT 0, ' +
      'first_token_ms INTEGER NOT NULL DEFAULT 0, ' +
      'UNIQUE (turn_id, seq))',
    'CREATE INDEX idx_requests_turn ON requests (turn_id, seq)',
    'CREATE TABLE messages (' +
      'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
      'session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE, ' +
      'turn_id INTEGER REFERENCES turns(id) ON DELETE CASCADE, ' +
      'request_id INTEGER REFERENCES requests(id) ON DELETE CASCADE, ' +
      'seq INTEGER NOT NULL, ' +
      'role INTEGER NOT NULL, ' +
      'content TEXT NOT NULL DEFAULT '''', ' +
      'tool_call_id TEXT NOT NULL DEFAULT '''', ' +
      'tool_name TEXT NOT NULL DEFAULT '''', ' +
      'tool_arguments TEXT NOT NULL DEFAULT '''', ' +
      'tool_reason TEXT NOT NULL DEFAULT '''', ' +
      'tool_ok INTEGER NOT NULL DEFAULT 0, ' +
      'created_at INTEGER NOT NULL, ' +
      'duration_ms INTEGER NOT NULL DEFAULT 0, ' +
      'UNIQUE (session_id, seq))',
    'CREATE INDEX idx_messages_session ON messages (session_id, seq)',
    'CREATE INDEX idx_messages_turn ON messages (turn_id, seq)',
    'CREATE INDEX idx_messages_request ON messages (request_id)'
  ];
  { v2: the live-runtime discovery row. Additive: v1 history is untouched. }
  Result[1].Version := 2;
  Result[1].Name := 'session runtimes';
  Result[1].Statements := [
    'CREATE TABLE session_runtimes (' +
      'session_id TEXT PRIMARY KEY REFERENCES sessions(id) ON DELETE CASCADE, ' +
      'pid INTEGER NOT NULL, ' +
      'socket_path TEXT NOT NULL, ' +
      'status INTEGER NOT NULL DEFAULT 0, ' +
      'started_at INTEGER NOT NULL, ' +
      'updated_at INTEGER NOT NULL)'
  ];
  { v3: MCP server config, scoped global/workspace/agent. Additive. }
  Result[2].Version := 3;
  Result[2].Name := 'mcp servers';
  Result[2].Statements := [
    'CREATE TABLE mcp_servers (' +
      'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
      'scope INTEGER NOT NULL, ' +
      'workspace_id INTEGER NOT NULL DEFAULT 0, ' +
      'agent_id TEXT NOT NULL DEFAULT '''', ' +
      'name TEXT NOT NULL, ' +
      'command TEXT NOT NULL, ' +
      'args TEXT NOT NULL DEFAULT ''[]'', ' +
      'env TEXT NOT NULL DEFAULT ''[]'', ' +
      'cwd TEXT NOT NULL DEFAULT '''', ' +
      'enabled INTEGER NOT NULL DEFAULT 1, ' +
      'list_timeout_ms INTEGER NOT NULL DEFAULT 0, ' +
      'call_timeout_ms INTEGER NOT NULL DEFAULT 0, ' +
      'created_at INTEGER NOT NULL, ' +
      'UNIQUE (scope, workspace_id, agent_id, name))',
    'CREATE INDEX idx_mcp_servers_scope ON mcp_servers ' +
      '(scope, workspace_id, agent_id)'
  ];
  { v4: subagent lineage. Additive: v3 history is untouched. }
  Result[3].Version := 4;
  Result[3].Name := 'subagent lineage';
  Result[3].Statements := [
    'ALTER TABLE sessions ADD COLUMN parent_session_id TEXT NOT NULL ' +
      'DEFAULT ''''',
    'ALTER TABLE sessions ADD COLUMN depth INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE sessions ADD COLUMN label TEXT NOT NULL DEFAULT ''''',
    'CREATE INDEX idx_sessions_parent ON sessions (parent_session_id)',
    'ALTER TABLE messages ADD COLUMN ref_session_id TEXT NOT NULL DEFAULT '''''
  ];
  { v5: the ambient message's producing-task identity (label + source).
    Additive: v4 history is untouched. }
  Result[4].Version := 5;
  Result[4].Name := 'ambient task identity';
  Result[4].Statements := [
    'ALTER TABLE messages ADD COLUMN label TEXT NOT NULL DEFAULT ''''',
    'ALTER TABLE messages ADD COLUMN source TEXT NOT NULL DEFAULT '''''
  ];
  { v6: the ambient message's outcome status. Additive. }
  Result[5].Version := 6;
  Result[5].Name := 'ambient status';
  Result[5].Statements := [
    'ALTER TABLE messages ADD COLUMN status TEXT NOT NULL DEFAULT '''''
  ];
  { v7: HTTP transport for MCP servers. Additive columns. (Renumbered from v4
    during the rebase: main took v4-v6 for subagents.) }
  Result[6].Version := 7;
  Result[6].Name := 'mcp http transport';
  Result[6].Statements := [
    'ALTER TABLE mcp_servers ADD COLUMN transport INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE mcp_servers ADD COLUMN url TEXT NOT NULL DEFAULT ''''',
    'ALTER TABLE mcp_servers ADD COLUMN headers TEXT NOT NULL DEFAULT ''[]'''
  ];
  { v8: OAuth tokens for MCP servers, keyed like the config row. Additive.
    (Renumbered from v5 during the rebase: main took v4-v6 for subagents.) }
  Result[7].Version := 8;
  Result[7].Name := 'mcp oauth tokens';
  Result[7].Statements := [
    'CREATE TABLE mcp_oauth_tokens (' +
      'scope INTEGER NOT NULL, ' +
      'workspace_id INTEGER NOT NULL DEFAULT 0, ' +
      'server_name TEXT NOT NULL, ' +
      'client_id TEXT NOT NULL DEFAULT '''', ' +
      'client_secret TEXT NOT NULL DEFAULT '''', ' +
      'access_token TEXT NOT NULL DEFAULT '''', ' +
      'refresh_token TEXT NOT NULL DEFAULT '''', ' +
      'expires_at INTEGER NOT NULL DEFAULT 0, ' +
      'token_scope TEXT NOT NULL DEFAULT '''', ' +
      'updated_at INTEGER NOT NULL, ' +
      'UNIQUE (scope, workspace_id, server_name))'
  ];
  { v9: context-checkpoint checkpoints (keyframes) and a whole-session FTS5 index.
    Additive. FTS5 requires SQLITE_ENABLE_FTS5 at build time. }
  Result[8].Version := 9;
  Result[8].Name := 'context checkpoints and fts';
  Result[8].Statements := [
    'CREATE TABLE session_checkpoints (' +
      'session_id TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE, ' +
      'seq INTEGER NOT NULL, ' +
      'summary TEXT NOT NULL, ' +
      'created_at INTEGER NOT NULL, ' +
      'PRIMARY KEY (session_id, seq))',
    'CREATE VIRTUAL TABLE messages_fts USING fts5(' +
      'content, tool_reason, tool_name, tool_arguments, label, ' +
      'session_id UNINDEXED, message_id UNINDEXED, tokenize=''unicode61'')',
    'INSERT INTO messages_fts ' +
      '(content, tool_reason, tool_name, tool_arguments, label, session_id, ' +
      'message_id) ' +
      'SELECT content, tool_reason, tool_name, tool_arguments, label, ' +
      'session_id, id FROM messages'
  ];
  { v10: reply metadata - a session title (extracted + an operator override) and
    the per-reply keyword set. Additive. }
  Result[9].Version := 10;
  Result[9].Name := 'reply metadata';
  Result[9].Statements := [
    'ALTER TABLE sessions ADD COLUMN title TEXT NOT NULL DEFAULT ''''',
    'ALTER TABLE sessions ADD COLUMN title_override TEXT NOT NULL DEFAULT ''''',
    'CREATE TABLE reply_keywords (' +
      'message_id INTEGER NOT NULL REFERENCES messages(id) ON DELETE CASCADE, ' +
      'keyword TEXT NOT NULL, ' +
      'PRIMARY KEY (message_id, keyword))',
    'CREATE INDEX idx_reply_keywords_keyword ON reply_keywords (keyword)'
  ];
  { v11: session lifecycle flags for the /sessions modal. Additive. }
  Result[10].Version := 11;
  Result[10].Name := 'session lifecycle flags';
  Result[10].Statements := [
    'ALTER TABLE sessions ADD COLUMN pinned INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE sessions ADD COLUMN archived INTEGER NOT NULL DEFAULT 0'
  ];
  { v12: approval path scoping - directory/extension dimensions on a rule.
    SQLite cannot ALTER a UNIQUE constraint in place, so the table is rebuilt
    with the extended UNIQUE; existing rows keep their exact meaning (the new
    columns default to ''). }
  Result[11].Version := 12;
  Result[11].Name := 'approval path scoping';
  Result[11].Statements := [
    'CREATE TABLE approvals_new (' +
      'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
      'effect INTEGER NOT NULL, ' +
      'scope INTEGER NOT NULL, ' +
      'workspace_id INTEGER NOT NULL DEFAULT 0, ' +
      'session_id TEXT NOT NULL DEFAULT '''', ' +
      'ref TEXT NOT NULL, ' +
      'params TEXT NOT NULL DEFAULT ''[]'', ' +
      'any_params INTEGER NOT NULL DEFAULT 0, ' +
      'directory TEXT NOT NULL DEFAULT '''', ' +
      'extension TEXT NOT NULL DEFAULT '''', ' +
      'created_at INTEGER NOT NULL, ' +
      'UNIQUE (effect, scope, workspace_id, session_id, ref, params, ' +
      'any_params, directory, extension))',
    'INSERT INTO approvals_new ' +
      '(id, effect, scope, workspace_id, session_id, ref, params, any_params, ' +
      'directory, extension, created_at) ' +
      'SELECT id, effect, scope, workspace_id, session_id, ref, params, ' +
      'any_params, '''', '''', created_at FROM approvals',
    'DROP TABLE approvals',
    'ALTER TABLE approvals_new RENAME TO approvals',
    'CREATE INDEX idx_approvals_scope ON approvals (scope, workspace_id, ' +
      'session_id)'
  ];
  { v13: the workspace change log (src/changes). Additive: two new tables.
    Two hashes per transition is what makes a stored patch stateless - it
    applies or it refuses - and keyframes bound replay so a restore never walks
    the whole history. }
  Result[12].Version := 13;
  Result[12].Name := 'workspace change log';
  Result[12].Statements := [
    'CREATE TABLE file_changes (' +
      'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
      'workspace_id INTEGER NOT NULL, ' +
      'session_id TEXT NOT NULL DEFAULT '''', ' +
      'turn_id INTEGER NOT NULL DEFAULT 0, ' +
      'message_id INTEGER NOT NULL DEFAULT 0, ' +
      'path TEXT NOT NULL, ' +
      'kind INTEGER NOT NULL, ' +
      'before_hash TEXT NOT NULL DEFAULT '''', ' +
      'after_hash TEXT NOT NULL DEFAULT '''', ' +
      'patch TEXT NOT NULL DEFAULT '''', ' +
      'patch_bytes INTEGER NOT NULL DEFAULT 0, ' +
      'capped INTEGER NOT NULL DEFAULT 0, ' +
      'before_size INTEGER NOT NULL DEFAULT 0, ' +
      'after_size INTEGER NOT NULL DEFAULT 0, ' +
      'source INTEGER NOT NULL DEFAULT 0, ' +
      'external_session TEXT NOT NULL DEFAULT '''', ' +
      'created_at INTEGER NOT NULL)',
    'CREATE INDEX idx_changes_ws_path ON file_changes (workspace_id, path, id)',
    'CREATE INDEX idx_changes_session ON file_changes (session_id, id)',
    'CREATE INDEX idx_changes_message ON file_changes (message_id)',
    'CREATE TABLE file_keyframes (' +
      'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
      'workspace_id INTEGER NOT NULL, ' +
      'path TEXT NOT NULL, ' +
      'hash TEXT NOT NULL, ' +
      'content TEXT NOT NULL, ' +
      'through_change_id INTEGER NOT NULL, ' +
      'created_at INTEGER NOT NULL)',
    'CREATE UNIQUE INDEX idx_keyframe_at ON file_keyframes ' +
      '(workspace_id, path, through_change_id)'
  ];
  { v14: the workspace board (src/HildiBoard). Additive. Append-only
    by design: a correction supersedes via a pointer, never an update, so a topic
    keeps both a current truth and its history. }
  Result[13].Version := 14;
  Result[13].Name := 'workspace board';
  Result[13].Statements := [
    'CREATE TABLE board_entries (' +
      'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
      'workspace_id INTEGER NOT NULL, ' +
      'from_session TEXT NOT NULL DEFAULT '''', ' +
      'from_label TEXT NOT NULL DEFAULT '''', ' +
      'kind INTEGER NOT NULL, ' +
      'topic TEXT NOT NULL, ' +
      'title TEXT NOT NULL, ' +
      'body TEXT NOT NULL DEFAULT '''', ' +
      'reply_to INTEGER NOT NULL DEFAULT 0, ' +
      'supersedes INTEGER NOT NULL DEFAULT 0, ' +
      'paths TEXT NOT NULL DEFAULT '''', ' +
      'deleted_at INTEGER NOT NULL DEFAULT 0, ' +
      'deleted_by TEXT NOT NULL DEFAULT '''', ' +
      'pinned INTEGER NOT NULL DEFAULT 0, ' +
      'created_at INTEGER NOT NULL)',
    'CREATE INDEX idx_board_ws_topic ON board_entries (workspace_id, topic, id)',
    'CREATE INDEX idx_board_ws_kind ON board_entries (workspace_id, kind, id)',
    'CREATE TABLE board_reads (' +
      'session_id TEXT PRIMARY KEY, ' +
      'last_id INTEGER NOT NULL DEFAULT 0)',
    'CREATE TABLE board_lock (' +
      'workspace_id INTEGER NOT NULL, ' +
      'topic TEXT NOT NULL, ' +
      'locked_by TEXT NOT NULL, ' +
      'locked_at INTEGER NOT NULL, ' +
      'PRIMARY KEY (workspace_id, topic))',
    { Search spans messages and the board with one vocabulary, the same way the
      messages index does. }
    'CREATE VIRTUAL TABLE board_fts USING fts5(' +
      'title, body, topic, session_id UNINDEXED, entry_id UNINDEXED)'
  ];
  { v15: the task list (src/HildiTasks). Additive. Mutable state, by
    contrast with the board: a card's status changes and the change is the point.
    One level of nesting is enforced in code, not by the schema, because the
    refusal needs a message. }
  Result[14].Version := 15;
  Result[14].Name := 'task list';
  Result[14].Statements := [
    'CREATE TABLE task_cards (' +
      'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
      'workspace_id INTEGER NOT NULL, ' +
      'title TEXT NOT NULL, ' +
      'body TEXT NOT NULL DEFAULT '''', ' +
      'status INTEGER NOT NULL DEFAULT 0, ' +
      'claimed_by TEXT NOT NULL DEFAULT '''', ' +
      'claimed_at INTEGER NOT NULL DEFAULT 0, ' +
      'status_at INTEGER NOT NULL DEFAULT 0, ' +
      'blocked_on_id INTEGER NOT NULL DEFAULT 0, ' +
      'blocked_on_kind INTEGER NOT NULL DEFAULT 0, ' +
      'parent INTEGER NOT NULL DEFAULT 0, ' +
      'position INTEGER NOT NULL DEFAULT 0, ' +
      'from_session TEXT NOT NULL DEFAULT '''', ' +
      'from_label TEXT NOT NULL DEFAULT '''', ' +
      'done_note TEXT NOT NULL DEFAULT '''', ' +
      'created_at INTEGER NOT NULL, ' +
      'updated_at INTEGER NOT NULL)',
    'CREATE INDEX idx_tasks_ws_status ON task_cards (workspace_id, status, ' +
      'position)',
    'CREATE INDEX idx_tasks_ws_parent ON task_cards (workspace_id, parent)',
    'CREATE INDEX idx_tasks_ws_claim ON task_cards (workspace_id, claimed_by)'
  ];
  { v16: when a board read cursor last moved. Additive.

    A cursor records WHERE a session had read to; without a timestamp it cannot
    say WHEN. That matters for revival: a session returning after days must be
    told it was away, not left believing it is current. 0 = never stamped (an
    existing row from before this migration), which reads as "unknown", not "now". }
  Result[15].Version := 16;
  Result[15].Name := 'board cursor last seen';
  Result[15].Statements := [
    'ALTER TABLE board_reads ADD COLUMN last_seen_at INTEGER NOT NULL DEFAULT 0'
  ];

  { v17: net rows. A turn that edits one path three times must not present three
    diffs - patches that undo each other read as a large change. The recorder
    also writes one folded row per path at the turn boundary, carrying
    diff(first before, last after). is_net distinguishes the two kinds so a
    summary reads only net rows and a call drill-down reads only per-call rows;
    without the flag they would double-count. Additive: every existing row is a
    per-call row, which is what DEFAULT 0 says. }
  Result[16].Version := 17;
  Result[16].Name := 'net change rows';
  Result[16].Statements := [
    'ALTER TABLE file_changes ADD COLUMN is_net INTEGER NOT NULL DEFAULT 0',
    'CREATE INDEX idx_changes_turn ON file_changes (workspace_id, turn_id, is_net)'
  ];

  { v18: a bucket column on approvals. Additive.

    A bucket rule is coarse by design and carries an EMPTY ref - that is what
    makes it match any command of its effect class rather than one binary. But
    the approvals table required a non-empty ref, so every bucket grant failed to
    persist with "approval ref is required". The matching logic worked; nothing
    could store it.

    A bucket grant is identified by the bucket alone, so ref stays '' for those
    rows and this column carries the discriminator. 0 = an ordinary ref-keyed
    rule, which is every existing row. }
  Result[17].Version := 18;
  Result[17].Name := 'approval buckets';
  Result[17].Statements := [
    'ALTER TABLE approvals ADD COLUMN bucket INTEGER NOT NULL DEFAULT 0',
    'CREATE INDEX idx_approvals_bucket ON approvals (bucket)'
  ];

  { v19: mark a turn's change rows as reverted. An undone turn is soft-deleted,
    so its rows stay in the log; without a marker the history dialog would offer
    a turn whose files are already back at the pre-turn state, and reverting it
    again would fail the CAS with a conflict instead of reading "already
    undone". Additive: 0 means "still in effect", which is every existing row. }
  Result[18].Version := 19;
  Result[18].Name := 'reverted change rows';
  Result[18].Statements := [
    'ALTER TABLE file_changes ADD COLUMN reverted_at INTEGER NOT NULL DEFAULT 0',
    'CREATE INDEX idx_changes_turn_live ON file_changes (turn_id, reverted_at)'
  ];

  { v20: the redo window's floor.

    An undo opens a redo window over the suffix it took away. A NEW PROMPT
    ABANDONS that future - the operator moved on - so the window must close.
    Whether a turn is still redoable cannot be derived from its status, because
    the spec says abandoned turns KEEP tsUndone (the record still shows the work
    happened and that it was later undone). Without a recorded floor, a later
    /redo would happily re-apply work the operator abandoned several prompts
    ago: undo 5, prompt, undo 2, redo, and the redone suffix would begin at the
    original 5.

    So a session carries the id below which no undo is redoable. 0 means "no
    floor", which is every existing session and is the correct default: a
    session that never prompted after an undo has an open window. Additive. }
  Result[19].Version := 20;
  Result[19].Name := 'redo floor';
  Result[19].Statements := [
    'ALTER TABLE sessions ADD COLUMN redo_floor INTEGER NOT NULL DEFAULT 0'
  ];
  { The turn's SUMMARY, stored ON the turn rather than dug out of its assistant
    reply. The reply carries the frontmatter title and keywords, but reading them
    back meant finding that message and re-parsing it on every render - the same
    information the turn already records metrics for. Storing it makes recall a
    column read and makes it searchable. }
  Result[20].Version := 21;
  Result[20].Name := 'turn summary on the turn';
  Result[20].Statements := [
    'ALTER TABLE turns ADD COLUMN summary_title TEXT NOT NULL DEFAULT ''''',
    'ALTER TABLE turns ADD COLUMN summary_keywords TEXT NOT NULL DEFAULT ''''',
    { A turn's OWN search index. messages_fts indexes conversation content; a
      turn's title and keywords are metadata about the turn, and an operator
      searching for what they did wants the turn, not the message that happened
      to contain the words. }
    'CREATE VIRTUAL TABLE turns_fts USING fts5(' +
      'summary_title, summary_keywords, session_id UNINDEXED, ' +
      'turn_id UNINDEXED, tokenize=''unicode61'')',
    'INSERT INTO turns_fts ' +
      '(summary_title, summary_keywords, session_id, turn_id) ' +
      'SELECT summary_title, summary_keywords, session_id, id FROM turns'
  ];
  { v22: a human-facing label, a "when to use this" description, and a learned
    auth requirement on an MCP server. All additive and defaulting to a neutral
    value, so every existing row stays valid. The description is not decoration:
    it reaches the model via the harness context (see TMcpProvider.StatusText),
    so tool selection is informed rather than guessed from the server's name.

    Renumbered from 21: main claimed 21 for the turn summary while this branch
    was open, and a DUPLICATE version number is silently skipped by a database
    already at that version, so the columns would never be added. }
  Result[21].Version := 22;
  Result[21].Name := 'mcp label, description and auth';
  Result[21].Statements := [
    'ALTER TABLE mcp_servers ADD COLUMN label TEXT NOT NULL DEFAULT ''''',
    'ALTER TABLE mcp_servers ADD COLUMN description TEXT NOT NULL DEFAULT ''''',
    'ALTER TABLE mcp_servers ADD COLUMN auth INTEGER NOT NULL DEFAULT 0'
  ];
  { PROVIDERS: a named provider definition, so the endpoint, model and request
    parameters stop living only in the environment.

    Numbered 23 and placed at INDEX 22: the MCP lane took version 22 at index
    21, and both lanes independently wrote to Result[21]. A merge that kept both
    lines would have silently dropped one - the array is positional, so two
    blocks at one index means one never runs, with no error and no failing test.

    EVERY PARAMETER COLUMN IS NULLABLE ON PURPOSE. NULL is the SQL spelling of
    the request-parameter tri-state: absent means "omit the key, let the provider
    decide". The obvious `NOT NULL DEFAULT 0` would make every provider a
    zero-temperature provider, which is a real and very different setting.

    `active` carries a PARTIAL UNIQUE INDEX rather than a convention: at most one
    row may have active = 1, enforced by the database instead of by code that
    remembers to clear the old flag. }
  Result[22].Version := 23;
  Result[22].Name := 'providers, agents and request provenance';
  Result[22].Statements := [
    { --- a connection ------------------------------------------------- }
    'CREATE TABLE providers (' +
      'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
      'name TEXT NOT NULL UNIQUE, ' +
      'provider TEXT NOT NULL DEFAULT '''', ' +
      'endpoint TEXT NOT NULL DEFAULT '''', ' +
      'model TEXT NOT NULL DEFAULT '''', ' +
      'active INTEGER NOT NULL DEFAULT 0, ' +
      'created_at INTEGER NOT NULL, ' +
      'updated_at INTEGER NOT NULL, ' +
      'last_used_at INTEGER NOT NULL DEFAULT 0)',
    'CREATE UNIQUE INDEX idx_providers_one_active ON providers (active) ' +
      'WHERE active = 1',
    { --- a behaviour --------------------------------------------------- }
    { NULLABLE parameter columns: NULL is the SQL spelling of "omit the key from
      the request". NOT NULL DEFAULT 0 would make every agent a zero-temperature
      agent, which is a real and very different setting. }
    'CREATE TABLE agents (' +
      'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
      'name TEXT NOT NULL UNIQUE, ' +
      'provider_name TEXT NOT NULL DEFAULT '''', ' +
      'model TEXT NOT NULL DEFAULT '''', ' +
      'system_prompt TEXT NOT NULL DEFAULT '''', ' +
      'reasoning_effort TEXT NOT NULL DEFAULT '''', ' +
      'tier TEXT NOT NULL DEFAULT '''', ' +
      'temperature REAL, ' +
      'top_p REAL, ' +
      'max_tokens INTEGER, ' +
      'frequency_penalty REAL, ' +
      'presence_penalty REAL, ' +
      'seed INTEGER, ' +
      'stop TEXT NOT NULL DEFAULT ''[]'', ' +
      'active INTEGER NOT NULL DEFAULT 0, ' +
      'created_at INTEGER NOT NULL, ' +
      'updated_at INTEGER NOT NULL)',
    'CREATE UNIQUE INDEX idx_agents_one_active ON agents (active) ' +
      'WHERE active = 1',
    { The built-in agent arrives ACTIVE: an install with agents and none active
      resolves to nothing, and every session already runs on this behaviour. }
    'INSERT INTO agents (name, provider_name, model, system_prompt, active, ' +
      'created_at, updated_at) ' +
      'VALUES (''hildi'', '''', '''', '''', 1, 0, 0)',
    { --- what a request actually recorded ------------------------------ }
    { Per REQUEST, because a provider can change mid-session. This is HISTORY -
      what ran - as distinct from an agent, which is what you intend. }
    'ALTER TABLE requests ADD COLUMN provider TEXT NOT NULL DEFAULT ''''',
    'ALTER TABLE requests ADD COLUMN parameters TEXT NOT NULL DEFAULT ''''',
    'ALTER TABLE requests ADD COLUMN agent_name TEXT NOT NULL DEFAULT ''''',
    { On the TURN as well, so a summary can report what ran without joining
      requests. }
    'ALTER TABLE turns ADD COLUMN provider TEXT NOT NULL DEFAULT ''''',
    'ALTER TABLE turns ADD COLUMN agent_name TEXT NOT NULL DEFAULT ''''',
    'ALTER TABLE turns ADD COLUMN model TEXT NOT NULL DEFAULT '''''
  ];
  { MCP TIMEOUTS: clear values that were never CHOSEN.

    A row's list/call timeout wins over the client default, and 0 means "use the
    default". Stored rows carry 60000/180000 - which are exactly the old
    compiled-in defaults and the mcp_smoke example's hardcoded pair - so the new
    5s/20s defaults never applied to them, and a hung server still took a minute
    to report. The operator asked for 5s and got 60.

    Zero only those two exact pairs: a value that differs was deliberately set
    by someone and is left alone. This is a one-way data fix, so it is narrow on
    purpose. }
  Result[23].Version := 24;
  Result[23].Name := 'mcp timeouts reset to the client default';
  Result[23].Statements := [
    'UPDATE mcp_servers SET list_timeout_ms = 0 ' +
      'WHERE list_timeout_ms = 60000',
    'UPDATE mcp_servers SET call_timeout_ms = 0 ' +
      'WHERE call_timeout_ms = 180000'
  ];

  { v25: rebuild approvals so BUCKET is part of the uniqueness key.

    v12 created the constraint without a bucket column, and v18's
    ALTER TABLE ADD COLUMN cannot change a constraint. A bucket rule's identity
    IS its bucket - ref is empty, directory/extension are empty - so two
    different bucket grants were byte-identical across every constrained column.
    SaveApproval's INSERT OR IGNORE then discarded the second one SILENTLY: the
    dialog said "always allow WRITES", nothing was stored, and the operator was
    asked again. Rebuild rather than ALTER, exactly as v12 did for
    directory/extension. }
  Result[24].Version := 25;
  Result[24].Name := 'approvals unique includes bucket';
  Result[24].Statements := [
    'CREATE TABLE approvals_new (' +
      'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
      'effect INTEGER NOT NULL, ' +
      'scope INTEGER NOT NULL, ' +
      'workspace_id INTEGER NOT NULL DEFAULT 0, ' +
      'session_id TEXT NOT NULL DEFAULT '''', ' +
      'ref TEXT NOT NULL, ' +
      'params TEXT NOT NULL DEFAULT ''[]'', ' +
      'any_params INTEGER NOT NULL DEFAULT 0, ' +
      'directory TEXT NOT NULL DEFAULT '''', ' +
      'extension TEXT NOT NULL DEFAULT '''', ' +
      'bucket INTEGER NOT NULL DEFAULT 0, ' +
      'created_at INTEGER NOT NULL, ' +
      'UNIQUE (effect, scope, workspace_id, session_id, ref, params, ' +
      'any_params, directory, extension, bucket))',
    'INSERT INTO approvals_new ' +
      '(id, effect, scope, workspace_id, session_id, ref, params, any_params, ' +
      'directory, extension, bucket, created_at) ' +
      'SELECT id, effect, scope, workspace_id, session_id, ref, params, ' +
      'any_params, directory, extension, bucket, created_at FROM approvals',
    'DROP TABLE approvals',
    'ALTER TABLE approvals_new RENAME TO approvals',
    'CREATE INDEX idx_approvals_scope ON approvals (scope, workspace_id, ' +
      'session_id)',
    'CREATE INDEX idx_approvals_bucket ON approvals (bucket)'
  ];

  { v26: exact-directory grants.

    A directory grant has always covered the SUBTREE. The directory-access ask
    needs "this directory only" as a distinct answer, and that difference is part
    of a rule's IDENTITY - the same directory granted exactly and granted as a
    subtree are two different grants. So this is a REBUILD, not an ADD COLUMN:
    the column must be in the UNIQUE key, or the second of the two would be
    silently discarded by INSERT OR IGNORE, which is exactly the bucket bug
    (v25) again, one column over. }
  Result[25].Version := 26;
  Result[25].Name := 'approvals exact-directory grants';
  Result[25].Statements := [
    'CREATE TABLE approvals_new (' +
      'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
      'effect INTEGER NOT NULL, ' +
      'scope INTEGER NOT NULL, ' +
      'workspace_id INTEGER NOT NULL DEFAULT 0, ' +
      'session_id TEXT NOT NULL DEFAULT '''', ' +
      'ref TEXT NOT NULL, ' +
      'params TEXT NOT NULL DEFAULT ''[]'', ' +
      'any_params INTEGER NOT NULL DEFAULT 0, ' +
      'directory TEXT NOT NULL DEFAULT '''', ' +
      'extension TEXT NOT NULL DEFAULT '''', ' +
      'exact_directory INTEGER NOT NULL DEFAULT 0, ' +
      'bucket INTEGER NOT NULL DEFAULT 0, ' +
      'created_at INTEGER NOT NULL, ' +
      'UNIQUE (effect, scope, workspace_id, session_id, ref, params, ' +
      'any_params, directory, extension, exact_directory, bucket))',
    'INSERT INTO approvals_new ' +
      '(id, effect, scope, workspace_id, session_id, ref, params, any_params, ' +
      'directory, extension, exact_directory, bucket, created_at) ' +
      'SELECT id, effect, scope, workspace_id, session_id, ref, params, ' +
      'any_params, directory, extension, 0, bucket, created_at FROM approvals',
    'DROP TABLE approvals',
    'ALTER TABLE approvals_new RENAME TO approvals',
    'CREATE INDEX idx_approvals_scope ON approvals (scope, workspace_id, ' +
      'session_id)',
    'CREATE INDEX idx_approvals_bucket ON approvals (bucket)'
  ];
end;

end.
