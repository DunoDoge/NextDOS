# Proposal

## Why

一期虚拟手柄 HUD 的摇杆只能发方向键 scancode（八向），飞行/赛车等需要模拟量的 DOS 游戏无法细腻操控。
dosbox-staging 的 gameport 仿真链路（`MAPPER_UpdateJoysticks` → SDL 摇杆轴/键 → `JOYSTICK_Move_X/Y`）
可以通过 SDL3 官方虚拟摇杆 API 无侵入接入，且 vendored 引擎零改动。一期 PRD §8 已存档该预案并完成可行性调研。

## What Changes

- HUD 摇杆增加逐控件模式：`eightway`（现状，方向键 scancode）与 `analog`（真 DOS gameport：2 轴模拟量 + 2 键）。
- 布局持久化向后兼容：`stick` 行新增模式字段，旧 5 字段行按 eightway 解析。
- 新增 NAPI 导出 `injectJoystick(x, y, b1, b2)`（轴值 -1..1 float，原生侧转 Sint16）与
  `setVirtualJoystick(enabled)`（boot 前布防虚拟设备），三处契约同步：`napi_init.cpp`、`Index.d.ts`、`DosEmulator`。
- 平台层（`cpp/ohos/`，非 vendored）：`GFX_InitSdl` 布防时初始化 joystick 子系统并 attach 一个 2 轴 2 键
  虚拟摇杆（先于 mapper `QueryJoysticks`）；`GFX_PollAndHandleEvents` 补上上游 `sdl_gui.cpp:2474-2483` 的
  ~20ms `SDL_UpdateJoysticks()` + `MAPPER_UpdateJoysticks()` 轮询（本项目此前不构建 sdl_gui.cpp，该循环不存在）；
  `ohos_input.cpp` 新增注入函数调 SDL `Set*Virtual*`。
- 引擎配置仍走 boot-time 生成：`DosEmulator.writeConfig()` 仅在 `hudOn 且布局含 analog 摇杆` 时写
  `[joystick] joysticktype = 2axis / timed = true / deadzone = 0`，未启用不写该段（保持默认 auto，
  物理手柄行为不变）；切换需重启模拟器。
- attach 失败回退：虚拟摇杆挂载失败时平台层把已解析的 `joysticktype` 回写为 `auto` 并打日志，
  避免 2axis 零设备路径；模拟模式默认关闭（gameport 暴露会使部分游戏自动切手柄控制）。
- 既有不变式全部保持：模拟模式所有释放路径（隐藏/暂停/重启/编辑/卸载/切模式）轴归零 + 键抬起；
  单一渲染路径；ArkTS 严格子集；`injectMouse`/键位契约不动。

## Capabilities

### New Capabilities

- `virtual-gamepad`: 触屏虚拟手柄 HUD 的摇杆模式行为——eightway/analog 双模式语义、布局持久化兼容、
  模拟注入节流与释放不变式、编辑面板模式切换入口。
- `napi-interface`: NAPI 模块 `entry` 的导出契约——本次新增 `injectJoystick` 与 `setVirtualJoystick`
  的参数语义、线程/时序约束与三处同步义务。
- `engine-config`: 应用生成的 dosbox-staging 配置规则——`[joystick]` 段的条件写入、boot-time 生效口径、
  与虚拟设备布防/回退的耦合。

### Modified Capabilities

（无——`openspec/specs/` 目前为空，本变更为首批能力 spec。）

## Impact

- 代码：
  - `entry/src/main/cpp/napi_init.cpp`、`cpp/types/libentry/Index.d.ts`（新导出）
  - `cpp/ohos/ohos_embed.h`、`ohos_gui.cpp`（布防/轮询/回退）、`ohos_input.cpp`（注入）
  - `ets/model/DosEmulator.ets`（包装 + writeConfig 条件段）、`ets/model/GamepadLayout.ets`（mode 字段编解码）
  - `ets/view/GamepadOverlay.ets`（analog 触摸路径、节流、轴归零）、编辑面板模式切换
- 依赖/构建：无新第三方依赖（SDL3 已 vendored）；`.native-build-arm64` / `.native-build-x86_64` 须双树链接通过。
- vendored 引擎：目标零改动；若实现中确需改动必须登记 `third_party/NOTICE.md` 并在交付说明中陈述理由。
- 文档：`docs/prd-virtual-gamepad.md`（二期状态与实现记录）、`docs/wiki/03/04/05`、`AGENTS.md`（若新增不变式）。
- 风险面：gameport 暴露改变部分游戏输入自动选择；物理手柄与虚拟设备共存行为待真机确认。
