# Component Specification: Multimodal Content v1

**Related Feature:** [FEATURE.md](FEATURE.md)

## Purpose

Let a `TChatMessage` carry ordered text and image parts, store image bytes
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

- [ ] `TChatMessage` gains an ordered parts list; `Content` is derived from its
      text parts and stays authoritative for every existing reader.
- [ ] A message with no image parts serializes byte-identically to today.
- [ ] A message with image parts serializes as an array of provider parts.
- [ ] Image bytes are stored by `sha256` digest; storing twice stores once.
- [ ] A reference can be a blob digest or a remote `https` URL.
- [ ] A reference that cannot be resolved becomes a text placeholder naming the
      digest and the reason — never a dropped part, never a request failure.
- [ ] A stored message reloaded from the store reconstructs its parts.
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

### Message parts

```pascal
type
  { What a part is. Video is in the provider schema and explicitly out of v1:
    adding the value later is additive, so it is named here and refused. }
  TContentPartKind = (cpText, cpImage);

  { Where an image's bytes come from. }
  TImageSourceKind = (
    isBlob,      // a digest into the blob store; hydrated at send time
    isUrl        // an https URL, passed through untouched
  );

  TImageSource = record
    Kind: TImageSourceKind;
    { isBlob: lowercase hex sha256. isUrl: https URL as given. }
    Ref: string;
    { 'low' | 'default' | 'high' | '' (omit the field). Provider-specific;
      unknown values are passed through, never validated here. }
    Detail: string;
    { Display-only, for the transcript and for the placeholder text. Unknown
      until the blob is read, so a reference may carry 0x0. }
    Width, Height: Integer;
    MimeType: string;           // 'image/png', 'image/jpeg'
  end;

  { One part. A message is an ordered list; order is preserved on the wire
    because models are sensitive to text-before-image vs image-before-text. }
  TContentPart = record
    Kind: TContentPartKind;
    Text: string;               // cpText only
    Image: TImageSource;        // cpImage only
  end;

  TContentPartArray = array of TContentPart;
```

### The message

```pascal
  TChatMessage = record
    Role: TChatRole;
    { For every existing reader: the concatenation of cpText parts, in order.
      For a message built without parts, exactly what it is today. }
    Content: string;
    { Additive. Empty means "text only" — the pre-existing shape, and the
      common case, which must take the identical code path. }
    Parts: TContentPartArray;
    ToolCallId: string;
    ToolCalls: array of TChatToolCall;
    ToolName: string;
    ToolOk: Boolean;
    DurationMs: Int64;
  end;
```

**Invariant, and the only one that matters:** if `Parts` is empty, the message is
text-only and every consumer behaves as it does today. `Content` is never
allowed to disagree with the concatenated text parts — a helper builds one from
the other, and nothing assigns them independently.

### Blob store

```pascal
type
  TBlobRef = record
    Digest: string;             // lowercase hex sha256
    MimeType: string;
    Width, Height: Integer;     // 0 when unknown
    Bytes: Integer;             // size, for reporting; never used to allocate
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
    { Returns the ref; a duplicate digest is a no-op returning the same ref. }
    function Put(const AData: string; const AMimeType: string;
      AWidth, AHeight: Integer; out ARef: TBlobRef;
      out AError: TBlobError): Boolean;

    { Loads the bytes FOR ONE REQUEST. The caller must not retain them. }
    function Get(const ADigest: string; out AData: string;
      out ARef: TBlobRef; out AError: TBlobError): Boolean;

    function Exists(const ADigest: string): Boolean;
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
    function Resolve(const ASource: TImageSource;
      out AUrl, AReason: string): Boolean;
  end;
```

`TLLMRequest` gains a single optional field:

