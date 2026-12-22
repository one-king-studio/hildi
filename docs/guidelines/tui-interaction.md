# TUI Interaction Guidelines

Rules for **how a dialog is driven**: keyboard focus, the tab ring, mouse
hit-testing, read-only fields, and what a key press means inside a section.
These were all paid for by live reports from the operator, not by the suite —
the rendering invariants live in `docs/guidelines/tui-rendering.md`.

Read this before adding a dialog, a focusable field, or a keybinding.

## 1. Keyboard first: everything is reachable without a mouse

Every action a dialog offers must be reachable by keyboard. A CTA that exists
only as a click region (a footer button with no key) is not keyboard
accessible, however pretty it is.

### 1.1 The tab ring: content stops, then footer CTAs

`TModal` owns ONE ring per dialog:

```
[ first content field ] -> ... -> [ last content field ] -> [ CTA 1 ] -> [ CTA 2 ] -> (wrap) back to the first field
```

- **Tab** steps forward, **Shift+Tab** backwards, and it **wraps** at the ends.
- It is implemented via a widget protocol on `TWidget`: `FocusStep(AForward)`,
  `FocusFirst(AFirst)`, `HasFocus`, `ClearFocus`.
- **A step is NON-WRAPPING and DECLINES the key at its own end** — returning
  `False` is the signal the host uses to hand Tab to its footer. A widget that
  wraps internally makes the footer unreachable.
- Containers forward the protocol to their children: `TContainer`,
  `TSingleChild`, `TScrollContainer`. **A composite that forgets to forward
  `FocusStep`/`FocusFirst`/`HasFocus`/`ClearFocus` makes its children
  unreachable** — the same rule the forwarding gate (`TestTUIForwarding`)
  enforces for `Measure`, `Render`, `HandleEvent` and `CopySelection`.
- `TForm` implements the protocol over its fields; `TForm.FocusNext` /
  `FocusPrev` (bound to Up/Down) still wrap, because they are the form's own
  navigation; Tab uses the non-wrapping `FocusStep`.

### 1.2 Footer CTAs are tab stops, and Enter/Space fires the focused one

- A focused footer CTA renders in the **accent colour** (`FooterFocusKeyAttr` /
  `FooterFocusActionAttr`); a highlight that does not move looks like Tab did
  nothing.
- **Enter or Space** activates the focused CTA exactly as a click does.
- **A subclass that handles Enter (or Tab) itself must let the footer ring see
  the key first.** Concretely: call `inherited HandleEvent` first, or check the
  footer focus before your own `case`. This is the bug that shipped: the ring
  moved focus and highlighted the CTA, but Enter still did the list's own
  action on six dialogs whose `HandleEvent` returned early.
- A footer pair with **no key** (a status phrase like `working`) is not a stop
  and cannot be clicked: `NextFooterStop` skips it.

### 1.3 Read-only fields are not tab stops

- A **read-only** field (`TFormField.ReadOnly`) shows its value and takes no
  edits: no caret (`FEdit.Active := Focused and not ReadOnly`), declines keys,
  and **is skipped by Tab/Shift+Tab, click-to-focus, and the initial focus
  seed**. A cursor that types nothing is worse than no cursor.
- The focus seed goes to the **first editable field** — not blindly to index 0.
- The scan is `TForm.NextFocusable`; the seed uses it after `Arrange`, and
  before `Arrange` the focused index is simply 0 (tests must arrange first).

### 1.4 Sections inside a dialog: Tab cycles, arrows act within

A dialog with more than one group of choices (the approval dialog: **Options**,
**Scope**, **Actions**) uses the same idea at a smaller scale:

- **Tab** cycles the **sections** (Shift+Tab backwards).
- The **arrows act within the focused section**:
  - Options: Up/Down pick an option;
  - Scope: Left/Right flips the value;
  - Actions: Left/Right moves between the footer's accept / deny, and Enter
    fires the highlighted one.
- The focused section must be **visible** — brighten its label (same columns, so
  nothing shifts) or use the option arrow; never rely on an invisible focus.
- Direct keybindings still work from any section (`g`/`w`/`s` for scope,
  digits for options). The section ring is a *discoverable* path, not the only
  one.
- A dialog that owns its own section ring hands the footer highlight to its
  Actions section through `FooterFocusIndex` (protected on `TModal`), and
  clears it in the other sections.
- If a dialog's old meaning for Tab collides with the ring (it cycled a value
  on Tab), decide explicitly: move that meaning to an arrow (see the approval
  dialog) or document why Tab is not the ring there.

### 1.5 Show the keys, and keep the hint true

- A key hint printed in a dialog must match what the key does: the scope hint
  reads `← → / g w s` because the arrows do the cycling now.
- The footer text is the contract: `enter accept   esc deny`. If a CTA is added
  or re-keyed, update both the footer and its `FooterClicked` mapping.
- **A hint that cannot be pressed is a lie.** Only list keys you handle.

## 2. Mouse: a click must do what the key does

Mouse support is secondary to the keyboard but must never disagree with it.

- **Hit-test geometry must be the geometry you drew.** Use the shared rules
  (`FooterWidth`, `FooterX`, `ModalFooterPad`, `NextFooterStop`) for hit-testing
  instead of re-deriving columns; two copies drift by a column.
- **Click a footer CTA → `FooterClicked(key)`**, the same entry point as Enter
  on the focused CTA. Never a second code path: "a CTA that behaves differently
  from the key printed on it is worse than one that does nothing".
- **Clicking a field focuses it**, then the event goes to it. Clicking a
  **read-only** field does not move focus to it.
