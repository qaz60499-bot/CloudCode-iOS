import Foundation

/// Contains credentials only in `mutations`; do not serialize or log the plan itself.
public struct ProviderConfigurationImportPlan: Sendable {
    public let originalProfiles: [ProviderProfile]
    public let profiles: [ProviderProfile]
    public let mutations: [ProviderKeyMutation]
    public let summaries: [ProviderConfigurationImportSummary]
    public let sourceFingerprint: String
}

public struct ProviderConfigurationImportSummary: Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let baseURL: URL
    public let keyCount: Int
    public let modelCount: Int
    public let isNew: Bool
    /// Also true when authentication changes, because retained credentials cannot be reused safely.
    public let endpointChanged: Bool
}

/// Error values deliberately carry no parser context, identifiers, URLs or credentials.
public enum ProviderConfigurationImportError: Error, LocalizedError, Equatable {
    case invalidDocument, unsupportedVersion, limitExceeded, invalidIdentifier
    case duplicateIdentifier, invalidEndpoint, invalidCatalog, invalidCredential
    case fingerprintMismatch, profileConflict, unknownLegacyTarget, retainedKeyConflict

    public var errorDescription: String? {
        switch self {
        case .invalidDocument: return "配置文件格式无效或缺少必填字段。"
        case .unsupportedVersion: return "不支持此配置文件版本。"
        case .limitExceeded: return "配置文件超过导入数量或大小限制。"
        case .invalidIdentifier: return "配置中包含无效的服务商或 Key 标识。"
        case .duplicateIdentifier: return "配置中存在重复或冲突的服务商或 Key 标识。"
        case .invalidEndpoint: return "服务商地址必须是有效的 HTTPS 地址，且不能使用本机地址、登录信息或查询参数。"
        case .invalidCatalog: return "模型或协议范围无效，每个 Key 必须声明自己的可用范围。"
        case .invalidCredential: return "配置中包含空白或格式无效的 Key。"
        case .fingerprintMismatch: return "Key 指纹与文件声明不一致。"
        case .profileConflict: return "导入标识与现有非自定义服务商冲突，请使用新的自定义标识。"
        case .unknownLegacyTarget: return "旧版配置只能更新已启用服务商中已存在的 Key。"
        case .retainedKeyConflict: return "更换地址或认证方式时，必须明确提供该服务商的全部已有 Key。"
        }
    }
}

/// Pure, bounded parsing and merge planning. No networking, vault access or persistence occurs here.
public enum ProviderConfigurationTransfer {
    private static let maximumBytes = 1_048_576
    private static let maximumModels = 4_096

    private struct Header: Decodable { let schemaVersion: Int }
    private struct V2: Decodable {
        let schemaVersion: Int
        let generatedAt: String?
        let providers: [V2Provider]
    }
    private struct V2Provider: Decodable {
        let providerID: String
        let displayName: String
        let baseURL: String
        let protocols: [ProviderProtocol]
        let preferredProtocol: ProviderProtocol
        let authMode: ProviderAuthMode
        let models: [String]
        let keys: [V2Key]
    }
    private struct V2Key: Decodable {
        let slotID: String
        let label: String
        let secret: String
        let fingerprint: String?
        let models: [String]
        let protocols: [ProviderProtocol]
    }

    public static func plan(data: Data, profiles: [ProviderProfile]) throws -> ProviderConfigurationImportPlan {
        guard !data.isEmpty else { throw ProviderConfigurationImportError.invalidDocument }
        guard data.count <= maximumBytes else { throw ProviderConfigurationImportError.limitExceeded }
        guard Set(profiles.map(\.id)).count == profiles.count else {
            throw ProviderConfigurationImportError.duplicateIdentifier
        }
        do {
            let version = try JSONDecoder().decode(Header.self, from: data).schemaVersion
            let result: (profiles: [ProviderProfile], mutations: [ProviderKeyMutation], summaries: [ProviderConfigurationImportSummary])
            switch version {
            case 1: result = try legacyPlan(ProviderBootstrapPayload.decodeBootstrap(from: data), profiles: profiles)
            case 2: result = try v2Plan(JSONDecoder().decode(V2.self, from: data), profiles: profiles)
            default: throw ProviderConfigurationImportError.unsupportedVersion
            }
            // Dots are legal IDs, so check the assembled Keychain references as well as IDs.
            var references = Set<String>()
            for profile in result.profiles {
                for slot in profile.keySlots {
                    let reference = ProviderCatalog.keyReference(providerID: profile.id, keySlotID: slot.id)
                    guard references.insert(reference).inserted else {
                        throw ProviderConfigurationImportError.duplicateIdentifier
                    }
                }
            }
            return ProviderConfigurationImportPlan(
                originalProfiles: profiles, profiles: result.profiles, mutations: result.mutations,
                summaries: result.summaries, sourceFingerprint: ProviderFingerprint.sha256(data)
            )
        } catch let error as ProviderConfigurationImportError {
            throw error
        } catch {
            // Decoding errors can contain raw input. Never propagate their context to the UI/log.
            throw ProviderConfigurationImportError.invalidDocument
        }
    }

