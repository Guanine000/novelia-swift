import SwiftUI
import OSLog
import UIKit
import UniformTypeIdentifiers

/// 收敛关于信息、更新开关、开源许可与诊断日志，采用统一纸面卡片风格。
struct AboutAndDiagnosticsView: View {
    @AppStorage(NoveliaUpdateStore.enabledKey) private var checksUpdates = true
    @AppStorage(SettingsKey.networkECHEnabled) private var echEnabled = false
    @AppStorage(ReaderDebugOptions.showsTOCDiagnosticsKey) private var showsTOCDiagnostics = false
    @AppStorage(SettingsKey.readerEPUBReadium) private var epubUsesReadium = false
    private let policy = ReaderEnginePolicy.current
    private var paginationEngine: ReaderEnginePolicy.Engine {
        policy.engine(for: .epub, paged: true, prefersReadium: epubUsesReadium)
    }
    @EnvironmentObject private var settingsDeps: SettingsDependencies
    @EnvironmentObject private var webDAVSync: WebDAVSyncStore
    @State private var isExportingLogs = false
    @State private var isShowingLogShare = false
    @State private var logFileURL: URL?
    @State private var logExportError: String?

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "未知"
    }

    private var minimumOSText: String {
        // 固定展示真实最低支持版本，避免侧载重签名工具改写 Info.plist 的 MinimumOSVersion 后误显示为 iOS 10.0+。
        "iOS 15+"
    }

    private var paginationEngineText: String {
        "当前分页引擎：" + (paginationEngine == .native ? "原生分页" : "Readium")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: NoveliaStyle.radiusMedium, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [NoveliaStyle.brandGreen, NoveliaStyle.brandGreen.opacity(0.72)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                        Image(systemName: "books.vertical.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Novelia")
                            .font(.system(size: 18, weight: .bold, design: .rounded))
                            .foregroundStyle(NoveliaStyle.ink)
                        HStack(spacing: 8) {
                            Text("版本 \(appVersion)")
                                .font(.system(size: 12, weight: .medium, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(NoveliaStyle.muted)
                            Text(minimumOSText)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundStyle(NoveliaStyle.brandGreen)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(NoveliaStyle.brandGreen.opacity(0.12), in: Capsule())
                        }
                        Text(paginationEngineText)
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(NoveliaStyle.muted)
                    }
                    Spacer()
                }
                .padding(16)
                .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)

                MeCardSection(title: "更新与许可") {
                    MeToggleRow(
                        title: "启动时检查更新",
                        systemImage: "sparkles.rectangle.stack",
                        iconTint: NoveliaStyle.brandGreen,
                        isOn: $checksUpdates
                    )

                    MeRowDivider()

                    NavigationLink {
                        ThirdPartyLicensesView()
                    } label: {
                        MeNavigationRow(
                            title: "开源许可",
                            subtitle: "GPL-3.0 与第三方组件声明",
                            systemImage: "doc.plaintext",
                            iconTint: Color.teal
                        )
                    }
                    .buttonStyle(.plain)
                }

                MeCardSection(title: "诊断与日志") {
                    MeToggleRow(
                        title: "显示目录诊断信息",
                        subtitle: "在目录中显示书籍结构解析说明、章节 spine 编号与诊断提示。排查排版问题时打开，平时保持关闭。",
                        systemImage: "stethoscope",
                        iconTint: Color.orange,
                        isOn: $showsTOCDiagnostics
                    )

                    MeRowDivider()

                    Button {
                        exportLogs()
                    } label: {
                        MeNavigationRow(
                            title: isExportingLogs ? "正在准备日志…" : "导出应用日志",
                            systemImage: isExportingLogs ? "hourglass" : "square.and.arrow.up",
                            iconTint: NoveliaStyle.brandGreen,
                            showsChevron: false
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isExportingLogs)
                }

                MeSectionFooter(text: "导出最近 7 天的应用诊断日志。只保留错误码、耗时和计数等排查信息，不包含账号、文件路径和书籍正文。")
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 28)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .navigationTitle("关于、许可与诊断")
        .navigationBarTitleDisplayMode(.inline)
        .compatSheet(isPresented: $isShowingLogShare) {
            if let logFileURL {
                LogActivitySheet(activityItems: [logFileURL])
            }
        }
        .alert("无法导出日志", isPresented: Binding(
            get: { logExportError != nil },
            set: { if !$0 { logExportError = nil } }
        )) {
            Button("好", role: .cancel) { logExportError = nil }
        } message: {
            Text(logExportError ?? "")
        }
    }

    private func exportLogs() {
        guard !isExportingLogs else { return }
        isExportingLogs = true
        let readerEngine = policy.paginationDiagnostic(prefersReadium: epubUsesReadium)
        let aiConfig = settingsDeps.readingAI.configuration
        let summary = ApplicationLogExporter.EnvironmentSummary(
            readerEngine: readerEngine,
            webDAVEnabled: webDAVSync.isEnabled,
            echEnabled: echEnabled,
            aiEnabled: aiConfig.isEnabled,
            aiFormat: aiConfig.requestFormat.rawValue
        )
        Task {
            do {
                let url = try await Task.detached(priority: .userInitiated) {
                    try ApplicationLogExporter.makeFile(summary: summary)
                }.value
                logFileURL = url
                isShowingLogShare = true
            } catch {
                logExportError = error.localizedDescription
            }
            isExportingLogs = false
        }
    }
}

