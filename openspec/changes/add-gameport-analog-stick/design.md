# Design

## Context

一期 HUD（`GamepadOverlay` + `GamepadLayout`，纯 ArkTS）摇杆只发方向键 scancode。二期接通真 gameport，
技术底座在一期调研（`docs/prd-virtual-gamepad.md` §8）上已定：SDL3 官方虚拟摇杆 API
（vendored `third_party/SDL`，`SDL_AttachVirtualJoystick` / `SDL_SetJoystickVirtual{Axis,Button}`，
头文件明示线程安全、值在下一次 `SDL_UpdateJoysticks()` 生效、Set* 需已打开的 `SDL_Joystick*`）。

对一期调研的一处**修正**（读源码得出）：上游 `sdl_gui.cpp:2474-2483` 的 ~20ms
`SDL_UpdateJoysticks()` + `MAPPER_UpdateJoysticks()` 轮询循环，在本项目**不参与构建**——
`ohos_gui.cpp` 顶替了 sdl_gui.cpp，其 `GFX_PollAndHandleEvents()` 没有该循环。因此引擎侧唯一缺的
一块不是引擎补丁，而是我们自己的平台层要补齐这个轮询（仍满足零 vendored 改动）。

引擎侧关键事实（读源码核实）：

- `embed_main()` 顺序：… step7 `ParseConfigFiles` → step8 `GFX_InitSdl()` → `DOSBOX_InitModules()`
  → `GFX_InitAndStartGui()` → step9 `MAPPER_BindKeys()`（内部 `QueryJoysticks()` 读
  `[joystick]` 配置并 `SDL_GetJoysticks`）。`GFX_InitSdl` 是唯一先于 mapper 摇杆探测的平台层挂载点；
  stop 走 `GFX_Quit()` → `SDL_Quit()`。
- `QueryJoysticks()`：显式 `2axis` 不做 auto 检测；零设备时 `joytype` 保持 `JOY_2AXIS`，
  `CreateBindGroups` 仍建组（`sdl_joystick == nullptr` 的哑组），`UpdateJoystick` 每周期跑——
  这就是「2axis 零设备」隐患，必须由平台层保证挂载成功或回退。
- 配置段 `[joystick]`（`src/hardware/input/joystick.cpp`）：`joysticktype` 默认 `auto`，
  `timed` 默认 `true`；boot-time（`WhenIdle`）。
- 回退通道可用引擎公开 API：`control->GetSection("joystick")->GetProperty("joysticktype")->SetValue("auto")`
  （与 CONFIG.COM 同路径），在 step8 内改已解析值，先于 step9 消费。平台层调引擎 API 是既有惯例
  （`MAPPER_*`、`MOUSE_*` 同理），不属于 vendored 改动。

## Goals / Non-Goals

**Goals:**

- HUD 摇杆逐控件支持 `analog` 模式：拖动 → 2 轴连续值，2 个可绑定摇杆键，guest 以 DOS gameport 语义消费。
- vendored 引擎（`third_party/**`）零改动；所有 native 改动落在 `cpp/ohos/` 与 `cpp/napi_init.cpp`。
- 未启用模拟模式时，native/UI/配置三条路径与现状逐字节等价（含物理手柄行为）。
- 一期全部不变式保持（释放路径、单一渲染路径、ArkTS 严格子集、注入契约）。

**Non-Goals:**

- 不做 gameport 摇杆以外的虚拟设备（4 轴/FCS/CH、hat、第二个虚拟手柄）。
- 不做物理手柄与虚拟摇杆的映射界面或优先级仲裁（共存行为只验证、不调优）。
- 不做运行时切换生效（boot-time 口径不变）；不做手柄震动/力反馈。
- 不改 `KeyboardPanel`、`ControlKeyBar`、`EmulatorScreen` 与 IME 链路。

## Decisions

### D1 新文件 `cpp/ohos/ohos_joystick.cpp`：虚拟 gameport 的唯一属主

