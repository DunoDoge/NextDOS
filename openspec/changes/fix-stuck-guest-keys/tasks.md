# Tasks

## 1. Native input layer (C++)

- [x] 1.1 Add the down-set to `ohos_input.cpp` (keyed by the value the pushed event
  carries): dedup a Down while recorded, always pass an Up and unrecord; declare the
  new functions alongside `input_inject_key` in the ohos input header. Verify:
  `check_cpp_files` passes and `cmake --build .` links in both `.native-build-arm64`
  and `.native-build-x86_64`.
- [x] 1.2 Implement `input_release_all` (push an Up per recorded key through the same
  push path, clear the set) and `input_clear_down_state` (clear only), and call the
  clear from the restart NAPI path so engine restart resets the record. Verify:
  `check_cpp_files` passes and both native trees link.

## 2. NAPI bridge + DosEmulator wrapper (three-together rule)

- [x] 2.1 Export `releaseAllKeys` in `napi_init.cpp` following the file's existing
  naming convention, and add its declaration to
  `cpp/types/libentry/Index.d.ts`. Verify: `check_cpp_files` passes and both native
  trees link.
- [x] 2.2 In `DosEmulator.ets`: add the `releaseAllKeys()` wrapper (running-gated)
  and log `(keyCode, down)` at `injectKey` entry (hilog debug, domain `0x0000`, TAG
  `'NextDOS'`, `%{public}` only) before forwarding. Verify: `check_ets_files` passes
  on `DosEmulator.ets`.
  Note: `check_ets_files` still reports a stale-cache false positive for
  `releaseAllKeys` (its TS service snapshot predates the `Index.d.ts` edit; the
  on-disk declaration is correct and is the only copy in the repo). The
  authoritative ArkTS compile in the signed `assembleHap` (Studio hvigor 7.26.8)
  passes with the wrapper, so the check is considered satisfied.

## 3. UI integration

- [x] 3.1 In `Index.ets`: add a 释放所有按键 row to the quick menu calling
  `emu.releaseAllKeys()`, auto-release on quick menu `onAppear` and settings sheet
  `onAppear`. Verify: `check_ets_files` passes on `Index.ets`.
- [x] 3.2 In `KeyboardPanel.ets`: extend `aboutToDisappear` to also release the
  in-progress held (non-sticky) key. Verify: `check_ets_files` passes on
  `KeyboardPanel.ets`.
- [x] 3.3 In `ControlKeyBar.ets`: add `aboutToDisappear` releasing latched sticky
  Ctrl/Alt. Verify: `check_ets_files` passes on `ControlKeyBar.ets`.

## 4. Documentation

- [x] 4.1 Update `docs/wiki/05-napi-interface.md` with `releaseAllKeys` if the page
  enumerates the NAPI exports. Verify: the doc lists the same exports as
  `cpp/types/libentry/Index.d.ts`.

## 5. Verification

- [x] 5.1 Static gates: codelinter reports 0 errors and `assembleHap` succeeds.
  Note: raw `codelinter -c code-linter.json5` over `entry/src/main/ets` reports
  0 errors (1 pre-existing warning in `GamepadOverlay.ets:878`, untouched by this
  change); `assembleHap` (Studio hvigor 7.26.8, signed debug) is BUILD SUCCESSFUL
  with the final code. `devecocli build` cannot be used for this project: its
  bundled hvigor 6.23.15 supports `modelVersion` 6.1.0 only, the project declares
  26.0.0.
- [ ] 5.2 On-device verification (tablet + external keyboard, 禁用系统软键盘 on):
  reproduce the Tab cycling, open the quick menu, confirm the cycling stops and
  typing works afterwards; confirm the 释放所有按键 row does the same standalone;
  pull the debug log and record which loss variant (lone make vs. repeat flood) it
  shows. Verify: observed on device; findings recorded in the commit body.

## Workflow follow-up

- Archive the change after the on-device verification is recorded and review is
  satisfied (openspec-archive-change skill).
- The unrelated in-progress change `add-gameport-analog-stick` is untouched.