    private static func v2Plan(_ payload: V2, profiles: [ProviderProfile]) throws
        -> (profiles: [ProviderProfile], mutations: [ProviderKeyMutation], summaries: [ProviderConfigurationImportSummary]) {
        try validateCount(payload.providers.count, maximum: 64)
        var merged = profiles
        var mutations: [ProviderKeyMutation] = []
        var summaries: [ProviderConfigurationImportSummary] = []
        var providerIDs = Set<String>()
        for provider in payload.providers {
            try insertIdentifier(provider.providerID, into: &providerIDs)
            try validateText(provider.displayName, maximum: 512)
            let endpoint = try validatedEndpoint(provider.baseURL)
            try validateModels(provider.models)
            try validateProtocols(provider.protocols)
            guard provider.protocols.contains(provider.preferredProtocol) else {
                throw ProviderConfigurationImportError.invalidCatalog
            }
            try validateCount(provider.keys.count, maximum: 32)
            let index = merged.firstIndex { $0.id == provider.providerID }
            let previous = index.map { merged[$0] }
            if let previous, previous.source != .custom {
                throw ProviderConfigurationImportError.profileConflict
            }
            let endpointChanged = previous.map { $0.baseURL != endpoint || $0.authMode != provider.authMode } ?? false
            var slotIDs = Set<String>()
            var slots: [ProviderKeySlot] = []
            for key in provider.keys {
                try insertIdentifier(key.slotID, into: &slotIDs)
                try validateText(key.label, maximum: 512)
                let fingerprint = try validatedFingerprint(secret: key.secret, declared: key.fingerprint)
                try validateModels(key.models)
                try validateProtocols(key.protocols)
                guard Set(key.models).isSubset(of: Set(provider.models)),
                      Set(key.protocols).isSubset(of: Set(provider.protocols)) else {
                    throw ProviderConfigurationImportError.invalidCatalog
                }
                slots.append(ProviderKeySlot(
                    id: key.slotID, label: key.label, fingerprint: fingerprint, status: .needsValidation,
                    models: key.models, protocols: key.protocols, modelProtocols: [:]
                ))
                mutations.append(ProviderKeyMutation(
                    reference: ProviderCatalog.keyReference(providerID: provider.providerID, keySlotID: key.slotID),
                    secret: key.secret
                ))
            }
            // A visible model/protocol must be explicitly scoped to an imported key.
            guard Set(provider.models) == Set(slots.flatMap(\.models)),
                  Set(provider.protocols) == Set(slots.flatMap(\.protocols)) else {
                throw ProviderConfigurationImportError.invalidCatalog
            }
            let retained = previous?.keySlots.filter { !slotIDs.contains($0.id) } ?? []
            guard !endpointChanged || retained.isEmpty else {
                throw ProviderConfigurationImportError.retainedKeyConflict
            }
            for var slot in retained {
                // Freeze legacy fallbacks to their old scope before changing the provider catalog.
                if slot.models.isEmpty { slot.models = previous?.models ?? [] }
                if slot.protocols.isEmpty { slot.protocols = previous?.protocols ?? [] }
                try validateModels(slot.models)
                try validateProtocols(slot.protocols)
                slot.status = .needsValidation
                slot.modelProtocols = [:]
                slots.append(slot)
            }
            try validateCount(slots.count, maximum: 32)
            let models = unique(provider.models + retained.flatMap { $0.models.isEmpty ? previous?.models ?? [] : $0.models })
            let protocols = unique(provider.protocols + slots.flatMap(\.protocols))
            try validateModels(models)
            let profile = ProviderProfile(
                id: provider.providerID, displayName: provider.displayName, baseURL: endpoint,
                enabled: previous?.enabled ?? true, protocols: protocols, preferredProtocol: provider.preferredProtocol,
                authMode: provider.authMode, models: models, keySlots: slots, readiness: .needsValidation,
                source: .custom, customModelAllowed: false, autoRotateKeys: previous?.autoRotateKeys ?? false
            )
            if let index { merged[index] = profile } else { merged.append(profile) }
            summaries.append(summary(profile, importedKeyCount: provider.keys.count, isNew: previous == nil, endpointChanged: endpointChanged))
        }
        return (merged, mutations, summaries)
    }

