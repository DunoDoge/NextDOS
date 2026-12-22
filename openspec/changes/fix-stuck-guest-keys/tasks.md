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
- [x] 5.2 Tab 自释放（本机 2in1 HUAWEI MateBook Pro，HarmonyOS 6.1，真机）：
  `uinput -K -d 2049` 注入只有 make 的 Tab（平台侧确认 "you have a key 2049 not
  release"），hilog 依次出现 `injectKey code=2049 down=1` 与 `down=0`，即应用自己补发
  break；guest 命令行补全只前进一步，随后 4 秒的两张截图内容一致。`de` + Tab、以及与
  之相隔数秒的两次真实按键，均只推进一次。`uitest uiInput keyEvent 2049` 的真实 make/up
  只多出一个 unmatched break（引擎 mapper 视为 no-op）。
- [x] 5.3 恢复路径仍有效（同机型）：`uinput -K -d 2017` 造出只有 make 的字母 A，guest
  打字机持续刷屏；打开设置面板（onAppear 调 `releaseAllKeys`）后刷屏立即停止，关闭面板
  后继续输入不再复现。快捷菜单的「释放所有按键」行走同一接口；2in1 不挂载快捷菜单，该项
  只在触屏机型可达（代码路径一致，未在触屏机型复测）。
- [ ] 5.4 去重未单独真机取证：原生按 scancode 记录按下态、重复 down 直接丢弃，但
  guest 的打字机重复会掩盖"一次 make 还是两次 make"，界面层无法区分，本轮只做代码核对。
  Tab 走 make/break 成对注入，不进入按下态，因此该修复不依赖去重结论。

## Workflow follow-up

- Archive the change after the on-device verification is recorded and review is
  satisfied (openspec-archive-change skill).
- The unrelated in-progress change `add-gameport-analog-stick` is untouched.
