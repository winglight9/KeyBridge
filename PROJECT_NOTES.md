# KeyBridge（键桥）项目记录

## 总体要求
- 在两台 Mac 之间通过直连链路共享键盘、触控板手势、剪贴板与麦克风。
- 保持原生功能键与外接显示器控制工具（如 MonitorControl / Status Trio）的兼容。

## 更新与排障记录

### 2026-12-04：修复媒体/亮度功能键（`systemDefined`）未转发问题
- **现象**：
  - M1 Pro（发送端）连接 Mac mini（接收端）后，F3（调度中心）、搜索（Spotlight）等扩展功能键可正常转发并生效；
  - 音量调节、亮度调节按键在接收端无效，且发送端本机仍会弹出系统音量/亮度浮窗。
  - 同时观察到 Mac mini 默认音频输出为 DisplayPort 外接显示器（`HD320U`），macOS 原生系统音量滑块为灰色，需通过 DDC/CI 工具（如 Status Trio / MonitorControl）接收媒体键或直接发 DDC 指令调节。
- **根因**：
  - F3 / Spotlight 走 `.keyDown` / `.keyUp`（扩展键码 `128...255`），携带物理键盘 HID `sender ID`；
  - 音量/亮度键走 `CGEventType = 14`（`NSEvent.EventType.systemDefined`，`subtype = 8`），由 macOS WindowServer 从 HID Consumer 页合成，常**不携带原始物理键盘的 `IOHIDEvent` sender ID**；
  - [DeviceEventCapture.swift](Sources/KeyBridge/Services/DeviceEventCapture.swift) 原先对所有非手势事件强校验 `!senders.isEmpty`，导致 `senders.isEmpty` 的 `systemDefined` 媒体键被归为 `unidentified` 放行留在发送端本地。
- **改动**：
  - 在 `DeviceEventCapture.handle(_:event:)` 中新增 `systemMediaKey` 兜底条件：当 `nativeKeyboardEnabled` 启用、`type.rawValue == NativeKeyboardEvent.systemType`、`NativeKeyboardEvent.accepts(event)` 为真、`senders.isEmpty` 且 `sourcePID == 0` 时，允许通过校验并拦截转发至接收端，同时统计 `systemKeyCompanionMatched`。
- **验证**：
  - Release 构建 `./script/build_and_run.sh --build-only` 通过；
  - 已同步更新 Mac mini M4 与 M1 Pro 两端 `/Applications/KeyBridge.app` 并重启；
  - 实测 M1 Pro 键盘音量与亮度键可正常转发并在 Mac mini 端触发控制生效。
