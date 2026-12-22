# Design

## Context

当前工程只有单个 `entry` HAP（[entry/src/main/module.json5](../../../entry/src/main/module.json5)），`deviceTypes` 为 `phone / tablet / 2in1`，权限只有 `INTERNET` 与 `FILE_ACCESS_PERSIST`。全部 ArkTS、`cpp`（`libentry.so`）与 `resources/rawfile` 都在 `entry` 内。

实现前验证发现：hvigor 7.26.8 在 `PreBuild` 阶段强制要求根 `build-profile.json5` 的 `modules[].name` 与模块 `module.json5` 的 `module.name` 一致，且根模块名必须唯一（报错 `The module name ... in build-profile.json5 ... must be same as moduleName in module.json5`）。因此原设计「两个 entry HAP 同叫 `entry`」不可行；改为在单个 `entry` HAP 之外增加仅 `tablet/2in1` 安装的 feature HAP 承载 ACL 声明。

平台约束与文档事实：

- 本地 SDK `PermissionDefinitions.json`：`ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY` 为 `system_grant`、`system_basic`、`provisionEnable: true`、`isKernelEffect: true`，支持设备仅 `PC/2in1 | Tablet`。
- 官方 FAQ：权限在子模块或 entry 模块的 `module.json5` 声明均可，**子模块声明后权限在整个应用生效**。
- Feature HAP 可配置 `deviceTypes` 与 `deliveryWithInstall`，随应用安装并按设备范围分发；`entry` HAP 与 `feature` HAP 同属一个 app 包。
- 权限声明在 `entry` 的 `module.json5` 中会随手机 HAP 安装；而 feature HAP 的 `deviceTypes` 仅 `tablet/2in1`，手机不安装该 HAP，从而手机上不存在 ACL 声明。
- `module.json5` 的 `name` 决定模块沙箱路径；保留 `entry` 不变即可保留 `haps/entry/files` 与 `haps/entry/preferences`。
- 引擎侧已具备 ACL 生效后的运行前提：`dyn_cache.h` 先尝试 RWX 匿名映射，失败回退 RW + `mprotect(PROT_EXEC)`，再失败则 normal core；ARM64 发射器对齐补丁已在树内。`DosEmulator.writeConfig()` 保持 `core=auto` 不变。

## Goals / Non-Goals

**Goals:**

- 单一 `entry` HAP 保持不变（权限、`deviceTypes`、代码、引擎、资源、模块名与 Ability 身份），不迁移代码、不拆 HSP、不改变数据路径。
- 新增最小 feature HAP `acl_platform` 仅在 `tablet/2in1` 安装并声明 `ALLOW_WRITABLE_CODE_MEMORY`；手机上不存在该 HAP 与 ACL 声明。
- 单个 `assembleApp` 产出包含 `entry` + `acl_platform` 的同一个 `.app`；`libentry.so` 仍只在 `entry` 中一份。
- 平板/2in1 安装 `acl_platform` 后 ACL 对整个应用生效，dynrec 可使用 RWX 缓存；手机与坚盾模式继续优雅降级。
- 更新模块布局、构建命令与权限位置文档。

**Non-Goals:**

- 不改 `core=auto` 为强制 `core=dynamic`。
- 不拆分 ArkTS/native/rawfile 到 HSP 或新 entry HAP，不改 `DosEmulator` context/rawfile 读取方式。
- 不新增/修改 DOSBox 引擎行为、NAPI 导出、设置项或应用功能。
- 不产出 AGC 申请文案/录屏材料（另行处理）。
- 不改动 `entry` 的 `module.name` 或任务数据目录。

## Decisions

### D1 最小 feature HAP `acl_platform` 承载 ACL 声明

- 新增模块 `acl_platform/`：
  - `module.json5`: `name: "acl_platform"`、`type: "feature"`、`deviceTypes: ["tablet", "2in1"]`、`deliveryWithInstall: true`、`installationFree: false`、`requestPermissions: [{ name: "ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY" }]`；不声明 `abilities` / `pages` / `mainElement`。
  - `build-profile.json5`：`apiType: "stageMode"`、`targets: [{ "name": "default" }]`，不配置 native 选项；若 stage 构建要求 feature 关联 entry，按 FAQ 使用 `entryModules: ["entry"]` 或确认无需配置。
  - `oh-package.json5`：独立包名 `acl_platform`，无依赖。
  - `hvigorfile.ts`：`hapTasks`。
  - 不创建业务 `ets/`、`cpp/` 或大体积资源；可由 hvigor 打包空壳 HAP。
- 根 `build-profile.template.json5` 与本地 `build-profile.json5`：在 `entry` 模块之后追加 `acl_platform` 的 `default` target，`applyToProducts: ["default"]`。FAQ 要求 feature 模块位于所依赖 entry 之后。
- 理由：hvigor 不允许两个模块使用同一 `module.name`；直接给 `entry` 声明 ACL 会违规；改名拆两个 entry HAP 会破坏一端的数据路径；feature HAP 不包含引擎/代码，包体几乎为零，权限在子模块声明后对整个应用生效。

### D2 权限作用域与设备分发

