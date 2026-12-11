# Spec Delta

## Purpose

NAPI 模块 `entry`（libentry.so）面向 ArkTS 的导出契约中，虚拟 gameport 相关的两个新导出
（运行时注入与 boot 前布防）的参数语义、时序约束与三处同步义务。

## ADDED Requirements

### Requirement: injectJoystick 导出契约

NAPI 模块 SHALL 导出 `injectJoystick(x: number, y: number, b1: boolean, b2: boolean)`：
`x`/`y` 为 -1..1 的归一化轴值（越界按端点夹取，原生侧量化为 Sint16 全量程），`b1`/`b2` 为
摇杆键 1/2 的目标态。该调用 SHALL 线程安全（SDL Set*Virtual* 官方声明线程安全），值在引擎
下一次摇杆轮询生效。虚拟摇杆未布防或未挂载成功时该调用 MUST 为安全 no-op（不得崩溃、不得
影响键盘/鼠标注入通道）。

#### Scenario: 正常注入

- **WHEN** ArkTS 在引擎运行且虚拟摇杆已挂载时调用 `injectJoystick(0.5, -0.5, true, false)`
- **THEN** 虚拟摇杆 X 轴 ≈ +16384、Y 轴 ≈ -16384，键 1 按下、键 2 抬起，引擎下一次轮询读取到该状态

#### Scenario: 未布防时 no-op

- **WHEN** 虚拟摇杆未布防（模拟模式关闭）时调用 `injectJoystick`
- **THEN** 调用静默忽略，无错误抛出，guest 键盘/鼠标行为不受影响

### Requirement: setVirtualJoystick 导出契约

NAPI 模块 SHALL 导出 `setVirtualJoystick(enabled: boolean)`：在 `start()`/`reset()` 之前调用，
告知平台层下一次引擎启动是否布防虚拟 gameport。该设置 SHALL 只是布防意图：实际挂载发生在引擎
启动的 SDL 初始化阶段，挂载结果由平台层日志与回退逻辑体现（不通过返回值同步上报）。
未布防的引擎启动 SHALL 保持现状：不初始化 joystick 子系统、不挂载虚拟设备、不改变物理手柄行为。

#### Scenario: 布防后启动挂载虚拟摇杆

- **WHEN** ArkTS 写出含 2axis 的配置并调用 `setVirtualJoystick(true)` 后 `start()`
- **THEN** 引擎 SDL 初始化阶段挂载一个 2 轴 2 键虚拟摇杆，先于 mapper 摇杆探测发生

#### Scenario: 不布防保持现状

- **WHEN** 模拟模式从未开启，引擎正常启动
- **THEN** 不挂载虚拟摇杆，[joystick] 段不写 2axis，物理手柄（若连接）行为与本变更前一致

### Requirement: NAPI 契约三处同步

任何新导出（含上述两个）MUST 同步落于三处：`cpp/napi_init.cpp` 实现、`cpp/types/libentry/Index.d.ts`
类型声明、`ets/model/DosEmulator.ets` 包装。`DosEmulator.injectJoystick` SHALL 与 `injectKey` 同口径
仅在引擎 running 时转发；`DosEmulator` 的布防调用 SHALL 与配置生成同点（writeConfig 路径）执行。

#### Scenario: 三处一致

- **WHEN** 实现完成
- **THEN** Index.d.ts 声明、napi_init.cpp 注册表、DosEmulator 包装三处的函数名与参数语义一致
