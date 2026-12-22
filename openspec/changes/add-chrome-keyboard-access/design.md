# Design

## Context

See proposal.md. Constraints that shape the design:
- Guest-owned keys (Tab, arrows, Enter family) must stay intercepted: Tab is the only
  path to command-line completion and the direction keys would otherwise move focus
  onto chrome buttons that a following Enter then activates.
- The guest uses F1..F12, Ctrl+letter, Alt+letter, arrows, Tab, Enter and Esc heavily,
  so the entry chord must avoid all of those.
- 2in1 is the hard case (no control overlay, no in-app keyboard) but the same fix
  should cover tablets and phones with a hardware keyboard.
- `modalOpen()` already makes every hardware-key path decline, so anything opened as a
  modal is guaranteed to own the keyboard.

## Decisions

### D1: `Ctrl+Alt+C` is the host chord

Ctrl+Alt+letter is rare in DOS software (Ctrl+letter and Alt+letter are common, the
three-key chord is not) and it survives every form factor's keyboard. Alternatives
rejected:
- The Meta/Windows key (2076/2077): the guest never needs it, but 2in1 delivers it to
  the system launcher before the app sees it.
- F11/F12 or Ctrl+F1: DOS applications bind function keys, and DOSBox itself uses
  Ctrl+F1 for the keymapper.
- Alt+Enter: DOSBox's own fullscreen toggle.
- A double-tap of a modifier: indistinguishable from the guest's own use of Ctrl/Alt.

### D2: One modal action sheet, not restored focus traversal

Re-enabling traversal for chrome would re-create the original defect: any chrome
button in the traversal order is a landing site for the direction keys the guest
needs. A modal sheet instead:
- is exempt from injection by construction (`modalOpen`), so arrow/Tab/Enter behave
  like a normal ArkUI dialog inside it;
- covers every chrome surface with one implementation (title row, control bar,
  KeyboardPanel) instead of eight `tabIndex` states that all have to switch together;
- gives the same entry point on 2in1, tablet and phone.

### D3: Rows are Buttons; the first row takes focus on appear

A `Button` with custom content keeps the app's row styling while inheriting the
framework's focus and Enter/Space activation semantics; a plain focusable `Row` would
need a hand-written Enter handler. The sheet builder requests focus on the first row
id in `onAppear` so the panel is usable with zero pointer movement.

### D4: The chord is consumed at `onKeyPreIme`, both halves, before guest injection

The chord is checked before `injectGuestOwnedKey` in both the root and the IME-field
handlers, and its key-down and key-up are both consumed, so the guest never sees a
bare `C` make or an unmatched break. While any modal is open the chord is ignored
(`modalOpen`), so it cannot stack a second sheet on the settings sheet.

### D5: Opening the sheet follows the modal contract

Opening releases guest-held keys (`releaseAllKeys`), exactly like the quick menu and
the settings sheet: the overlay owns the keyboard and a key held behind it would be
unreachable. Closing writes the one-way `isShow` state back in `onDisappear`.

### D6: Dismissal returns the keyboard to the guest

Esc (handled by the sheet) or a tap outside closes it; the page root keeps focus, so
the next Tab/direction key is intercepted for the guest again with no extra state.

## Risks / Trade-offs

- [Chord collides with a guest application] → Ctrl+Alt+C is not a DOS conventional
  binding; if a report appears, moving the chord is a one-line change in
  `Index.isChromeChord`.
- [`getModifierKeyState` is optional in the SDK] → treated as "no chord" when absent;
  the sheet is then reachable only by pointer, which is the status quo, never a crash.
- [Sheet rows duplicate quick-menu actions] → the quick menu is a pointer popup with
  its own fit constraints; sharing its builder would tie a keyboard surface to a
  pointer bubble's layout. The handlers themselves (`emu.reset`, `openSettings`,
  `handleMountButton`, …) are shared, only the row chrome is duplicated.

## Follow-ups (2026-12-22, after on-device implementation)

Measured on the MateBook Pro 2in1 (HarmonyOS 6.1) with the signed HAP:

- **D3 superseded.** `Button` rows never held framework focus on device (`requestFocus`
  in `onAppear` left Enter inert, and the root already sees every key), so the panel uses
  a plain focusable-free `Row` plus an app-driven selection: `@State actionFocus`,
  `moveActionFocus`, `runAction`, handled in `handleActionPanelKey` (Up/Down/Tab/
  Space/Enter/Esc). This also keeps `tabIndex` out of the picture entirely.
- **D5 superseded.** The panel is *not* a `bindSheet`: with a sheet open neither the
  sheet content nor the root `onKeyPreIme` received the direction keys (measured), which
  would leave the panel keyboard-dead. It is an in-page overlay, a direct child of the
  page `Stack`, and therefore has no one-way `isShow` to write back; `showActionSheet`
  is set false by Esc, the outside tap, and the rows that open another surface.
- **New constraint: the overlay must sit outside every `if (!IS_DESKTOP)` branch.** On
  the 2in1 `IS_DESKTOP` is true, so the first version, nested inside that branch, never
  built at all (a `PANELBUILD` hilog probe stayed silent even with the condition forced).
- **New constraint: the scrim must be the full-size `Stack` itself.** An empty `Column`
  at 100% x 100% paints nothing (canvas stayed undimmed); the dim (`#66000000`) and the
  outside-tap dismissal live on the wrapper `Stack`, and the card's `.onClick(() => {})`
  consumes its own taps.
- **New constraint: row icon/label must be read inside the builder.** `@Builder`
  arguments are evaluated when the enclosing branch runs, so a row built from arguments
  kept stale text: after pausing, the row still read 暂停 while the title bar already
  showed the resume glyph. `actionRow` now calls `actionIcon(index)`/`actionLabel(index)`.
- **D1 modifier source superseded.** `KeyEvent.getModifierKeyState` reported false for
  every key under injected input on device, so Ctrl/Alt are latched by
  `trackHostModifiers` from the same key stream; the root `onBlur` clears the latches
  (a modifier released while another window had focus never delivers its key-up).