- 手机只安装 `entry` HAP（`deviceTypes` 包含 phone；`acl_platform` 仅 tablet/2in1），其 `module.json` 不含 ACL 声明，运行保护模式 guest 时因缺少权限回退 normal core。
- 平板/2in1 同时安装 `entry` 与 `acl_platform`，ACL 声明属于应用权限集合，进程内 `libentry.so` 的 `mmap(PROT_EXEC)`/`mprotect(PROT_EXEC)` 可成功，dynrec 在保护模式进入点工作。
- `hvigorw assembleApp` 一次消费一个 product 即可产出包含两者的 `.app`，AGC 上传一个包；应用市场按各 HAP 的 `deviceTypes` 下发。
- 需真机/AGC 验证两点：feature HAP 不会安装到手机；feature HAP 的 ACL 能让 entry HAP 内的 native 代码获得 RWX 权限（官方 FAQ 说明子模块权限应用级生效，但需实测）。

### D3 运行时引擎与降级保持不变

- 不修改 `third_party/**`、不新增 NOTICE 条目、不新增 NAPI 导出；`DosEmulator.writeConfig()` 不添加 `core = dynamic`。
- 现有 `dyn_cache.h` 的 RWX → RW+mprotect → normal core 降级链与 ARM64 发射器补丁原样沿用；`C_PER_PAGE_W_OR_X` 保持开启。
- 坚盾守护模式下即使已安装 ACL feature HAP，匿名可执行内存申请仍被系统禁止，现有降级链保证回退 normal core、不闪退。
- 不引入 DeviceSecurityKit 或其他新系统库依赖。

### D4 构建与验证工具链

- `devecocli build` 内置的 hvigor 6.23.15-next 不支持本工程 `modelVersion: 26.0.0`（报错只支持 6.1.0）；使用环境中的 `hvigorw`（command-line-tools 7.26.8）执行 `assembleApp`（`hvigorw --no-daemon -p product=default -p buildMode=debug assembleApp`）。文档需注明该工具版本约束。
- 产物检查：
  - 解包 `.app`：`entry` HAP 的 `module.json` 为 `module.name: "entry"`、`deviceTypes: [phone, tablet, 2in1]`、无 ACL；`acl_platform` HAP 的 `module.json` 为 `type: "feature"`、`deviceTypes: [tablet, 2in1]`、含 ACL 权限名；`libentry.so` 仍只在 `entry` 中每 ABI 一份。
  - 真机：手机安装/升级后无 ACL 且能启动、数据保留；平板/2in1 使用带 ACL 的调试 Profile 安装后验证 feature HAP 安装、ACL 生效、dynrec 初始化成功、资源部署正常；开启坚盾模式回归不闪退。
- 文档同步：`AGENTS.md`、`docs/wiki/06-build-and-run.md` 的模块布局与构建门禁；`docs/engine-internals.md` 中「未声明该权限」改为「仅在平板/2in1 feature HAP 声明」。

## Risks / Trade-offs

- [AGC/应用市场把 `deliveryWithInstall` feature HAP 也安装到手机，或审核不认可 feature HAP 承载 ACL] → 核对 `.app` 内 feature HAP 的 `deviceTypes` 与 AGC 支持设备配置；真机/应用市场分发验证；申请 ACL 时备注「手机使用不带 ACL 的 HAP，ACL 仅在平板/2in1 安装的 feature HAP 声明」。若平台强制安装 feature HAP 到手机，需回退评估两个不同名 entry HAP + 数据迁移。
- [feature HAP 无 Ability/代码导致 hvigor/打包校验失败] → 第一阶段直接构建并解包最小 feature HAP；若需要最小占位资源/`entryModules` 配置，按 hvigor 报错补齐且保持无 native 代码。
- [手机运行的 entry HAP 仍包含可被权限开启的 JIT 代码路径，审核可能质疑] → 这是 AGC 规则解释风险；该 HAP 不声明也不请求 ACL，权限只能由仅在平板/2in1 安装的 feature HAP 带入；申请材料中如实说明。
- [ACL 声明在 feature HAP 但切模式/权限系统若按 HAP 粒度授权可能不生效] → 官方 FAQ 明确子模块声明权限应用级生效；仍以真机验证为准；若不生效则回到其他方案。
- [ACL 声明但签名 Profile 无 ACL 导致平板/2in1 安装失败] → 手机用普通 Profile 仅安装 `entry`；平板/2in1 使用带 ACL 的试用调试/发布 Profile。
- [坚盾模式下 ACL 不生效] → 沿用现有双级降级并真机开启坚盾回归。
- [devecocli 内置 hvigor 与 modelVersion 不兼容] → 使用 command-line-tools 的 `hvigorw` 7.26.8，并在文档中记录。

## Migration Plan

1. 新增 `acl_platform` feature HAP 与根 `build-profile` 注册，使用 `hvigorw assembleApp` 构建并解包 `.app` 验证两个 HAP 的清单、权限与引擎归属。
2. 更新 `entry` 权限/模块文档与构建说明；确认 `entry` 配置与源码未变（仅新增模块配置及文档）。
3. 手机端：覆盖安装新 `.app` 或 `entry` HAP，验证数据保留、无 ACL、可启动、保护模式回退 normal core。
4. 平板/2in1：使用带 ACL 的调试 Profile 安装 `entry` + `acl_platform`，验证数据保留、ACL 生效与 dynrec；开启坚盾模式验证降级不闪退。
5. 回滚：若分发/审核验证失败，移除 `acl_platform` 模块及其根配置即可恢复原单 `entry` 构建，用户数据路径从未改变。
