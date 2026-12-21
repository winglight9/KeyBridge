# KeyBridge / 键桥 1.7.3

## Highlights / 主要更新

### Connection, Input & Audio Hardening / 连接、输入与音频体验加固
- **Shared microphone auto-retry & failure alerts / 共享麦克风自动重试与多次失败通知弹窗**：Automatically retries wired microphone sharing once the physical link recovers, and presents a notification alert after repeated failures. / 有线物理链路恢复后自动重试共享麦克风，多次重试仍失败时弹出通知提示。
- **Persistent connection auto-reconnect & anti-throttling / 长连接自动重连与防降频优化**：Keeps the active session warm and auto-reconnects in the background, eliminating idle first-keystroke latency. / 支持后台长连接自动重连与防降频优化，消除空闲一段时间后的首字输入延迟。
- **Menu bar icon status dot badge / 菜单栏图标状态圆点角标**：Displays live connection status directly via a dot badge on the menu bar icon. / 菜单栏图标新增状态圆点角标，实时直观呈现当前连接状态。
- **Third-party Fn long-press voice input / 第三方长按 Fn 语音输入接管**：Properly captures and forwards long-press `Fn` voice input for third-party IMEs such as WeChat Input. / 正确接管并转发长按 `Fn` 触发的语音输入，兼容微信输入法等第三方输入法。
- **Host-guest lock & disconnect restore / 主-客关系确认后锁定，断开后恢复各自控制**：Locks the confirmed host-guest direction for the duration of the session and restores independent local control to both Macs on disconnect. / 主-客关系确认后即锁定直至断开连接，断开后两边立即恢复各自独立控制。
- **Lock-screen & auto-logout risk detection / 防休眠自动检测锁屏与自动注销风险并预警**：Proactively detects system lock-screen and auto-logout policies while sleep prevention is active and warns you in advance (keyboard input cannot be forwarded once either Mac returns to the login screen). / 防休眠期间自动检测系统锁屏与自动注销风险并提前预警（任意设备退回登录界面后均无法使用键鼠）。
- **Native multi-finger gestures enabled by default / 原生多指手势默认开启**：Enables native trackpad multi-finger gesture forwarding out of the box while keeping the toggle available in the gear menu. / 原生多指手势默认开启，并在齿轮菜单中保留随时关闭的开关。

## Upgrade Notes / 升级说明

> Please update both Macs to **1.7.3** to ensure consistent connection recovery, role locking, and gesture defaults.
>
> 请将两台 Mac 同步升级到 **1.7.3**，以获得一致的重连、主-客锁定与默认手势体验。
