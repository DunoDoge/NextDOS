# Proposal

## Why

On a tablet with an external hardware keyboard and 禁用系统软键盘 enabled, a single
Tab press can leave the guest with a permanently held key: the key-up is lost in the
ArkUI key dispatch / OS delivery layer (blockSoftKeyboard unmounts the IME field, so
the tree has no focus anchor and the Tab up never reaches any app callback — the
project has already measured two other key-delivery quirks of this class), and the
engine's typematic emulation (keyboard.cpp, correct DOS behavior) then re-presses the
held key every ~33 ms forever. The user-visible result is the reported bug: the DOS
shell endlessly cycles command-line completion candidates with no way to stop it
except killing the app. The app today has no recovery path at all: it cannot forward
a key-up it never received, ArkUI's `KeyEvent` carries no repeat/held-state field,
and the SDK exposes no window-level key hook.

The same stuck-key class is reachable through two in-app gaps found during analysis:
`KeyboardPanel.aboutToDisappear` releases latched modifiers but not a key whose touch
is still down when the panel unmounts, and `ControlKeyBar` never releases its latched
sticky Ctrl/Alt on unmount.

## What Changes

- New NAPI export `releaseAllKeys`: the native input layer tracks every scancode it
  injected as down and, on call, pushes a synthetic SDL key-up for each through the
  normal event queue, so the engine thread consumes the breaks on its own dispatch
  path (thread-safe; no engine globals touched from the JS thread). This disarms the
  engine typematic and un-sticks the guest.
- Quick menu gains a 释放所有按键 action, and opening the quick menu or the settings
  sheet automatically releases all guest-held keys (input paths already decline while
  a modal is open; held keys must not linger behind it — same contract the gamepad
  HUD already follows).
- `DosEmulator.injectKey` gains a down-latch: a Down whose key is already latched down
  is dropped (host auto-repeat floods collapse to a single guest make; the engine
  typematic is the single, DOS-correct repeat source), Ups always pass and unlatch.
  The latch clears on `reset()`, on `stop()` (the next start boots a fresh keyboard)
  and on release-all.
- `KeyboardPanel.aboutToDisappear` also releases the in-progress held (non-sticky) key.
- `ControlKeyBar` gains `aboutToDisappear` releasing latched sticky Ctrl/Alt.
- `DosEmulator.injectKey` logs `(keyCode, down)` at debug level — cheap permanent
  diagnostics and the on-device instrument that lets the next repro tell apart the
  two platform-side loss variants (single lost key-up vs. OS repeat flood).

## Capabilities

### New Capabilities

- `guest-key-release`: releasing and deduplicating key injections into the guest —
  the release-all escape hatch, the injection down-latch, and the unmount/handoff
  release guarantees of every on-screen key surface.

### Modified Capabilities

(none — the project has no specs yet; this is the first)

## Impact

- `entry/src/main/cpp/ohos/ohos_input.cpp`: down-scancode tracking + release-all.
- NAPI export trio updated together per project rule: `cpp/napi_init.cpp`,
  `cpp/types/libentry/Index.d.ts`, `ets/model/DosEmulator.ets` (export, release
  wrapper, down-latch, debug log).
- `ets/pages/Index.ets`: quick-menu action row, auto-release on quick menu / settings
  sheet open.
- `ets/view/KeyboardPanel.ets`, `ets/view/ControlKeyBar.ets`: unmount release fixes.
- `docs/wiki/05-napi-interface.md` if it enumerates the NAPI exports.
- No vendored-engine patch (`third_party/**` untouched, NOTICE.md unchanged); engine
  typematic and config behavior unchanged; no new permissions; no settings-schema
  change.
- On-device verification is required (emulator cannot reproduce external-keyboard
  dispatch).
