# Attachments

## Overview

Let a message in the agent loop carry **non-text content** — images first —
alongside its text, so the model can see things the harness can only produce as
pixels: a screenshot of the TUI, a rendered diagram, a chart, a captured error
window.

The loop is text-only today in a way that reaches all the way down:
`TChatMessage.Content` is a `string` (`src/llm/LLMClient.pas:27`), the request
serializer emits it as a JSON string (`src/llm/LLMClient.pas:1137`), and
`messages.content` is a text column in SQLite
(`src/domain/HildiStore.pas:2607`). The provider already accepts more — the
Fireworks `chat/completions` schema takes `content: string | array of parts`, and
a part may be `{"type":"image_url","image_url":{"url":...}}` where the url is an
`https` link, a `base64` data URI, or an `mm_file://` reference. So this is a
gap in the harness, not a gap in the API.

## Problem Statement

**The immediate pain is the TUI lane, and it is the reason this feature exists.**

Everything in `src/tui/` is verified by arithmetic and unit tests. Nothing in
that lane has ever been *seen*: not by the agent that built it, not by an
automated gate. The recorded post-mortem is blunt — six separate times a
component was correct and correct-looking, passed its tests, and was found
broken only when the operator opened it. Four composites silently did not
forward `HandleEvent`; a CTA widget existed with zero instances in the demo.

The agent working that lane has no way to observe the thing it is building. A
text rendering (`TSurfaceMemory` rows printed to stdout) catches geometry and
clipping — it has, repeatedly, and it is cheap — but it cannot answer "does this
read as an inset well", "is that border dim enough", "does this spacing look
deliberate". Those are the questions that are currently being answered by
sending work to the operator, and that round trip is the bottleneck.

An attachment channel closes that loop: render the widget to a PNG, attach it,
look at it, fix what is wrong. That is the primary consumer.

The second pain is narrower and already written down: MCP tool results may carry
non-text blocks, and `MCP_Client_v1.SPEC` committed v1 to degrading them
to *"a placeholder note in v1 — never silently dropped."* Attachments are what
lets that eventually become real content instead of a note.

## Goals

- **One message model that can carry parts.** Text is a part; an image is a
  part. A message with no non-text parts serializes exactly as it does today.
- **Images are referenced, never inlined into stored content.** The bytes live
  once, addressed by digest; the message carries the reference. The request
  hydrates to base64 only at send time.
- **Nothing is ever silently dropped.** An image that cannot be attached becomes
  a visible placeholder in the transcript, in the model's view, and in the log.
- **The text path pays nothing.** A text-only session must produce byte-identical
  requests, identical store rows, and no extra memory. This is not a refactor of
  the common case; it is an addition beside it.
- **The model sees what the operator sees.** A screenshot attached by the
  harness and one pasted by the operator are the same kind of thing.

## User Stories

- As the agent working a rendering task, I want to attach a PNG of a rendered
  widget so that I can look at it and correct my own work instead of asking the
  operator to describe it.
- As an operator, I want to paste or point at an image in a message so that I
  can show the harness a screenshot without transcribing it into words.
- As a harness author, I want a tool result that yields an image (an MCP
  screenshot tool, a chart generator) to reach the model as an image so that the
  tool is actually useful.
- As an operator managing a long session, I want old images to stop costing
  tokens once they are no longer relevant, so that one screenshot does not
  poison the rest of the conversation.

## Acceptance Criteria

### Functional Requirements

- [ ] A message carries an ordered list of text and image parts; `Content`
      remains the concatenation of its text parts, so every existing reader
      (chat view, FTS, store, transcript) keeps working unchanged.
- [ ] A message with zero image parts serializes to `content: "<string>"`,
      byte-identical to today's request.
- [ ] A message with image parts serializes to `content: [{type,text},
      {type:"image_url",image_url:{url,detail}}]`.
- [ ] Image bytes are stored once in a content-addressed blob table
      (`sha256` hex), never in `messages.content`.
- [ ] Storing the same image twice stores one blob.
- [ ] A `base64` data URI and an `https` URL are both expressible as a reference.
- [ ] A stored image that can no longer be read degrades to a text placeholder
      naming its digest and dimensions, in both the transcript and the request.
- [ ] Attaching an image requires no TUI the operator cannot use: a headless
      path exists (a tool result, a flag, or an API call) because the primary
      consumer is a headless agent.

### Non-Functional Requirements

- [ ] A text-only session's request JSON is unchanged (asserted by a golden
      test), and its store rows are unchanged.
- [ ] No image bytes are held in memory longer than the request that needs them.
- [ ] `mm_file://` is **not** accepted in v1 (see Out of Scope) and produces a
      clear error rather than a silent failure.
- [ ] macOS + Linux; no new third-party dependency (`base64` is in `fcl-base`,
      already installed).
- [ ] `make check` green, including the leak gate: blobs and part arrays are
      owned and freed.

## Success Metrics

### Quantitative

- A rendered widget can go from code to a PNG the model has seen in one command.
- Peak memory during a request with one 2 MB PNG stays within a small multiple
  of today's peak (measured, not assumed).
- Token cost of an attached image is bounded by the `detail` setting, and a
  `low`-detail 1600×1000 screenshot costs orders of magnitude less than the same
  image at `high`.

### Qualitative

- The text path is provably untouched — a reviewer can see the common case is
  unchanged without reading the new code.
- A placeholder in the transcript tells the reader *what* was dropped and where
  it went.

## Constraints

### Technical

