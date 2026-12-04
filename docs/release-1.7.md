# KeyBridge / 键桥 1.7

1.7 fixes choppy shared-microphone audio that made speech recognition (dictation, voice input methods) return no text even though the input level meter moved.

1.7 修复了共享麦克风的音频断续问题：此前电平表有反应，但语音输入法（如豆包输入法）识别不出文字。

## Changes / 更新内容

- **Continuous microphone audio.** macOS delivers the source microphone in ~100 ms batches. Four bounded queues along the path (capture output, send threshold, receiver write queue, virtual-device ring buffer) were sized for single 20 ms frames, so every batch lost roughly 38 ms. Measured on the receiving Mac: zero-filled samples dropped from 38% to 0.000%, with no silence gaps of 32 samples or longer.
- **声音不再断续。** macOS 每约 100 ms 批量交付一次来源麦克风音频，而链路上的四处有界队列（采集输出、发送阈值、接收端写入队列、虚拟设备环形缓冲）按单个 20 ms 帧设计，每批丢失约 38 ms。接收端实测：零值采样从 38% 降至 0.000%，不再出现 32 个采样以上的静音空洞。
- The virtual microphone now keeps a 40 ms prebuffer and tolerates up to 200 ms ahead, instead of clearing its buffer on small timing drift. Under backpressure, each application-side queue is capped at ~160 ms (worst-case queued latency ~0.5–0.7 s); end-to-end latency was not separately measured.
- 虚拟麦克风改为 40 ms 预缓冲、最多允许超前 200 ms，轻微时序抖动不再清空缓冲。背压下应用侧各段队列均限制在约 160 ms（整体最坏排队延迟压低至约 0.5–0.7 秒以内）；端到端延迟未单独测量。
- Build scripts work with the macOS system bash 3.2.
- 构建脚本兼容 macOS 自带的 bash 3.2。

## Upgrading / 升级须知

> [!IMPORTANT]
> 1.7 is signed with a different local development certificate than 1.6. After updating, macOS treats it as a new app: grant **Input Monitoring**, **Accessibility** and **Microphone** again on both Macs. If an old 键桥 entry is listed but toggling it does not help, remove it with `-` and let KeyBridge request access again (or run `tccutil reset All org.keybridge.app`, then reopen KeyBridge).
>
> 1.7 与 1.6 使用了不同的本地开发证书签名。更新后 macOS 会把它当作新应用：请在两台 Mac 上重新授予**输入监控**、**辅助功能**和**麦克风**权限。若列表里还有旧的「键桥」但开关无效，用 `-` 删除后让键桥重新申请（或执行 `tccutil reset All org.keybridge.app` 后重新打开键桥）。

1. Quit KeyBridge on both Macs before replacing `/Applications/KeyBridge.app`. Replacing a running copy can make it fail to launch.
   替换 `/Applications/KeyBridge.app` 前先在两台 Mac 上退出键桥，覆盖正在运行的程序可能导致无法启动。
2. On the receiving Mac, KeyBridge asks to update the microphone component the next time sharing starts (or install `KeyBridge-Microphone-1.7.pkg`). No restart is needed.
   接收端下次开启共享时会提示更新麦克风组件（或手动安装 `KeyBridge-Microphone-1.7.pkg`），无需重启。
3. Update both Macs. The wire protocol is unchanged, so a 1.7 Mac still talks to 1.6, but the audio fix needs 1.7 on both the sending and receiving side.
   两台都要更新。通信协议未变，1.7 仍可与 1.6 连接，但音频修复需要发送端和接收端都是 1.7。

## Microphone level tip / 电平提示

KeyBridge passes audio through without gain changes. If the level looks low, raise the source Mac's input volume (System Settings → Sound → Input) or move closer to its microphone. A closed MacBook lid disables its built-in microphone.

键桥不改变音频增益。电平偏低时，请调高来源 Mac 的输入音量（系统设置 → 声音 → 输入）或靠近其麦克风；MacBook 合盖时内置麦克风会被关闭。
