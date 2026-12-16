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

### D3 — SUPERSEDED by D4. Blobs are a working set, not an archive.

The original decision read: *"blobs are never collected in v1 — content-addressed
and deduped; deleting a message must not delete bytes another message still
needs; refcounting or a sweep is a later feature, and a wrong one here loses user
data."*

That was correct **while the store held originals**. It is wrong now. See D4.

### D4 — we own the attachments; there is no byte-for-byte promise

The operator keeps the original. The harness stores only the derived form, and
it is the harness's job to make the attachment *fit the model*, not to preserve
it. SPEC Amendment 4 has the full argument. The operative consequences:

- **Originals are never written.** Read → hash → derive → release.
- **No fidelity guarantee** to anyone, ever.
- **Pruning is permitted** (not implemented in v1). Correctness must therefore
  not depend on a blob existing forever: a pruned blob degrades to a named
  placeholder, exactly like an unreadable one. A message must never become
  unreadable because its attachment was pruned.
- **Exact bytes are a different retrieval** — the file tools or a hex dump, not
  this pipeline. Conflating perception with archival is what made "keep the
  original" look necessary.
- **Video and audio are out of scope in v1** and are transcribed, not stored:
  video becomes sampled frames (i.e. images); audio becomes a speech codec. Both
  need `ffmpeg`, which is installed here but **not vendored** — that breaks the
  "one binary, no runtime" property and is a separate packaging decision.

---

## Phase 0 — the golden test first (do this before any prose design)

- [x] **0.1** Add a test that captures the current text-only request body for a
      fixed conversation and compares it to a checked-in golden file.
      `FFakeTransport.LastBody` already exists and is used by
      `TestLLM`; reuse it.
      **DONE (`0e88194`).** Fixture at `tests/data/llm_request_textonly.json`,
      538 bytes, byte-exact. Generated out-of-band by a throwaway probe, never
      by the test.
- [x] **0.2** Confirm it fails if you reorder a key or add a field.
      **DONE.** Two guard tests, both verified against a real mutation of the
      serializer (`"parts": "MUTANT"` in the messages loop). The mutation also
      exposed that the test binary did not depend on `$(LLM_SRCS)` — fixed in
      `d8f5362`.
- [x] **0.3** This test is the acceptance criterion for "the text path pays
      nothing". Every later phase must leave it green with **no golden update**.
      **Standing rule.** The fixture also pins that `ToolName`/`ToolOk`/
      `DurationMs` never reach the wire, since they are populated in it.

> Doing this first is deliberate. The SPEC's central promise is that the common
> case does not move; a test written after the change can only describe what the
> change did.

## Phase 1 — the message model (additive, no behaviour change)

> **Amended by SPEC Amendment 1.** There is no `Parts` union and no derived
> `Content`. `Content` is the text, always. Attachments are a separate optional
> list. See the SPEC's "Attachments" contract section.

- [x] **1.1** Add `TAttachmentSource`, `TAttachment`, `TAttachmentArray` to
      `src/llm/LLMClient.pas`, exactly as the SPEC declares them.
- [x] **1.2** Add `Attachments: TAttachmentArray` to `TChatMessage`, and
      `ImageResolver: IImageResolver` to `TChatRequest`. Leave every existing
      field alone. **`Content` keeps its exact current meaning.**
- [x] **1.3** Unit tests: a message with no attachments is byte-identical; a
      message with attachments keeps `Content` as its plain text; nothing
      writes a placeholder or a digest into `Content`.
- [x] **1.4** Assert the invariant directly: `Content` is never decorated.
      **DONE.** 4 tests in `TestLLM`: no attachments by default; attaching
      never alters `Content`; no placeholder/digest/`sha256` ever appears in
      `Content`; attachments and emptiness both survive record assignment.

**Gate:** Phase 0's golden stays green untouched.

**Gate:** Phase 0's golden stays green untouched.

## Phase 2 — the wire format

- [x] **2.1** In the request serializer (`src/llm/LLMClient.pas`, the `messages`
      loop), emit `content` as a **string** when `Attachments` is empty, and as
      an **array** when it is not.
