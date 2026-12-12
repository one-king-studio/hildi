# Attachments — TODO (Multimodal Content v1)

**Owner:** the lane that picked this up.
**Spec:** [`Multimodal_Content_v1.SPEC.md`](Multimodal_Content_v1.SPEC.md)
**Feature:** [`FEATURE.md`](FEATURE.md)

---

## Decisions taken before coding

Two of the SPEC's open questions are now closed. Both were recorded as
recommendations in board #149 and are promoted to decisions here.

### D1 — `user` messages only carry images

Confirmed against Fireworks' own example, not inferred:

```python
messages=[{"role": "user", "content": [
    {"type": "text", "text": "Can you describe this image?"},
    {"type": "image_url", "image_url": {"url": f"data:image/jpeg;base64,{image_base64}"}}
]}]
```

`user` is the role the documented shape uses. The schema forbids nothing, but
server behaviour for images on other roles varies and is unverified — so v1 does
not depend on it.

**Consequence, and it is the whole shape of the tool path:** an image produced
by a TOOL cannot ride the tool result. The tool acknowledges immediately and the
harness posts a `user` message carrying the image on the next turn. One code
path; no dependence on unverified behaviour.

### D2 — a tool reads the file; the model never handles bytes

**The convenience the operator asked for:** rather than making the caller
base64 an image, a tool does it.

```
model calls  attach_image {"path": "build/widget.png", "detail": "high"}
tool returns "attached widget.png (1920x1080, 84 KB) as image 3f2a…"   ← immediate
harness then posts a user message carrying that image                  ← next turn
```

The acknowledgement is a TEXT tool result, so the model can reason about what it
just attached (name, dimensions, size, digest prefix) in the same turn. The
image itself arrives as a `user` message the model reads at the next request —
exactly the promotion D1 requires.

### D3 — blobs are never collected in v1

Content-addressed and deduped. Deleting a message must not delete bytes another
message still needs; refcounting or a sweep is a later feature, and a wrong one
here loses user data.

---

## Phase 0 — the golden test first (do this before any prose design)

- [ ] **0.1** Add a test that captures the current text-only request body for a
      fixed conversation and compares it to a checked-in golden file.
      `FFakeTransport.LastBody` already exists and is used by
      `TestLLM`; reuse it.
- [ ] **0.2** Confirm it fails if you reorder a key or add a field.
- [ ] **0.3** This test is the acceptance criterion for "the text path pays
      nothing". Every later phase must leave it green with **no golden update**.

> Doing this first is deliberate. The SPEC's central promise is that the common
> case does not move; a test written after the change can only describe what the
> change did.

## Phase 1 — the message model (additive, no behaviour change)

- [ ] **1.1** Add `TContentPartKind`, `TImageSourceKind`, `TImageSource`,
      `TContentPart`, `TContentPartArray` to `src/llm/LLMClient.pas`, exactly as
      the SPEC declares them.
- [ ] **1.2** Add `Parts: TContentPartArray` to `TChatMessage`. Leave every
      existing field alone.
- [ ] **1.3** Add the helper that builds `Content` from the `cpText` parts, and
      the assertion that nothing assigns both independently. The SPEC's
      invariant: **empty `Parts` ⇒ text-only ⇒ identical to today.**
- [ ] **1.4** Unit tests: a message with no parts is byte-identical; a message
      with text parts concatenates in order; a message with an image part keeps
      `Content` as its text only.

**Gate:** Phase 0's golden stays green untouched.

## Phase 2 — the wire format

- [ ] **2.1** In the request serializer (`src/llm/LLMClient.pas`, the `messages`
      loop), emit `content` as a string when `Parts` is empty, and as an array
      when it is not.
- [ ] **2.2** Emit `{"type":"image_url","image_url":{"url":...,"detail":...}}`,
      omitting `detail` when `''`.
- [ ] **2.3** `IImageResolver` on `TLLMRequest`; `nil` means "no resolver", and
      every image part then degrades to a placeholder — **never an error**.
- [ ] **2.4** Tests: array shape matches Fireworks' documented example exactly;
      a missing resolver produces a placeholder part, not a raise.

**Gate:** `llm-standalone` still builds. **`src/llm/` must not learn about the
store** — the resolver is the seam and nothing else.

## Phase 3 — the blob store (domain)

