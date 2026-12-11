# Tasks

## 1. 平台层：虚拟 gameport（cpp/ohos + napi）

- [x] 1.1 新建 `cpp/ohos/ohos_joystick.cpp`：布防标志（原子）、`SDL_Joystick*`/instance id
  （mutex 保护）、`nextdos::set_virtual_joystick` / `attach_if_armed` / `detach` /
  `input_inject_joystick(x, y, b1, b2)`（-1..1 夹取 + `lround(v*32767)` 量化，未挂载 no-op）；
  `ohos_embed.h` 声明对应 API。验证：`.native-build-arm64` 编译通过（见 5.x 门禁）。
- [x] 1.2 `ohos_gui.cpp`：`GFX_InitSdl()` 末尾（mapper 探测前）调 `attach_if_armed()`
  （布防时 `SDL_InitSubSystem(SDL_INIT_JOYSTICK)` + `SDL_INIT_INTERFACE(SDL_VirtualJoystickDesc)`
  naxes=2/nbuttons=2 + attach + open）；`GFX_Quit()` 在 `SDL_Quit()` 前调 `detach()`。
  验证：未布防路径 `SDL_Init` 调用与参数和现状一致（diff 审查）。
- [x] 1.3 attach 失败回退：`attach_if_armed()` 失败分支 `LOG_ERROR` +
  `control->GetSection("joystick")->GetProperty("joysticktype")->SetValue("auto")`。
  验证：代码审查确认回退发生在 `MAPPER_BindKeys` 之前的引擎线程路径。
- [x] 1.4 `ohos_gui.cpp` `GFX_PollAndHandleEvents()` 头部补 ~20ms 循环（镜像上游
  `sdl_gui.cpp:2474-2483`：`GetTicksDiff > 20` → `MAPPER_IsUsingJoysticks()` 才
  `SDL_UpdateJoysticks()` → `MAPPER_UpdateJoysticks()`）。验证：与上游逐行对照审查。
- [x] 1.5 NAPI 三处同步：`napi_init.cpp` 注册 `injectJoystick` / `setVirtualJoystick`；
  `cpp/types/libentry/Index.d.ts` 声明；`DosEmulator.ets` 包装（`injectJoystick` 带 `running`
  门控，同 `injectKey` 口径）。验证：三处函数名/参数语义对照表审查通过。

## 2. 模型层：布局模式与配置生成（ets/model）

- [x] 2.1 `GamepadLayout.ets`：新增 `GamepadStickMode` 枚举与 `GamepadWidget.mode` 字段；
  `stick` 行编码加第 6 字段（`eightway|analog` 整词），decode 对 5 字段行/未知值回退
  `eightway`；新增 `hasAnalogStick(list)`；预设池新增 `Joystick` 分组（`Joy1`= -100 /
  `Joy2`= -101 哨兵，标签「手柄」）与 `groupOf` 支持。验证：`check_ets_files` 通过；
  手工核对新旧行编解码往返（含一期旧布局样本）。
- [x] 2.2 `DosEmulator.writeConfig()`：`hudOn && hasAnalogStick(decode(gamepadLayout))`
  单点判定，为真时写 `[joystick]`（2axis / timed=true / deadzone=0）并
  `testNapi.setVirtualJoystick(true)`，为假不写段并 `setVirtualJoystick(false)`。
  验证：`check_ets_files` 通过；审查确认段与布防同源。
- [x] 2.3 `Index.ets`：HUD 开关切换与编辑完成/还原默认的布局持久化路径补
  `emu.rewriteConfig()` 调用。验证：审查确认只在既有持久化点追加，无新增引擎调用路径。

## 3. HUD：analog 摇杆与编辑入口（ets/view）

- [x] 3.1 `GamepadOverlay.ets` 模拟状态机：analog 摇杆触摸路径（死区 22% + 旋钮上限共用，
  死区外线性重标定，两轴按位移向量归一）；int16 量化节流（轴/键全等跳过）；Joy1/Joy2
  哨兵 `code` 分派进模拟状态槽，`code >= 0` 保持 `injectKey` 现状。验证：`check_ets_files`
  通过；`injectKey` 调用点 diff 确认八向路径零改动。
