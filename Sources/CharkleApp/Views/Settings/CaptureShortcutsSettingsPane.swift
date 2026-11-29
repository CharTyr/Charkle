import KeyboardShortcuts
import SwiftUI

/// Tab 5: 采集与快捷键 (Capture & Shortcuts) — macOS Screen Recording permission guidance,
/// live recordable global shortcuts via `KeyboardShortcuts.Recorder`, and crisp in-app shortcut tables.
public struct CaptureShortcutsSettingsPane: View {
    @Environment(\.colorScheme) private var colorScheme

    public let coordinator: AppCoordinatorStore
    public let onSyncHotkeysEnabled: (Bool) -> Void

    @State private var hasScreenCapturePermission: Bool = ScreenCapturePermissionChecker.hasScreenRecordingAccess()

    public init(
        coordinator: AppCoordinatorStore,
        onSyncHotkeysEnabled: @escaping (Bool) -> Void
    ) {
        self.coordinator = coordinator
        self.onSyncHotkeysEnabled = onSyncHotkeysEnabled
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsSection("权限与全局采集") {
                SettingsRow(
                    title: "屏幕录制权限",
                    subtitle: hasScreenCapturePermission ? "已授权" : "未授权，区域截图需要此权限",
                    subtitleColor: hasScreenCapturePermission
                        ? CharkleTheme.positive(for: colorScheme)
                        : CharkleTheme.warning(for: colorScheme)
                ) {
                    HStack(spacing: 8) {
                        Button("重新检测") {
                            hasScreenCapturePermission = ScreenCapturePermissionChecker.hasScreenRecordingAccess()
                            coordinator.showToast(
                                hasScreenCapturePermission ? "屏幕录制权限已授权" : "未检测到屏幕录制权限",
                                icon: hasScreenCapturePermission ? "checkmark.shield.fill" : "exclamationmark.triangle.fill",
                                tone: hasScreenCapturePermission ? .success : .warning
                            )
                        }
                        .buttonStyle(.charkle(.standard, size: .sm))
                        .fixedSize()

                        if !hasScreenCapturePermission {
                            Button("打开系统设置") {
                                _ = ScreenCapturePermissionChecker.requestAccessPromptIfNeeded()
                                ScreenCapturePermissionChecker.openSystemSettings()
                            }
                            .buttonStyle(.charkle(.accent, size: .sm))
                            .fixedSize()
                        } else {
                            Button("系统设置") {
                                ScreenCapturePermissionChecker.openSystemSettings()
                            }
                            .buttonStyle(.charkle(.standard, size: .sm))
                            .fixedSize()
                        }
                    }
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "启用全局快捷键"
                ) {
                    Toggle("", isOn: Binding(
                        get: { coordinator.globalHotkeysEnabled },
                        set: { newVal in
                            guard coordinator.globalHotkeysEnabled != newVal else { return }
                            coordinator.globalHotkeysEnabled = newVal
                            onSyncHotkeysEnabled(newVal)
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
            }

            SettingsSection("全局快捷键") {
                recorderRow(title: "区域截图", name: .captureArea)
                SettingsCardDivider()
                recorderRow(title: "收藏剪贴板", name: .collectClipboard)
                SettingsCardDivider()
                recorderRow(title: "呼出刘海浮窗", name: .toggleNotchShelf)
                SettingsCardDivider()
                SettingsRow(title: "恢复默认快捷键") {
                    Button("恢复默认快捷键") {
                        GlobalHotkeyManager.resetDefaults()
                        onSyncHotkeysEnabled(coordinator.globalHotkeysEnabled)
                        coordinator.showToast("已恢复默认快捷键", icon: "arrow.counterclockwise")
                    }
                    .buttonStyle(.charkle(.standard, size: .sm))
                    .fixedSize()
                }
            }

            SettingsSection("画廊与整理") {
                shortcutRow("快速预览", keys: ["Space"])
                SettingsCardDivider()
                shortcutRow("快速跳转", keys: ["⌘", "J"])
                SettingsCardDivider()
                shortcutRow("新建情绪板", keys: ["⌘", "N"])
                SettingsCardDivider()
                shortcutRow("筛选栏", keys: ["⇧", "⌘", "S"])
                SettingsCardDivider()
                shortcutRow("收起侧边栏", keys: ["⌘", "\\"])
                SettingsCardDivider()
                shortcutRow("检查器", keys: ["⌥", "⌘", "I"])
                SettingsCardDivider()
                shortcutRow("收件箱归档", keys: ["1 – 9"])
                SettingsCardDivider()
                shortcutRow("拷贝 / 剪切 / 粘贴", keys: ["⌘C", "⌘X", "⌘V"])
            }

            SettingsSection("情绪板画布") {
                shortcutRow("旋转 90°", keys: ["R", "⇧R"])
                SettingsCardDivider()
                shortcutRow("水平 / 垂直翻转", keys: ["⇧H", "⇧V"])
                SettingsCardDivider()
                shortcutRow("平移画布", keys: ["中键拖拽"])
                SettingsCardDivider()
                shortcutRow("撤销 / 重做", keys: ["⌘Z", "⇧⌘Z"])
            }
        }
        .onAppear {
            hasScreenCapturePermission = ScreenCapturePermissionChecker.hasScreenRecordingAccess()
        }
    }

    private func recorderRow(
        title: String,
        name: KeyboardShortcuts.Name
    ) -> some View {
        SettingsRow(title: title) {
            KeyboardShortcuts.Recorder(for: name) { _ in
                handleShortcutRecorded(title: title, name: name)
            }
            .fixedSize()
            .opacity(coordinator.globalHotkeysEnabled ? 1.0 : 0.6)
        }
    }

    private func handleShortcutRecorded(title: String, name: KeyboardShortcuts.Name) {
        onSyncHotkeysEnabled(coordinator.globalHotkeysEnabled)
        let current = GlobalHotkeyManager.displayString(for: name, fallback: "")
        if current.isEmpty {
            coordinator.showToast("已清除「\(title)」快捷键", icon: "keyboard")
        } else {
            coordinator.showToast("已更新「\(title)」：\(current)", icon: "keyboard", tone: .success)
        }
    }

    private func shortcutRow(_ description: String, keys: [String]) -> some View {
        HStack(spacing: 12) {
            Text(description)
                .font(CharkleTheme.text(.body))
                .foregroundStyle(.primary)
            Spacer(minLength: 10)
            HStack(spacing: 4) {
                ForEach(Array(keys.enumerated()), id: \.offset) { _, keycap in
                    Text(keycap)
                        .font(CharkleTheme.text(.caption, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(CharkleTheme.secondaryInk(for: colorScheme))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .frame(minWidth: 22)
                        .background(
                            CharkleTheme.surfaceSubtle(for: colorScheme),
                            in: RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: CharkleTheme.Radius.sm, style: .continuous)
                                .strokeBorder(
                                    CharkleTheme.hairline(for: colorScheme),
                                    lineWidth: CharkleTheme.hairlineWidth
                                )
                        )
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
