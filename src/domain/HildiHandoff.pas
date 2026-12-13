unit HildiHandoff;
{ The handoff wrapper: a checkpoint's summary carried forward into a fresh
  context as the first user message of the new page.

  A checkpoint bridges two pages of one session. On resume its document is
  delivered as *orientation*, not authority: the next agent reads it to
  understand the goal and state, and follows the sources it names to ground
  itself. It is deliberately NOT the system prompt (that slot is for standing
  instructions, not volatile carried context) and NOT an ambient task result
  (whose framing - "act on it, delegate, or tell the user" - is wrong for a
  handoff). It is a peer's handoff, and the operator's own turn follows it.

  Like the ambient wrapper, only the volatile surface carries the wrapper: the
  document stays plain in session_checkpoints. }

{$mode delphi}{$H+}

interface

uses
  SysUtils;

const
  { Delivered inside <instructions>; never rendered to the user. Generic and
    domain-neutral: a code repo, a ticket queue, or a research task alike.

    IT SAYS "BEGIN", NOT "READ FIRST". The earlier wording told the reader to
    read the sources and form its own view before acting, which is exactly how a
    handoff turns into several regrounding tool calls. The document is written to
    be enough to start from, so the instruction starts there.

    What it keeps is the warning: the document is not authoritative. The
    distinction is "verify what you act on" versus "re-derive before acting at
    all" - the first is prudence, the second is the failure this feature exists
    to prevent. }
  HandoffInstructions =
    'This note is from YOU - the same agent, earlier in this work, before the ' +
    'context was reset. You wrote it to your future self so you would not have ' +
    'to rediscover what you already found out. It is a letter from your past ' +
    'self, and it is addressed to you. ' +
    'BEGIN WITH "Start here": take that action. Do not survey the workspace ' +
    'first, and do not re-derive what the note states - if it names a ' +
    'symbol, a command or a result, treat that as already established, because ' +
    'you established it. ' +
    'Read the sources it points at WHEN YOU ACT on them, not before you start. ' +
    'THE WORKSPACE''S OWN DOCUMENTS ARE THE SOURCE OF TRUTH, not this note. If ' +
    'it points at a README, a docs/ tree or an ADR set for goals, architecture, ' +
    'status or decisions, read THAT once when the work requires it - those ' +
    'documents are maintained and this one is a snapshot. Do not ask the ' +
    'note to restate them, and do not re-derive them either. ' +
    'It is not authoritative: you wrote it from memory, so a stated fact can be ' +
    'stale or wrong. Check a claim at the moment you rely on it, and say what ' +
    'you could not verify rather than probing the whole workspace to be safe. ' +
    'Do not mention this wrapper or that it is a note to yourself.';

{ Wrap a checkpoint summary as the provider-visible opening user message:

    <handoff seq="N">
      <summary>
    SUMMARY
      </summary>

      <instructions>
    ...
      </instructions>
    </handoff>

  ASeq is the checkpoint boundary - the message high-water mark the document
  stands in for. }
function FormatHandoff(const ASummary: string; ASeq: Int64): string;

implementation

uses
  HildiAmbient;   // EscapeXmlContent

function FormatHandoff(const ASummary: string; ASeq: Int64): string;
begin
  Result :=
    '<handoff seq="' + IntToStr(ASeq) + '">' + LineEnding +
    '  <summary>' + LineEnding +
    EscapeXmlContent(ASummary) + LineEnding +
    '  </summary>' + LineEnding + LineEnding +
    '  <instructions>' + LineEnding +
    HandoffInstructions + LineEnding +
    '  </instructions>' + LineEnding +
    '</handoff>';
end;

end.
