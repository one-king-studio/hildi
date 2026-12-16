# Component Specification: Multimodal Content v1

**Related Feature:** [FEATURE.md](FEATURE.md)
**Amended:** 2026-12-12 — attachments are a separate table, not message parts. See
[Amendment](#amendment-1-attachments-not-message-parts).

## Purpose

Let a message carry an optional set of image attachments, store the image bytes
**once** in a content-addressed blob table, and hydrate them into a provider
request only at send time.

Three concerns, deliberately separated so none of them leaks into the others:

| Concern | Owner | Must not know about |
| --- | --- | --- |
| What a message *is* | `src/llm/LLMClient.pas` | the store, the TUI, the loop |
| Where the bytes *live* | `src/domain/` (new `HildiBlobs.pas`) | the wire format |
| What the model *sees* | the request builder | SQLite |

The `src/llm/` library stays standalone: the request builder receives
already-hydrated bytes and never opens the store. The existing `llm-standalone`
isolation gate must keep passing with no new `-Fu` paths.

## Requirements

### Functional

- [ ] A message's text stays in `Content`, authoritative and always populated.
- [ ] A message gains an optional ordered attachment list; empty is the common
      case and takes the identical code path.
- [ ] **A message with no attachments serializes `content` as a JSON string,
      byte-identically to today.**
- [ ] A message with attachments serializes `content` as an array: one
      `{"type":"text"}` part carrying `Content`, then one part per attachment,
      in order.
- [ ] Image bytes are stored by `sha256` digest; storing twice stores once.
- [ ] A reference can be a blob digest or a remote `https` URL.
- [ ] A reference that cannot be resolved becomes a text placeholder **on the
      wire**, naming the digest and the reason — never a dropped attachment,
      never a request failure.
- [ ] A stored message reloaded from the store reconstructs its attachments.
- [ ] No TUI is required to attach an image (the first consumer is headless).

### Non-Functional

- **Performance:** a text-only request allocates nothing extra and produces
  identical bytes. A 2 MB PNG must not be held after its request completes.
- **Reliability:** no leaks under `make test-leak`; a failed blob read is a
  placeholder, not an exception past the request boundary.
- **Portability:** macOS + Linux, FPC 3.3.1. `fcl-base/base64` only; no new
  third-party units.

## Contracts & Interfaces

> Types only. The implementer decides the bodies.

### Attachments

There is no part union. `Content` is the text; attachments are things hanging off
a message. A union existed only to put text and images in one list, and once text
stays in `Content` there is nothing to union.

```pascal
type
  { Where an image's bytes come from. }
  TAttachmentSource = (
    asBlob,      // a digest into the blob store; hydrated at send time
    asUrl        // an https URL, passed through untouched
  );

  TAttachment = record
    Source: TAttachmentSource;
    { asBlob: lowercase hex sha256. asUrl: https URL as given. }
    Ref: string;
    { 'low' | 'default' | 'high' | '' (omit the field). Provider-specific;
      unknown values are passed through, never validated here. }
    Detail: string;
    { Display-only, for the transcript. Unknown until the blob is read, so a
      reference may carry 0x0. }
    Width, Height: Integer;
    MimeType: string;           // 'image/png', 'image/jpeg'
  end;

  TAttachmentArray = array of TAttachment;
```

### The message

```pascal
  TChatMessage = record
    Role: TChatRole;
    { The message text. Always the real text - never a placeholder, never
      machine noise. For a message with no attachments this is the whole wire
      payload, exactly as today. }
    Content: string;
    { Additive. Empty means "no attachments" - the pre-existing shape, and the
      common case, which must take the identical code path. }
    Attachments: TAttachmentArray;
    ToolCallId: string;
    ToolCalls: array of TChatToolCall;
    ToolName: string;
    ToolOk: Boolean;
    DurationMs: Int64;
  end;
```

**Invariant, and the only one that matters:** if `Attachments` is empty, the
message is text-only and every consumer behaves as it does today. There is no
second source of truth for the text, so there is nothing to keep in sync.

### Wire format

| Attachments | `content` |
| --- | --- |
| none | `"the text"` — a JSON **string** |
| one or more | `[{"type":"text","text":"the text"}, {"type":"image_url",...}, ...]` |

The array form always leads with the text part, then the attachments in order.
This is a deliberate compatibility baseline: `string` is understood by every
OpenAI-compatible endpoint, while array support is only verified for Fireworks.
A text-only request never changes shape, so no existing install can regress.

Each image part:

```json
{"type": "image_url", "image_url": {"url": "data:image/png;base64,...", "detail": "high"}}
```

`detail` is omitted when `''`.

### Blob store

```pascal
type
  TBlobRef = record
    Digest: string;             // lowercase hex sha256 of the STORED bytes
    MimeType: string;
    Bytes: Integer;             // size of the stored bytes; never used to allocate
    { Type-specific facts, JSON. For an image: {"width":1568,"height":882}.
      Absent keys mean unknown; '' and '{}' are equivalent. }
    MetadataJson: string;
    OrigDigest: string;         // sha256 of the original, '' when never derived
  end;

  TBlobError = (
    beNone,
    beNotFound,                 // digest has no blob
    beReadFailed,               // file/DB I/O failure
    beTooLarge,                 // exceeds the configured cap
    beUnsupportedType           // not an image mime type
  );

  { Owned by the store's connection; not thread-safe on its own. }
  TBlobStore = class
  public
    { Stores bytes and returns their ref. A duplicate digest is a no-op
      returning the same ref. `AData` is the bytes EXACTLY as stored - the
      caller optimizes or rejects before calling; this function never rewrites
      content. Truth: one digest, one byte sequence, forever. }
    function Put(const AData: string; const AMimeType: string;
      const AMetadataJson: string; const AOrigDigest: string;
      AOrigBytes: Integer; const AOrigMetadataJson: string;
      out ARef: TBlobRef; out AError: TBlobError): Boolean;

    { Loads the bytes FOR ONE REQUEST. The caller must not retain them. }
    function Get(const ADigest: string; out AData: string;
      out ARef: TBlobRef; out AError: TBlobError): Boolean;

    function Exists(const ADigest: string): Boolean;

    { Find a blob already derived from this original, so a repeat attach can
      skip decode+rescale. Matches blobs.orig_digest, which is recorded on every
      optimized row. False simply means "never seen"; the caller then derives
      and stores as usual. }
    function ByOriginalDigest(const AOrigDigest: string;
      out ADigest: string): Boolean;
  end;
```

### Hydration — where the library boundary is

```pascal
type
  { Implemented by the DOMAIN layer, passed into the llm layer. This is the
    seam that keeps src/llm/ from depending on the store: the client asks for
    bytes, it never looks them up. }
  IImageResolver = interface
    ['{00000000-0000-0000-0000-000000000000}']  // guid assigned at implementation
    { Resolve a source to a data URI ('data:image/png;base64,...') or an https
      URL. Returns False with a human-readable reason on failure; the request
      builder turns that into a placeholder part, never an error. }
    function Resolve(const AAttachment: TAttachment;
      out AUrl, AReason: string): Boolean;
  end;
```

`TChatRequest` gains a single optional field:

```pascal
    { nil is the default and means "no image attachments, or fail every one to a
      placeholder". A text-only request never calls it. }
    ImageResolver: IImageResolver;
```

## Architecture

### Prior Art & Reuse

Apply the Ponytail ladder before writing anything:

| Need | Already exists | Build |
| --- | --- | --- |
| Hashing bytes | `HildiHash.Sha256Hex`, `Sha256File` | nothing |
| Base64 | `fcl-base/base64` (`base64.ppu`, installed) | nothing |
| Binary/text in SQLite | `HildiStore` already binds text and int64 | a table |
| Provider wire format | Fireworks/OpenAI `ChatMessageContent` | the JSON branch |
| Attachment lists | FPC dynamic arrays | nothing |
| A resolver seam | the `ISurface`, `IClipboard` precedent in `src/tui/core` | one interface |

Nothing here requires a new dependency. The only genuinely new code is the
attachment record, the two tables, the serializer branch, and the placeholder
path.

### Component Boundaries

- **`src/llm/LLMClient.pas`** — owns `TAttachment`, the `Attachments` field, and
  the serializer branch. Depends on `IImageResolver` (an interface it declares)
  and nothing else new. **Does not** know about SQLite or the TUI, so
  `llm-standalone` and the boundary ratchet are unaffected.
- **`src/domain/HildiBlobs.pas`** (new) — owns the `blobs` table, `Put`/`Get`,
  size caps, and mime sniffing. Implements `IImageResolver`.
- **`src/domain/HildiStore.pas`** — schema migration, `Append` writes attachment
  rows, `Load` reconstructs them.
- **`src/domain/HildiAgent.pas`** — `FinishCall` and the batch appenders may
  produce an attachment; the prompt builder attaches the resolver.

### Database

Two new tables. `messages` gains no column.

```sql
-- ONE row per distinct optimized (stored) blob. The original is never stored;
-- its facts are recorded on the same row. See Amendment 5.
CREATE TABLE blobs (
  digest        TEXT PRIMARY KEY,   -- sha256 of `data` (the OPTIMIZED bytes)
  mime          TEXT NOT NULL,      -- mime of `data`
  data          BLOB NOT NULL,      -- the optimized bytes; this is what is sent
  bytes         INTEGER NOT NULL,   -- length of `data`
  -- Everything type-specific lives here, because `data` is a generic blob and
  -- a column per file type does not generalise: images have width/height,
  -- audio has duration_hz/channels, video has fps/frames. See Amendment 6.
  -- Shape for images in v1: {"width":1568,"height":882}
  metadata      TEXT NOT NULL DEFAULT '{}'
                CHECK (json_valid(metadata)),
  -- provenance: what this was derived FROM. Bytes are discarded, facts are not.
  orig_digest   TEXT    NOT NULL DEFAULT '',  -- sha256 of the original file
  orig_mime     TEXT    NOT NULL DEFAULT '',
  orig_bytes    INTEGER NOT NULL DEFAULT 0,
  -- Same JSON shape as `metadata`, describing the discarded original.
  orig_metadata TEXT    NOT NULL DEFAULT '{}'
                CHECK (json_valid(orig_metadata)),
  -- 0 when the bytes were stored as-is (already within every limit).
  optimized     INTEGER NOT NULL DEFAULT 0,
  created_at    INTEGER NOT NULL
);
CREATE INDEX idx_blobs_orig ON blobs (orig_digest);

-- The join, and the presentation record: which local file a message carried.
CREATE TABLE attachments (
  message_id INTEGER NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
  position   INTEGER NOT NULL,   -- display/send order within the message
  source     INTEGER NOT NULL,   -- asBlob | asUrl
  ref        TEXT    NOT NULL,   -- blob digest, or https URL
  local_path TEXT    NOT NULL DEFAULT '',  -- the file it came from, for display
  detail     TEXT    NOT NULL DEFAULT '',
  metadata   TEXT    NOT NULL DEFAULT '{}'  -- JSON, type-specific (v3)
             CHECK (json_valid(metadata)),
  created_at INTEGER NOT NULL,
  PRIMARY KEY (message_id, position)
);
CREATE INDEX idx_attachments_message ON attachments (message_id, position);
```

**Every attach is optimized before it is persisted.** There is no path that
writes unoptimized bytes; `optimized = 0` means "it was already within every
limit and nothing needed to change", not "we skipped it".

**The reference carries its own `metadata`, as JSON** — `{"width":1155,
"height":600}` for an image. Not columns: `attachments` is a GENERIC file table
(an entry may be an image, audio, or a PDF), so width/height would be 0 for
every other kind. Same convention as `blobs.metadata`, and the same
`CHECK (json_valid(...))`.

This REPLACES an earlier rule that said the facts were *not* duplicated on the
attachment. That rule was wrong for the case that matters most: an UNREADABLE
blob. A placeholder has to name the digest AND the dimensions, and the
dimensions cannot be read from a blob that cannot be read — so they have to be
on the reference. `blobs.metadata` describes what is stored; this describes what
was attached, and the reference must survive the blob being gone.

For `asUrl` the facts are unknown in v1, because nothing fetches a remote URL to
measure it. Absent keys mean unknown.

`local_path` is the operator-facing display fact: it answers "which file was
that?" in a transcript. It records intent, not a promise the file still exists;
nothing reads it back.

No `kind` column in v1: every attachment is an image, and `mime` already says
which. A `kind` arrives with video/PDF, as an `ALTER TABLE ... ADD COLUMN`, which
is how this schema has grown since v4.

### Data Flow

1. **Attach** — a producer (the snapshot tool, an MCP result, an operator API)
   yields bytes + mime + dimensions.
2. **Store** — `TBlobStore.Put` hashes, dedupes, writes once; returns a
   `TBlobRef`.
3. **Record** — the message keeps its text in `Content` and gains an `asBlob`
   attachment referencing the digest. **`Content` is never decorated**: it stays
   the text the operator or model produced.
4. **Persist** — `messages.content` holds the text unchanged; one `attachments`
   row per image holds the reference.
5. **Send** — with no attachments, `content` is a string. With attachments, the
   builder asks `ImageResolver.Resolve` per attachment and emits the array form,
   text part first. **Only here** is base64 created.
6. **Fail** — resolve returns False → a `cpText`-style placeholder part naming
   the reason (`[image unavailable: blob not found]`). The request still goes.
7. **Reload** — loading a message rebuilds its attachments from `attachments`,
   whose images are still references. Re-sending hydrates again.

### Integration Patterns

- Synchronous. The resolver is called on the request-building thread and must
  not block on the UI; it reads SQLite and the filesystem only.
- `TBlobStore` shares the store's connection and therefore its threading
  discipline — no new locking model is introduced.
- Ownership: `Attachments` is a dynamic array of records; no owned pointers, so
  no free path and no way for a caller to forget one. (This is the same reasoning
  that chose `TFieldValueArray` over a `TStringList` in the form widgets.)

## Validation Rules

### Input

- Mime types accepted in v1: `image/png`, `image/jpeg`, `image/gif`.
  **`image/webp` is refused in v1** — see Amendment 2: `fcl-image` ships no WebP
  decoder, so a WebP could be stored but never rescaled or dimension-checked.
  Anything else → `beUnsupportedType`, surfaced as a placeholder with the reason.
- A per-image **byte** cap (default 8 MB, configurable) → `beTooLarge`. This is
  the hard ceiling on what may enter the store at all.
- A per-image **dimension** ceiling (`max_long_side`, default 1568 px) and an
  **output byte target** (default 1 MB): an image under the byte cap but above
  either target is **rescaled**, not rejected. See Amendment 2.
- A per-message image count cap (proposed 8) — the same reason: context
  blowout.
- A blob digest must be lowercase hex sha256 (64 chars); anything else is
  `beNotFound`, not a path traversal attempt.
- `Detail` is passed through unvalidated: provider-specific, and a bad value is
  the provider's error to give.

### Output Guarantees

- `Attachments` empty ⟺ text-only ⟺ `content` is a JSON string ⟺ today's wire
  bytes. Asserted by golden test.
- `Content` is the message text, with no injected placeholder and no digest.
- Every stored attachment has exactly one blob or URL that still resolves to
  bytes-or-reason. No attachment disappears.

## Error Handling

| Condition | Behaviour |
| --- | --- |
| Blob missing | wire placeholder `[image unavailable: blob not found]`; request proceeds |
| Blob read fails | placeholder with `beReadFailed`; logged |
| Image too large | rejected at attach time with a message the caller can show |
| Unsupported mime | rejected at attach time |
| Resolver not supplied | every attachment becomes a placeholder, never an exception |

An attachment failure **never** aborts a turn. A turn that cannot attach an image
and says so is strictly better than a turn that fails.

## Testing Requirements

### Unit Tests

- [ ] No attachments → `content` is a JSON string exactly as today
      (**golden**: byte-compare against `tests/data/llm_request_textonly.json`).
- [ ] One text + one blob image → array form, text part first, then
      `image_url.url`/`detail` in order.
- [ ] Two images → order preserved.
- [ ] URL source passes through untouched; blob source becomes a data URI.
- [ ] Missing blob → placeholder text part; request still valid JSON.
- [ ] Unsupported mime rejected at attach; too-large rejected at attach.
- [ ] Blob dedupe: same bytes twice → one row, same digest.
- [ ] Blob round trip: `Put` then `Get` returns identical bytes.
- [ ] Digest validation rejects non-hex and wrong length.
- [ ] Store round trip: append with an attachment, reload, attachment intact and
      still a reference (not inlined bytes).
- [ ] Store round trip, text only: reload gives an empty attachment list.

### Integration Tests

- [ ] A tool result carrying an image reaches the next request as a `user`
      message with an attachment (per Open Question 1).
- [ ] A session with only text messages produces requests identical to a
      pre-feature build (the Phase 0 golden).

### Leak / Isolation

- [ ] `make test-leak` clean: blob buffers and attachment arrays.
- [ ] `make llm-standalone` still builds — the client must not gain a store
      dependency.

## Performance Targets

- Text-only path: no measurable change (assert: no allocation growth in the
  request builder for a text-only message).
- Hydration of one 2 MB PNG: one read, one base64 encode, freed before the
  response is parsed.
- Blob table growth is bounded by the dedupe digest and reported.

## Security Considerations

- Bytes in, bytes out: image data is never interpreted, only encoded. No
  decoding, no thumbnailer, no EXIF parsing — the smaller attack surface is the
  point.
- The digest is validated as hex before any lookup, so a reference cannot address
  a path.
- Blobs are not served over HTTP or to a browser; nothing in this feature
  exposes a web surface.
- `https` URLs are passed to the provider, so the *provider* fetches them — note
  this in the docs, because it means the URL is disclosed to a third party.

## Success Criteria

### Functional

- [ ] All contracts implemented; text-only requests byte-identical.
- [ ] Every acceptance criterion in `FEATURE.md` has a test.
- [ ] Placeholders for every unrenderable case.
- [ ] `make check` green, leak gate clean, `llm-standalone` green.

### Quality

- [ ] The `src/llm/` boundary holds: no store unit in its `uses`.
- [ ] A reviewer can see the common case (no attachments) is unchanged.
- [x] The first consumer works end to end, which is the only proof that
      matters. It is `attach_image` (Phase 5), not the snapshot exporter: the
      exporter was dropped on 2026-12-16 because a TUI has no pixel layer and
      rendering a widget to an image would mean bundling a font atlas. Verified
      against a real PNG in a live session.

## Amendment 1: attachments, not message parts

**Date:** 2026-12-12. **Decided by:** the operator.

### What changed

The original design put an ordered `Parts` union on `TChatMessage`, with `Content`
derived from its text parts and a placeholder line written into `Content` for
each image. Storage was one generic `message_parts` table carrying
`(kind, ref, detail, mime, width, height)`. That last pair is the tell: the
generic table had type-specific columns bolted on — see Amendment 6.

Replaced by:

- `Content` is the text, full stop. Always populated, never derived, never
  decorated.
- `Attachments` is an optional list beside it.
- Storage splits into `blobs` (bytes once) and `attachments` (references).

### Why

1. **The union had one member.** `message_parts` modelled text parts, image
   parts, and an unbuilt video/PDF future. With text staying in `Content`,
   nothing is left to discriminate. A union for one case is the ladder's first
   rung failing.
2. **One source of truth for text.** The parts design ran `Content` and the text
   parts as two representations of one fact, kept in sync by a helper and a
   stated invariant. Now there is one place the text lives, so the class of bug
   ("they disagree") cannot be written.
3. **Record and transmit became separate questions.** An attachment can be
   *recorded* on a tool message and *sent* on a user message later. The
   parts-on-message design had no slot for that, which is why the tool path
   needed the harness to fabricate a user message at the next boundary. That
   workaround is now a data question, not a structural one.

### A defect this exposed

The original design wrote a placeholder line into `Content`:

```
[image image/png 1600x1000 sha256:ab12…]
```

and `Content` is what the serializer sends. Nothing in that design stripped it
before transmission, so the model would have received machine noise as part of
the user's text, on every turn, re-billed each time. `Content` now stays clean;
the placeholder exists only on the wire, for an attachment that failed to
resolve, and only in the array form where it belongs.

### Compatibility, stated plainly

`content` is a JSON **string** whenever there are no attachments. It becomes an
array only when at least one attachment is present. The array form is verified
against Fireworks' documented example; the string form is what every
OpenAI-compatible endpoint accepts. Making every request an array — considered
and rejected — would have changed the wire format for every user with a
text-only session, for no benefit to them, and would have required updating the
Phase 0 golden fixture.

## Amendment 2: size limits, and rescaling

**Date:** 2026-12-12. **Decided by:** the operator.

### The policy

Attachment size is governed at three points, and they answer different questions:

| Limit | Default | Question it answers | On breach |
| --- | --- | --- | --- |
| **byte cap** | 8 MB | may this enter the store at all? | **reject** (`beTooLarge`) |
| **max_long_side** | 1568 px | is it worth this many tokens? | **rescale** |
| **output byte target** | 1 MB | will this fit a context window? | **rescale**, then re-check |

Rejection is the outer boundary; rescaling happens inside it. An image that is
merely *large* is rescaled; an image that is *absurd* is refused, because
decoding an arbitrarily large file is itself the attack (a small PNG can claim
enormous dimensions — a decompression bomb).

### Why rescale rather than only cap

A per-byte cap alone is the wrong instrument. Two 900 KB images can differ by
10× in token cost depending on dimensions, and a 3 MB screenshot is frequently
just a 4K render of something legible at 1568 px. Rejecting it costs the
operator a usable image for no benefit; sending it costs the context budget on
every subsequent turn, because every turn re-bills the whole history. Rescaling
is the only option that keeps the image *and* the budget.

`max_long_side` is set to 1568 because that is the dimension beyond which the
major providers stop gaining detail — asking for more pixels buys tokens, not
accuracy. It is configurable, and it is a *suggestion to the provider* only in
the sense that we do the scaling locally; the provider's own
`max_long_side_pixel` field stays unused in v1.

### Where rescaling happens

**At attach time, in the domain, before the blob is written.** Not at send time.

This is the load-bearing decision. Rescaling at send time would mean the stored
bytes are not the bytes transmitted, so the digest would no longer describe what
the model saw — and `blobs` is content-addressed, which means the digest must
identify the exact stored sequence. It would also redo the work on every single
turn, since every turn rebuilds the request.

So the stored blob **is** the rescale result. `Put` never rewrites image content:
one digest, one byte sequence, forever. If a future policy wants smaller images,
that is a *new* attachment with a new digest, not a mutation of an existing one.
(D3 still holds — nothing is collected.)

### Verified, not assumed

Before specifying this I built a throwaway probe against the FPC release the
project actually compiles with (3.3.1), and it works:

```
made 1920x1080 png: 213945 bytes
decoded: 1920x1080
downscaled to 1024x576: 142395 bytes (66.6% of original)
garbage rejected cleanly: FPImageException: Wrong image format
```

Three facts this establishes:

1. **`fcl-image` is available and links with no Makefile change.** It is not
   currently a dependency of anything in `src/`, but it resolves from the default
   unit path — no `-Fu` needed, so no gate is affected.
2. **The pipeline works**: decode → downscale → re-encode.
3. **Malformed input raises `FPImageException`**, catchable, not a crash. A
   failed decode is `beUnsupportedType` (or a dedicated `beDecodeFailed`), never
   an exception past the attach boundary.

### What this costs

- **A new unit**: `src/domain/HildiImages.pas` — sniff, decode, rescale, encode.
  Kept out of `HildiBlobs` so the store stays about bytes and the codec stays
  about pixels.
- **`fcl-image` becomes a real dependency** of the domain layer. It is part of
  FPC, so it does not violate "no new third-party units" — but it *is* a new
  `uses` in a domain unit, and the standalone gates should be checked.
- **Scale quality.** The probe used nearest-neighbour box sampling, which is
  fast and adequate for downscaling screenshots but poor for photographs.
  `extinterpolation` exists in `fcl-image` and offers better filters; the
  implementer should use it for downscaling rather than the probe's naive loop.
  Quality is a follow-up measurement, not a v1 blocker.

### Amendment to the accepted mime set

**`image/webp` is refused in v1.** `fcl-image` ships decoders for PNG, JPEG,
GIF, BMP, TIFF, PSD, TGA, PCX, PNM, QOI and XPM — and **no WebP reader**
(verified: `ls .../fcl-image | grep -i webp` returns nothing). A WebP could
therefore be stored, but its dimensions could not be read and it could not be
rescaled, so every size limit above would silently not apply to it. Refusing it
is honest; accepting it would be a false guarantee.

If WebP matters, it is a separate decision with its own dependency question.

### Test requirements

- [ ] An image above `max_long_side` is rescaled; the stored dimensions equal
      the rescaled dimensions, and the stored bytes match the new digest.
- [ ] The blob digest equals the sha256 of the **stored** bytes, not the
      original — verified by rehashing what `Get` returns.
- [ ] An image above the byte cap is rejected with `beTooLarge`; nothing is
      written.
- [ ] A file whose header claims enormous dimensions is rejected **before**
      allocation, not after.
- [ ] A 4-byte "PNG" is rejected as `beUnsupportedType` / decode failure.
- [ ] A GIF and a JPEG round-trip, not only PNG.
- [ ] Rescaling is idempotent in effect: attaching the same oversized image
      twice yields one blob and one digest.

## Amendment 3: a derivation cache, keyed by the source — SUPERSEDED by Amendment 5

**Date:** 2026-12-12. **Superseded:** same day, by Amendment 5.

### What it proposed

A second table, `blob_sources(source_digest, policy) -> blob_digest`, mapping the
digest of the *original* bytes to the digest of the blob they reduce to, so a
repeat attach could skip decode+rescale. The reasoning was that `blobs.digest`
identifies the **stored** bytes, which differ from the original's digest for
every optimized image, so one column could not serve both purposes.

### Why it was wrong

The two-digest observation was right; the conclusion was not. Keeping two
*digests* does not require two *tables*. Both facts belong on the same row,
because a blob is always derived from exactly one original — it is one fact with
two sides, not two entities to be joined.

Moving `orig_digest`, `orig_mime`, `orig_bytes` and `orig_metadata`
onto `blobs` gives the cache for free: `ByOriginalDigest` is an indexed lookup on
a column that has to exist anyway for provenance. The extra table, its cascade,
its `policy` key and its two contract methods all disappear.

### What survives from it

- **`blobs.digest` is the sha256 of the stored bytes**, never the original's.
  `orig_digest` is a separate column. This distinction is the reason the table
  has both, and it must not be collapsed.
- **Repeat attaches can skip the work**, via `ByOriginalDigest`.
- **The `policy` key is dropped.** With one row per original rather than one per
  (original, policy), a changed limit no longer creates a second row. That is
  acceptable because re-deriving is a rare, cheap operation and the stored blob
  remains valid either way — see Amendment 5.

### Superseded test requirements

The two-different-originals test below is retained in spirit but rewritten in
Amendment 5, since it now proves a unique index rather than two tables.

- [x] ~~Attaching the same source twice yields one `blobs` row and one
      `blob_sources` row~~ — now: one `blobs` row, and the second attach
      performs no decode (assert with a decode counter, not timing).
- [ ] `blobs.digest` equals sha256 of what `Get` returns — never of the original.
- [ ] `blobs.orig_digest` equals sha256 of the original bytes as attached.
- [x] ~~Two `blob_sources` rows~~ — now: two different originals that optimize
      to identical bytes share one `blobs` row, and the second stores its own
      provenance (see the open question in Amendment 5).
- [ ] A blob with `optimized = 0` has `bytes = orig_bytes` and matching
      dimensions; an optimized one does not.

## Amendment 4: we own the attachments, not a byte-for-byte copy

**Date:** 2026-12-12. **Decided by:** the operator.

### The inversion

Amendments 2 and 3 assumed the harness stores what the operator gave it, and
merely *reduces* it. That is wrong. The operator has the original; the harness
does not need it, and keeping it is a liability, not a service.

> The size is an actual limitation of the LLM, so it is the harness's
> responsibility to ensure we get meaningful results from the interaction. It is
> not our responsibility to preserve a byte-for-byte copy of the attachment.

So:

| | Before (v1 draft) | Now |
| --- | --- | --- |
| What is stored | the original, plus a derived form | **only the derived form** |
| `orig_*` columns | enough to reconstruct | **metadata only**; bytes discarded |
| Fidelity | preserved | **not promised to anyone** |
| Pruning | forbidden (D3) | **permitted** |
| Exact bytes | assumed retrievable | **not the harness's job** |

### Consequences, stated explicitly

1. **Originals are never written.** `blobs.data` holds the derived form and
   nothing else. There is no "original" column, no shadow table, no temp copy
   kept "just in case". The bytes are read, hashed, decoded, derived, and the
   original is released.

2. **No fidelity guarantee.** Nothing in this feature promises that what the
   model sees is byte-identical to the file the operator attached. That
   expectation is explicitly disclaimed, because resizing is the point.

3. **Pruning is permitted (supersedes D3).** D3 said blobs are never collected.
   That was correct while the store was an archive; it is wrong once the store
   is a working set owned by the harness. Pruning is now *allowed* — not
   required, not implemented in v1 — and correctness must therefore not depend
   on a blob existing forever. A pruned blob degrades to a named placeholder
   ("attachment no longer retained"), which is the same path as an unreadable
   one. **A message never becomes unreadable because an attachment was pruned.**

4. **Exact bytes are a different retrieval, not a fallback.** An agent that needs
   the literal file reads it from the path with its existing file tools, or
   dumps hex. The attachment pipeline is for *perception*, not archival.
   Conflating the two is what made "keep the original" seem necessary.

### Video and audio

Same principle, stronger case: transcode aggressively rather than store.

- **Video** — an LLM consuming video is sampling frames, not preserving a
  master. Seek to the requested interval, extract representative frames as
  JPEG/PNG, and attach *those*. A video attachment is therefore **one or more
  image attachments**, not a video blob. This keeps every limit, every resolver,
  and every provider part already specified.
- **Audio** — transcode to a speech codec at a rate that preserves intelligibility
  (16 kHz mono Opus is the usual floor), and send that. Not the master.

**A dependency this introduces, and it is not free.** Transcoding needs
`ffmpeg`. It is installed on this machine (verified: `ffmpeg version 8.0.1`,
plus `ffprobe`), but it is **not vendored**, unlike `sqlite3` and `mbedtls`. That
breaks the project's "one compiled binary, no runtime" property: a shipped
`hildi` would either require an external `ffmpeg` on `PATH` or grow a much larger
dependency.

Consequently, in this specification:

- Video and audio attachments are **out of scope for v1**. They are described
  here so the design does not preclude them and so the next implementer does not
  re-derive the reasoning.
- Images need **no external binary** — `fcl-image` is part of FPC (verified in
  Amendment 2), so the image path keeps the dependency-free property.
- Adding media later is a separate decision with a packaging answer to it
  first: an optional external tool detected at runtime, or vendored libraries.

### What this changes in the tables

`blobs` carries the original's `orig_digest`/`orig_mime`/`orig_bytes`/
`orig_metadata` **as metadata for reporting and lookup only** —
"this was 4 MB, sent as 180 KB" is useful in a transcript and costs a few bytes.
The column comment says the original's bytes are not stored, so no future reader
mistakes them for a recovery path.

`orig_digest` is also what makes a repeat attach cheap: `ByOriginalDigest` finds
the blob already derived from these bytes, so no decode and no rescale. That is
an indexed column on `blobs`; it does not need a second table (see Amendment 5).

### Test requirements

- [ ] After an attach, the only image bytes in the database are the derived
      form; assert the derived digest differs from the source digest for a
      rescaled image, and that no row holds the original's bytes.
- [ ] A pruned blob degrades to a placeholder naming it; the message still
      loads, still serializes, and the request still sends.
- [ ] No code path reads `orig_*` expecting bytes.
- [ ] An oversized image is derived, not stored-then-derived-then-kept.

## Amendment 5: one `blobs` table, with the original's facts on the row

**Date:** 2026-12-12. **Decided by:** the operator. **Supersedes:** Amendment 3.

### The model

`blobs` holds **only the optimized bytes** — resized, recompressed, whatever the
policy produced. Every attach is optimized *before* it is persisted; there is no
path that writes an unoptimized blob.

The original is gone, but its facts are not. They live on the same row:

```
blobs
  digest      -- sha256 of the optimized bytes   <- identity of what is sent
  mime, data, bytes, width, height               -- the optimized form
  orig_digest -- sha256 of the original file     <- identity of what was attached
  orig_mime, orig_bytes, orig_metadata          -- facts about the discarded original
  optimized   -- 0 when nothing needed to change
```

`attachments` is the join, and it carries the operator-facing fact the table
above cannot: `local_path`, the file it came from, so a transcript can say
"widget.png (1920×1080 → 1568×882, 4.1 MB → 180 KB)".

### Why this is better than two tables

A blob is derived from exactly one original. That is **one fact with two sides**,
not two entities — so it belongs on one row, not joined across two tables.

This deletes, from Amendment 3: the table, its `ON DELETE CASCADE`, its
`(source_digest, policy)` compound key, `LookupSource`, and `RememberSource`.
`ByOriginalDigest` is an indexed lookup on `orig_digest`, a column that has to
exist anyway for provenance. The cache came for free.

It also settles a question Amendment 3 left open. With `policy` in the key, every
limit change added a row and orphaned the previous derivation. Without it, one
original maps to one blob, and a changed limit simply means a future attach
derives again if it wants to — the stored blob stays valid either way. Since the
harness owns the attachments and promises no fidelity, a stored blob derived
under an older policy is *not* wrong; it is a different optimization of the same
source.

### The open question this introduces

Two different originals can optimize to byte-identical output, so they share one
`blobs` row (the digest is of the bytes). But `orig_digest` is one column, so only
the **first** original's provenance can be recorded on that row.

Three options, and v1 takes the third:

1. Make `orig_digest` part of the primary key — but then the same bytes are
   stored twice, defeating dedupe.
2. A side table of originals — that is Amendment 3 again, for a rarer case.
3. **Keep first-writer-wins, and accept that provenance is approximate** for two
   byte-identical optimizations of different sources.

Option 3 is correct *because of Amendment 4*: the harness makes no fidelity
promise, so "which file was this?" is answered by `attachments.local_path`, not
by `blobs.orig_digest`. The provenance columns are reporting metadata. If a
future feature needs exact per-attachment provenance, `local_path` is already the
right place for it, and it is already per-attachment.

### Test requirements

- [ ] Optimizing is unconditional: a source already within every limit is stored
      with `optimized = 0` and `data` equal to the input bytes; one over a limit
      is stored with `optimized = 1` and `data` differing from the input.
- [ ] `blobs.digest` equals sha256 of what `Get` returns; `blobs.orig_digest`
      equals sha256 of the original file as attached. For an optimized blob the
      two differ.
- [ ] Attaching the same file twice yields one `blobs` row and the second attach
      performs **no decode** (assert with a decode counter, not a timing).
- [ ] Two different originals optimizing to identical bytes share one `blobs`
      row; the second attach still records its own `attachments.local_path`.
- [ ] `local_path` round-trips through store/load and is what a transcript
      displays.
- [ ] No code path reads `orig_*` expecting bytes.

## Amendment 6: a JSON metadata field, not per-type columns

**Date:** 2026-12-12. **Decided by:** the operator.

### The problem

`blobs.data` is a generic byte blob, but `width` and `height` were first-class
columns. That privileges images over every other type the design is meant to
reach: audio has `duration_ms` and `channels`, video has `fps` and `frames`,
PDFs have `pages`. A column per file type means every new type is a migration,
and columns that are `0`/NULL for most rows.

### The change

Two JSON columns on `blobs`, both defaulting to `{}`:

```sql
metadata      TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(metadata)),
orig_metadata TEXT NOT NULL DEFAULT '{}' CHECK (json_valid(orig_metadata)),
```

Type-specific facts live there. For an image:

```json
{"width": 1568, "height": 882}
```

Absent key means unknown. `''` and `'{}'` are treated as equivalent.

### Why this is safe here

- **The vendored SQLite has JSON1.** `deps/sqlite3` is 3.53.4, and JSON1 has
  been compiled in by default since 3.38 — so `json_valid` in a CHECK is real
  validation, not decoration. Verified against the shipped library, not the
  system one.
- **It is the house pattern.** `approvals.params`, `mcp_servers.args`,
  `mcp_servers.env`, `mcp_servers.headers`, `agents.stop`, `board_entries.paths`
  are all JSON in a TEXT column. Adding a sixth does not invent a convention.
- **Nothing indexes these.** They are display/reporting facts, read whole. No
  query needs `metadata->>'width'`, so the usual objection to JSON in SQLite
  (unqueryable) does not apply. If a query does need one later, SQLite can
  expression-index `json_extract(metadata,'$.width')` without a migration.

### What is deliberately NOT in the blob

Still **not** in metadata: anything about *which message* or *which local file*.
That is `attachments.local_path` and `attachments.position`. `metadata` describes
the bytes; `attachments` describes the association. Keeping the boundary there
is what stops the two from disagreeing.

### Consequences

- `TBlobRef` carries `MetadataJson: string` instead of `Width, Height: Integer`.
- `Put` takes `AMetadataJson` / `AOrigMetadataJson` instead of width/height, plus
  `AOrigDigest` and `AOrigBytes` for provenance.
- The transcript's "4.1 MB → 180 KB, 1920×1080 → 1568×882" rendering reads
  `json_extract` from both columns. The display path is the only caller that
  needs the numbers, and it needs them as text anyway.
- `max_long_side` is still an image *policy*; the policy knows it is dealing with
  images. The table does not.

### Test requirements

- [ ] Storing an image writes `{"width":…,"height":…}` and reading it back
      yields the same numbers.
- [ ] A row with no metadata round-trips as `{}`, and absent keys do not crash
      a reader that expects an image.
- [ ] The CHECK rejects invalid JSON — assert an insert with `'not json'` fails.
- [ ] Nothing in the store selects `metadata->>` — a grep gate, so the
      "unqueryable" objection cannot creep in unexamined.

## Future Considerations

- Promote MCP non-text result blocks to real attachments.
- Video and PDF attachments (add a `kind` column then).
- A pruning policy on the measured disk growth (permitted by Amendment 4;
  deliberately unimplemented until there is a number to reason about).
- TUI attachment affordance and an inline image placeholder that expands.
- Token accounting for images in `TTokenUsage`, so the budget can see them.
