# Proposal

## Why

Issue #3: since the guest owns Tab, the direction keys and the Enter family (PR #2's
`onKeyPreIme` interception), the app's own chrome has no keyboard route at all. Every
touch-only chrome surface carries `tabIndex(-1)`, so focus traversal skips it, and the
root page consumes the traversal keys before they could drive focus. On 2in1 the
title-row symbols (pause / reset / mount folder / mount CD / settings) are the whole
control surface, and 2in1 mounts no control overlay, so a keyboard-only user cannot
pause, mount a drive or open settings at all. Tablets and phones keep the control bar
and the in-app keyboard, but a hardware keyboard cannot select any of those buttons
either.

The fix cannot be "stop intercepting these keys": Tab is the only way the guest
receives command-line completion, and the direction keys plus Enter must not activate
chrome buttons behind the user's back. It cannot be "put chrome back into traversal"
either, for the same reason: traversal is exactly what consumed the guest's keys in
the first place. The app needs an explicit, host-owned way in, using keys the guest
does not need.

## What Changes

- A host chord, `Ctrl+Alt+C`, opens a keyboard-reachable control sheet ("按键面板")
  listing the chrome actions: 暂停/继续, 重启模拟器, 挂载 C: 目录, 挂载 CD 映像,
  释放所有按键, 设置, plus 屏幕键盘 on touch form factors.
- While the sheet is open the guest receives no keys (the existing `modalOpen`
  contract already declines every injection path), so arrow keys and Tab navigate the
  rows and Enter activates the focused row.
- The chord is consumed at the root `onKeyPreIme` stage and does not reach the guest;
  with Ctrl+Alt held, a DOS application never sees the `C` make either.
- Esc or a tap outside closes the sheet; focus returns to the page root.

## Impact

- Affected specs: `chrome-keyboard-access` (new capability).
- Affected code: `entry/src/main/ets/pages/Index.ets` (chord detection, action sheet
  builder, `modalOpen`), `AGENTS.md`, `docs/wiki/02-ui-layer.md`.
- No engine, NAPI, config or resource changes. No new permission.
