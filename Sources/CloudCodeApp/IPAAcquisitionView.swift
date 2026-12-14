import SwiftUI
import UIKit
import CloudCodeCore

@MainActor
struct IPAAcquisitionView: View {
    @ObservedObject var model: CloudCodeViewModel
    @State private var capability = IPAAcquisitionCapability(available: false, detail: "正在检查手机端获取工具…")
    @State private var account: IPAAccountInfo?
    @State private var email = ""
    @State private var password = ""
    @State private var authenticationCode = ""
    @State private var searchTerm = ""
    @State private var searchResults: [IPAAppSearchResult] = []
    @State private var selectedApp: IPAAppSearchResult?
    @State private var versions: [IPAVersionInfo] = []
    @State private var selectedVersionIdentifier: String?
    @State private var receipt: IPADownloadReceipt?
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var isBusy = false
    @State private var isConfirmingRevoke = false
    @State private var sharingFile: IPAShareFile?

    var body: some View {
        Form {
            Section("手机端工具") {
                Text(capability.detail)
                    .font(.footnote)
                    .foregroundStyle(capability.available ? Color.secondary : Color.orange)
                if !capability.available {
                    Text("当前构建没有可用的下载工具时，登录和搜索会保持关闭；此页面不会把 Apple ID 密码发送给模型。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            Section("App Store 账号") {
                Text(account.map { "已登录：\($0.email ?? $0.displayName ?? "账号")" } ?? "尚未确认登录状态")
                    .font(.subheadline)
                TextField("Apple ID 邮箱", text: $email)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.emailAddress)
                    .disabled(!capability.available || isBusy)
                SecureField("密码", text: $password)
                    .textContentType(.password)
                    .disabled(!capability.available || isBusy)
                SecureField("验证码（如需要）", text: $authenticationCode)
                    .keyboardType(.numberPad)
                    .disabled(!capability.available || isBusy)
                Button("登录 / 更新登录状态") {
                    Task { await authenticate() }
                }
                .disabled(!capability.available || isBusy || email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || password.isEmpty)
                HStack {
                    Button("刷新账号状态") {
                        Task { await refreshAccount() }
                    }
                    .disabled(!capability.available || isBusy)
                    Spacer()
                    Button("撤销登录", role: .destructive) {
                        isConfirmingRevoke = true
                    }
                    .disabled(!capability.available || isBusy || account == nil)
                }
            }

            Section("搜索 iPhone App") {
                TextField("App 名称或 Bundle ID", text: $searchTerm)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .disabled(!capability.available || isBusy)
                Button("搜索 App Store") {
                    Task { await search() }
                }
                .disabled(!capability.available || isBusy || searchTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !searchResults.isEmpty {
                Section("搜索结果") {
                    ForEach(searchResults.indices, id: \.self) { index in
                        let app = searchResults[index]
                        Button {
                            Task { await loadVersions(for: app) }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(app.name ?? app.bundleIdentifier ?? "未命名 App")
                                    .foregroundStyle(.primary)
                                Text([app.bundleIdentifier, app.version.map { "当前版本 \($0)" }].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .disabled(isBusy)
                    }
                }
            }

            if let selectedApp {
                Section("\(selectedApp.name ?? "App")的版本") {
                    if versions.isEmpty {
                        Text("选择 App 后读取历史版本。")
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("版本", selection: Binding(
                            get: { selectedVersionIdentifier ?? versions[0].externalVersionIdentifier },
                            set: { selectedVersionIdentifier = $0 }
                        )) {
                            ForEach(versions, id: \.externalVersionIdentifier) { version in
                                Text(versionLabel(version)).tag(version.externalVersionIdentifier)
                            }
                        }
                        .disabled(isBusy)
                        Button("下载所选 IPA") {
                            Task { await downloadSelectedVersion() }
                        }
                        .disabled(!capability.available || isBusy)
                    }
                }
            }

            if let receipt {
                Section("下载完成") {
                    Text("\(receipt.inspection.displayName ?? "IPA") \(receipt.inspection.version ?? "")")
                    if receipt.versionIdentifierVerification == .notReported {
                        Text("上游未回传所选版本 ID。IPA 文件结构、Bundle ID、arm64 与 SHA-256 已校验，但无法独立确认下载内容对应所选历史版本。")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    Text("SHA-256：\(receipt.sha256)")
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    Button {
                        sharingFile = IPAShareFile(url: URL(fileURLWithPath: receipt.filePath))
                    } label: {
                        Label("分享 / 存入文件", systemImage: "square.and.arrow.up")
                    }
                    Text("文件已下载到 Cloud Code 私有目录，尚未安装。可在分享菜单中保存到“文件”或选择设备上可用的安装器。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if isBusy {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("正在处理，请保持此页面打开。")
                    }
                }
            }

            if let statusMessage {
                Section { Text(statusMessage).foregroundStyle(.secondary) }
            }
            if let errorMessage {
                Section { Text(errorMessage).foregroundStyle(.red) }
            }
        }
        .navigationTitle("IPA 获取")
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadCapability() }
        .onDisappear {
            password = ""
            authenticationCode = ""
        }
        .confirmationDialog("撤销本机 App Store 登录状态？", isPresented: $isConfirmingRevoke, titleVisibility: .visible) {
            Button("撤销登录", role: .destructive) {
                Task { await revokeAccount() }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("仅撤销 IPA 获取工具保存的本机登录状态，不会删除或更改 Apple ID。")
        }
        .sheet(item: $sharingFile) { file in
            IPAActivityView(url: file.url)
        }
    }

    private func loadCapability() async {
        capability = await model.ipaAcquisitionCapability()
        guard capability.available else { return }
        await refreshAccount()
    }

    private func refreshAccount() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        errorMessage = nil
        do {
            account = try await model.ipaAcquisitionAccountInfo()
            statusMessage = "账号状态已刷新。"
        } catch {
            account = nil
            statusMessage = "未读取到账户信息；可能尚未登录或当前网络不可用。"
        }
    }

    private func authenticate() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        errorMessage = nil
        statusMessage = nil
        do {
            account = try await model.authenticateIPAAccount(
                email: email.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                authenticationCode: authenticationCode.isEmpty ? nil : authenticationCode
            )
            password = ""
            authenticationCode = ""
            statusMessage = "登录成功。"
        } catch {
            password = ""
            authenticationCode = ""
            errorMessage = "登录失败。请检查 Apple ID、密码、验证码和网络后重试。"
        }
    }

    private func search() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        errorMessage = nil
        statusMessage = nil
        selectedApp = nil
        versions = []
        receipt = nil
        do {
            searchResults = try await model.searchIPAApps(
                IPASearchRequest(term: searchTerm.trimmingCharacters(in: .whitespacesAndNewlines), limit: 20)
            )
            statusMessage = "找到 \(searchResults.count) 个 iPhone App。"
        } catch {
            searchResults = []
            errorMessage = "搜索失败。请检查网络和 App Store 登录状态。"
        }
    }

    private func loadVersions(for app: IPAAppSearchResult) async {
        guard !isBusy else { return }
        selectedApp = app
        versions = []
        selectedVersionIdentifier = nil
        receipt = nil
        isBusy = true
        defer { isBusy = false }
        errorMessage = nil
        do {
            let results = try await model.ipaVersions(
                IPAVersionsRequest(bundleIdentifier: app.bundleIdentifier, appID: app.appID)
            )
            versions = results
            selectedVersionIdentifier = results.first(where: { $0.isLatest })?.externalVersionIdentifier ?? results.first?.externalVersionIdentifier
            statusMessage = results.isEmpty ? "没有返回可下载的版本。" : "已读取 \(results.count) 个版本；下载时会使用所选版本的原始 ID。"
        } catch {
            errorMessage = "读取历史版本失败。请检查网络、账号授权和 App Store 是否提供该应用版本。"
        }
    }

    private func downloadSelectedVersion() async {
        guard !isBusy, let selectedApp else { return }
        isBusy = true
        defer { isBusy = false }
        errorMessage = nil
        statusMessage = nil
        do {
            let downloadedReceipt = try await model.downloadIPA(
                IPADownloadRequest(
                    bundleIdentifier: selectedApp.bundleIdentifier,
                    appID: selectedApp.appID,
                    externalVersionIdentifier: selectedVersionIdentifier,
                    purchaseIfNeeded: false
                )
            )
            receipt = downloadedReceipt
            statusMessage = downloadedReceipt.versionIdentifierVerification == .notReported
                ? "IPA 文件校验通过；上游未回传所选版本 ID，无法独立确认具体历史版本。"
                : "IPA 已下载并完成校验。"
        } catch {
            receipt = nil
            errorMessage = "下载或校验失败。请确认账号有权获取该版本、网络正常且手机存储空间充足。"
        }
    }

    private func revokeAccount() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        errorMessage = nil
        do {
            try await model.revokeIPAAccount()
            account = nil
            statusMessage = "本机 IPA 获取登录状态已撤销。"
        } catch {
            errorMessage = "撤销登录状态失败。"
        }
    }

    private func versionLabel(_ version: IPAVersionInfo) -> String {
        var label = version.displayVersion ?? version.externalVersionIdentifier
        if version.isLatest { label += " · 最新" }
        if let releaseDate = version.releaseDate {
            label += " · \(releaseDate.formatted(date: .abbreviated, time: .omitted))"
        }
        return label
    }
}

private struct IPAShareFile: Identifiable {
    let id = UUID()
    let url: URL
}

private struct IPAActivityView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) { }
}
