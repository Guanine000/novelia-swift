import SwiftUI
import OSLog
import UIKit
import UniformTypeIdentifiers

/// 未登录时网页收藏与阅读历史的提示。
private struct CloudLoginPrompt: View {
    @EnvironmentObject private var auth: AccountAuthStore
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        CompatUnavailable {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        } actions: {
            Button("登录 Novelia 账号") { auth.isLoginPresented = true }
                .buttonStyle(.borderedProminent)
                .tint(NoveliaStyle.brandGreen)
        }
        .padding(.vertical, 22)
    }
}

/// 网页端阅读历史（发现 → 阅读历史）。
struct CloudReadingHistoryListView: View {
    @EnvironmentObject private var auth: AccountAuthStore
    @EnvironmentObject private var readingHistory: ReadingHistoryStore
    @State private var confirmsClear = false
    @State private var actionError: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if auth.username == nil {
                    CloudLoginPrompt(title: "登录后同步阅读历史", systemImage: "clock.arrow.circlepath",
                                     message: "登录 Novelia 账号后，可继续阅读网页端最近读过的作品。")
                } else if readingHistory.items.isEmpty && readingHistory.isLoading {
                    HStack { Spacer(); ProgressView("正在加载阅读历史…"); Spacer() }
                        .padding(.vertical, 28)
                } else if readingHistory.isPaused {
                    Label("阅读历史上报已暂停。继续记录后，新的阅读才会写入云端。", systemImage: "pause.circle")
                        .font(NoveliaStyle.fontFootnote)
                        .foregroundStyle(NoveliaStyle.muted)
                }
                if readingHistory.items.isEmpty && !readingHistory.isLoading && auth.username != nil {
                    CompatUnavailable {
                        Label("暂无阅读历史", systemImage: "clock")
                    } description: {
                        Text(readingHistory.errorMessage ?? "网页端最近阅读过的作品会显示在这里。")
                    } actions: {
                        Button("重新加载") { Task { await readingHistory.refresh(account: auth.username) } }
                            .buttonStyle(.borderedProminent)
                            .tint(NoveliaStyle.brandGreen)
                    }
                }