- [x] 3.2 释放不变式：`releaseStick()` 在 analog 模式发 `injectJoystick(0,0,false,false)`
  （已零态免发）并清节流基线与状态槽；确认六个既有触发点（active/editing/paased/session/
  aboutToDisappear/模式切换）全部覆盖。验证：逐触发点代码路径审查；无新增平行释放路径。
- [x] 3.3 编辑面板：摇杆选中态加模式切换（八向/模拟）并持久化；Joy1/Joy2 预设在无 analog
  摇杆时弱提示；模式切换附「重启模拟器后生效」提示文案。验证：`check_ets_files` 通过。

## 4. 离线门禁（缺一不可）

- [x] 4.1 C++ 双树链接：`.native-build-arm64` 与 `.native-build-x86_64` 各自用其
  `CMakeCache.txt` 记录的 `CMAKE_COMMAND` 执行 `cmake --build .`，均编译+链接通过（输出为证）。
- [x] 4.2 ArkTS：所有改动 `.ets` 过 `check_ets_files`（0 error）；codelinter 0 error。
- [x] 4.3 assembleHap：在 DevEco Studio（或配套 hvigor 命令行）执行通过并部署。若环境不可用，
  在交付说明中明示「assembleHap 未执行」，不得声称已验证。
- [x] 4.4 vendored 审计：`git diff --stat entry/src/main/cpp/third_party/` 为空；若非空，
  每处改动登记 `third_party/NOTICE.md` 并在交付说明陈述理由。

## 5. 真机验证（不可离线替代；在 DevEco 模拟器或真机执行）

- [ ] 5.1 DOS 内轴/键读取：Y: 盘或自备 `joycheck` 类工具读 gameport——analog 摇杆拖动轴值
  连续变化、死区内归零、Joy1/Joy2 按抬正确；`timed=true` 下无轴漂移。
- [ ] 5.2 游戏实测：至少一款飞行或赛车游戏（模拟量操控）用 analog 摇杆可玩、操控细腻度明显
  优于八向；确认游戏未因 gameport 暴露而意外切走键鼠输入（八向模式下无 gameport）。
- [ ] 5.3 模式切换与配置：八向↔模拟切换 → 配置段写入/移除正确；「重启模拟器」后
  `[joystick]` 生效（joycheck 可见）；冷启动后布局模式与 hudOn 保持。
- [ ] 5.4 释放与卡键：拖动中依次触发 隐藏 HUD / 打开全键盘 / 设置 sheet / 暂停 / 重启 /
  进入编辑 / 切模式 / 杀进程重启——恢复后无卡键、无轴漂移、无按住的 Joy 键。
- [ ] 5.5 物理手柄共存（如有条件）：连接蓝牙手柄 + 虚拟摇杆同时在场，记录 joy1/joy2 归属顺序
  与各自可用性；不玩手柄时（未布防）物理手柄行为与一期一致。
- [ ] 5.6 回归：八向模式全行为与一期一致（8 方向、连击换向、抬手释放）；Joy 键与 sticky
  Ctrl 组合；HUD 空白区触摸仍落画布/IME；2in1 无 HUD 无 gameport。

## 6. 文档同步

- [x] 6.1 `docs/prd-virtual-gamepad.md`：二期状态改「已实现」+ 实现记录（含 §8 预案与最终
  实现的差异：轮询循环落点修正、Joy 键方案 B、模式词编码）。
- [x] 6.2 `docs/wiki/03-model-layer.md`（GamepadLayout 模式字段、writeConfig 条件段）、
  `04-native-layer.md`（ohos_joystick.cpp、轮询循环、回退）、`05-napi-interface.md`
  （两个新导出，导出数 15→17）。
- [x] 6.3 `AGENTS.md`：虚拟手柄条目补充模拟模式不变式（释放即轴归零、布防与 [joystick] 段
  同源、未启用不写段）；`NOTICE.md` 仅在 4.4 审计发现 vendored 改动时更新。

## Workflow follow-up

- 实现完成后运行 `/openspec-verify-change` 校验实现与 artifacts 一致。
- 归档（`/openspec-archive-change`）等待用户明确指令。
- commit/push 仅凭用户明确指令；commit 信息遵循 commitlint（scope 建议 `engine` 或 `view`+`model`
  拆分，由用户定），正文记录 4.x/5.x 所跑检查。
