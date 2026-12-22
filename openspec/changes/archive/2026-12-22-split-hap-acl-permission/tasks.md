# Tasks

## 1. 新增 ACL feature HAP 并验证打包

- [x] 1.1 创建 `acl_platform` feature HAP 最小模块（`hvigorfile.ts`、`build-profile.json5`、`oh-package.json5`、`src/main/module.json5`）：`name: "acl_platform"`、`type: "feature"`、`deviceTypes: ["tablet", "2in1"]`、`deliveryWithInstall: true`，`requestPermissions` 仅声明 `ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY`，无 Ability/页面/代码/资源；在 `build-profile.template.json5` 与本地 `build-profile.json5` 的 `entry` 之后登记该模块；验证 `hvigorw --no-daemon -p product=default -p buildMode=debug assembleApp` 成功产出 `.app`
- [x] 1.2 解包 `.app` 验证：`entry` HAP 的 `module.json` 保留 `module.name: "entry"`、`type: "entry"`、`deviceTypes: ["phone", "tablet", "2in1"]` 且无 ACL；`acl_platform` HAP 的 `module.json` 为 `name: "acl_platform"`、`type: "feature"`、`deviceTypes: ["tablet", "2in1"]` 且含 `ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY`；两者同属一个 bundle/app
- [x] 1.3 验证 `entry` HAP 保持单份引擎与现有结构：解包 `.app` 后每 ABI 仅 `entry` 中存在一份 `libentry.so`，`acl_platform` HAP 无 `.so`/业务代码；`entry/src/main/module.json5` 的权限仍为 `INTERNET` + `FILE_ACCESS_PERSIST`，`deviceTypes`/`module.name`/Ability 与数据路径均未改变

## 2. 文档与静态门禁

- [x] 2.1 更新 `docs/engine-internals.md` 中「不声明该权限」的描述为「仅在 `tablet/2in1` 的 `acl_platform` feature HAP 声明，安装后权限对整个应用生效，手机 `entry` HAP 不声明 ACL」；验证文档描述与最终 `module.json5` 一致
- [x] 2.2 更新 `AGENTS.md` 与 `docs/wiki/06-build-and-run.md`：记录 `entry` + `acl_platform` 模块布局、`hvigorw assembleApp` 整包构建门禁及 command-line-tools 7.26.8 与 `devecocli` 版 hvigor 的版本约束；验证文档中的命令可执行且产物路径与实际输出一致
- [x] 2.3 确认 `DosEmulator.writeConfig()` 未新增 `core = dynamic`；`git diff` 确认 `third_party/dosbox-staging/src` 无改动、无新增 NAPI 导出、`NOTICE.md` 补丁集无新增条目；验证 grep 与 diff 结果符合预期

## 3. 构建产物与静态检查门禁

- [x] 3.1 再次执行 `hvigorw --no-daemon -p product=default -p buildMode=debug assembleApp` 并解包 `.app` 复核双 HAP 清单、ACL 仅存在于 `acl_platform`、引擎仅在 `entry` 且每 ABI 一份；验证产物结构与测试脚本/检查命令一致
- [x] 3.2 运行代码检查（`codelinter` 或项目可用等价检查）确认 0 error，且两套 `.native-build-*` 原生构建仍链接成功；验证检查结果并记录

## 4. 真机 / 模拟器验证

- [ ] 4.1 手机覆盖安装旧单 HAP 版本到新构建（仅 `entry` 被安装，不安装 `acl_platform`）：验证升级后 preferences/沙盒文件/挂载记录/CD 槽位保留，已安装 HAP 无 ACL 声明，应用可启动，保护模式 DOS 程序回退 normal core 且不闪退
- [ ] 4.2 平板/2in1 使用包含 ACL 的调试/发布 Profile 安装 `entry` + `acl_platform`：验证 `acl_platform` 被安装、升级数据路径保留、`fd.img` 与资源树部署正常、保护模式 guest 下 dynrec 初始化成功并运行、无崩溃
- [ ] 4.3 在平板/2in1 开启坚盾守护模式后运行保护模式 guest：验证可执行内存申请失败时记录既有降级日志（`DYNCACHE`/`Dynrec cache unavailable`），模拟器继续以 normal core 稳定运行且不闪退
- [ ] 4.4 将已验证的构建/产物检查/真机结果（明确命令与离线限制说明）记录到本次提交说明；若环境无法覆盖平板 ACL、feature HAP 分发或坚盾验证，明确标注未验证项
