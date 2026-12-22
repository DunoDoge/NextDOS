# Tasks

## 1. Chord and state

- [x] 1.1 `Index.isChromeChord(event)` recognizes Ctrl+Alt+C; Ctrl/Alt are latched by
  `trackHostModifiers` from the same key stream (`getModifierKeyState` reports false under
  real input on device), and the root `onBlur` clears the latches.
  Verify: ArkTS check + build.
- [x] 1.2 Root and IME-field `onKeyPreIme` consume the chord before guest injection and
  ignore it while `modalOpen`. Verify: build; device log shows no `injectKey` for the
  chord.
- [x] 1.3 `showActionSheet` joins `modalOpen()` and opening releases held keys.

## 2. Panel

- [x] 2.1 `actionSheet()` builder with rows 暂停/继续, 重启模拟器, 挂载 C: 目录,
  挂载 CD 映像, 释放所有按键, 设置 (+ 屏幕键盘 on touch). Rows are `Row`s driven by
  `handleActionPanelKey` (Up/Down/Tab/Space/Enter/Esc), not framework focus.
- [x] 2.2 `@State actionFocus` starts at row 0 on open; Esc and a tap outside close it;
  the card consumes its own taps.
- [x] 2.3 Mount it as an IN-PAGE overlay directly inside the page Stack, outside every
  `if (!IS_DESKTOP)` branch (on 2in1 that branch never builds). Not a `bindSheet`: a
  sheet takes key delivery away from the page (measured). The dim and the outside-tap
  dismissal live on the full-size Stack itself (an empty scrim Column paints nothing).

## 3. Documentation

- [x] 3.1 `AGENTS.md`: replace the "no keyboard escape hatch" trade-off note with the
  chord contract and its scope.
- [x] 3.2 `docs/wiki/02-ui-layer.md`: document the chord, the panel and the
  `modalOpen` interaction.

## 4. Verification

- [x] 4.1 `assembleApp` succeeds and codelinter reports 0 errors.
  Observed 2026-12-22: BUILD SUCCESSFUL (17 s), codelinter `Errors: 0` (1 pre-existing
  warning in `GamepadOverlay.ets`, untouched by this change).
- [x] 4.2 On 2in1: Ctrl+Alt+C opens the (dimmed) panel, Down/Up move the highlight,
  Enter pauses and the row flips to 继续, Esc closes, a tap outside closes, a tap on the
  card does not, and the guest command line is untouched throughout.
  Observed 2026-12-22 on the MateBook Pro 2in1 (`127.0.0.1:37565`, HarmonyOS 6.1) with
  `uinput` keystrokes: chord opened the panel over the boot screen, Down×2 / Up×2 moved
  the highlight, Enter flipped the row to 继续 (emulator paused, title glyph switched to
  play), Esc and an outside tap closed it, a tap on the card did not (row tap ran its
  action), and the guest prompt stayed at `Z:\>_` with no injected characters. Canvas
  brightness over the DOS box measured 46.4 with the panel open vs 61.2 closed, i.e. the
  dim really paints.
