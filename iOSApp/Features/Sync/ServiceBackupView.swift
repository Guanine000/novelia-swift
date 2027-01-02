// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import BackupCrypto

/// 预览解密结果只保留在此页面。普通备份和自动同步均不能隐式启用服务凭据导出。
struct ServiceBackupView: View {
    let bookmark: Data
    @EnvironmentObject private var sync: SyncDependencies
    @EnvironmentObject private var settings: SettingsDependencies
    @EnvironmentObject private var web: WebDAVSyncStore
    @State private var file: Data?
    @State private var preview: ServiceBackup?
    @State private var key: Data?
    @State private var password = ""
    @State private var repeatPassword = ""
    @State private var rotate = false
    @State private var ready = false
    @State private var busy = false
    @State private var error = ""
    @State private var status = ""
    @State private var backupDAV = false
    @State private var backupAI = false
    @State private var includeDAV = false
    @State private var includeAI = false
    @State private var restoreDAV = false
    @State private var restoreAI = false
    @State private var confirmSave = false
    @State private var confirmRestore = false
    private var newPassword: Bool { file == nil || rotate }
    private var needsUnlock: Bool { file != nil && preview == nil }
    private var ai: ReadingAIStore { settings.readingAI }

    var body: some View {
        Form {
            Section {
                Label(preview != nil ? "已解锁加密副本" : file == nil ? "独立加密备份" : "已找到加密副本",
                      systemImage: "lock.shield").font(.headline)
                if busy { ProgressView("正在处理…") }
                if !status.isEmpty { Text(status).foregroundStyle(NoveliaStyle.brandGreen).font(.footnote) }
                if !error.isEmpty { Text(error).foregroundStyle(NoveliaStyle.danger).font(.footnote) }
                if !ready && !busy { Button("重新读取") { load() } }
            } footer: {
                Text("服务配置独立保存在 Novelia-Services.nvb。请在删除应用前确认云盘已上传，并单独保管恢复密码。")
            }
            if ready {
                if needsUnlock {
                    Section {
                        SecureField("恢复密码", text: $password).accessibilityIdentifier("service-unlock-password")
                        Button("解锁并查看") { unlock() }.disabled(password.isEmpty)
                        Button("使用本机钥匙串解锁") { unlock(cached: true) }
                    } footer: { Text("重装或更换签名后请使用恢复密码。解锁不会修改本机设置。") }
                } else {
                    if let preview { restoreSection(preview) }
                    exportSection
                }
            }
        }
        .navigationTitle("服务配置与密钥")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(busy)
        .navigationBarBackButtonHidden(busy)
        .onAppear { if !ready && !busy { load() } }
        .onDisappear { password = ""; repeatPassword = ""; key = nil; preview = nil }
        .confirmationDialog("替换目录中唯一的服务配置？", isPresented: $confirmSave, titleVisibility: .visible) {
            Button("确认替换", role: .destructive) { save() }
            Button("取消", role: .cancel) {}
        } message: { Text("只保存已勾选的本机项目。未勾选的旧凭据也将从本次副本中移除。") }
        .confirmationDialog("确认恢复所选服务？", isPresented: $confirmRestore, titleVisibility: .visible) {
            Button("确认恢复") { restore() }
            Button("取消", role: .cancel) {}
        } message: { Text("覆盖所选本机配置。WebDAV 将暂停，未包含密码时会清除原密码。AI 密钥只用于原接口。") }
    }

    @ViewBuilder private func restoreSection(_ p: ServiceBackup) -> some View {
        Section {
            if let d = p.dav {
                Toggle("WebDAV" + (d.password == nil ? " · 无密码" : " · 含密码"), isOn: $restoreDAV)
                Text(verbatim: d.address + " · " + d.username).font(.footnote).foregroundStyle(.secondary)
            }
            if let a = p.ai {
                Toggle("AI" + (a.key == nil ? " · 无密钥" : " · 含密钥"), isOn: $restoreAI)
                Text(verbatim: a.endpoint + " · " + a.config.model).font(.footnote).foregroundStyle(.secondary)
            }
            Button("恢复所选服务") { confirmRestore = true }.disabled(!restoreDAV && !restoreAI)
        } header: { Text("恢复 · " + p.date.formatted(date: .abbreviated, time: .shortened)) }
          footer: { Text("核对地址后再恢复。不自动联网，不恢复小说和社区登录。") }
    }

