import SwiftUI
import UIKit
import UniformTypeIdentifiers
import CloudCodeCore

/// Secrets stay in the pending in-memory plan; only its non-secret summary is rendered.
@MainActor
struct ProviderConfigurationImportView: View {
    @ObservedObject var model: CloudCodeViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var plan: ProviderConfigurationImportPlan?
    @State private var showFileImporter = false
    @State private var cameFromClipboard = false
    @State private var importing = false
    @State private var message: String?
    @State private var importedProviderIDs: [String] = []
    @State private var verifyingProviderID: String?
    @State private var verificationMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("读取配置") {
                    PasteButton(payloadType: String.self) { values in
                        guard values.count == 1, let value = values.first else { return }
                        guard value.utf8.count <= 1_048_576 else {
                            plan = nil
                            message = "配置不得超过 1 MB。"
                            return
                        }
                        prepare(Data(value.utf8), fromClipboard: true)
                    }
                    .disabled(importing)
                    Button("选择 JSON 文件") { showFileImporter = true }
                        .disabled(importing)
                    Text("支持完整厂商配置和旧版 Key 配置。粘贴或读取文件后先核对地址；确认导入前不会保存 Key 或联系厂商。")
                        .font(.footnote)
                }
                if let plan {
                    ForEach(plan.summaries) { item in
                        Section(item.displayName) {
                            LabeledContent("操作", value: item.isNew ? "新增厂商" : "更新厂商")
                            Text(item.baseURL.absoluteString)
                                .font(.footnote)
                                .textSelection(.enabled)
                            LabeledContent("配置", value: "\(item.keyCount) 个 Key · \(item.modelCount) 个模型")
                            if let profile = plan.profiles.first(where: { $0.id == item.id }) {
                                Text(profile.protocols.map(\.rawValue).joined(separator: " / "))
                                    .font(.footnote)
                            }
                            if item.endpointChanged {
                                Text("地址或鉴权已改变。后续请求将向新地址发送此配置中的 Key，请确认该地址可信。")
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                    Section {
                        Button("确认导入到 Keychain") { commit(plan) }
                            .disabled(importing || model.isProviderKeyMutationInFlight)
                        if importing { ProgressView("正在保存并回验…") }
                        Text("Key 仅写入本机 Keychain，模型能力先标记为待验证。文件导入后请自行删除原始配置；粘贴导入成功后仅清除仍为本次配置的剪贴板内容。")
                            .font(.footnote)
                    }
                }
                if let message {
                    Section { Text(message).font(.footnote) }
                }
                if !importedProviderIDs.isEmpty {
                    Section("切换并验证") {
                        ForEach(importedProviderIDs, id: \.self) { providerID in
                            if let profile = model.providerProfiles.first(where: { $0.id == providerID }) {
                                Button {
                                    verifyImportedProvider(providerID)
                                } label: {
                                    HStack(spacing: 10) {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(profile.displayName)
                                            Text("切换到此厂商并验证")
                                                .font(.footnote)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if verifyingProviderID == providerID {
                                            ProgressView()
                                        }
                                    }
                                }
                                .accessibilityLabel("\(profile.displayName)，切换到此厂商并验证")
                                .accessibilityIdentifier("ProviderImport.SwitchAndVerify.\(providerID)")
                                .disabled(verifyingProviderID != nil || model.isRunning)
                            }
                        }
                        if let verificationMessage {
                            Text(verificationMessage)
                                .font(.footnote)
                                .accessibilityIdentifier("ProviderImport.VerificationResult")
                        }
                        Text("这会将当前路由切换到所选厂商，并向其发起一次 Key 与模型验证请求；不会创建聊天任务。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("导入厂商配置")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }.disabled(importing)
                }
            }
            .interactiveDismissDisabled(importing)
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.json]) { result in
                guard !importing else { return }
                switch result {
                case .success(let url): readFile(url)
                case .failure: message = "文件提供方未能打开所选 JSON。请确认文件可用后再选择。"
                }
            }
            .onDisappear { plan = nil }
        }
    }

    private func prepare(_ input: Data, fromClipboard: Bool) {
        guard !importing else { return }
        plan = nil
        message = nil
        importedProviderIDs = []
        verificationMessage = nil
        var data = input
        defer { data.resetBytes(in: 0..<data.count) }
        do {
            plan = try ProviderConfigurationTransfer.plan(data: data, profiles: model.providerProfiles)
            cameFromClipboard = fromClipboard
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? "配置校验失败，未写入任何 Key。"
        }
    }

    private func readFile(_ url: URL) {
        plan = nil
        importedProviderIDs = []
        verificationMessage = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let files = SecureFileMutation()
            var coordinationError: NSError?
            var coordinatedData: Result<Data, Error>?
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) { coordinatedURL in
                coordinatedData = Result {
                    let identity = try files.identity(of: coordinatedURL, allowedRoot: nil)
                    return try files.readFile(at: coordinatedURL, allowedRoot: nil, expectedIdentity: identity, maxBytes: 1_048_577)
                }
            }
            if let coordinationError { throw coordinationError }
            guard let coordinatedData else { throw CocoaError(.fileReadUnknown) }
            var data = try coordinatedData.get()
            defer { data.resetBytes(in: 0..<data.count) }
            prepare(data, fromClipboard: false)
        } catch {
            message = "所选文件无法读取。请确认它已完整下载，并重新从“文件”中选择。原文件未修改。"
        }
    }

    private func commit(_ pending: ProviderConfigurationImportPlan) {
        guard !importing else { return }
        importing = true
        message = nil
        Task { @MainActor in
            defer { importing = false }
            if await model.applyProviderConfigurationImport(pending) {
                if cameFromClipboard,
                   let current = UIPasteboard.general.string,
                   ProviderFingerprint.sha256(Data(current.utf8)) == pending.sourceFingerprint {
                    UIPasteboard.general.items = []
                }
                plan = nil
                importedProviderIDs = pending.summaries.map(\.id)
                verificationMessage = nil
                message = "配置已导入。请选择一个厂商完成路由切换与验证。"
            } else {
                message = model.lastError ?? "导入失败，未确认保存。"
            }
        }
    }

    private func verifyImportedProvider(_ providerID: String) {
        guard verifyingProviderID == nil else { return }
        verifyingProviderID = providerID
        verificationMessage = nil
        let displayName = model.providerProfiles.first(where: { $0.id == providerID })?.displayName ?? providerID
        Task { @MainActor in
            defer { verifyingProviderID = nil }
            if await model.selectImportedProviderAndVerify(providerID) {
                verificationMessage = "已切换到 \(displayName)，Key 与模型验证通过。"
            } else {
                verificationMessage = model.providerKeyCheckMessage ?? model.lastError ?? "验证未完成；当前路由已保留，请检查厂商配置。"
            }
        }
    }
}