- FPC 3.3.1, `{$mode delphi}{$H+}`; Conventional Commits; `make check` green.
- Must not change the meaning of `TChatMessage.Content` — too many readers.
- The LLM library must stay standalone: `llm-standalone` and the boundary
  ratchet must not learn about the store or the TUI. **The blob store cannot be
  reached from `src/llm/`.** The client receives hydrated data; it does not look
  it up.
- Provider-agnostic: the Fireworks/OpenAI part shape is the v1 wire format;
  other gateways in `LLMProviders` inherit it.

### Business / Time

- ~~The snapshot exporter (card #37) is the intended first consumer.~~
  **Dropped as a consumer (2026-12-16):** a TUI has no pixel layer, so rendering
  a widget to an image would mean bundling a font atlas. `attach_image` is the
  first consumer now, and it is headless - which is what the "no TUI required"
  criterion was really asking for.

## Dependencies

### Internal

- `src/llm/LLMClient.pas` — `TChatMessage`, `TChatMessageArray`, the request
  serializer at `:1137`.
- `src/llm/LLMProvider.pas`, `src/llm/LLMProviders.pas` — the provider/model
  registry, so a request can know whether its model accepts images at all.
- `src/domain/HildiStore.pas` — `messages` table and `Append`.
- `src/domain/HildiHash.pas` — `Sha256`, `Sha256Hex`, `Sha256File` already exist.
- `src/domain/HildiAgent.pas` — `FinishCall` (`:1685`) and the batch appenders
  (`:1759`) are where a tool result becomes a message.
- `fcl-base/base64` — encode/decode, already available.
- Supersedes nothing. `MCP_Client_v1.SPEC`'s placeholder decision is
  refined by this feature, not replaced.

### External

- Fireworks `chat/completions` — `ChatMessageContent`,
  `ChatMessageContentImageURL`. Verified against
  `docs.fireworks.ai/api-reference/post-chatcompletions` (schema fetched, not
  recalled).

## Risks

- **Context blowout.** One base64 PNG can be megabytes; every turn re-bills the
  whole context. `TTokenUsage` already had to widen to `Int64` after a long
  session crossed `MaxInt`. Mitigation: reference-not-inline (hard requirement),
  per-request image cap, eviction of stale images to placeholders, `detail:low`
  default for screenshots.
- **Store bloat and data loss.** If bytes go in `messages.content`, every
  transcript row grows and the FTS index carries binary. Mitigation: blobs
  table, digest-addressed, content column untouched.
- **A text-only regression.** A part-based rewrite of `Content` would touch
  every reader. Mitigation: additive `Parts` field; golden test proving the
  text-only request is byte-identical.
- **Provider variance.** Servers disagree on whether `tool` messages may carry
  images and on which `detail` values are honoured. Mitigation: v1 image parts
  on `user` messages only (see Open Question 1), and treat unknown `detail` as
  omitted.
- **Silent drop.** The failure mode that started this lane. Mitigation: an
  unrenderable image is a *visible* placeholder with a reason string, asserted
  by test.
- **The feature is built and nothing uses it.** Also the recorded failure mode
  of this repo. Mitigation: the acceptance criterion "no TUI required" exists so
  the consumer can be a headless tool on day one - and `attach_image` is that
  tool. It is called by the runtime with no TUI in the path, and it was
  exercised end to end against a real PNG.

## Out of Scope

- **Video.** The schema accepts it; nothing in this harness produces it.
- **`mm_file://` / the Files API.** A second upload path with its own lifecycle;
  not needed for screenshots.
- **Pasting an image into the TUI.** A clipboard-image path is a separate
  feature on top of a working channel, not a prerequisite for the agent to see
  a PNG.
- **OCR, captioning, image processing, resizing.** We send what we have and let
  the provider's preprocessing do its job; `max_long_side_pixel` is passed
  through if set, not computed.
- **A blob browser / garbage collector UI.** A GC policy question is open
  (Open Question 2); a UI is not v1.
- **Streaming image input.** Images are per-message, not per-delta.

## Future Considerations

- MCP non-text result blocks promoted from placeholder note to real parts
  (`MCP_Client_v1.SPEC`).
- PDF and audio parts, once a consumer exists.
- Clipboard paste and a TUI attachment indicator.
- Per-turn image retention policy driven by the context budget machinery rather
  than a fixed count.

## Open Questions

1. **Which roles may carry an image?** The schema puts `role` and `content` in
   one `ChatMessage` shape, so nothing in the API forbids a `tool` message with
   an image part — but server behaviour varies. Recommendation: **v1 attaches
   images to `user` messages only.** A tool that produces an image returns a
   *reference*; the harness promotes it to a `user` message carrying the image
   on the following turn, with a text line naming the tool call it came from.
   This keeps one code path and does not depend on unverified server behaviour.
2. **Blob lifetime.** Content-addressed blobs are deduplicated, so deleting one
   message must not delete bytes another message still needs. Options: never
   collect (simplest, bounded by disk), collect on session delete, or a
   reference count. Recommendation: **never collect in v1**, revisit when disk
   usage is measured.
3. **`detail` default.** `low` for harness screenshots (cheap, and a terminal
   grid is low-information), `high` for operator-supplied? Or one global
   default? Recommendation: per-attachment, defaulting to `default`, with the
   snapshot tool passing `low`.

## Notes

**ICE score:** Impact 8, Confidence 7, Ease 5 → **20/30**. High impact because it
unblocks the most bug-prone lane in the repo and is the only way an agent can
verify visual output. Confidence is lower than usual because provider behaviour
for non-`user` roles is unverified. Ease is mid because the message record is
shared by the loop, the store, and every transcript reader.

**The design principle, stated once:** text is the common case and must not
move. Parts are additive. Anything that requires rewriting the text path is the
wrong approach.
