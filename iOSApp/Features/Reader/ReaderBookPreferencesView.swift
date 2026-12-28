import SwiftUI

/// 本书文字转换与替换入口；不控制阅读样式的作用范围。
struct ReaderBookPreferencesView: View {
    @EnvironmentObject private var settings: ReaderSettings
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.appPaperStyle) private var appPaperStyleRaw = AppPaperStyle.gray.rawValue
    @AppStorage(SettingsKey.appDarkOLED) private var appDarkOLED = false
    @State private var draft = ReadingTextProjection()
    @State private var source = ""
    @State private var replacement = ""
    private enum RuleField: Hashable { case source, replacement }
    @FocusState private var editingRule: RuleField?

    private var canAddRule: Bool {
        !source.isEmpty && source.utf16.count <= 120 && replacement.utf16.count <= 120 && draft.replacements.count < 1000
    }

    var body: some View {
        CompatNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    MeCardSection(title: "效果预览") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(draft.apply(source.isEmpty ? "这是本书的文字预览，閱讀偏好只影响显示。" : source))
                                .font(.system(size: 16, design: .serif))
                                .lineSpacing(5)
                                .foregroundStyle(NoveliaStyle.ink)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(14)
                        .background(NoveliaStyle.paper.opacity(0.65), in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium, style: .continuous))
                        .padding(12)
                    }

                    MeCardSection(title: "文字显示") {
                        HStack(spacing: 12) {
                            MeIconBadge(systemImage: "character.book.closed", tint: .blue)
                            Text("简繁转换")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(NoveliaStyle.ink)
                            Spacer(minLength: 8)
                            Menu {
                                Picker("简繁转换", selection: $draft.chinese) {
                                    ForEach(ReadingTextProjection.Chinese.allCases) { Text($0.title).tag($0) }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(draft.chinese.title)
                                        .font(.system(size: 13, weight: draft.chinese == .original ? .medium : .semibold))
                                        .foregroundStyle(draft.chinese == .original ? NoveliaStyle.ink : NoveliaStyle.brandGreen)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(draft.chinese == .original ? NoveliaStyle.muted.opacity(0.75) : NoveliaStyle.brandGreen.opacity(0.85))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    draft.chinese == .original ? Color.primary.opacity(0.05) : NoveliaStyle.brandGreen.opacity(0.12),
                                    in: Capsule()
                                )
                            }
                            .accessibilityLabel("简繁转换，\(draft.chinese.title)")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)

                        MeRowDivider()

                        ReaderSettingToggleRow(
                            title: "启用本书文字替换",
                            systemImage: "arrow.left.arrow.right",
                            iconTint: NoveliaStyle.brandGreen,
                            isOn: $draft.enabled
                        )
                    }

                    MeCardSection(title: "添加替换规则") {
                        VStack(spacing: 10) {
                            TextField("原词，例如人名", text: $source)
                                .focused($editingRule, equals: .source)
                                .submitLabel(.next)
                                .onSubmit { editingRule = .replacement }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall, style: .continuous))

                            TextField("替换为（可留空）", text: $replacement)
                                .focused($editingRule, equals: .replacement)
                                .submitLabel(.done)
                                .onSubmit { editingRule = nil }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall, style: .continuous))

                            Button {
                                NoveliaHaptics.light()
                                draft.replacements[source] = replacement
                                source = ""
                                replacement = ""
                                editingRule = nil
                            } label: {
                                Text("添加或更新")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(canAddRule ? .white : NoveliaStyle.muted)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(
                                        canAddRule ? NoveliaStyle.brandGreen : Color.primary.opacity(0.06),
                                        in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(!canAddRule)
                        }
                        .padding(14)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        MeCardSection(title: "本书规则") {
                            let keys = draft.replacements.keys.sorted()
                            if keys.isEmpty {
                                HStack(spacing: 10) {
                                    Image(systemName: "text.badge.plus")
                                        .font(.system(size: 15))
                                        .foregroundStyle(NoveliaStyle.muted)
                                    Text("尚未添加替换规则")
                                        .font(.system(size: 14))
                                        .foregroundStyle(NoveliaStyle.muted)
                                    Spacer()
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 16)
                            } else {
                                ForEach(Array(keys.enumerated()), id: \.element) { index, key in
                                    if index > 0 {
                                        Rectangle()
                                            .fill(NoveliaStyle.hairline)
                                            .frame(height: 0.75)
                                            .padding(.leading, 14)
                                    }
                                    let value = draft.replacements[key] ?? ""
                                    HStack(spacing: 8) {
                                        HStack(spacing: 8) {
                                            Text(key)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundStyle(NoveliaStyle.ink)
                                            Image(systemName: "arrow.right")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(NoveliaStyle.muted)
                                            if value.isEmpty {
                                                Text("（删除）")
                                                    .font(.system(size: 13))
                                                    .foregroundStyle(NoveliaStyle.muted)
                                            } else {
                                                Text(value)
                                                    .font(.system(size: 14))
                                                    .foregroundStyle(NoveliaStyle.brandGreen)
                                            }
                                            Spacer(minLength: 4)
                                        }
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            source = key
                                            replacement = value
                                            editingRule = .replacement
                                        }

                                        Button(role: .destructive) {
                                            NoveliaHaptics.light()
                                            draft.replacements[key] = nil
                                        } label: {
                                            Image(systemName: "trash")
                                                .font(.system(size: 13))
                                                .foregroundStyle(NoveliaStyle.danger)
                                                .frame(width: 30, height: 30)
                                                .background(NoveliaStyle.danger.opacity(0.10), in: Circle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("删除规则 \(key)")
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                }
                            }
                        }
                        MeSectionFooter(text: "先简繁转换（并同步修正本书字形语言），再按最长词优先替换一次；不改原文件。应用时重新排版。")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 28)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .background(NoveliaStyle.paper.ignoresSafeArea())
            .compatNavigationBarPaperBackground(NoveliaStyle.paper)
            .compatScrollDismissesKeyboardInteractively()
            .navigationTitle("本书文字处理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .compatTopBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .compatTopBarTrailing) {
                    Button("应用") { settings.setProjection(draft); dismiss() }
                        .font(.body.weight(.semibold))
                }
            }
            .onAppear { draft = settings.projection }
        }
        .id("\(appPaperStyleRaw)-\(appDarkOLED)")
        .preferredColorScheme(settings.appearance.preferredColorScheme)
        .compatPresentationBackground(NoveliaStyle.paper)
    }
}