    private static func legacyPlan(_ payload: ProviderBootstrapPayload, profiles: [ProviderProfile]) throws
        -> (profiles: [ProviderProfile], mutations: [ProviderKeyMutation], summaries: [ProviderConfigurationImportSummary]) {
        try validateCount(payload.providers.count, maximum: 64)
        var merged = profiles
        var providerIDs = Set<String>()
        var mutations: [ProviderKeyMutation] = []
        var summaries: [ProviderConfigurationImportSummary] = []
        for provider in payload.providers {
            try insertIdentifier(provider.providerID, into: &providerIDs)
            guard let index = merged.firstIndex(where: { $0.id == provider.providerID && $0.enabled }) else {
                throw ProviderConfigurationImportError.unknownLegacyTarget
            }
            _ = try validatedEndpoint(merged[index].baseURL.absoluteString)
            try validateCount(provider.keys.count, maximum: 32)
            var slotIDs = Set<String>()
            for key in provider.keys {
                try insertIdentifier(key.slotID, into: &slotIDs)
                guard let slotIndex = merged[index].keySlots.firstIndex(where: { $0.id == key.slotID }) else {
                    throw ProviderConfigurationImportError.unknownLegacyTarget
                }
                try validateText(key.label, maximum: 512)
                let fingerprint = try validatedFingerprint(secret: key.secret, declared: key.fingerprint)
                merged[index].keySlots[slotIndex].fingerprint = fingerprint
                merged[index].keySlots[slotIndex].status = .needsValidation
                merged[index].keySlots[slotIndex].modelProtocols = [:]
                mutations.append(ProviderKeyMutation(
                    reference: ProviderCatalog.keyReference(providerID: provider.providerID, keySlotID: key.slotID),
                    secret: key.secret
                ))
            }
            merged[index].readiness = .needsValidation
            summaries.append(summary(merged[index], importedKeyCount: provider.keys.count, isNew: false, endpointChanged: false))
        }
        return (merged, mutations, summaries)
    }

    private static func summary(_ profile: ProviderProfile, importedKeyCount: Int, isNew: Bool, endpointChanged: Bool)
        -> ProviderConfigurationImportSummary {
        ProviderConfigurationImportSummary(
            id: profile.id, displayName: profile.displayName, baseURL: profile.baseURL,
            keyCount: importedKeyCount, modelCount: profile.models.count, isNew: isNew, endpointChanged: endpointChanged
        )
    }

    private static func validateCount(_ count: Int, maximum: Int) throws {
        guard count > 0 else { throw ProviderConfigurationImportError.invalidDocument }
        guard count <= maximum else { throw ProviderConfigurationImportError.limitExceeded }
    }