private enum ApplicationLogExporter {
    struct EnvironmentSummary: Sendable {
        let readerEngine: String
        let webDAVEnabled: Bool
        let echEnabled: Bool
        let aiEnabled: Bool
        let aiFormat: String
    }

    static func makeFile(summary: EnvironmentSummary) throws -> URL {
        let startDate = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? .distantPast
        let now = Date()
        let journal = DiagnosticJournal.shared
        let persistedEntries = journal.entries(since: startDate)
        let logEntries: [OSLogEntryLog]
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let entries = try store.getEntries(at: store.position(date: startDate))
            logEntries = entries.compactMap { $0 as? OSLogEntryLog }.filter { $0.subsystem == ShareableLogPolicy.subsystem }
        } catch {
            logEntries = []
        }
        let systemEvents = logEntries.compactMap { entry -> DiagnosticJournalEntry? in
            guard let message = ShareableLogPolicy.message(
                subsystem: entry.subsystem, category: entry.category, text: entry.composedMessage
            ) else { return nil }
            return DiagnosticJournalEntry(date: entry.date, launch: journal.launch, level: levelName(entry.level),
                                          category: entry.category, message: message)
        }
        let mergedEntries = DiagnosticJournal.supplement(
            persisted: persistedEntries, currentSystemEvents: systemEvents, launch: journal.launch
        )
        var launchSections: [(label: String, lines: [ShareableLogLine])] = []
        for entry in mergedEntries {
            let line = ShareableLogLine(secondsAgo: max(0, Int(now.timeIntervalSince(entry.date))),
                                        level: entry.level, category: entry.category, message: entry.message)
            let label = "Launch \(entry.launch) (\(entry.launch == journal.launch ? "current" : "previous"))"
            if launchSections.last?.label == label {
                launchSections[launchSections.count - 1].lines.append(line)
            } else {
                launchSections.append((label: label, lines: [line]))
            }
        }
        // 按分类分配有界预算后，再按启动批次分段并合并连续重复记录。
        let bounded = boundedSections(launchSections, maxLines: 10_000, reservedPerCategory: 100)
        let messages = ShareableLogAggregator.collapseByLaunch(bounded)
        let txtDiagnosticCount = mergedEntries.filter { $0.category == "txt" }.count
        let downloadEvents = mergedEntries.filter { $0.category == "novel-download" }
        let downloadErrors = downloadEvents.filter { $0.level == "error" || $0.level == "fault" }.count
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "未知"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "未知"
        var lines = [
            "Novelia iOS 应用诊断日志（隐私过滤版）",
            "版本：\(version) (\(build))",
            "系统：\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)（\(UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone")）",
            "配置摘要：分页引擎=\(summary.readerEngine)，ECH=\(summary.echEnabled ? "开启" : "关闭")，WebDAV=\(summary.webDAVEnabled ? "开启" : "关闭")，AI=\(summary.aiEnabled ? "开启(\(summary.aiFormat))" : "关闭")",
            "范围：最近 7 天；保留本次与以前启动的 App 诊断文件，并补充本次启动的系统日志；按启动批次分段，连续重复事件合并为一行并标注 (×次数)",
            "持久化诊断记录：\(persistedEntries.count)",
            "本次启动读取的应用事件：\(logEntries.count)；通过隐私过滤：\(systemEvents.count)；有界折叠后行数：\(messages.count)",
            "省略未经审查的应用事件：\(logEntries.count - systemEvents.count)",
            "不包含系统／框架日志；仅导出已审查的诊断格式，时间为距导出时的秒数。",
            "已读取的 TXT 导入 / 解码 / 分章事件数：\(txtDiagnosticCount)",
            "整本下载诊断事件：\(downloadEvents.count)，错误：\(downloadErrors)",
            ""
        ]
        lines.append(contentsOf: messages.isEmpty ? ["没有符合隐私过滤规则的应用诊断事件。"] : messages)

        let filename = "Novelia-shareable-logs.txt"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// 每个分类先保留最近的保底名额，剩余名额按全局新鲜度补齐，避免单一高频分类独占导出预算。
    private static func boundedSections(
        _ sections: [(label: String, lines: [ShareableLogLine])],
        maxLines: Int,
        reservedPerCategory: Int
    ) -> [(label: String, lines: [ShareableLogLine])] {
        let categories = sections.flatMap { $0.lines.map(\.category) }
        guard categories.count > maxLines else { return sections }
        let selected = ShareableLogBudget.selectedIndices(
            categories: categories, maxLines: maxLines, reservedPerCategory: reservedPerCategory
        )
        var flatIndex = 0
        return sections.compactMap { section in
            let lines = section.lines.compactMap { line -> ShareableLogLine? in
                defer { flatIndex += 1 }
                return selected.contains(flatIndex) ? line : nil
            }
            return lines.isEmpty ? nil : (label: section.label, lines: lines)
        }
    }

    private static func levelName(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: "debug"
        case .info: "info"
        case .notice: "notice"
        case .error: "error"
        case .fault: "fault"
        default: "undefined"
        }
    }
}