- [x] **2.2** The array form leads with the text part
      (`{"type":"text","text":Content}`), then one part per attachment, in
      order. Emit `{"type":"image_url","image_url":{"url":...,"detail":...}}`,
      omitting `detail` when `''`.
- [x] **2.3** A failed resolve becomes a placeholder **text part** in the array,
      naming the reason — **never an error**, and never a change to `Content`.
- [x] **2.4** `ImageResolver` on `TChatRequest`; `nil` means no resolver, so
      every attachment degrades to a placeholder.
- [x] **2.5** Tests: array shape matches Fireworks' documented example exactly;
      string form is byte-identical for a text-only message; a missing resolver
      produces a placeholder part, not a raise.

> **Compatibility baseline, do not relitigate:** `string` whenever there are no
> attachments. `string` is accepted by every OpenAI-compatible endpoint; array
> support is verified only for Fireworks. Making every request an array would
> change the wire format for every text-only session and would require editing
> the Phase 0 golden — which is the exact signal that the change is wrong.

**DONE (`5471519`, Phase 2 in `HEAD`).** Verified against the DOCUMENTED provider
example by printing a real request body, not just by asserting on my own
expectation:

    "content": [{"type":"text","text":"describe"},
                 {"type":"image_url","image_url":{"url":"data:image/png;base64,AA","detail":"high"}}]

7 tests. The text-only golden is green with no fixture change.

**Gate:** `llm-standalone` still builds. **`src/llm/` must not learn about the
store** — the resolver is the seam and nothing else.

## Phase 3 — the blob store (domain)

- [x] **3.1** Migration — **check the next free number first; do not trust this
      paragraph.** When written, v25 was already taken by another lane
      (approvals-unique-includes-bucket), and the next free was **26**. Verify
      against `src/domain/HildiStoreMigrations.pas` immediately before landing:
      `grep -oE 'Version := [0-9]+' | sort -n | tail -1`.
      Tables: **BOTH** `blobs (digest TEXT PRIMARY KEY, mime TEXT, data BLOB,
      bytes INTEGER, metadata TEXT CHECK (json_valid(metadata)), orig_digest,
      orig_mime, orig_bytes, orig_metadata, optimized INTEGER, created_at)`
      **and** `attachments (message_id, position, source, ref, local_path,
      detail, created_at)` with `PRIMARY KEY (message_id, position)`.
      They may share one migration version or take two; either way the ceiling
      moves by one or two.
      A duplicate version is skipped **silently** — no error, no failing test.
- [x] **3.2** `TBlobStore` in the domain, as the SPEC declares it. `Put` is
      idempotent by digest; `Get` is for one request and callers must not retain.
- [x] **3.3** Tests: same bytes twice ⇒ one row; `get` round-trips; unknown
      digest ⇒ `beNotFound`; oversized ⇒ `beTooLarge`; non-image ⇒
      `beUnsupportedType`.
- [ ] **3.4** A migration test asserting versions are unique and contiguous —
      `TestMigrationVersionsAreUniqueAndContiguous` already exists and will
      catch a collision, but add the new version to its expectations if needed.

## Phase 3b — size limits and rescaling (Amendment 2)

> **Verified before specing, not assumed.** A throwaway probe against FPC 3.3.1
> decoded a 1920×1080 PNG, downscaled it to 1024×576 (66.6% of the bytes),
> re-encoded it, and rejected a garbage file with a catchable
> `FPImageException`. `fcl-image` resolves from the default unit path — **no
> Makefile change**.

- [x] **3b.1** New unit `src/domain/HildiImages.pas`: sniff mime from **magic
      bytes** (not the extension), read dimensions, decode, rescale, re-encode.
      Kept separate from `HildiBlobs` so the store stays about bytes and the
      codec about pixels.
- [x] **3b.2** Three limits, three behaviours:
      - byte cap (default 8 MB) → **reject** `beTooLarge`
      - `max_long_side` (default 1568 px) → **rescale**
      - output byte target (default 1 MB) → **rescale**, then re-check
- [x] **3b.3** **Rescale at attach time, before the blob is written.** Not at
      send time: the digest must identify the exact stored bytes, and rescaling
      per turn would redo the work on every request.
