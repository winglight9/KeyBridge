# KeyBridge / 键桥 1.7.3

## Highlights / 主要更新

### Connection, Input & Audio Hardening / 连接、输入与音频体验加固
- **Shared microphone auto-retry & failure alerts / 共享麦克风自动重试与多次失败通知弹窗**：Automatically retries wired microphone sharing once the physical link recovers, and presents a notification alert after repeated failures. / 有线物理链路恢复后自动重试共享麦克风，多次重试仍失败时弹出通知提示。
- **Persistent connection auto-reconnect & anti-throttling / 长连接自动重连与防降频优化**：Keeps the active session warm and auto-reconnects in the background, eliminating idle first-keystroke latency. / 支持后台长连接自动重连与防降频优化，消除空闲一段时间后的首字输入延迟。
- **Menu bar icon status dot badge / 菜单栏图标状态圆点角标**：Displays live connection status directly via a dot badge on the menu bar icon. / 菜单栏图标新增状态圆点角标，实时直观呈现当前连接状态。
- **Fn key forwarding & hardware-state limitation / Fn 键转发与硬件长按边界**：Forwards physical `Fn` events (supporting double-tap `Fn` and regular shortcut-triggered voice input). Note that due to macOS user-space limitations, **long-press `Fn`** detection that queries hardware key state (e.g., WeType's default long-press `Fn` voice key or built-in Globe dictation) is not supported—please bind voice input to a standard shortcut instead. / 已转发物理 `Fn` 事件（支持双击 `Fn` 及普通快捷键触发语音）。受 macOS 用户态系统限制，依赖底层硬件按住状态检测的**长按 `Fn`**（如微信输入法默认长按 `Fn` 语音键、系统自带地球键听写）暂不支持，建议改用其他快捷键。
- **Deterministic host-guest roles & disconnect restore / 主-客关系不自动漂移，断开恢复各自控制**：Confirmed host-guest direction never drifts automatically during a session (while still allowing manual switching anytime), and disconnecting immediately restores independent local control on both Macs. / 连接期间程序不会自动改写已确认的主-客方向（人工仍可随时手动切换），点击「断开连接」后两边立即恢复各自控制。
- **Lock-screen & auto-logout risk detection / 防休眠自动检测锁屏与自动注销风险并预警**：Proactively detects system lock-screen and auto-logout policies while sleep prevention is active and warns you in advance (keyboard input cannot be forwarded once either Mac returns to the login screen). / 防休眠期间自动检测系统锁屏与自动注销风险并提前预警（任意设备退回登录界面后均无法使用键鼠）。
- **Native multi-finger gestures enabled by default / 原生多指手势默认开启**：Enables native trackpad multi-finger gesture forwarding out of the box while keeping the toggle available in the gear menu. / 原生多指手势默认开启，并在齿轮菜单中保留随时关闭的开关。

## Upgrade Notes / 升级说明

> Please update both Macs to **1.7.3** to ensure consistent connection recovery, role locking, and gesture defaults.
>
> 请将两台 Mac 同步升级到 **1.7.3**，以获得一致的重连、主-客锁定与默认手势体验。