- A motion event (button `mbNone`) only brightens (hover); it never selects.
  Selection happens on a press. A release may end a drag.
- The wheel scrolls the surface **under the pointer** (the command band in the
  approval dialog, the body otherwise). Two scrollbars, two areas, same look.
- **Dim the background once per modal**; a modal that dims again each frame
  accumulates and goes black.
- Clicking outside the footer must reach the content — do not swallow it.

## 3. Read-only values: show all of it

- A read-only field whose value is **wider than its control** scrolls it as a
  **marquee**: one cell per tick, a gap, then wrap (`TPromptLine.Marquee`,
  `MarqueeIntervalMs`, `MarqueeGapCells`). With no caret, there is nothing else
  to bring the tail into view.
- The marquee **registers an animation only while the text overflows**; a value
  that fits costs nothing and the app does not tick for it.
- An editable field keeps caret-follow scrolling (no marquee).
- For the same reason a read-only field has no caret and is skipped by the tab
  ring (§1.3).

## 4. Animation and the frame clock

- Widgets **never read the clock**; the app passes it via `Advance(ANowMs)`.
  Every composite on the path must **forward** `Advance`/`Animating` —
  `TModal` → `TScrollContainer` → `TForm` → field → editor. Before this was
  wired, a field's marquee could never be reached from the modal.
- A widget registers an animation with `SetAnimation(interval)` on discrete
  state changes and clears it when it stops (`docs/guidelines/tui-rendering.md`).

## 5. Labels, titles, and picking

- Dialog **titles and field labels are Title Case**: `Add Provider`,
  `Base URL`, `API Key`. (Constants in code stay lower-case; only the strings
  shown to the operator are Title Case.)
- **A pick field is a pick, not a text box** (`TPickField`): the slug must be
  one this build can speak. Give it a **display label** separate from its value
  when the operator-facing text differs from the key (`SetLabelledItems`:
  "Fireworks.ai" shown, `fireworks` returned).
- When a stored value is not in the offered list, **append it** (`AppendItem`)
  so an edit cannot silently turn the row into some other one.
- A field that **decides other fields** (the provider type filling Name and
  Base URL) goes **first** in the form, and its change must re-apply the
  defaults — including *clearing* values it filled in when switching away from
  a fixed choice.
- A form is only what is genuinely its own: a **fixed vendor's** name and base
  URL are facts (read-only, filled in); an **OpenAI-compatible** endpoint is the
  operator's own (editable). Do not offer a field that belongs elsewhere — the
  provider form has **no model field** (a model belongs to an agent).
- Put the first selection first in the tab order; a missing default is a blank
  form, not a filled one.

## 6. Validation, errors, and busy state

- The field **renders its own error**; a field that can be invalid but cannot
  draw why looks like a hang (`docs/features/TUI_Widgets/Form_Widgets_v1.SPEC.md`).
- Errors are direct, not blur-gated: `Submit` marks every field; a pristine
  form is not shouting (`ShowError`).
- A host-side failure (connection check, store error) is painted by the dialog
  below the form, in the accent colour; it must not close the dialog.
- A **busy** state holds the modal open and disables submission so the operator
  cannot double-submit.

## 7. Testing what you just built

The suite cannot see a terminal, so pin the behaviour:

- **For a ring**: Tab from the first field steps through the fields, then the
  footer CTAs, then wraps; Shift+Tab goes back; a focused CTA activates on
  Enter/Space; a read-only field is never landed on.
- **For a section ring**: Tab moves between sections; the arrows act only in
  their own section; the reported choice carries the scope/option the operator
  could see.
- **For a marquee**: scrolling a wide value, inert when it fits, off by default.
- **For a forwarding rule**: the composite forwarding gate in
  `tests/TestTUIForwarding.pas` must cover any new method a child depends on.
- Arrange before asserting a focus seed: the seed happens in `Arrange`.
- Compare non-ASCII glyphs by **code point** (`Ord(Cell.Ch[1]) = $2190`); a test
  unit without `{$codepage utf8}` compares the bytes, not the glyph.
- **Constructing a dialog is a test.** A crash at construction (two
  duplicate `AddField` calls) sat on `main` with a green gate because no test
  ever constructed the form.

## 8. Pitfalls that cost a live bug

| Symptom | Cause | Fix |
| --- | --- | --- |
| footer CTA highlighted but Enter does nothing | subclass `HandleEvent` returns before `inherited` | let the footer ring see the key first (§1.2) |
| Tab skips the footer and loops the form | a widget wrapped its own step | non-wrapping step; the modal owns the ring (§1.1) |
| two highlights on screen | footer focus not cleared when focus re-enters content | `ClearFocus` on the content before setting footer focus |
| marquee never moves | `Advance` not forwarded through a composite | forward it (§4) |
| click lands a column off | hit-test re-derived the geometry | use the shared rule (§2) |
| a value cut off at the border | read-only field has no caret to follow | marquee (§3) |
| Tab moves focus onto a field you cannot type in | read-only is still a stop | `NextFocusable` skips it (§1.3) |
| a hint names a key that does nothing | hint and handler drifted | update both (§1.5) |

## Related

- `docs/guidelines/tui-rendering.md` — measure/arrange invariants, animation
  registration, idle loop.
- `docs/design/TUI_Design_Language.md` — glyphs, colour, layout.
- `docs/features/TUI_Widgets/Form_Widgets_v1.SPEC.md` — `TForm`/field contracts.
- `docs/features/TUI_Widgets/` — the widget kit's own feature artifacts.