- [ ] **3b.4** `Put` never rewrites image content. One digest, one byte
      sequence. A different optimization is a new blob with a new digest.
- [ ] **3b.4a** **One table (Amendment 5, superseding Amendment 3).**
      `blobs` holds only the **optimized** bytes, plus the original's facts on
      the same row: `orig_digest`, `orig_mime`, `orig_bytes`, `orig_metadata`,
      and `optimized` (0 = stored as-is). A blob derives from
      exactly one original, so it is one fact with two sides — not two tables.
- [ ] **3b.4b** `ByOriginalDigest` is an indexed lookup on `orig_digest`, so a
      repeat attach skips decode+rescale. No `policy` key: a stored blob derived
      under an older policy is a different optimization, not a wrong one, and no
      fidelity is promised (D4).
- [ ] **3b.4c** Tests: same file twice ⇒ one `blobs` row **and no decode on the
      second** (decode counter, not timing); `blobs.digest` = sha256 of what
      `Get` returns and `orig_digest` = sha256 of the input, different for an
      optimized blob; two different originals optimizing to identical bytes
      share one row and each keeps its own `attachments.local_path`;
      `optimized = 0` implies `data` equals the input bytes.
- [x] **3b.5** Reject a header claiming enormous dimensions **before**
      allocation — a small PNG can declare a decompression bomb.
- [ ] **3b.6** Use `extinterpolation` filters for downscale quality, not the
      probe's nearest-neighbour loop (fast, but poor on photographs).
- [x] **3b.7** Tests: oversized-by-dimension is rescaled and the **stored**
      dimensions equal the rescaled ones; the digest equals the sha256 of the
      **stored** bytes (rehash what `Get` returns); above-cap rejected with
      nothing written; bomb header rejected pre-allocation; 4-byte "PNG"
      rejected; GIF and JPEG round-trip, not only PNG; attaching the same
      oversized image twice yields one blob.

> **`image/webp` is refused in v1.** `fcl-image` has no WebP reader (verified),
> so a WebP could be stored but never rescaled or dimension-checked — every
> limit above would silently not apply. Refusing is honest; accepting would be
> a false guarantee.

## Phase 4 — the resolver (the domain side of the seam)

- [x] **4.1** `TStoreImageResolver` implementing `IImageResolver`: `asBlob` reads
      the blob and base64-encodes to a data URI; `asUrl` passes through.
- [x] **4.2** On failure return `False` with a human reason — the wire layer
      turns that into a placeholder part naming the digest and dimensions.
- [x] **4.3** Test: a blob-backed attachment hydrates to `data:image/png;base64,…`;
      a missing blob yields a placeholder part in the built request, and the
      request still sends.

## Phase 4b — persistence (was missing from the plan)

