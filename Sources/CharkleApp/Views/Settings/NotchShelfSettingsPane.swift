import CharkleCore
import SwiftUI

/// Tab 4: 刘海浮窗 (Notch Shelf) — Dedicated control surface for Charkle's signature top-edge inspiration drop shelf
/// and Ultra-Low-Resource Minimal Capture Mode.
public struct NotchShelfSettingsPane: View {
    public let coordinator: AppCoordinatorStore
    public let onToggleNotchPreview: () -> Void
    public let onSyncDefaultNotchTarget: (NotchTargetMode) -> Void
    public let onEnterMinimalCaptureMode: () -> Void

    public init(
        coordinator: AppCoordinatorStore,
        onToggleNotchPreview: @escaping () -> Void,
        onSyncDefaultNotchTarget: @escaping (NotchTargetMode) -> Void = { _ in },
        onEnterMinimalCaptureMode: @escaping () -> Void = {}
    ) {
        self.coordinator = coordinator
        self.onToggleNotchPreview = onToggleNotchPreview
        self.onSyncDefaultNotchTarget = onSyncDefaultNotchTarget
        self.onEnterMinimalCaptureMode = onEnterMinimalCaptureMode
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSection("刘海浮窗") {
                SettingsRow(
                    title: "启用刘海浮窗"
                ) {
                    Toggle("", isOn: Binding(
                        get: { coordinator.notchShelfEnabled },
                        set: { newVal in
                            guard coordinator.notchShelfEnabled != newVal else { return }
                            coordinator.notchShelfEnabled = newVal
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "悬停顶部自动展开"
                ) {
                    Toggle("", isOn: Binding(
                        get: { coordinator.notchHoverTriggerEnabled },
                        set: { newVal in
                            guard coordinator.notchHoverTriggerEnabled != newVal else { return }
                            coordinator.notchHoverTriggerEnabled = newVal
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!coordinator.notchShelfEnabled)
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "托盘展开形态"
                ) {
                    Picker("", selection: Binding(
                        get: { coordinator.notchPresentationMode },
                        set: { newMode in
                            guard coordinator.notchPresentationMode != newMode else { return }
                            coordinator.notchPresentationMode = newMode
                        }
                    )) {
                        ForEach(NotchShelfPresentationMode.allCases, id: \.self) { mode in
                            Text(mode.shortLabel).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 264)
                    .disabled(!coordinator.notchShelfEnabled)
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "默认收纳目标"
                ) {
                    Picker("", selection: Binding(
                        get: { coordinator.defaultNotchTargetMode },
                        set: { newMode in
                            guard coordinator.defaultNotchTargetMode != newMode else { return }
                            coordinator.defaultNotchTargetMode = newMode
                            onSyncDefaultNotchTarget(newMode)
                        }
                    )) {
                        Text("收件箱").tag(NotchTargetMode.inbox)
                        Text("文件夹").tag(NotchTargetMode.folder)
                        Text("活跃情绪板").tag(NotchTargetMode.activeMoodboard)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 236)
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "预览刘海浮窗",
                    subtitle: GlobalHotkeyManager.displayString(for: .toggleNotchShelf, fallback: "⌥⇧S")
                ) {
                    Button("立即预览") {
                        onToggleNotchPreview()
                    }
                    .buttonStyle(SettingsPrimaryButtonStyle())
                    .fixedSize()
                }
            }

            SettingsSection("极简采集模式") {
                SettingsRow(
                    title: "进入极简采集模式",
                    subtitle: "关闭主窗口，仅留刘海与菜单栏"
                ) {
                    Button("立即进入") {
                        onEnterMinimalCaptureMode()
                    }
                    .buttonStyle(SettingsSecondaryButtonStyle())
                    .fixedSize()
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "启动时进入极简模式"
                ) {
                    Toggle("", isOn: Binding(
                        get: { coordinator.launchInMinimalCaptureMode },
                        set: { newVal in
                            guard coordinator.launchInMinimalCaptureMode != newVal else { return }
                            coordinator.launchInMinimalCaptureMode = newVal
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "关闭主窗口时进入极简模式"
                ) {
                    Toggle("", isOn: Binding(
                        get: { coordinator.enterMinimalModeOnWindowClose },
                        set: { newVal in
                            guard coordinator.enterMinimalModeOnWindowClose != newVal else { return }
                            coordinator.enterMinimalModeOnWindowClose = newVal
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
            }
        }
    }
}