状态与职责集中在一个新平台层文件（`ohos_embed.h` 声明 `nextdos::` API）：

- `set_virtual_joystick(bool armed)`：NAPI 线程调用（start/reset 前），原子写布防意图。
- 引擎线程生命周期钩子：`GFX_InitSdl()` 末尾调 `attach_if_armed()`，`GFX_Quit()` 调 `detach()`。
- `input_inject_joystick(float x, float y, bool b1, bool b2)`：NAPI 线程调用。

理由：`ohos_input.cpp` 是键/鼠标（SDL 事件合成），虚拟摇杆是「持有 SDL 设备句柄的常驻状态」，
生命周期绑 GFX 而非事件注入；独立文件避免把设备生命周期塞进事件翻译层，也方便 wiki 分节。
替代方案（塞进 ohos_gui.cpp 全局 `sdl` 结构）被否：注入入口在 NAPI 侧，跨文件共享静态会更乱。

### D2 布防挂载：`SDL_InitSubSystem(SDL_INIT_JOYSTICK)` + attach，而非改 `SDL_Init` 参数

`GFX_InitSdl()` 保持 `SDL_Init(SDL_INIT_VIDEO)` 原样；布防时在其后
`SDL_InitSubSystem(SDL_INIT_JOYSTICK)` → `SDL_INIT_INTERFACE(SDL_VirtualJoystickDesc)`
（`naxes=2, nbuttons=2`，普通 joystick 类型、名字 `"NextDOS Virtual Gameport"`、自定 vendor/product id）
→ `SDL_AttachVirtualJoystick` → 记录 instance id → `SDL_OpenJoystick` 取注入句柄。

理由：未布防路径与现状完全一致（零风险）；`QueryJoysticks` 本就按需 init 子系统，attach 前置即可。
任务描述里「改为 `SDL_Init(SDL_INIT_VIDEO | SDL_INIT_JOYSTICK)`」的意图由此等价实现。

### D3 attach 失败回退：step8 内把已解析 `joysticktype` 回写 `auto`

`attach_if_armed()` 任一步失败（子系统 init / attach / open）：`LOG_ERROR` 记原因，然后
`control->GetSection("joystick")->GetProperty("joysticktype")->SetValue("auto")`，
使 step9 `QueryJoysticks` 走 auto（零设备 → `JOY_NONE_FOUND` → 不建组，安全）。
若 SetValue 亦失败（理论上不会），仅打日志继续——这是最终兜底，风险已知并记入交付说明。
回退只影响当次启动的内存值，不改磁盘配置与用户设置（下次启动重走同一判定）。

### D4 轮询补齐：`ohos_gui.cpp` `GFX_PollAndHandleEvents` 头部镜像上游 ~20ms 循环

```cpp
static auto last_check_joystick = GetTicks();
auto now = GetTicks();
if (GetTicksDiff(now, last_check_joystick) > 20) {
    last_check_joystick = now;
    if (MAPPER_IsUsingJoysticks()) SDL_UpdateJoysticks();
    MAPPER_UpdateJoysticks();
}
```

逐行镜像 `sdl_gui.cpp:2474-2483`（含 `MAPPER_IsUsingJoysticks()` 门控——未用摇杆时不调
`SDL_UpdateJoysticks`，与上游开销一致）。未布防时 `mapper.sticks.num == 0`，`MAPPER_UpdateJoysticks`
对零组循环为空转，行为与现状等价（该调用本身就是上游每帧路径）。

### D5 注入契约：单导出全量状态 `injectJoystick(x, y, b1, b2)`

- ArkTS 传 float `-1..1`（越界原生侧夹取），原生 `lround(v * 32767)` 量化 Sint16（避开 -32768 边界）。
- 一次调用携带 2 轴 + 2 键的**完整目标态**：ArkTS 侧（GamepadOverlay）是唯一状态源，
  native 不做差分/锁存，`SDL_SetJoystickVirtualAxis/Button` 幂等设置即可。
