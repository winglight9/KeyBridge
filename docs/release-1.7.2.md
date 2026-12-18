# KeyBridge / 键桥 1.7.2

## Highlights / 主要更新

### Sleep Prevention Without Blocking Screen Saver / 防休眠不再阻止屏保
- Removed display-sleep blocking (`PreventUserIdleDisplaySleep`). KeyBridge now only prevents system idle sleep (`PreventUserIdleSystemSleep`) while connected, so your macOS screen saver and display sleep continue to work normally.
- 彻底移除阻止显示器休眠的权限申请（`PreventUserIdleDisplaySleep`），连接期间仅阻止整机系统休眠（`PreventUserIdleSystemSleep`），不再阻止屏保与熄屏。

### Security & Stability Hardening / 安全与稳定性全面修复
- **Pairing MITM protection**: Bound both peers' long-term Ed25519 signing keys into the HKDF salt and 6-digit pairing code derivation.
- **Emergency return & stuck-key fixes**: `Control–Option–Command–Escape` now stops forwarding cleanly and releases held keys on the target Mac without auto-resuming 250ms later; locking or sleeping the source Mac also releases held keys on the target Mac.
- **Input capture & native keyboard fixes**: Fixed `CFRunLoopStop` race and removed main-thread blocking sleep on teardown; fixed native keyboard forwarding when connecting via the device picker; broadened external keyboard HID recognition (HHKB, Keychron, MX Keys, etc.).
- **Transport hardening**: Prevented unauthenticated wired connections from dropping active sessions; fixed Bluetooth Central/Peripheral role collisions and stale delegate races.
- **Audio driver & capture fixes**: Fixed ARM64 seqlock memory ordering, moved authentication out of `gWriterLock`, built universal (`arm64` + `x86_64`) audio driver binary, and fixed 96 kHz / 192 kHz microphone silent drops.

### Refined macOS Menu Bar UI / 菜单栏界面优化
- Cleaner, more compact macOS native popover layout with grouped inset cards, refined status pills, and removed redundant explanatory captions.
- 菜单栏弹窗全面精简与原生质感重塑，移除冗余说明小字，信息层级更紧凑清晰。

## Upgrade Notes / 升级说明

> Because 1.7.2 strengthens pairing key derivation to bind long-term signing keys, **update both Macs to 1.7.2** and re-approve the 6-digit pairing code once.
>
> 由于 1.7.2 加固了配对握手密钥推导（绑定双方长期签名公钥），**请将两台 Mac 同步升级到 1.7.2**，升级后重新核对一次 6 位配对码即可。
