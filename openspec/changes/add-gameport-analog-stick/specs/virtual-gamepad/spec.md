# Spec Delta

## Purpose

触屏虚拟手柄 HUD 的摇杆输入行为：eightway（方向键 scancode）与 analog（真 DOS gameport 2 轴 + 2 键）
两种模式的语义、布局持久化兼容、注入节流与全路径释放不变式，以及编辑入口。

## ADDED Requirements

### Requirement: 摇杆双模式语义

HUD 的每个摇杆控件 SHALL 具有独立模式：`eightway` 按现有八向扇区逻辑注入方向键 scancode；
`analog` 将摇杆位置映射为 X/Y 轴模拟量（归一化 -1..1，含死区与旋钮行程上限，几何参数与 eightway 共用）
注入 guest gameport，并支持 2 个摇杆键（Joy1/Joy2）。模拟模式下方向不再产生方向键 scancode。

#### Scenario: analog 拖杆产生连续轴值

- **WHEN** 模拟模式摇杆被拖动到半径中点偏右的位置
- **THEN** 注入的 X 轴值随位移连续变化（节流下仅值变化时发送），Y 轴接近 0

#### Scenario: eightway 行为保持不变

- **WHEN** 八向模式摇杆按现有扇区逻辑操作
- **THEN** 注入的仍是方向键 scancode 的 down/up 组合，与一期行为一致

### Requirement: 模拟模式触点生命周期

analog 摇杆 SHALL 只跟踪第一个落在其上的触点；摇杆触点抬手或系统取消时轴值 SHALL 归零
（0, 0），但不得连带释放其他控件持有的 Joy1/Joy2 键（多指不变式：每个控件独立管理自己的
按住状态）。Joy 键经其所属按钮自身的释放路径抬起。模拟注入 SHALL 仅在轴值或键态实际变化时
发送（节流），不重复发送相同状态。

#### Scenario: 抬手归零

- **WHEN** 拖动中的模拟摇杆触点抬起（另一手指仍按住 Joy 键）
- **THEN** 注入一次轴归零后的全量状态，且该 Joy 键保持按下

#### Scenario: 节流

- **WHEN** 触点 Move 事件未引起轴值（按固定精度量化后）或键态变化
- **THEN** 不发送注入调用

### Requirement: 模拟模式全路径释放

所有既有释放路径（HUD 隐藏/不可交互、暂停、引擎 reset（session 变化）、进入编辑、组件卸载、
模式切换）在摇杆处于 analog 模式时 SHALL 同样执行轴归零 + 摇杆键抬起，不得在 guest 留下
非零轴或按住的键。

#### Scenario: 暂停时释放

- **WHEN** 模拟摇杆拖动中引擎进入暂停
- **THEN** 轴归零、摇杆键抬起；恢复后不残留旧轴值

#### Scenario: 切换模式释放

- **WHEN** 编辑面板把摇杆从 analog 切回 eightway
- **THEN** 切换前先执行一次模拟释放（轴归零、键抬起），随后走八向路径

### Requirement: 布局持久化向后兼容

摇杆布局记录 SHALL 携带模式字段；解码时缺少模式字段的旧记录 MUST 按 eightway 解析且其余字段
语义不变。编码格式沿用逐行文本方案，非法/未知模式值按 eightway 处理。

#### Scenario: 旧布局载入

- **WHEN** 一期保存的 5 字段 `stick` 行被解码
- **THEN** 得到 eightway 摇杆，位置与尺寸不变

#### Scenario: 新布局往返

- **WHEN** 一个 analog 摇杆被编码后再次解码
- **THEN** 模式、位置、尺寸均保持

### Requirement: 编辑面板模式切换入口

编辑态选中摇杆时，编辑面板 SHALL 提供模式切换（八向 / 模拟）；2 个摇杆键的绑定方式为固定语义：
analog 模式下 HUD 按钮可绑定 `Joy1` / `Joy2`（作为摇杆键 1/2 注入），eightway 布局中不存在该绑定。
模式切换 SHALL 持久化并在下次引擎重启后经配置生效。

#### Scenario: 切换到模拟并持久化

- **WHEN** 用户在编辑面板将摇杆切为模拟并完成编辑
- **THEN** 布局记录含 analog 模式字段；引擎重启后 guest 暴露 2 轴 2 键 gameport

#### Scenario: 绑定 Joy 键

- **WHEN** 用户将某 HUD 按钮绑定为 Joy1 并在 analog 模式下按下
- **THEN** 注入摇杆键 1 按下，抬手注入摇杆键 1 抬起

### Requirement: 模拟模式默认关闭且显式开启

新建/默认布局的摇杆 SHALL 为 eightway；analog 仅在用户显式切换后生效（gameport 暴露会改变部分
DOS 游戏的输入自动选择，不得隐式开启）。

#### Scenario: 默认布局不受影响

- **WHEN** 用户从未碰过模式设置且升级到本版本
- **THEN** 默认布局摇杆仍为 eightway，[joystick] 配置不写 2axis