                ForEach(readingHistory.items) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        BrowseDetailLink(destination: .novel(item.novel)) {
                            NovelRow(novel: item.novel)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                deleteHistoryItem(item)
                            } label: { Label("删除记录", systemImage: "trash") }
                        }
                        HStack {
                            if let timestamp = item.lastReadAt, timestamp > 0 {
                                Text(Self.relativeDate(timestamp))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(NoveliaStyle.muted)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                deleteHistoryItem(item)
                            } label: {
                                Label("删除", systemImage: "trash")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(NoveliaStyle.muted)
                        }
                        .padding(.horizontal, 12)
                    }
                }

                if let error = readingHistory.errorMessage, !readingHistory.items.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(NoveliaStyle.fontFootnote)
                        .foregroundStyle(NoveliaStyle.warning)
                    Button("重试加载") {
                        Task {
                            if readingHistory.canLoadMore {
                                await readingHistory.loadMore(account: auth.username, retry: true)
                            } else {
                                await readingHistory.refresh(account: auth.username)
                            }
                        }
                    }
                    .tint(NoveliaStyle.brandGreen)
                } else if readingHistory.canLoadMore {
                    if readingHistory.isLoadingMore {
                        HStack { Spacer(); ProgressView("正在加载更多历史…"); Spacer() }
                            .padding(.vertical, 12)
                    }
                    Color.clear
                        .frame(height: 1)
                        .accessibilityHidden(true)
                        .id("history-page-\(readingHistory.items.count)")
                        .task(id: "\(auth.username ?? "")-\(readingHistory.items.count)-\(readingHistory.isLoading)-\(readingHistory.isLoadingMore)") {
                            await readingHistory.loadMore(account: auth.username)
                        }
                } else if !readingHistory.isLoading && !readingHistory.items.isEmpty {
                    Text("已加载全部阅读历史")
                        .font(NoveliaStyle.fontFootnote)
                        .foregroundStyle(NoveliaStyle.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }

                if auth.username != nil {
                    Button("刷新阅读历史") { Task { await readingHistory.refresh(account: auth.username) } }
                        .font(.system(size: 13, weight: .medium))
                        .tint(NoveliaStyle.brandGreen)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
            .padding(20)
        }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .navigationTitle("最近阅读")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .compatTopBarTrailing) {
                if auth.username != nil {
                    Menu {
                        Button(readingHistory.isPaused ? "继续记录" : "暂停记录") {
                            guard let identity = auth.sessionIdentity else { return }
                            Task {
                                guard auth.sessionIdentity == identity else { return }
                                do { try await readingHistory.setPaused(!readingHistory.isPaused, account: identity.account) }
                                catch { if auth.sessionIdentity == identity { actionError = error.localizedDescription } }
                            }
                        }
                        Button("清空历史", role: .destructive) { confirmsClear = true }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("阅读历史操作")
                }
            }
        }
        .alert("清空云端阅读历史？", isPresented: $confirmsClear) {
            Button("清空", role: .destructive) {
                guard let identity = auth.sessionIdentity else { return }
                Task {
                    guard auth.sessionIdentity == identity else { return }
                    do { try await readingHistory.clear(account: identity.account) }
                    catch { if auth.sessionIdentity == identity { actionError = error.localizedDescription } }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这会删除账号在网页端的全部网络小说阅读历史。")
        }
        .alert("操作未完成", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("好", role: .cancel) { actionError = nil }
        } message: { Text(actionError ?? "") }
        .onValueChange(of: auth.sessionIdentity) { _, _ in
            confirmsClear = false
            actionError = nil
        }
        .task(id: auth.sessionIdentity) { await readingHistory.refresh(account: auth.username) }
    }

    private func deleteHistoryItem(_ item: NoveliaCloudReadingHistoryItem) {
        guard let identity = auth.sessionIdentity else { return }
        Task {
            guard auth.sessionIdentity == identity else { return }
            do { try await readingHistory.delete(item, account: identity.account) }
            catch { if auth.sessionIdentity == identity { actionError = error.localizedDescription } }
        }
    }
}

/// 网页端网络小说收藏（发现 → 收藏）。
struct CloudFavoritesListView: View {
    @EnvironmentObject private var auth: AccountAuthStore
    @EnvironmentObject private var favorites: FavoritesStore
    @State private var showsFolders = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if auth.username == nil {
                    CloudLoginPrompt(title: "登录后同步网页收藏", systemImage: "person.crop.circle.badge.checkmark",
                                     message: "此处会显示你在 Novelia 网页端收藏的作品。")
                } else if favorites.novels.isEmpty && favorites.isLoading {
                    HStack { Spacer(); ProgressView("正在同步网页收藏…"); Spacer() }
                        .padding(.vertical, 28)
                } else if favorites.novels.isEmpty {
                    CompatUnavailable {
                        Label("网页收藏夹为空", systemImage: "heart")
                    } description: {
                        Text(favorites.errorMessage ?? "在作品详情中收藏后，这里会与网页端保持同步。")
                    } actions: {
                        Button("重新加载") { Task { await favorites.refresh(account: auth.username) } }
                            .buttonStyle(.borderedProminent)
                            .tint(NoveliaStyle.brandGreen)
                    }
                }

                ForEach(favorites.novels) { novel in
                    VStack(alignment: .leading, spacing: 4) {
                        BrowseDetailLink(destination: .novel(novel)) {
                            NovelRow(novel: novel)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                removeFavorite(novel)
                            } label: {
                                Label("取消收藏", systemImage: "heart.slash")
                            }
                        }
                        HStack {
                            Spacer()
                            Button(role: .destructive) {
                                removeFavorite(novel)
                            } label: {
                                Label("取消收藏", systemImage: "heart.slash")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(NoveliaStyle.muted)
                        }
                        .padding(.horizontal, 12)
                    }
                }

