import AppKit
import CharkleCore
import SwiftUI

/// Tab 1: 通用 (General) — Accent source strategy, App Icon switcher, default gallery layout preference,
/// and re-runnable onboarding guide.
public struct GeneralSettingsPane: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let coordinator: AppCoordinatorStore
    public let syncAndAI: SyncAndAIStore

    private let appIconManager = CharkleAppIconManager.shared
    @State private var hoveredIconVariant: CharkleAppIconVariant? = nil
    @State private var showFormatPreviewRules: Bool = false

    private var formatOverrideSummary: String {
        let count = coordinator.quickLookPreferences.formatModes.count
        return count == 0 ? "全部跟随全局" : "已自定义 \(count) 项"
    }

    public init(coordinator: AppCoordinatorStore, syncAndAI: SyncAndAIStore) {
        self.coordinator = coordinator
        self.syncAndAI = syncAndAI
    }

    public var body: some View {
        let activeAccent = CharkleTheme.accent(for: colorScheme, source: coordinator.accentSource)
        let accentSoft = CharkleTheme.accentSoft(for: colorScheme, source: coordinator.accentSource)
        let accentBorder = CharkleTheme.accentBorder(for: colorScheme, source: coordinator.accentSource)
        let accentButtonFill = CharkleTheme.accentButtonFill(for: colorScheme, source: coordinator.accentSource)
        let accentButtonInk = CharkleTheme.accentButtonForeground(for: colorScheme, source: coordinator.accentSource)

        VStack(alignment: .leading, spacing: 18) {
            SettingsSection("外观与图标") {
                SettingsRow(
                    title: "强调色来源"
                ) {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(accentSoft)
                                .frame(width: 22, height: 22)
                            Circle()
                                .fill(activeAccent)
                                .frame(width: 12, height: 12)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: CharkleTheme.hairlineWidth)
                                )
                        }
                        .animation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion), value: coordinator.accentSource)

                        CharkleSegmentedControl(
                            selection: Binding(
                                get: { coordinator.accentSource },
                                set: { newSource in
                                    guard coordinator.accentSource != newSource else { return }
                                    coordinator.accentSource = newSource
                                }
                            ),
                            options: CharkleAccentSource.allCases,
                            size: .regular,
                            fullWidth: false,
                            title: { $0.displayTitle }
                        )
                    }
                }

                SettingsCardDivider()

                VStack(alignment: .leading, spacing: 10) {
                    Text("应用图标")
                        .font(CharkleTheme.text(.body, weight: .medium))

                    HStack(spacing: 10) {
                        ForEach(CharkleAppIconVariant.allCases) { variant in
                            let selected = appIconManager.currentVariant == variant
                            let hovered = hoveredIconVariant == variant
                            let tileShape = RoundedRectangle(cornerRadius: CharkleTheme.Radius.settingsInner, style: .continuous)

                            Button {
                                withAnimation(CharkleMotion.accessible(CharkleMotion.settleStrong, reduced: reduceMotion)) {
                                    appIconManager.select(variant)
                                }
                            } label: {
                                HStack(spacing: 11) {
                                    ZStack(alignment: .topTrailing) {
                                        if let img = appIconManager.previewImage(for: variant) {
                                            Image(nsImage: img)
                                                .resizable()
                                                .interpolation(.high)
                                                .aspectRatio(contentMode: .fit)
                                                .frame(width: 44, height: 44)
                                                .clipShape(RoundedRectangle(cornerRadius: CharkleTheme.Radius.popoverInner, style: .continuous))
                                                .shadow(color: Color.black.opacity(0.14), radius: 5, y: 2)
                                        }
                                        if selected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundStyle(accentButtonInk, accentButtonFill)
                                                .offset(x: 4, y: -4)
                                        }
                                    }

                                    Text(variant.title)
                                        .font(CharkleTheme.text(.body, weight: selected ? .semibold : .medium))
                                        .foregroundStyle(.primary)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 9)
                                .background(
                                    selected
                                        ? accentSoft
                                        : (hovered ? SettingsPalette.subtleFill(for: colorScheme) : Color.clear),
                                    in: tileShape
                                )
                                .overlay(
                                    tileShape.strokeBorder(
                                        selected ? accentBorder : Color.clear,
                                        lineWidth: CharkleTheme.hairlineWidth
                                    )
                                )
                                .contentShape(tileShape)
                            }
                            .buttonStyle(CharkleTactileButtonStyle())
                            .onHover { isHovering in
                                if isHovering {
                                    hoveredIconVariant = variant
                                } else if hoveredIconVariant == variant {
                                    hoveredIconVariant = nil
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                SettingsCardDivider()

                SettingsRow(
                    title: "画廊默认排布"
                ) {
                    Picker("", selection: Binding(
                        get: { coordinator.defaultGalleryLayoutMode },
                        set: { newMode in
                            guard coordinator.defaultGalleryLayoutMode != newMode || coordinator.galleryLayoutMode != newMode else { return }
                            coordinator.setDefaultGalleryLayoutMode(newMode)
                        }
                    )) {
                        ForEach(GalleryLayoutMode.allCases, id: \.self) { mode in
                            Text(mode.localizedLabel).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 396)
                }
            }

            SettingsSection("快速预览") {
                SettingsRow(
                    title: "默认预览布局"
                ) {
                    CharkleSegmentedControl(
                        selection: Binding(
                            get: { coordinator.quickLookPreferences.globalMode },
                            set: { newMode in
                                guard coordinator.quickLookPreferences.globalMode != newMode else { return }
                                coordinator.quickLookPreferences.globalMode = newMode
                            }
                        ),
                        options: QuickLookPreviewMode.allCases,
                        size: .regular,
                        fullWidth: false,
                        title: { $0.displayTitle }
                    )
                }

                SettingsCardDivider()

                SettingsRow(
                    title: "打开视频时自动播放",
                    subtitle: "关闭后打开本地视频与视频书签默认暂停在首帧"
                ) {
                    Toggle("", isOn: Binding(
                        get: { coordinator.autoPlayVideo },
                        set: { coordinator.autoPlayVideo = $0 }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                SettingsCardDivider()

                CharkleDisclosureGroup(isExpanded: $showFormatPreviewRules) {
                    VStack(spacing: 0) {
                        ForEach(Array(QuickLookFormatKey.allCases.enumerated()), id: \.element.id) { idx, format in
                            if idx > 0 {
                                SettingsCardDivider()
                            }
                            HStack(spacing: 12) {
                                Text(format.displayTitle)
                                    .font(CharkleTheme.text(.body, weight: .regular))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                CharkleSegmentedControl(
                                    selection: Binding(
                                        get: { coordinator.quickLookPreferences.rule(for: format) },
                                        set: { newRule in
                                            coordinator.quickLookPreferences.setRule(newRule, for: format)
                                        }
                                    ),
                                    options: QuickLookFormatRule.allCases,
                                    size: .compact,
                                    fullWidth: false,
                                    title: { $0.displayTitle }
                                )
                            }
                            .padding(.vertical, 7)
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    HStack(spacing: 8) {
                        Text("按格式自定义预览模式")
                            .font(CharkleTheme.text(.body, weight: .medium))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text(formatOverrideSummary)
                            .font(CharkleTheme.text(.caption))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }

            SettingsSection("引导") {
                SettingsRow(
                    title: "首次使用引导"
                ) {
                    Button("重新查看") {
                        coordinator.closeSettings()
                        coordinator.presentOnboarding()
                    }
                    .buttonStyle(SettingsPrimaryButtonStyle())
                    .fixedSize()
                }
            }
        }
    }
}
