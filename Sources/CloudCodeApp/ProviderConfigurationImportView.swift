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
    @State private var verifyingProviderID: String?
    @State private var importedProviderIDs: [String] = []
    @State private var message: String?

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
                if !importedProviderIDs.isEmpty {
                    Section("导入后：切换并验证") {
                        ForEach(importedProviderIDs, id: \.self) { providerID in
                            let displayName = model.providerProfiles.first(where: { $0.id == providerID })?.displayName ?? providerID
                            Button {
                                guard verifyingProviderID == nil else { return }
                                verifyingProviderID = providerID
                                Task { @MainActor in
                                    defer { verifyingProviderID = nil }
                                    if await model.selectImportedProviderAndVerify(providerID) {
                                        message = "\(displayName) 已切换；Key 和上游模型验证通过。"
                                    } else {
                                        message = model.providerKeyCheckMessage ?? "\(displayName) 已切换，但验证未通过。"
                                    }
                                }
                            } label: {
                                if verifyingProviderID == providerID {
                                    Label("正在验证 \(displayName)…", systemImage: "hourglass")
                                } else {
                                    Label("切换到 \(displayName) 并验证", systemImage: "checkmark.shield")
                                }
                            }
                            .disabled(importing || verifyingProviderID != nil || model.isProviderKeyMutationInFlight)
                            .accessibilityIdentifier("ImportedProviderAction.\(providerID)")
                        }
                        Text("选择后会切换当前请求路由，并读取已导入 Key、检查上游与模型兼容性。")
                            .font(.footnote)
                    }
                }
                if let message {
                    Section { Text(message).font(.footnote) }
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
                case .failure: message = "未能读取配置文件。"
                }
            }
            .onDisappear { plan = nil }
        }
    }

    private func prepare(_ input: Data, fromClipboard: Bool) {
        guard !importing else { return }
        plan = nil
        message = nil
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
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let files = SecureFileMutation()
            let identity = try files.identity(of: url, allowedRoot: nil)
            // readFile is bounded/truncating; read one extra byte so oversized input is rejected.
            var data = try files.readFile(at: url, allowedRoot: nil, expectedIdentity: identity, maxBytes: 1_048_577)
            defer { data.resetBytes(in: 0..<data.count) }
            prepare(data, fromClipboard: false)
        } catch {
            message = "无法读取配置，请选择不超过 1 MB 的普通 JSON 文件。原文件未修改。"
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
                message = "配置已导入。选择一个厂商即可切换当前路由并验证。"
            } else {
                message = model.lastError ?? "导入失败，未确认保存。"
            }
        }
    }
}