- [ ] **3.1** Migration — **check the next free number first; do not trust this
      paragraph.** When written, v25 was already taken by another lane
      (approvals-unique-includes-bucket), and the next free was **26**. Verify
      against `src/domain/HildiStoreMigrations.pas` immediately before landing:
      `grep -oE 'Version := [0-9]+' | sort -n | tail -1`.
      Table: `blobs (digest TEXT PRIMARY KEY, mime TEXT, data BLOB,
      width INTEGER, height INTEGER, bytes INTEGER, created_at)`.
      A duplicate version is skipped **silently** — no error, no failing test.
- [ ] **3.2** `TBlobStore` in the domain, as the SPEC declares it. `Put` is
      idempotent by digest; `Get` is for one request and callers must not retain.
- [ ] **3.3** Tests: same bytes twice ⇒ one row; `get` round-trips; unknown
      digest ⇒ `beNotFound`; oversized ⇒ `beTooLarge`; non-image ⇒
      `beUnsupportedType`.
- [ ] **3.4** A migration test asserting versions are unique and contiguous —
      `TestMigrationVersionsAreUniqueAndContiguous` already exists and will
      catch a collision, but add the new version to its expectations if needed.

## Phase 4 — the resolver (the domain side of the seam)

- [ ] **4.1** `TStoreImageResolver` implementing `IImageResolver`: `isBlob` reads
      the blob and base64-encodes to a data URI; `isUrl` passes through.
- [ ] **4.2** On failure return `False` with a human reason — the wire layer
      turns that into a placeholder naming the digest and dimensions.
- [ ] **4.3** Test: a blob-backed source hydrates to `data:image/png;base64,…`;
      a missing blob yields a placeholder part in the built request, and the
      request still sends.

## Phase 5 — the tool (the convenience)

- [ ] **5.1** `attach_image {path, detail?}` — reads the file, sniffs the mime
      from the magic bytes (not the extension), decodes the PNG/JPEG header for
      width/height, `Put`s the blob, and returns an **immediate text
      acknowledgement**: name, dimensions, size, digest prefix.
- [ ] **5.2** The tool does **not** put an image in its result. It records the
      digest on the turn so the harness can promote it (D1/D2).
- [ ] **5.3** `TAgentLoop` promotes pending attachments into a `user` message at
      the next request boundary — one place, adjacent to where `FinishCall`
      appends tool results.
- [ ] **5.4** Tests: a real PNG round-trips to a `user` message with one image
      part; a missing file fails as a readable tool error; a 4-byte "png" is
      rejected as unsupported rather than stored.
- [ ] **5.5** **Bounds:** refuse above a configured cap with a clear message.
      The SPEC's risk section names context blowout as the main hazard.

## Phase 6 — never silently dropped

- [ ] **6.1** An unreadable blob degrades to a placeholder naming digest and
      dimensions, **in the transcript and in the request**.
- [ ] **6.2** Test the placeholder both places.
- [ ] **6.3** `mm_file://` is refused with a clear error, not ignored.

## Phase 7 — the first consumer (card #37)

- [ ] **7.1** `render_widget` / snapshot export: render a widget to PNG, `Put`
      the blob, attach it — the loop the FEATURE exists for.
- [ ] **7.2** Confirm it works **headlessly** (no TUI). The acceptance criterion
      explicitly requires it.

---

## Gates, per commit

- `make check` green — both suite passes, all isolation checks.
- **`llm-standalone` green**: `src/llm/` must not reach the store.
- **`boundary-ratchet` green**: the app may not grow store access; the resolver
  lives in the domain.
- **Phase 0's golden untouched** through Phases 1–2. If it needs updating, the
  text path moved and the change is wrong.
- Leak gate: blobs and part arrays are owned and freed.

## Traps, from this repo's own record

- **Migration versions are a shared mutable resource.** Two lanes have collided
  twice. v25 is the next free number *today*; re-check before landing.
- **`TChatMessage` has many readers.** Chat view, FTS, store, transcript. Do not
  change what `Content` means — additive `Parts` only.
- **Do not inline bytes in `messages.content`.** Every turn re-bills the whole
  context; `TTokenUsage` already had to widen to `Int64`.
- **A test that cannot fail is not evidence.** Verify the golden and each
  placeholder test by mutation before trusting them.
- **Register fields by construction** if the TUI snapshot exporter uses `TForm`:
  `TTextField.Create(FForm, 'name')` and nothing else.

## Not in v1

Video (`cpVideo` is named in the enum and refused), `mm_file://`, blob GC,
multi-image-per-message optimisation, provider-specific `max_long_side_pixel`.