    private var hasDAV: Bool {
        !web.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !web.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var hasAI: Bool {
        (try? ai.configuration.validated()) != nil
    }

    @ViewBuilder private var exportSection: some View {
        Section {
            Toggle("WebDAV 地址、账号与同步选项", isOn: $backupDAV)
                .onValueChange(of: backupDAV) { _, on in if !on { includeDAV = false } }
            if backupDAV {
                Text(verbatim: hasDAV ? web.address + " · " + web.username : "请先在 WebDAV 设置中填写地址和账号。").font(.footnote)
                Toggle("包含 WebDAV 密码", isOn: $includeDAV).disabled(!hasDAV)
            }
            Toggle("AI 接口、协议与模型", isOn: $backupAI)
                .onValueChange(of: backupAI) { _, on in if !on { includeAI = false } }
            if backupAI {
                Text(verbatim: hasAI ? ai.configuration.baseURL + " · " + ai.configuration.model : "请先在 AI 设置中填写有效的接口和模型。").font(.footnote)
                Toggle("包含 API 密钥", isOn: $includeAI).disabled(!hasAI)
            }
        } header: { Text("备份本机配置") } footer: { Text("密码和密钥需主动勾选。请确认当前地址与凭据相符。") }
        Section {
            if file != nil { Toggle("保存时更换恢复密码", isOn: $rotate) }
            if newPassword {
                SecureField("设置恢复密码（至少 12 个字符）", text: $password).textContentType(.newPassword)
                SecureField("再次输入恢复密码", text: $repeatPassword).textContentType(.newPassword)
            }
            Button(file == nil ? "保存加密配置" : "用本机配置更新副本") {
                if file == nil { save() } else { confirmSave = true }
            }.disabled((!backupDAV && !backupAI) || (backupDAV && !hasDAV) || (backupAI && !hasAI))
        } header: { Text("加密保护") } footer: {
            Text("Argon2id · AES-256-GCM。恢复密码无法找回。更换密码不会让已经复制的文件失效。")
        }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        status = ""
        error = ""
        Task { @MainActor in
            defer { busy = false }
            do { try await work() }
            catch { self.error = ((error as? ServiceBackupIssue) ?? .storage).localizedDescription }
        }
    }

    private func load() {
        perform {
            let data = bookmark
            file = try await Task.detached { try ServiceBackupFile.load(data) }.value
            ready = true
        }
    }

    private func remember(_ bytes: Data, _ dataKey: Data) {
        do { try sync.backupKeys.write(dataKey.base64EncodedString(), scope: BackupEnvelope.scope(bytes)) }
        catch { status += " 本机未记住密钥，请保留恢复密码。" }
    }

    private func unlock(cached: Bool = false) {
        guard let bytes = file else { return }
        let secret = password
        password = ""
        perform {
            do {
                let result: (Data, Data)
                if cached {
                    guard let text = try sync.backupKeys.read(scope: BackupEnvelope.scope(bytes)),
                          let stored = Data(base64Encoded: text) else { throw ServiceBackupIssue.missing }
                    result = (try BackupEnvelope.open(bytes, key: stored), stored)
                } else {
                    result = try await Task.detached { try BackupEnvelope.unlock(bytes, password: secret) }.value
                }
                preview = try JSONDecoder().decode(ServiceBackup.self, from: result.0).checked()
                key = result.1
                remember(bytes, result.1)
            } catch { throw ServiceBackupIssue.locked }
        }
    }

    private func save() {
        let old = file, currentKey = key, secret = password, change = newPassword, directory = bookmark
        if change {
            guard secret.trimmingCharacters(in: .whitespacesAndNewlines).count >= 12,
                  secret.utf8.count <= 1024, secret == repeatPassword else {
                error = "请使用至少 12 个字符的恢复密码，并确认两次输入一致。"
                return
            }
        }
        password = ""
        repeatPassword = ""
        perform {
            let snapshot: ServiceBackup
            do {
                snapshot = try ServiceBackup.capture(web, ai, webSelected: backupDAV, password: includeDAV,
                                                     aiSelected: backupAI, key: includeAI)
            } catch { throw (error as? ServiceBackupIssue) ?? .invalid }
            let result = try await Task.detached {
                let data = try JSONEncoder().encode(snapshot)
                let next: (Data, Data)
                if !change, let old, let currentKey {
                    next = (try BackupEnvelope.replace(old, key: currentKey, data: data), currentKey)
                } else {
                    next = try BackupEnvelope.create(data, password: secret)
                }
                guard try BackupEnvelope.open(next.0, key: next.1) == data else { throw ServiceBackupIssue.storage }
                try BackupDirectory.access(directory, write: true) { folder in
                    try ServiceBackupFile.save(next.0, previous: old, in: folder)
                }
                return next
            }.value
            file = result.0
            key = nil
            preview = nil
            rotate = false
            restoreDAV = false
            restoreAI = false
            status = "已写入并校验加密配置。"
            remember(result.0, result.1)
            if change, let old { try? sync.backupKeys.write(nil, scope: BackupEnvelope.scope(old)) }
        }
    }

    private func restore() {
        guard var selected = preview else { return }
        if !restoreAI { selected.ai = nil }
        if !restoreDAV { selected.dav = nil }
        perform {
            try selected.apply(web, ai)
            status = restoreDAV ? "配置已恢复，请核对后手动开启 WebDAV。" : "AI 配置已恢复。"
            restoreDAV = false
            restoreAI = false
        }
    }
}