/// 样式作用范围属于阅读设置，文字规则始终与本书绑定。
struct ReaderBookStyleScopeSection: View {
    @EnvironmentObject private var settings: ReaderSettings
    var onChange: () -> Void = {}
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MeCardSection(title: "样式作用范围") {
                ReaderSettingToggleRow(
                    title: "本书使用独立样式",
                    systemImage: "slider.horizontal.below.rectangle",
                    iconTint: NoveliaStyle.brandGreen,
                    isOn: Binding(get: { settings.usesBookPreferences }, set: {
                        settings.setBookPreferencesEnabled($0)
                        onChange()
                    })
                )
            }
            MeSectionFooter(text: "开启后，字号、主题和排版只用于本书；关闭后继承全局设置。背景资源沿用全局。本书文字处理规则独立保存，不受此开关影响。")
        }
    }
}

struct ReaderSearchRangeKey: EnvironmentKey { static let defaultValue: Range<Int>? = nil }
extension EnvironmentValues {
    var readerSearchRange: Range<Int>? { get { self[ReaderSearchRangeKey.self] } set { self[ReaderSearchRangeKey.self] = newValue } }
}
struct ReaderScrollFrames: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue(), uniquingKeysWith: { _, new in new }) }
    static func visible(_ frames: [String: CGRect]) -> String? {
        frames.filter { $0.value.maxY > 100 }.min { $0.value.minY < $1.value.minY }?.key
    }
}
struct ScrollReadingReturnPoint: Equatable { let chapter: Int; let anchor: String? }