                if let error = favorites.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(NoveliaStyle.fontFootnote)
                        .foregroundStyle(NoveliaStyle.danger)
                }
                if favorites.canLoadMore && auth.username != nil {
                    if favorites.isLoadingMore {
                        HStack { Spacer(); ProgressView("正在加载更多收藏…"); Spacer() }
                            .padding(.vertical, 8)
                    } else {
                        Button("加载更多收藏") { Task { await favorites.loadMore(account: auth.username) } }
                            .font(.system(size: 13, weight: .semibold))
                            .tint(NoveliaStyle.brandGreen)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                }
                if auth.username != nil {
                    Button("刷新网页收藏") { Task { await favorites.refresh(account: auth.username) } }
                        .font(.system(size: 13, weight: .medium))
                        .tint(NoveliaStyle.brandGreen)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
            }
            .padding(20)
        }
        .refreshable { await favorites.refresh(account: auth.username) }
        .background(NoveliaStyle.paper.ignoresSafeArea())
        .navigationTitle("网页收藏")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .compatTopBarTrailing) {
                if auth.username != nil {
                    Button("收藏夹") { showsFolders = true }
                }
            }
        }
        .compatSheet(isPresented: $showsFolders) {
            CloudFolderEditor(folders: favorites.folders,
                              create: { try await favorites.createFolder(title: $0, account: auth.username ?? "") },
                              rename: { try await favorites.renameFolder(id: $0, title: $1, account: auth.username ?? "") },
                              delete: { try await favorites.deleteFolder(id: $0, account: auth.username ?? "") })
        }
        .task(id: auth.sessionIdentity) { await favorites.refreshIfNeeded(account: auth.username) }
    }

    private func removeFavorite(_ novel: Novel) {
        guard let identity = auth.sessionIdentity else { return }
        Task {
            guard auth.sessionIdentity == identity else { return }
            do { try await favorites.remove(novel, account: identity.account) }
            catch { if auth.sessionIdentity == identity { favorites.report(error) } }
        }
    }
}

struct CloudFolderEditor: View {
    let folders: [NoveliaCloudFolder]
    let create: (String) async throws -> Void
    let rename: (String, String) async throws -> Void
    let delete: (String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var renaming: NoveliaCloudFolder?
    @State private var renameTitle = ""
    @State private var errorMessage: String?
    @State private var isBusy = false

    var body: some View {
        CompatNavigationStack {
            Form {
                Section("新建") {
                    TextField("收藏夹名称", text: $title)
                    Button("创建") { Task { await run { try await create(title); title = "" } } }
                        .disabled(isBusy || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Section("已有收藏夹") {
                    if folders.isEmpty { Text("还没有收藏夹") }
                    ForEach(folders) { folder in
                        HStack {
                            Text(folder.title)
                            Spacer()
                            if folder.id == "default" {
                                Text("默认").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions {
                            Button("重命名") { renaming = folder; renameTitle = folder.title }.tint(NoveliaStyle.brandGreen)
                            if folder.id != "default" {
                                Button("删除", role: .destructive) { Task { await run { try await delete(folder.id) } } }
                            }
                        }
                    }
                }
                if let errorMessage {
                    Section { Text(errorMessage).foregroundStyle(NoveliaStyle.danger) }
                }
            }
            .navigationTitle("收藏夹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .alert("重命名收藏夹", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("名称", text: $renameTitle)
                Button("保存") {
                    guard let folder = renaming else { return }
                    Task { await run { try await rename(folder.id, renameTitle) } }
                }
                Button("取消", role: .cancel) { renaming = nil }
            }
        }
    }

    private func run(_ work: () async throws -> Void) async {
        isBusy = true
        defer { isBusy = false }
        do { try await work(); errorMessage = nil }
        catch { errorMessage = error.localizedDescription }
    }
}

private extension CloudReadingHistoryListView {
    static func relativeDate(_ timestamp: Int64) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        return "最近阅读：" + formatter.localizedString(for: Date(timeIntervalSince1970: TimeInterval(timestamp)), relativeTo: Date())
    }
}