- 线程安全：SDL 明示 any-thread；但句柄生命周期在引擎线程（close 与 inject 并发会悬垂），
  `ohos_joystick.cpp` 内用一把 `std::mutex` 保护 open/close/inject 三点（注入 ~触摸频率，锁开销可忽略）。
  替代方案（原子世代号）复杂度不值。

理由（对比 `injectJoystickAxis(n, v)` / `injectJoystickButton(n, down)` 分立导出）：全量态天然
免「轴键交错乱序」，也贴合 SDL 虚拟设备「整态快照」模型；导出面更小（一个而非两个）。

### D6 摇杆键绑定：HUD 按钮可绑定 `Joy1` / `Joy2` 预设（方案 B）

- `GamepadLayout` 预设池新增分组 `Joystick`（标签「手柄」），含 `Joy1` / `Joy2` 两项；
  `GamepadWidget.code` 用保留负数哨兵（`-100` / `-101`，仅模型层知悉，非 HarmonyOS KeyCode）。
- 注入分派在 overlay：`code >= 0` 走 `injectKey`（现状），`code == JOY1/JOY2` 写入模拟状态槽并
  重发全量 `injectJoystick`；摇杆拖动同理只改轴槽。八向摇杆与 Joy 键互不影响（八向仍可用 Joy 键，
  此时轴恒 0——有效组合，如「八向 + Joy1」模拟「键盘方向 + 手柄键」）。
- 非模拟模式下按 Joy 键：状态照发、native 未布防时 no-op；编辑面板在无 analog 摇杆时对
  Joy1/Joy2 预设给出弱提示（不禁止，避免规则复杂化）。

理由（对比方案 A「摇杆控件内嵌固定两键」）：不挤占摇杆拖动区、复用既有按钮编辑/布局/多指体系、
用户可自由摆位。方案 A 需要在摇杆内做触点分区，破坏「摇杆只跟踪一个触点」的既有语义。

### D7 布局编码：`stick` 行第 6 字段模式词

```
stick|<id>|<cx>|<cy>|<size>|eightway|analog   →  stick|<id>|<cx>|<cy>|<size>|<mode>
```

- `<mode>` ∈ `eightway` | `analog`（整词，自描述）；`decode`：5 字段旧行 / 未知值 → `eightway`。
- `GamepadWidget` 增 `mode: GamepadStickMode`（新 enum，默认 `Eightway`）；
  `GamepadLayout.hasAnalogStick(list)` 供配置判定。
- 按钮行格式不变（code 哨兵落在现有数字字段内，兼容）。

### D8 配置与布防同源：`writeConfig()` 单点判定

`DosEmulator.writeConfig()` 内：

```
const analog = AppSettings.gamepadHudOn && GamepadLayout.hasAnalogStick(
    GamepadLayout.decode(AppSettings.gamepadLayout));
if (analog) conf += '[joystick]\njoysticktype = 2axis\ntimed = true\ndeadzone = 0\n\n';
testNapi.setVirtualJoystick(analog);
```

- 同一布尔既写段又布防，杜绝「写了 2axis 未布防」「布防了配置 auto」组合。
- 触发 `rewriteConfig()` 的新增调用点：HUD 开关切换、编辑完成/还原默认的布局持久化后
  （Index 既有路径上补一行；生效仍等下次重启，与设置页「重启模拟器」口径一致）。
- 2in1 边缘：hudOn 理论上可经账号同步为 true 而 HUD 不挂载——届时 gameport 布防但无人注入，
  guest 见居中 2 轴手柄；接受该边缘（与「物理手柄连接但不玩」同类），真机验证项覆盖。
  替代方案（模型层引 deviceType 判定）会把设备分支引入模型层，不值。

### D9 overlay 模拟路径：几何复用、量化节流、全路径归零

- 几何：死区 22%（`STICK_DEADZONE`）与旋钮上限（`STICK_KNOB_LIMIT`）与八向共用；
  死区外线性重标定 `v' = sign(v)·(|v|−dz)/(1−dz)`（死区边 → 0，边缘 → ±1），两轴独立按位移向量归一。