private struct LogActivitySheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct ThirdPartyLicensesView: View {
    /// GPL-3.0 第 5(a) 条要求的修改日期。scripts/build_local_release.py 要求它等于
    /// 发布提交的日期，因此每次发布构建时都需更新。
    static let modifiedDate = "2027-01-01"
    /// iOS 15 目标不链接 YueduCoreText，开源许可页不将其列为本二进制的组件。
    private var packages: [(name: String, version: String, license: String, file: String)] {
        let all: [(name: String, version: String, license: String, file: String)] = [
            ("SwiftSoup", "2.13.7", "MIT", "SwiftSoup-LICENSE.txt"),
            ("YueduCoreText", "0.55.3（本地兼容修改版）", "MPL-2.0", "YueduCoreText-LICENSE.txt"),
            ("ZIPFoundation", "3.0.1", "MIT", "ZIPFoundation-LICENSE.txt"),
            ("Readium swift-toolkit", "3.11.0", "BSD-3-Clause", "swift-toolkit-LICENSE.txt"),
            ("CryptoSwift", "1.10.0", "CryptoSwift License", "CryptoSwift-LICENSE.txt"),
            ("DifferenceKit", "1.3.0", "Apache-2.0", "DifferenceKit-LICENSE.txt"),
            ("Fuzi", "4.0.1", "MIT", "Fuzi-LICENSE.txt"),
            ("GCDWebServer", "4.0.1", "BSD-3-Clause", "GCDWebServer-LICENSE.txt"),
            ("SQLite.swift", "0.16.0", "MIT", "SQLite.swift-LICENSE.txt"),
            ("Zip", "2.1.2", "MIT", "Zip-LICENSE.txt"),
            ("Argon2", "20190702", "CC0-1.0", "Argon2-LICENSE.txt"),
            ("libmobi", "0.12", "LGPL-3.0-or-later", "libmobi-LICENSE.txt"),
            ("OpenCC 繁体词组表（派生）", "ver.1.4.2", "Apache-2.0", "OpenCC-LICENSE.txt")
        ]
        #if NOVELIA_READIUM_ONLY
        return all.filter { $0.name != "YueduCoreText" }
        #else
        return all
        #endif
    }
    /// 随 Readium 资源包一起分发的字体和脚本。
    private let readiumAssets: [(name: String, file: String)] = [
        ("ReadiumCSS 字体 AccessibleDfA（SIL OFL 1.1）", "ReadiumCSS-AccessibleDfA-LICENSE.txt"),
        ("ReadiumCSS 字体 iA Writer Duospace（SIL OFL 1.1）", "ReadiumCSS-iAWriterDuospace-LICENSE.txt"),
        ("OpenDyslexic 字体（Bitstream Vera / CC BY 3.0）", "OpenDyslexic-LICENSE.txt"),
        ("Readium 阅读器脚本中的第三方代码", "Readium-JavaScript-NOTICES.txt")
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                appLicenseCard

                MeSectionFooter(
                    text: "对应源码及第三方许可材料由分发者随本构建提供，或在配套源码说明中注明下载地址。公开项目仓库可能不包含私密测试构建，请按安装包版本和构建号获取配套材料。"
                )

                MeCardSection(title: "第三方依赖（\(packages.count)）") {
                    ForEach(Array(packages.enumerated()), id: \.element.name) { index, package in
                        if index > 0 {
                            licenseRowDivider
                        }
                        NavigationLink {
                            licenseText(package.file, title: package.name)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(package.name)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(NoveliaStyle.ink)
                                    Text("v\(package.version)")
                                        .font(.system(size: 12, weight: .regular, design: .monospaced))
                                        .foregroundStyle(NoveliaStyle.muted)
                                }
                                Spacer(minLength: 8)
                                Text(package.license)
                                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                                    .foregroundStyle(NoveliaStyle.brandGreen)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(NoveliaStyle.brandGreen.opacity(0.11), in: Capsule())
                                    .lineLimit(1)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(NoveliaStyle.muted.opacity(0.45))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                #if NOVELIA_READIUM_ONLY
                MeSectionFooter(text: "本应用使用的第三方软件、数据及其原始许可文本。此 iOS 15 版本使用 Readium 分页，不包含 YueduCoreText。简繁词表为 OpenCC 词典的修改版本。")
                #else
                MeSectionFooter(text: "本应用使用的第三方软件、数据及其原始许可文本。YueduCoreText 为基于上游 0.55.3 的本地兼容修改版（修改后的 MPL-2.0 源码位于配套源码包的 Vendor/YueduCoreText/），其 NOTICE 包含 Unicode License v3；简繁词表为 OpenCC 词典的修改版本。")
                #endif

                MeCardSection(title: "附加声明") {
                    NavigationLink {
                        licenseText("ECH-native.txt", title: "NoveliaECH 许可")
                    } label: {
                        MeNavigationRow(
                            title: "NoveliaECH 原生传输库许可",
                            subtitle: "移植自 Novelia 安卓版（nobYoQ/novelia）的 native/ech · GPL-3.0-only",
                            systemImage: "network.badge.shield.half.filled",
                            iconTint: Color.teal
                        )
                    }
                    .buttonStyle(.plain)

                    MeRowDivider()

                    Link(destination: URL(string: "https://github.com/nobYoQ/novelia/tree/fa93eef2508cfc9830db76842c8db82af6908e68/native/ech")!) {
                        externalLinkRow(
                            title: "查看安卓 ECH 源码（fa93eef）",
                            systemImage: "arrow.up.forward.app",
                            iconTint: Color.indigo
                        )
                    }
                    .buttonStyle(.plain)

                    MeRowDivider()

                    NavigationLink {
                        licenseText("Zip-MiniZip-NOTICE.txt", title: "MiniZip / Info-ZIP")
                    } label: {
                        MeNavigationRow(
                            title: "Zip 内嵌 MiniZip / Info-ZIP 许可",
                            systemImage: "doc.zipper",
                            iconTint: Color.orange
                        )
                    }
                    .buttonStyle(.plain)

                    #if !NOVELIA_READIUM_ONLY
                    MeRowDivider()

                    NavigationLink {
                        licenseText("YueduCoreText-NOTICE.txt", title: "附加声明")
                    } label: {
                        MeNavigationRow(
                            title: "YueduCoreText NOTICE / Unicode License v3",
                            systemImage: "text.book.closed",
                            iconTint: NoveliaStyle.brandGreen
                        )
                    }
                    .buttonStyle(.plain)

                    MeRowDivider()

                    Link(destination: URL(string: "https://github.com/CHANG-JUI-LIN/YueduCoreText/tree/48b8e660e413ca83f8c89157899ef11c7882b2c4")!) {
                        externalLinkRow(
                            title: "YueduCoreText 0.55.3 上游基线源码",
                            systemImage: "chevron.left.forwardslash.chevron.right",
                            iconTint: Color.blue
                        )
                    }
                    .buttonStyle(.plain)
                    #endif

                    MeRowDivider()

                    VStack(alignment: .leading, spacing: 6) {
                        Text("CryptoSwift 许可要求的致谢")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(NoveliaStyle.muted)
                        Text("This product includes software developed by the \"Marcin Krzyzanowski\" (http://krzyzanowskim.com/).")
                            .font(.system(size: 12.5, design: .monospaced))
                            .foregroundStyle(NoveliaStyle.ink.opacity(0.85))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(NoveliaStyle.paper.opacity(0.7), in: RoundedRectangle(cornerRadius: NoveliaStyle.radiusSmall, style: .continuous))
                    }
                    .padding(14)
                }

                MeCardSection(title: "Readium 随附字体与脚本") {
                    ForEach(Array(readiumAssets.enumerated()), id: \.element.file) { index, asset in
                        if index > 0 {
                            licenseRowDivider
                        }
                        NavigationLink {
                            licenseText(asset.file, title: asset.name)
                        } label: {
                            HStack(spacing: 12) {
                                Text(asset.name)
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundStyle(NoveliaStyle.ink)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(NoveliaStyle.muted.opacity(0.45))
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .navigationTitle("开源许可")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var appLicenseCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    MeIconBadge(systemImage: "checkmark.seal.fill", tint: NoveliaStyle.brandGreen)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("GNU GPL-3.0-only")
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .foregroundStyle(NoveliaStyle.ink)
                        Text("修改版本日期：\(Self.modifiedDate)")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(NoveliaStyle.muted)
                    }
                    Spacer()
                }

                Text("本项目自有源代码和项目文档采用 GNU GPL-3.0-only。该许可允许用户复制、修改和再分发；本软件不提供任何担保。")
                    .font(.system(size: 13.5))
                    .foregroundStyle(NoveliaStyle.ink)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

                Text("本项目是参考 GPL-3.0-only 安卓客户端 nobYoQ/novelia 制作的 Swift iOS 移植版本，包含 iOS 平台实现及后续修改。上游版权声明：Copyright (C) 2026 Novelia Android contributors. 本 iOS 移植及新增部分：Copyright (C) 2026 Novelia iOS contributors。修改版本日期：\(Self.modifiedDate)。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(NoveliaStyle.muted)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)

            Rectangle()
                .fill(NoveliaStyle.hairline)
                .frame(height: 0.75)

            NavigationLink {
                licenseText("GPL-3.0-only.txt", title: "GNU GPL-3.0-only")
            } label: {
                MeNavigationRow(
                    title: "GNU GPL-3.0-only 完整文本",
                    systemImage: "doc.text",
                    iconTint: NoveliaStyle.brandGreen
                )
            }
            .buttonStyle(.plain)

            MeRowDivider()

            Link(destination: URL(string: "https://github.com/Guanine000/novelia-swift")!) {
                externalLinkRow(
                    title: "查看公开项目仓库",
                    systemImage: "safari",
                    iconTint: Color.blue
                )
            }
            .buttonStyle(.plain)
        }
        .noveliaCard(cornerRadius: NoveliaStyle.radiusLarge)
    }

    private var licenseRowDivider: some View {
        Rectangle()
            .fill(NoveliaStyle.hairline)
            .frame(height: 0.75)
            .padding(.leading, 14)
    }

    private func externalLinkRow(title: String, systemImage: String, iconTint: Color) -> some View {
        HStack(spacing: 12) {
            MeIconBadge(systemImage: systemImage, tint: iconTint)
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(NoveliaStyle.ink)
            Spacer(minLength: 8)
            Image(systemName: "arrow.up.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NoveliaStyle.muted.opacity(0.6))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private func licenseText(_ file: String, title: String) -> some View {
        let url = Bundle.main.url(forResource: file, withExtension: nil, subdirectory: "ThirdPartyLicenses")
        let content = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        return LicenseTextView(text: content ?? "许可文件未找到：\(file)")
            .background(NoveliaStyle.paper.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// 使用可滚动的文本视图渲染长许可证文档，避免单个 SwiftUI Text 过大。
private struct LicenseTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.alwaysBounceVertical = true
        view.backgroundColor = UIColor(NoveliaStyle.paper)
        view.textColor = UIColor(NoveliaStyle.ink)
        view.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(
            for: .monospacedSystemFont(ofSize: 13, weight: .regular)
        )
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 24, right: 16)
        view.textContainer.lineFragmentPadding = 0
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        view.backgroundColor = UIColor(NoveliaStyle.paper)
        view.textColor = UIColor(NoveliaStyle.ink)
        if view.text != text {
            view.text = text
            view.setContentOffset(.zero, animated: false)
        }
    }
}
