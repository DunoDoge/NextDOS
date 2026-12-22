# device-packaging Specification

## Purpose

在单个应用包内按设备范围隔离受限 ACL 权限：主 `entry` HAP 不声明 ACL，仅在平板/2in1 安装的 feature HAP 声明 ACL，并保持现有引擎只打包一份、模块数据路径不变以及无权限环境下的稳定降级。

## Requirements

### Requirement: Device-scoped ACL carrier HAP in one app package

The application SHALL be packaged as a single app package containing the main `entry` HAP for `phone`, `tablet`, and `2in1`, plus a feature HAP whose supported device types are only `tablet` and `2in1`. The feature HAP SHALL follow application installation (`deliveryWithInstall`) and SHALL carry the ACL permission declaration without any application code or engine library.

#### Scenario: Phone installs only the entry HAP

- **WHEN** the application is distributed to a phone
- **THEN** the tablet/2in1-only feature HAP is not installed and the phone runs the entry HAP

#### Scenario: Tablet and 2in1 install both HAPs

- **WHEN** the application is distributed to a tablet or a 2in1 device
- **THEN** both the entry HAP and the tablet/2in1-only feature HAP are installed together

#### Scenario: Both HAPs exist in one uploaded app package

- **WHEN** the release app package is assembled
- **THEN** it contains the entry HAP and the feature HAP under the same bundle name, with the feature HAP declaring only `tablet` and `2in1`

### Requirement: ACL permission is isolated to the tablet and 2in1 feature HAP

Only the feature HAP targeting `tablet` and `2in1` SHALL declare the restricted ACL permission `ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY`. The entry HAP MUST NOT declare, request, or list that permission, and the feature HAP MUST NOT contain an emulator engine library or duplicated application code.

#### Scenario: Feature HAP declares the ACL permission

- **WHEN** the packaged module manifest of the tablet/2in1 feature HAP is inspected
- **THEN** its requested permissions include `ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY`

#### Scenario: Entry HAP has no ACL permission

- **WHEN** the packaged module manifest of the entry HAP is inspected
- **THEN** its requested permissions do not include `ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY`

#### Scenario: Feature HAP carries no duplicated code or engine

- **WHEN** the feature HAP package is inspected per ABI
- **THEN** it contains no emulator native library or duplicated application code

### Requirement: Single engine and application code package

The app package SHALL host the emulator engine library and all application code and resources in the existing `entry` HAP so the engine native library exists once per ABI in the app package. Adding the ACL feature HAP MUST NOT duplicate or relocate the engine, ArkTS code, or rawfile resources.

#### Scenario: Engine library is present once per ABI

- **WHEN** the assembled app package is inspected per ABI
- **THEN** the emulator native library exists only in the entry HAP once per ABI and not in the feature HAP

#### Scenario: Entry HAP launches the emulator without relocation

- **WHEN** the entry HAP is launched on any supported device
- **THEN** it loads the existing application code, resources, and engine without depending on a relocated shared package

### Requirement: Module identity and user data paths survive upgrade

The `entry` module SHALL retain its module name `entry` and entry ability identity. Adding the feature HAP MUST NOT change the entry module's sandbox files or preferences paths so upgrading from the previous single-HAP build preserves application data on both phone and tablet/2in1 devices.

#### Scenario: Upgrading on phone preserves user data

- **WHEN** a phone installs the new build over the previous single-HAP version
- **THEN** existing preferences, sandbox files, mounted-folder records, and the CD slot state remain available

#### Scenario: Upgrading on tablet or 2in1 preserves user data

- **WHEN** a tablet or 2in1 device installs the new build over the previous single-HAP version
- **THEN** existing preferences, sandbox files, mounted-folder records, and the CD slot state remain available

### Requirement: JIT is available only where the ACL permission is granted

On tablet and 2in1 devices where the ACL feature HAP is installed and the permission is granted and secure shield mode is off, the ACL permission SHALL apply application-wide so the emulator in the entry HAP can create its executable code cache and run protected-mode guests on the dynamic core. Real-mode guests SHALL keep automatic core selection and MUST NOT force the dynamic core at boot on any device.

#### Scenario: Protected-mode guest uses the dynamic core with ACL

- **WHEN** a protected-mode DOS guest runs on a tablet or 2in1 device with the ACL feature HAP installed and ACL granted, secure shield mode off
- **THEN** the dynamic recompiler initializes successfully and is used for execution without crashing

#### Scenario: Real-mode guest is not forced onto the dynamic core

- **WHEN** a real-mode DOS guest runs on any device
- **THEN** automatic core selection keeps the normal core until a protected-mode entry triggers the dynamic core

### Requirement: Fallback remains stable without executable memory permission

When executable code cache cannot be created — on the phone where the ACL feature HAP is not installed, or on any device in secure shield mode — the emulator MUST continue running on the normal core without crashing, while preserving existing emulation behavior and showing no fatal error to the user.

#### Scenario: Phone without ACL falls back to the normal core

- **WHEN** a protected-mode guest runs on a phone where the ACL feature HAP is not installed
- **THEN** the emulator stays on the normal core and continues running without crashing

#### Scenario: Secure shield mode disables executable memory and falls back

- **WHEN** secure shield mode is enabled on a tablet or 2in1 device and a protected-mode guest runs
- **THEN** executable code cache creation fails gracefully, the emulator stays on the normal core, and the app does not crash or exit
