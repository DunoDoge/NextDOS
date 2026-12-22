# Design

## Context

See proposal.md - Why for the repro (tablet + external keyboard + 禁用系统软键盘, one
Tab press, endless completion cycling) and the proposal's Impact for the touched
files. Static analysis closed every layer the app owns: ArkTS dispatch is Down/Up
symmetric in every focus configuration, the NAPI bridge is stateless, the SDL push
path has no filters, and keyboard.cpp's typematic (make arms it at ~33 ms, only the
matching break disarms it) is correct DOS behavior. The make/break split happens in
the platform's key delivery, upstream of every app callback, and ArkUI's `KeyEvent`
carries no repeat/held-state field — so the app cannot detect a stuck key at press
time and must instead guarantee recovery. Two variants remain possible until one
instrumented on-device repro: a single lost key-up (lone make) vs. an OS auto-repeat
flood of makes with a lost final key-up. Both terminate in the same guest state
(typematic armed, no break) and both are cured by the same release-all path, so the
fix does not depend on discriminating them.

Two in-app gaps of the same stuck-key class were found and are closed here: a key
whose touch is still down when `KeyboardPanel` unmounts is never released, and
`ControlKeyBar` never releases its latched sticky Ctrl/Alt on unmount.

## Goals / Non-Goals

**Goals:**

- One authoritative record of "keys we pushed down to the guest", kept at the
  native injection choke point that every input path (hardware keys, IME diff,
  KeyboardPanel, ControlKeyBar, GamepadOverlay) already funnels through.
- Recovery from any stuck key in at most two taps (open quick menu = auto-release;
  explicit 释放所有按键 row as the manual path), without restarting the emulator.
- Permanent, cheap diagnostics: every injection logged before any dedup, so the next
  on-device repro shows exactly what the platform delivered.

**Non-Goals:**

- Fixing the platform's lost key-up itself (upstream of all app callbacks; not
  observable at press time).
- Hardening the focus tree (sequential focusable anchor etc.) — a follow-up gated on
  the measurement the debug log will produce.
- The gamepad phase-2 analog stick (separate design in
  `docs/prd-virtual-gamepad.md`), issue #3's keyboard escape hatch, and any change
  to the engine's typematic semantics or config behavior.

## Decisions

### D1: One native down-set serves both dedup and release-all

`ohos_input.cpp` keeps a set of key values it has pushed down (scancode-level, the
same value the pushed SDL event carries). `input_inject_key`: a Down whose key is
recorded is dropped (host auto-repeat collapses; the guest's typematic stays the
only repeat source); an Up always passes and unrecords. `input_release_all` pushes
an Up per recorded key through the same push path and clears the set. All access is
on the NAPI/JS thread (every inject call site crosses it), so no locking is needed;
`SDL_PushEvent` is thread-safe and the engine thread consumes the breaks on its
normal dispatch path, disarming typematic.

Alternatives rejected:

- Calling `MAPPER_LosingFocus` from NAPI: it walks engine statics (mapper events,
  `KEYBOARD_ClrBuffer`) owned by the engine thread — a data race from the JS thread.
- An ArkTS-only down-latch looping `injectKey(key, false)`: can only release what
  the ArkTS layer remembers; leaves no authoritative record at the hop that actually
  reaches the guest, and would need the same native bookkeeping anyway for robustness.
- Dual state (ArkTS latch for dedup + native set for release): two records can
  desync; a single record at the choke point is simpler and guest-accurate.
  Scancode-keyed dedup is also guest-correct for the three keycode pairs that share
  a scancode (2010/2114, 2066/2116, 2117/2120): a sibling keycode's Down while the
  scancode is held is exactly the re-make the guest should not see.

### D2: Restart and stop clear the down-set in the NAPI path

Engine restart gives a fresh keyboard (keyboard_reset → clear_buffer → typematic
disarmed), so the injection record must reset with it: the restart NAPI handler
calls a native clear (`input_clear_down_state`) on the same JS thread as all set
access. The stop handler clears too, because a later start boots that same fresh
keyboard; leaving the records behind would deduplicate the first press of the new
run away as a repeat. This is the spec's "reset or stop clears the down state"
scenario.

### D3: Release triggers are the two modal surfaces plus a manual action