- 节流：ArkTS 侧先量化 `x16 = round(x*32767)`、`y16`、`j1/j2` 布尔，与上次已发状态全等则跳过
  （Move 事件 ~输入频率，绝大多数在 int16 精度下无变化）。
- 释放：`releaseStick()` 在 analog 模式下将轴归零并发送全量态（Joy 键由其他手指按住时**不**连带
  释放——它们是独立控件的 heldKeys，多指不变式与一期一致）；`releaseAll()` 现有六个触发点
  （active/editing/paused/session/unmount/mode 切换）自动全覆盖：先经 `releaseStick()` 轴归零，
  Joy 键随 heldKeys 循环抬起，末尾一次全量态发送兜底（已是零态则免发）——模拟释放挂在既有
  `releaseStick()` 内是关键，不新增平行路径。
- 模式切换即时释放 + 状态槽清零；`session`（引擎重启）时同理。

### D10 NAPI 三处同步清单（AGENTS.md 硬约束）

| 位置 | 增量 |
| --- | --- |
| `cpp/napi_init.cpp` | `InjectJoystick`（4 参）、`SetVirtualJoystick`（1 参）回调 + 注册表两项 |
| `cpp/types/libentry/Index.d.ts` | `injectJoystick: (x: number, y: number, b1: boolean, b2: boolean) => void`、`setVirtualJoystick: (enabled: boolean) => void` 声明 |
| `ets/model/DosEmulator.ets` | `injectJoystick(...)`（`running` 门控，同 `injectKey` 口径）；布防在 `writeConfig()` 内 |

## Risks / Trade-offs

- [attach 失败 + 2axis 零设备 → 引擎哑组路径隐患] → D3：step8 内回写 `auto` + 日志； SetValue 失败为最终兜底并记入交付说明。
- [gameport 暴露使部分游戏自动切手柄控制] → 模拟模式默认 `eightway`、显式开启；未启用不写段不布防。
- [虚拟/物理设备共存：`SDL_GetJoysticks` 顺序不定，虚拟摇杆可能成为 guest joy2] → 注入按 instance id 定位不受影响；joy1/joy2 归属顺序行为交真机验证记录，不在本期仲裁（Non-Goal）；若真机证明排序颠倒频发，后续变更再评估。
- [暂停期间注入被吞/恢复后轴残留] → 释放路径挂在 `releaseStick()`，暂停/重启边界先归零；引擎暂停时轮询停摆，恢复后读到的是归零态。
- [同进程重启（stop→start）状态残留] → `detach()` 显式 close+detach+清指针；布防标志跨启动保留（由下一次 `writeConfig` 重设）。
- [`MAPPER_UpdateJoysticks` 引入的常驻开销] → 镜像上游门控（`IsUsingJoysticks` 才 `SDL_UpdateJoysticks`）；零摇杆时仅一次空循环调用，与上游桌面版同开销。
- [Joy 键哨兵负数误入 `injectKey`] → 分派只在 overlay 一处（`code >= 0` 判定）；`DosEmulator.injectKey` 不改。
- [ArkTS 严格子集] → 无 `any`/`as`/对象字面量/解构；枚举显式类型；hilog 规范。
- [命令行 hvigor 过旧无法 assembleHap] → 门禁以 `.native-build-*` 双树 + `check_ets_files` + codelinter 为离线底线；assembleHap 需 DevEco Studio 执行，未跑则交付说明明示。

## Migration Plan

纯增量：旧布局/旧配置自动兼容（D7）；无数据迁移。回滚 = 撤销改动，无残留状态
（`setVirtualJoystick(false)` 路径即现状）。发布顺序无要求（HAP 与引擎同包）。

## Open Questions

- 模拟曲线手感（死区形状/重标定斜率）在真机上可能需要微调——常量级调整，不改结构。
- `[joystick]` 段是否需要 `autofire`/`swap34` 透出给用户：暂不出（默认值即正确行为）。