> The SPEC specifies this (data flow steps 4 and 7, plus "a stored message
> reloaded from the store reconstructs its attachments"). The original TODO
> never scheduled it — `message_parts` appeared zero times. Without this phase,
> attachments survive **within** a session (the in-memory conversation store
> keeps `TChatMessage` values) and vanish on reload: the bytes remain in
> `blobs` and the text in `content`, but the reference is gone, so the model
> stops seeing the image. Phase 6's "never silently dropped" is violated by
> omission.

- [x] **4b.1** `HildiStore.Append` writes one `attachments` row per attachment,
      in order, `position` 0..n.
- [x] **4b.2** Reconstruct `Attachments` on load. **There are SIX message-row
      decode sites** in `HildiStore.pas` — find them with
      `grep -n 'Rec.Role := TMessageRole' src/domain/HildiStore.pas` (currently
      2756, 3582, 3657, 3719, 3783, 3866). Reconstructing in one and not the
      others gives a session that reloads correctly in the TUI and wrongly in
      the agent.
- [ ] **4b.3** Bulk-load attachments for a page of messages (one query, grouped
      by `message_id`) — not one query per message.
- [x] **4b.4** Tests: round trip with an attachment → reference intact, bytes
      not inlined; text-only round trip → empty attachment list; a message with
      two attachments → order preserved.

## Phase 5 — the tool (the convenience)

- [x] **5.1** `attach_image {path, detail?}` — reads the file, sniffs the mime
      from the magic bytes (not the extension), decodes the PNG/JPEG header for
      width/height, `Put`s the blob, and returns an **immediate text
      acknowledgement**: name, dimensions, size, digest prefix.
- [x] **5.2** The tool does **not** put an image in its result. It records the
      digest on the turn so the harness can promote it (D1/D2).
- [x] **5.3** `TAgentLoop` promotes pending attachments into a `user` message at
      the next request boundary — one place, adjacent to where `FinishCall`
      appends tool results.
- [x] **5.4** Tests: a real PNG round-trips to a `user` message with one image
      part; a missing file fails as a readable tool error; a 4-byte "png" is
      rejected as unsupported rather than stored.
- [x] **5.5** **Bounds:** refuse above a configured cap with a clear message.
      The SPEC's risk section names context blowout as the main hazard.

## Phase 6 — never silently dropped

- [x] **6.1** An unreadable blob degrades to a placeholder naming digest and
      dimensions, **in the transcript and in the request**.
- [x] **6.2** Test the placeholder both places.
- [x] **6.3** `mm_file://` is refused with a clear error, not ignored.

## Phase 7 — the snapshot exporter: SCRAPPED

**Dropped by the operator, 2026-12-16.** There is no convenient way to render a
widget to pixels in a TUI: `src/tui/core` has a cell surface (`TCell`,
`TSurfaceMemory`) and no glyph or pixel layer at all, so a snapshot would mean
bundling a font atlas. Not worth it for the first consumer, and not needed to
prove attachments work - `attach_image` already did that with a real PNG.

**The acceptance criterion it existed for still holds, by another route.** The
FEATURE wanted proof that attaching an image needs no TUI. That is now satisfied
by `attach_image` (Phase 5): the headless runtime calls it, and there is no TUI
in the path.

### What replaces it: an ambient marker, not for tool attachments

The operator asked for "an ambient marker of some sort - but probably not for
images read via a tool call."

Read that as: a message that carries an attachment is invisible in the
transcript once it is sent, because `Content` stays plain text (deliberately -
see Amendment 1). For an image the model fetched through `attach_image` the
acknowledgement already says what happened, and the tool result sits right
there in the transcript. But an attachment that arrived some other way - an
ambient task result, a future operator API - would leave no trace.

So the marker belongs on the **ambient** path, not the tool path. Not built;
recorded here so the next piece starts from the reasoning.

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
  change what `Content` means — additive `Attachments` only. `Content` is the
  text and nothing else: no placeholder, no digest, no machine noise.
- **Do not inline bytes in `messages.content`.** Every turn re-bills the whole
  context; `TTokenUsage` already had to widen to `Int64`.
- **A broken test binary looks green.** `hildi-tests` did not depend on
  `$(LLM_SRCS)` until `d8f5362`, so any `src/llm/` edit tested stale code.
  Fixed — but the rule stands: if `make test` does not spend time compiling, the
  binary you just tested is not the code you just wrote. Verify by mutation.
- **`file_edit` has silently no-op'd in this workspace.** After any edit to a
  doc or test, grep the file for what you added. A reported success is not a
  write.
- **A test that cannot fail is not evidence.** Verify the golden and each
  placeholder test by mutation before trusting them.
- **Register fields by construction** if the TUI snapshot exporter uses `TForm`:
  `TTextField.Create(FForm, 'name')` and nothing else.

## Not in v1

- `mm_file://`, multi-image-per-message optimisation, provider-specific
  `max_long_side_pixel`.
- **A pruning policy.** Permitted by D4, deliberately not implemented: pick a
  retention rule only once real disk growth is measured. What matters now is
  that nothing *depends* on a blob living forever.
- **Video and audio.** Transcribe, never store the master: video becomes sampled
  frames (ordinary image attachments), audio becomes a speech codec. Both need
  `ffmpeg`, which is installed here but **not vendored** — that is a packaging
  decision (optional external tool, or vendored libraries) before any code.
  Images need no external binary: `fcl-image` ships with FPC.
