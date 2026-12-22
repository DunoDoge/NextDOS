# Proposal

## Why

NextDOS 要在平板/2in1 上让 DOSBox Staging 的动态重编译器（dynrec）真正使用可写可执行代码缓存，必须申请受限 ACL 权限 `ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY`（仅支持 Tablet / PC 2in1）。当前应用只有一个 `entry` HAP，`deviceTypes` 包含 `phone / tablet / 2in1`；若直接在该 HAP 声明 ACL，权限会随手机安装包一起安装到手机，违反 AGC「已分发手机的应用必须拆分包体，确保 ACL 权限未在手机设备运行的 HAP 上使用」的要求。

hvigor 强制根 `build-profile.json5` 的模块名与各模块 `module.json5` 的 `module.name` 一致，且模块名唯一，因此无法在同一工程内保留两个 `module.name: "entry"` 的 entry HAP。为避免更改模块名导致 ``haps/entry`` 数据路径迁移，也避免拆分 140 MB 的 `libentry.so`，采用按设备安装的 **feature HAP 承载 ACL 声明**：主 `entry` HAP 保持不变，另加一个只在 `tablet/2in1` 安装的 feature HAP 声明 ACL，权限在该 feature HAP 安装后对整个应用生效。

## What Changes

- 保持原 `entry` HAP 不变：`module.name: "entry"`、`type: "entry"`、`deviceTypes: ["phone", "tablet", "2in1"]`，权限仍只有 `INTERNET` 与 `FILE_ACCESS_PERSIST`，不声明、不请求 ACL；ArkTS、`cpp`/`libentry.so`、`resources/rawfile` 与页面全部留在 `entry`，不做模块迁移。
- 新增最小 feature HAP 模块 `acl_platform`：`type: "feature"`、`deviceTypes: ["tablet", "2in1"]`、`deliveryWithInstall: true`，`requestPermissions` 只声明 `ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY`；不包含 Ability、页面、ArkTS/native 代码或资源。
- 根 `build-profile.template.json5`（及本地 gitignored `build-profile.json5`）在 `entry` 之后登记 `acl_platform` 模块，两者都归属 `default` product；`hvigorw assembleApp` 产出同一个 `.app`，内含 `entry` 与 `acl_platform` 两个 HAP。
- 运行时保持 `core=auto` 与现有 W^X/坚盾降级逻辑不变：手机上不安装 `acl_platform`（手机运行的 `entry` HAP 无 ACL），无权限时回退 normal core；平板/2in1 安装 `acl_platform` 后 ACL 对整个应用生效，保护模式 guest 的 dynrec 可使用 RWX 缓存。
- 更新文档与验证门禁：记录 feature HAP 承载 ACL 的模块布局、构建工具版本要求与产物检查步骤。

## Capabilities

### New Capabilities

- `device-packaging`: 用一个仅在 `tablet/2in1` 安装的 feature HAP 承载 ACL 声明、主 `entry` HAP 不声明 ACL，从而在单 app 包内隔离权限并保留现有模块身份、数据路径与单份引擎。

### Modified Capabilities

(none — 项目此前没有 specs)

## Impact

- 新增 `acl_platform/` feature HAP 模块与最小配置（`hvigorfile.ts`、`build-profile.json5`、`oh-package.json5`、`src/main/module.json5`），不新增业务代码、资源或 native 库。
- `build-profile.template.json5` 与本地 `build-profile.json5` 的 `modules` 顺序为 `entry` 在前、`acl_platform` 在后。
- `entry/src/main/module.json5` 的权限与 `deviceTypes` 保持不变；`entry` 的 ArkTS/native/rawfile 路径与数据目录（`haps/entry/files`、`haps/entry/preferences`）均不变。
- 引擎 vendored 源码、`NOTICE.md` 补丁集、`core=auto` 配置、W^X/坚盾降级逻辑不变；不新增 NAPI 导出或设置项。
- AGC 发布 Profile 必须包含 ACL；平板/2in1 本地安装验证需要带 ACL 的调试/发布 Profile，手机 HAP 可用普通签名验证。
- 文档 `AGENTS.md`、`docs/wiki/06-build-and-run.md`、`docs/engine-internals.md` 需要更新模块布局、构建门禁与权限声明位置。
- 验证需要在真机/模拟器确认 feature HAP 仅分发/安装到平板/2in1、手机上不出现 ACL、平板/2in1 ACL 生效且 dynrec 可用、坚盾模式回退稳定；离线只能验证构建产物结构与 lint。
