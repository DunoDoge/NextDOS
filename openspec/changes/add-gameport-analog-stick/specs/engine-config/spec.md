# Spec Delta

## Purpose

应用生成的 dosbox-staging 配置（dosbox.conf）中 `[joystick]` 段的条件写入规则：何时暴露
2 轴 2 键 gameport、boot-time 生效口径、与虚拟设备布防/挂载回退的耦合，以及对其余配置段的
零影响约束。

## ADDED Requirements

### Requirement: [joystick] 段条件写入

配置生成器 SHALL 仅在「HUD 开启（hudOn）且布局中存在 analog 模式摇杆」时写 `[joystick]` 段：
`joysticktype = 2axis`、`timed = true`、`deadzone = 0`；其余一切情况（含 HUD 关闭、布局全部为
eightway、无摇杆）SHALL 不写该段，保持引擎默认 `auto`，物理手柄现有行为不变。该段为 boot-time
设置：写入后须重启模拟器才生效，严禁运行时 `config -set` 路径。

#### Scenario: 模拟启用时写入

- **WHEN** hudOn 且布局含 analog 摇杆时生成配置
- **THEN** 配置含 `[joystick]` 三行（2axis / timed=true / deadzone=0）

#### Scenario: 未启用不写段

- **WHEN** 布局只有 eightway 摇杆或 HUD 关闭
- **THEN** 生成的配置不含 `[joystick]` 段

#### Scenario: 模式切换经重启生效

- **WHEN** 用户在编辑面板切换摇杆模式
- **THEN** 配置即时重写，但 gameport 暴露状态在下次引擎重启后才变化（沿用设置页「重启模拟器」口径）

### Requirement: 虚拟摇杆布防与配置一致性

模拟模式的布防（setVirtualJoystick）SHALL 与 `[joystick]` 段的写入同源判定（同一布尔条件），
避免「写了 2axis 但未布防」或「布防了但配置是 auto」的组合。判定发生在 ArkTS 侧配置生成点，
原生侧不重复解析配置文件。

#### Scenario: 同源判定

- **WHEN** 配置生成器决定写/不写 [joystick] 段
- **THEN** 同一次调用以同一条件向原生层布防/解除布防

### Requirement: 挂载失败回退

引擎启动时若虚拟摇杆挂载失败（SDL attach 失败），平台层 SHALL 在 mapper 摇杆探测消费配置前
把已解析的 `joysticktype` 值回写为 `auto` 并记录日志，使引擎按无 gameport 现状启动；ArkTS 侧
不得因此崩溃或卡启动。回退是一次启动内的行为，不修改磁盘上的配置文件与用户设置。

#### Scenario: attach 失败安全回退

- **WHEN** 布防状态下 SDL 虚拟摇杆挂载失败
- **THEN** 该次启动以 auto（无 gameport）运行，日志记录失败原因，磁盘配置与设置不变

### Requirement: 引擎轮询路径补齐

引擎平台层 SHALL 在事件轮询中以 ~20ms 周期执行 `SDL_UpdateJoysticks()` 与 `MAPPER_UpdateJoysticks()`
（镜像上游 sdl_gui.cpp 行为，本项目此前缺失该循环）；无任何摇杆在用时该轮询 MUST 无害
（不崩溃、无可见开销）。

#### Scenario: 未布防时轮询无害

- **WHEN** 模拟模式从未开启，引擎正常轮询
- **THEN** 运行行为与本变更前一致，无崩溃与性能回退