```pascal
    { nil is the default and means "no image parts, or fail every image part to
      a placeholder". A text-only request never calls it. }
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
| Part arrays | FPC dynamic arrays | nothing |
| A resolver seam | the `ISurface`, `IClipboard` precedent in `src/tui/core` | one interface |

Nothing here requires a new dependency. The only genuinely new code is the
parts union, the blob table, the serializer branch, and the placeholder path.

### Component Boundaries

- **`src/llm/LLMClient.pas`** — owns `TContentPart`, the `Parts` field, and the
  serializer branch. Depends on `IImageResolver` (an interface it declares) and
  nothing else new. **Does not** know about SQLite or the TUI, so
  `llm-standalone` and the boundary ratchet are unaffected.
- **`src/domain/HildiBlobs.pas`** (new) — owns the `blobs` table, `Put`/`Get`,
  size caps, and mime sniffing. Implements `IImageResolver`.
- **`src/domain/HildiStore.pas`** — schema migration, `Append` writes the image
  references as part rows, `Load` reconstructs `Parts`.
- **`src/domain/HildiAgent.pas`** — `FinishCall` and the batch appenders may
  produce a part list; the prompt builder attaches the resolver.

### Data Flow

1. **Attach** — a producer (the snapshot tool, an MCP result, an operator API)
   yields bytes + mime + dimensions.
2. **Store** — `TBlobStore.Put` hashes, dedupes, writes once; returns a
   `TBlobRef`.
3. **Record** — the message carries a `cpImage` part whose `TImageSource` is
   `isBlob` + digest. `Content` gets a placeholder line so every text reader
   shows *something* (`[image image/png 1600x1000 sha256:ab12…]`).
4. **Persist** — `messages.content` is unchanged in shape (text + placeholder);
   a `message_parts` row carries `(message_id, ord, kind, ref, detail, mime,
   width, height)`.
5. **Send** — the request builder asks `ImageResolver.Resolve` per image part,
   gets a data URI, and emits the array form. **Only here** is base64 created.
6. **Fail** — resolve returns False → a `cpText` placeholder naming the reason
   (`[image unavailable: blob not found]`). The request still goes.
7. **Reload** — loading a message rebuilds `Parts` from `message_parts`, whose
   images are still references. Re-sending hydrates again.

### Integration Patterns

- Synchronous. The resolver is called on the request-building thread and must
  not block on the UI; it reads SQLite and the filesystem only.
- `TBlobStore` shares the store's connection and therefore its threading
  discipline — no new locking model is introduced.
- Ownership: `Parts` is a dynamic array of records; no owned pointers, so no
  free path and no way for a caller to forget one. (This is the same reasoning
  that chose `TFieldValueArray` over a `TStringList` in the form widgets.)

## Validation Rules

### Input

- Mime types accepted in v1: `image/png`, `image/jpeg`, `image/gif`,
  `image/webp`. Anything else → `beUnsupportedType`, surfaced as a placeholder
  with the reason.
- A per-image size cap (proposed 8 MB, configurable) → `beTooLarge`, surfaced
  as a placeholder. The cap exists to prevent a single attachment from silently
  consuming a context window.
- A per-message image count cap (proposed 8) — the same reason.
- A blob digest must be lowercase hex sha256 (64 chars); anything else is
  `beNotFound`, not a path traversal attempt.
- `Detail` is passed through unvalidated: provider-specific, and a bad value is
  the provider's error to give.

### Output Guarantees

- `Parts` empty ⟺ text-only ⟺ today's wire bytes. Asserted by golden test.
- `Content` always equals the concatenation of its `cpText` parts.
- Every `cpImage` part in a stored message has exactly one blob or URL that
  still resolves to bytes-or-reason. No part disappears.

## Error Handling

| Condition | Behaviour |
| --- | --- |
| Blob missing | `cpText` placeholder `[image unavailable: blob not found]`; request proceeds |
| Blob read fails | placeholder with `beReadFailed`; logged |
| Image too large | rejected at attach time with a message the caller can show |
| Unsupported mime | rejected at attach time |
| Resolver not supplied | every image part becomes a placeholder, never an exception |

An attachment failure **never** aborts a turn. A turn that cannot attach an
image and says so is strictly better than a turn that fails.

## Testing Requirements

### Unit Tests

- [ ] `Parts` empty → serializer emits a JSON string exactly as today
      (**golden**: byte-compare against a stored fixture).
- [ ] One text + one blob image → array form with `type`/`text` and
      `image_url.url`/`detail` in order.
- [ ] Two images → order preserved.
- [ ] URL source passes through untouched; blob source becomes a data URI.
- [ ] Missing blob → placeholder text part; request still valid JSON.
- [ ] Unsupported mime rejected at attach; too-large rejected at attach.
- [ ] `Content` derivation: build from parts, and from a plain string.
- [ ] Blob dedupe: same bytes twice → one row, same digest.
- [ ] Blob round trip: `Put` then `Get` returns identical bytes.
- [ ] Digest validation rejects non-hex and wrong length.
- [ ] Store round trip: append with parts, reload, parts intact and still
      references (not inlined bytes).

### Integration Tests

- [ ] A tool result carrying an image reaches the next request as a `user`
      message with an image part (per Open Question 1).
- [ ] A session with only text messages produces requests identical to a
      pre-feature build (golden fixture from `main`).

### Leak / Isolation

- [ ] `make test-leak` clean: blob buffers and part arrays.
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
- [ ] A reviewer can see the common case (no parts) is unchanged.
- [ ] The first consumer (the snapshot exporter) works end to end, which is the
      only proof that matters.

## Future Considerations

- Promote MCP non-text result blocks to real parts.
- Video and PDF parts (schema already has them).
- Blob GC policy once disk usage is measured.
- TUI attachment affordance and an inline image placeholder that expands.
- Token accounting for images in `TTokenUsage`, so the budget can see them.