Quick menu `onAppear` and settings sheet `onAppear` auto-release; the quick menu
gains a 释放所有按键 row for explicit recovery. Input paths already decline while
`modalOpen`, so no key may stay held behind those surfaces — the same contract
GamepadOverlay follows. Opening the in-app keyboard does NOT trigger release-all:
its unmount paths are being fixed at the source (D5), and a blanket release there
would mask regressions in those paths instead of surfacing them.

### D4: Diagnostics log before dedup, at the wrapper

`DosEmulator.injectKey` logs `(keyCode, down)` (hilog debug, domain `0x0000`, TAG
`'NextDOS'`, `%{public}` only) before forwarding, so the log captures what the
platform delivered, not what dedup let through — this is what discriminates the two
loss variants on device.

### D5: Unmount gaps closed at the source

`KeyboardPanel.aboutToDisappear` additionally releases the in-progress held
(non-sticky) key, not just latched modifiers; `ControlKeyBar` gains
`aboutToDisappear` releasing its latched sticky Ctrl/Alt. These release through the
existing `injectKey` path, so the down-set stays consistent.

### D6: No engine patch

`third_party/**` is untouched (no NOTICE.md entry): the typematic is correct DOS
behavior; the fix is entirely the app's injection hygiene plus a recovery path. The
NAPI export follows the project's three-together rule (`napi_init.cpp`,
`cpp/types/libentry/Index.d.ts`, `DosEmulator` wrapper).

## Risks / Trade-offs

- [Dedup drops a re-make whose first make the guest never saw (i8042 buffer
  overflow drop)] → the key recovers on the next full press cycle (its Up passes);
  overflow requires a guest that stalls reading input for multiple frames — the same
  keystroke is lost today, just differently.
- [Recovery by re-pressing the stuck key inserts an extra character] → with dedup the
  recovery re-press's Down is dropped and only its Up reaches the guest, so re-press
  becomes a clean stop for the cycling — an improvement over today, where the
  recovery press injects another make into the guest.
- [Release-all pushes breaks for keys the guest may not hold] → verified harmless:
  `KEYBOARD_AddKey` on an unmatched break is a no-op besides typematic disarm —
  which is exactly the disarm a stuck key needs.
- [Set desync between JS thread and engine thread] → the set is only touched on the
  JS thread; the engine thread only consumes queued SDL events. No shared mutable
  state.
- [Emulator cannot verify the repro] → on-device verification with the user's
  tablet + external keyboard is required (tasks group 5); the debug log is the
  measurement instrument. If neither device is reachable, the change ships with its
  static gates only and this is stated explicitly.

## Migration Plan

No data, settings-schema, or engine-config migration; roll forward only. Rollback =
revert the commit — behavior returns to today's (stuck keys have no recovery path).

## Open Questions

- Which platform loss variant the repro exhibits (lone make vs. repeat flood) —
  answered by the debug log during on-device verification; does not change the
  approach, specs, or task breakdown.

## Follow-up (2026-12-22): measured variant and the Tab self-release

The open question is answered, and it changes the fix for one key. On the local 2in1
(HUAWEI MateBook Pro, HarmonyOS 6.1) a lone-make loss is **deterministic for Tab**:
three consecutive Tab presses at `onKeyPreIme` logged `injectKey code=2049 down=1`
with no `down=0` at all, while the direction keys (2012..2015) and Enter (2054)
logged both halves. The release-all path therefore only stopped the cycling after the
fact — the reported symptom ("press Tab, completion keeps jumping") came back on
every press, because nothing ever disarmed the typematic.

D1's recovery-by-re-press does not apply to a key whose key-up is never delivered:
the recovery press is another lone make, so the cycling restarts instead of stopping.
The fix for such a key belongs at the injection site, not in recovery: Tab is
injected as a make/break pair per platform key-down (`DosKeyMap.needsSynthesizedKeyUp`
-> `Index.injectGuestOwnedKey`), and a real up, if a platform ever delivers one, is
injected too and lands as an unmatched break the mapper ignores. Consequence accepted:
Tab's native dedup latch never holds the key, so an OS-level repeat flood of Tab
key-downs becomes one completion per delivered press instead of a collapsed single
make; Tab is not a hold key, and the alternative (scheduling a deferred break) would
add a timer purely to preserve a latch that has nothing left to protect.
