import SwiftUI

struct BridgePopover: View {
    @ObservedObject var store: BridgeStore

    private var statusColor: Color {
        switch store.phase {
        case .connected: return .green
        case .unstable, .pairing: return .orange
        case .disconnected: return .red
        default: return .secondary
        }
    }

    private var surfaceFill: Color { Color.primary.opacity(0.045) }
    private var surfaceStroke: Color { Color.primary.opacity(0.08) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerBar

            if store.identityLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(store.text("Loading device identity…", "正在读取设备身份…"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(surfaceFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(surfaceStroke, lineWidth: 0.5))
            }

            if store.identityNeedsAuthorization {
                Button {
                    store.allowIdentityAccess()
                } label: {
                    Text(store.text("Retry device identity", "重试读取设备身份"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            routeCard
                .disabled(store.routeLocked)

            if !store.pairingCode.isEmpty {
                pairingCard
            } else if store.phase == .pairing {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(store.text("Waiting for the other Mac to confirm pairing.", "等待另一台 Mac 确认配对。"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.orange.opacity(0.22), lineWidth: 0.5))
            }

            modeSelector

            if let selection = store.confirmMode {
                modeConfirmationCard(for: selection)
            }

            statusStrip

            actionBar

            optionsCard

            footerBar
        }
        .padding(12)
        .frame(width: 352)
    }

    private var headerBar: some View {
        HStack(spacing: 9) {
            Image(nsImage: BrandAssets.appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: 32, height: 32)
                .accessibilityLabel(store.appName)

            Text(store.appName)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)

            Spacer(minLength: 6)

            HStack(spacing: 5) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6, height: 6)
                Text(store.status)
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(statusColor.opacity(0.12), in: Capsule())
            .overlay(Capsule().stroke(statusColor.opacity(0.2), lineWidth: 0.5))
        }
    }

    private var routeCard: some View {
        VStack(spacing: 0) {
            devicePickerRow(
                icon: "keyboard",
                label: store.text("From", "来源"),
                selection: Binding(get: { store.sourceID }, set: store.chooseSource),
                source: true
            )
            hairlineDivider
            devicePickerRow(
                icon: "macbook",
                label: store.text("To", "目标"),
                selection: Binding(get: { store.targetID }, set: store.chooseTarget),
                source: false
            )
            if store.routeLocked {
                hairlineDivider
                HStack(spacing: 5) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                    Text(store.text("Host and guest locked until disconnected", "主-客关系已锁定，断开连接后可重新选择"))
                        .font(.system(size: 10.5))
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
        }
        .background(surfaceFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(surfaceStroke, lineWidth: 0.5))
    }

    private func devicePickerRow(icon: String, label: String, selection: Binding<String>, source: Bool) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                Text(label)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 64, alignment: .leading)

            Picker(label, selection: selection) {
                ForEach(store.options) { option in
                    Text(option.name + (option.id == store.local.id ? store.text(" (this Mac)", "（本机）") : ""))
                        .tag(option.id)
                        .disabled(source && !option.canSource)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .controlSize(.small)
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private var modeSelector: some View {
        HStack(spacing: 6) {
            modeButton(.wired, title: store.text("Direct cable", "有线直连"), icon: "cable.connector")
            modeButton(.bluetooth, title: store.text("Bluetooth", "蓝牙"), icon: "dot.radiowaves.left.and.right")
        }
    }

    private func modeButton(_ mode: LinkMode, title: String, icon: String) -> some View {
        let active = store.mode == mode
        return Button {
            store.requestMode(mode)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(active ? Color.accentColor : Color.secondary)
                Text(title)
                    .font(.system(size: 12, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                active ? Color.accentColor.opacity(0.12) : surfaceFill,
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(active ? Color.accentColor.opacity(0.55) : surfaceStroke, lineWidth: active ? 1 : 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func modeConfirmationCard(for selection: LinkMode) -> some View {
        HStack(spacing: 8) {
            Text(selection == .bluetooth
                 ? store.text("Switch to Bluetooth?", "确认切换到蓝牙？")
                 : store.text("Switch to direct cable?", "确认切换到有线？"))
                .font(.system(size: 12, weight: .medium))
            Spacer(minLength: 4)
            Button(store.text("Cancel", "取消")) {
                store.confirmMode = nil
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            Button(store.text("Switch", "切换")) {
                store.switchMode()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.orange.opacity(0.28), lineWidth: 0.5))
    }

    private var statusStrip: some View {
        let isWarning = store.phase == .unstable || !store.error.isEmpty
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: store.forwarding ? "arrow.right.circle.fill" : "keyboard")
                    .font(.system(size: 11.5))
                    .foregroundStyle(store.forwarding ? Color.accentColor : Color.secondary)
                Text(store.routeDescription)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 6)
                if let latency = store.latency {
                    Text(String(format: "%.1f ms", latency))
                        .font(.system(size: 10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
            }

            if !store.error.isEmpty {
                Text(store.localizedDetail(store.error))
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            } else if !store.detail.isEmpty, !store.ready {
                Text(store.localizedDetail(store.detail))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            isWarning ? Color.orange.opacity(0.09) : surfaceFill,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isWarning ? Color.orange.opacity(0.25) : surfaceStroke, lineWidth: 0.5)
        )
    }

    private var actionBar: some View {
        HStack(spacing: 6) {
            Button {
                store.disconnect()
            } label: {
                Text(store.text("Disconnect", "断开连接"))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(store.phase == .disconnected)

            Button {
                store.retry()
            } label: {
                Text(store.text("Retry", "重试连接"))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            if store.mode == .wired, store.phase == .disconnected || store.phase == .unstable {
                Button {
                    store.requestMode(.bluetooth)
                } label: {
                    Text(store.text("Bluetooth…", "蓝牙…"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .controlSize(.regular)
        .font(.system(size: 12, weight: .medium))
    }

    private var optionsCard: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(store.text("Keep Mac awake", "连接期间防休眠"))
                        .font(.system(size: 12))
                    if store.automaticLockPreventionActive {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.green)
                            .accessibilityLabel(store.text("Active", "已生效"))
                    }
                    Spacer(minLength: 6)
                    Toggle(store.text("Keep Mac awake", "连接期间防休眠"), isOn: $store.preventAutomaticLock)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .help(store.text(
                    "Prevents system sleep while connected; display sleep and screen saver continue normally.",
                    "连接期间阻止整机休眠，显示器休眠与屏保保持正常。"
                ))

                if !store.automaticLockPreventionError.isEmpty {
                    Text(store.localizedDetail(store.automaticLockPreventionError))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if store.preventAutomaticLock {
                    if store.hasLockScreenRisk {
                        VStack(alignment: .leading, spacing: 4) {
                            let reasons = store.chinese ? store.lockScreenRiskReasonsZh : store.lockScreenRiskReasonsEn
                            Text(store.text(
                                "Risk: \(reasons.joined(separator: "; ")). If either Mac returns to the login screen, keyboard forwarding stops.",
                                "风险提示：\(reasons.joined(separator: "；"))。一旦任意设备退回登录界面，键盘将无法继续使用。"
                            ))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            Button(store.text("Lock Screen Settings", "锁定屏幕设置")) {
                                store.openLockScreenSettings()
                            }
                            .controlSize(.mini)
                            .buttonStyle(.bordered)
                        }
                    } else {
                        Text(store.text(
                            "Note: If either Mac locks or returns to the login screen, keyboard forwarding stops.",
                            "提示：若任意设备锁屏或退回登录界面，键盘将无法继续使用。"
                        ))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            hairlineDivider

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(store.text("Share microphone", "共享麦克风"))
                        .font(.system(size: 12))
                    if store.microphonePreparing {
                        ProgressView().controlSize(.mini)
                    }
                    Spacer(minLength: 6)
                    Toggle(
                        store.text("Share microphone", "共享麦克风"),
                        isOn: Binding(get: { store.microphoneEnabled || store.microphonePreparing }, set: store.setMicrophoneEnabled)
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
                .help(store.microphonePreparing
                      ? store.text("Click again to cancel setup.", "再次点击可取消准备。")
                      : store.microphoneStatus)

                if store.microphonePreparing || !store.microphoneError.isEmpty {
                    Text(store.microphoneError.isEmpty ? store.microphoneSetupMessage : store.microphoneError)
                        .font(.system(size: 10.5))
                        .foregroundStyle(store.microphoneError.isEmpty ? Color.secondary : Color.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else if ["sending", "receiving", "paused", "muted"].contains(store.microphoneState) {
                    Text(store.microphoneStatus)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            hairlineDivider

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(store.text("Launch at login", "开机自启动"))
                        .font(.system(size: 12))
                    Spacer(minLength: 6)
                    Toggle(
                        store.text("Launch at login", "开机自启动"),
                        isOn: Binding(get: { store.launchAtLogin }, set: store.setLaunchAtLogin)
                    )
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                if store.launchAtLoginRequiresApproval {
                    HStack(spacing: 6) {
                        Text(store.text("Approve in System Settings → Login Items", "请在系统设置 → 登录项中允许"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button(store.text("Open", "打开")) {
                            store.openLaunchAtLoginSettings()
                        }
                        .controlSize(.mini)
                        .buttonStyle(.bordered)
                    }
                }

                if !store.launchAtLoginError.isEmpty {
                    Text(store.launchAtLoginError)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .background(surfaceFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(surfaceStroke, lineWidth: 0.5))
    }

    private var footerBar: some View {
        HStack(spacing: 6) {
            permissionPill(
                label: store.text("Input", "输入监控"),
                granted: store.inputPermission,
                action: store.grantInput
            )
            permissionPill(
                label: store.text("Control", "辅助功能"),
                granted: store.receivePermission,
                action: store.grantReceive
            )
            Spacer(minLength: 6)
            Menu {
                Button("English") { store.language = "en" }
                Button("简体中文") { store.language = "zh" }
                Divider()
                Button(store.gestureForwardingEnabled
                       ? store.text("Multi-finger gestures: On", "多指手势：已开启")
                       : store.text("Multi-finger gestures: Off", "多指手势：已关闭")) {
                    store.gestureForwardingEnabled.toggle()
                }
                Divider()
                Button(store.text("Disconnect", "断开连接")) { store.disconnect() }
                Button(store.text("Copy diagnostics", "复制诊断信息")) { store.copyDiagnostics() }
                Button(store.text("Forget paired Macs", "清除配对记录")) { store.forgetPairing() }
                Divider()
                Button(store.text("Quit KeyBridge", "退出键桥")) { store.quit() }
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 22)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    private func permissionPill(label: String, granted: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 10.5))
                Text(label)
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(granted ? Color.green : Color.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(
                granted ? Color.green.opacity(0.1) : Color.primary.opacity(0.045),
                in: Capsule()
            )
            .overlay(
                Capsule().stroke(granted ? Color.green.opacity(0.22) : surfaceStroke, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }

    private var pairingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(store.text("Compare code on both Macs", "核对两台 Mac 上的配对码"))
                .font(.system(size: 12, weight: .semibold))
            Text(store.pairingCode)
                .font(.system(size: 26, weight: .semibold, design: .monospaced))
                .tracking(4)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 2)
            if store.identityChanged {
                Text(store.text(
                    "The other Mac's identity changed. Confirm the new code carefully.",
                    "对方设备身份已变化，请重新核对配对码。"
                ))
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button(store.text("Disconnect", "断开")) {
                    store.disconnect()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Spacer()
                Button(store.localPairApproved
                       ? store.text("Waiting for peer", "等待对方确认")
                       : store.text("Allow pairing", "允许配对")) {
                    store.approvePairing()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(store.localPairApproved)
            }
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.accentColor.opacity(0.25), lineWidth: 0.5))
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(surfaceStroke)
            .frame(height: 0.5)
            .padding(.leading, 10)
    }
}