    private static func insertIdentifier(_ value: String, into seen: inout Set<String>) throws {
        guard !value.isEmpty, value.utf8.count <= 128,
              value.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0) }) else {
            throw ProviderConfigurationImportError.invalidIdentifier
        }
        guard seen.insert(value).inserted else { throw ProviderConfigurationImportError.duplicateIdentifier }
    }

    private static func validateText(_ value: String, maximum: Int) throws {
        guard !value.isEmpty, value == value.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw ProviderConfigurationImportError.invalidDocument
        }
        guard value.utf8.count <= maximum else { throw ProviderConfigurationImportError.limitExceeded }
    }

    private static func validateModels(_ models: [String]) throws {
        try validateCount(models.count, maximum: maximumModels)
        for model in models { try validateText(model, maximum: 1_024) }
        guard Set(models).count == models.count else { throw ProviderConfigurationImportError.invalidCatalog }
    }

    private static func validateProtocols(_ protocols: [ProviderProtocol]) throws {
        guard !protocols.isEmpty, Set(protocols).count == protocols.count else {
            throw ProviderConfigurationImportError.invalidCatalog
        }
    }

    private static func validatedFingerprint(secret: String, declared: String?) throws -> String {
        guard secret.utf8.count <= 16_384 else { throw ProviderConfigurationImportError.limitExceeded }
        guard !secret.isEmpty, !secret.unicodeScalars.contains(where: {
            CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
        }) else { throw ProviderConfigurationImportError.invalidCredential }
        let fingerprint = ProviderFingerprint.sha256(secret)
        if let declared, declared.lowercased() != fingerprint {
            throw ProviderConfigurationImportError.fingerprintMismatch
        }
        return fingerprint
    }

    private static func validatedEndpoint(_ raw: String) throws -> URL {
        guard raw.utf8.count <= 4_096,
              !raw.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              !raw.contains("\\"),
              let components = URLComponents(string: raw), components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
              let host = components.host?.lowercased(), !host.isEmpty,
              components.port.map({ (1...65_535).contains($0) }) ?? true,
              let url = components.url, !isLocalOrInvalidHost(host) else {
            throw ProviderConfigurationImportError.invalidEndpoint
        }
        return url
    }

    private static func isLocalOrInvalidHost(_ raw: String) -> Bool {
        let host = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        let dns = host.hasSuffix(".") ? String(host.dropLast()) : host
        if dns == "localhost" || dns.hasSuffix(".localhost") || dns == "localhost.localdomain" { return true }
        if host.contains(":") {
            // Expand IPv6 so alternate spellings and IPv4-mapped loopback cannot bypass validation.
            guard !host.contains("%") else { return true }
            var address = host
            if let lastColon = address.lastIndex(of: ":"), address[address.index(after: lastColon)...].contains(".") {
                let tail = String(address[address.index(after: lastColon)...])
                guard let bytes = ipv4Bytes(tail) else { return true }
                address = String(address[...lastColon]) + String(bytes[0] * 256 + bytes[1], radix: 16) + ":" + String(bytes[2] * 256 + bytes[3], radix: 16)
            }
            let halves = address.components(separatedBy: "::")
            guard halves.count <= 2 else { return true }
            func words(_ value: String) -> [UInt16]? {
                if value.isEmpty { return [] }
                let parts = value.split(separator: ":", omittingEmptySubsequences: false)
                let result = parts.compactMap { $0.count <= 4 ? UInt16($0, radix: 16) : nil }
                return result.count == parts.count ? result : nil
            }
            guard let first = words(halves[0]), let last = words(halves.count == 2 ? halves[1] : "") else { return true }
            let missing = 8 - first.count - last.count
            guard halves.count == 2 ? missing > 0 : missing == 0 else { return true }
            let values = first + Array(repeating: UInt16(0), count: missing) + last
            if values.prefix(7).allSatisfy({ $0 == 0 }), values[7] <= 1 { return true }
            if values.prefix(5).allSatisfy({ $0 == 0 }), values[5] == 0 || values[5] == 0xffff {
                return values[6] >> 8 == 127 || (values[6] == 0 && values[7] == 0)
            }
            return false
        }
        if dns.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }) {
            guard let bytes = ipv4Bytes(dns) else { return true }
            return bytes[0] == 127 || bytes.allSatisfy { $0 == 0 }
        }
        let labels = dns.split(separator: ".", omittingEmptySubsequences: false)
        // Reject legacy numeric IP spellings only when the entire host is numeric.
        // A DNS label such as 0x-gateway.example.com is an ordinary valid hostname.
        if labels.allSatisfy({ label in
            if label.hasPrefix("0x") {
                let digits = label.dropFirst(2)
                return !digits.isEmpty && digits.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            }
            return !label.isEmpty && label.utf8.allSatisfy { (48...57).contains($0) }
        }) { return true }
        return labels.isEmpty || labels.contains { label in
            label.isEmpty || label.count > 63 || label.hasPrefix("-") || label.hasSuffix("-") ||
                !label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }
    }

    private static func ipv4Bytes(_ value: String) -> [UInt16]? {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        let bytes = parts.compactMap { part -> UInt16? in
            guard !part.isEmpty, part.count <= 3, part.count == 1 || !part.hasPrefix("0"),
                  part.utf8.allSatisfy({ (48...57).contains($0) }), let byte = UInt16(part), byte <= 255 else { return nil }
            return byte
        }
        return bytes.count == 4 ? bytes : nil
    }

    private static func unique<T: Hashable>(_ values: [T]) -> [T] {
        var seen = Set<T>()
        return values.filter { seen.insert($0).inserted }
    }
}
