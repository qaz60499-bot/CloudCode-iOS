import Foundation
import CryptoKit

public enum ProviderProtocol: String, Codable, CaseIterable, Hashable, Sendable {
    case anthropic
    case openAIChat = "openai_chat"
    case openAIResponses = "openai_responses"
}

public enum ProviderAuthMode: String, Codable, Hashable, Sendable {
    case bearer
    case xAPIKey = "x-api-key"
    case both
}

public enum ProviderReadiness: String, Codable, Sendable {
    case ready = "READY"
    case partial = "PARTIAL"
    case unavailable = "UNAVAILABLE"
    case authFailed = "AUTH_FAILED"
    case capacity = "CAPACITY"
    case needsValidation = "NEEDS_VALIDATION"
}

public enum ProviderEndpointHealthState: String, Codable, Sendable {
    case healthy
    case degraded
}

public struct ProviderEndpointHealth: Codable, Equatable, Sendable {
    public var state: ProviderEndpointHealthState
    public var updatedAt: Date
    public var errorDomain: String?
    public var errorCode: Int?

    public init(
        state: ProviderEndpointHealthState,
        updatedAt: Date = Date(),
        errorDomain: String? = nil,
        errorCode: Int? = nil
    ) {
        self.state = state
        self.updatedAt = updatedAt
        self.errorDomain = errorDomain
        self.errorCode = errorCode
    }
}

public enum ProviderEndpointHealthClassifier {
    public static func shouldMarkDegraded(_ error: Error) -> Bool {
        if let providerError = error as? ProviderError {
            switch providerError {
            case .invalidResponse(let code):
                return (500...599).contains(code)
            case .missingAPIKey, .invalidEndpoint, .authenticationFailed, .clientRejected,
                 .capacityExhausted, .modelUnavailable, .rateLimited, .malformedEvent,
                 .streamInterrupted, .upstreamPending, .attachmentUnavailable, .attachmentTooLarge,
                 .unsupportedAttachmentType, .protocolIncompatible, .transport:
                return false
            }
        }
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .cannotParseResponse, .timedOut, .networkConnectionLost,
             .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
             .notConnectedToInternet, .cannotLoadFromNetwork:
            return true
        default:
            return false
        }
    }
}

public enum ProviderSource: String, Codable, Sendable {
    case desktopSnapshot = "desktop_snapshot"
    case builtIn = "built_in"
    case custom = "custom"
    case bootstrap = "bootstrap"
}

public enum ProviderKeyStatus: String, Codable, Sendable {
    case verified
    case unknown
    case unavailable
    case authFailed = "auth_failed"
    case capacity
    case needsValidation = "needs_validation"
}

public struct ProviderKeySlot: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var fingerprint: String
    public var status: ProviderKeyStatus
    public var models: [String]
    public var protocols: [ProviderProtocol]
    public var modelProtocols: [String: [ProviderProtocol]]
    /// Local metadata only. Absent in old JSON, which continues to use the legacy reference.
    public var keychainReference: String?

    public init(
        id: String,
        label: String,
        fingerprint: String,
        status: ProviderKeyStatus = .verified,
        models: [String] = [],
        protocols: [ProviderProtocol] = [],
        modelProtocols: [String: [ProviderProtocol]] = [:],
        keychainReference: String? = nil
    ) {
        self.id = id
        self.label = label
        self.fingerprint = fingerprint
        self.status = status
        self.models = models
        self.protocols = protocols
        self.modelProtocols = modelProtocols
        self.keychainReference = keychainReference
    }

    public var fingerprintPrefix: String {
        String(fingerprint.prefix(8))
    }
}

public struct ProviderProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var displayName: String
    public var baseURL: URL
    public var enabled: Bool
    public var protocols: [ProviderProtocol]
    public var preferredProtocol: ProviderProtocol
    public var authMode: ProviderAuthMode
    public var models: [String]
    public var keySlots: [ProviderKeySlot]
    public var readiness: ProviderReadiness
    public var source: ProviderSource
    public var customModelAllowed: Bool
    public var autoRotateKeys: Bool

    public init(
        id: String,
        displayName: String,
        baseURL: URL,
        enabled: Bool = true,
        protocols: [ProviderProtocol],
        preferredProtocol: ProviderProtocol,
        authMode: ProviderAuthMode,
        models: [String],
        keySlots: [ProviderKeySlot],
        readiness: ProviderReadiness = .ready,
        source: ProviderSource,
        customModelAllowed: Bool,
        autoRotateKeys: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.baseURL = baseURL
        self.enabled = enabled
        self.protocols = protocols
        self.preferredProtocol = preferredProtocol
        self.authMode = authMode
        self.models = Self.unique(models)
        self.keySlots = keySlots
        self.readiness = readiness
        self.source = source
        self.customModelAllowed = customModelAllowed
        self.autoRotateKeys = autoRotateKeys
    }

    public func keyReference(for keySlotID: String) -> String {
        keySlots.first(where: { $0.id == keySlotID })?.keychainReference
            ?? ProviderCatalog.keyReference(providerID: id, keySlotID: keySlotID)
    }

    public func normalizedForOfficialCompatibilityEndpoint() -> ProviderProfile {
        guard baseURL.host?.lowercased() == "generativelanguage.googleapis.com" else { return self }
        var normalized = self
        normalized.baseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/")!
        normalized.protocols = [.openAIChat]
        normalized.preferredProtocol = .openAIChat
        normalized.authMode = .xAPIKey
        let cleanModels = normalized.models.map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }
        normalized.models = cleanModels.isEmpty ? ["gemini-3-flash-preview"] : cleanModels
        for index in normalized.keySlots.indices {
            normalized.keySlots[index].protocols = [.openAIChat]
            let slotModels = normalized.keySlots[index].models.map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }
            normalized.keySlots[index].models = slotModels.isEmpty ? normalized.models : slotModels
            normalized.keySlots[index].modelProtocols = Dictionary(uniqueKeysWithValues:
                normalized.keySlots[index].models.map { ($0, [.openAIChat]) }
            )
        }
        return normalized
    }

    public func selectableModels(for keySlotID: String?) -> [String] {
        guard let keySlotID,
              let slot = keySlots.first(where: { $0.id == keySlotID }) else {
            return models
        }
        return slot.models.isEmpty ? models : Self.unique(slot.models)
    }

    public func models(for keySlotID: String?) -> [String] {
        guard let keySlotID,
              let slot = keySlots.first(where: { $0.id == keySlotID }) else {
            return models
        }
        if slot.status == .unavailable || slot.status == .authFailed {
            return []
        }
        return selectableModels(for: keySlotID)
    }

    public func protocolFor(model: String, keySlotID: String?) -> ProviderProtocol {
        protocolCandidates(for: model, keySlotID: keySlotID).first ?? preferredProtocol
    }

    public func protocolCandidates(for model: String, keySlotID: String?) -> [ProviderProtocol] {
        var ordered: [ProviderProtocol] = []
        func append(_ values: [ProviderProtocol]) {
            for value in values where !ordered.contains(value) {
                ordered.append(value)
            }
        }

        if let keySlotID,
           let slot = keySlots.first(where: { $0.id == keySlotID }),
           let verified = slot.modelProtocols[model], !verified.isEmpty {
            // Exact Key+model evidence owns the first position only while the runtime credential
            // still matches this slot's declared fingerprint. ProviderClientRouter performs that
            // comparison after the authoritative Keychain read and falls back to safe candidates
            // when the credential changed out-of-band.
            append(verified)
            if id == ProviderCatalog.agentRouterID { append(safeProtocolCandidates(for: model, keySlotID: keySlotID)) }
            return ordered
        }
        return safeProtocolCandidates(for: model, keySlotID: keySlotID)
    }

    public func safeProtocolCandidates(for model: String, keySlotID: String?) -> [ProviderProtocol] {
        var ordered: [ProviderProtocol] = []
        func append(_ values: [ProviderProtocol]) {
            for value in values where !ordered.contains(value) {
                ordered.append(value)
            }
        }

        if let keySlotID,
           let slot = keySlots.first(where: { $0.id == keySlotID }) {
            if id == ProviderCatalog.agentRouterID {
                let normalizedModel = model.lowercased()
                if normalizedModel.hasPrefix("claude-") || normalizedModel.contains("/claude-") {
                    if slot.protocols.contains(.anthropic) { append([.anthropic]) }
                    if slot.protocols.contains(.openAIChat) { append([.openAIChat]) }
                } else {
                    if slot.protocols.contains(.openAIChat) { append([.openAIChat]) }
                    if slot.protocols.contains(.anthropic) { append([.anthropic]) }
                }
                append(slot.protocols)
                return ordered
            }
            if slot.protocols.contains(preferredProtocol) { append([preferredProtocol]) }
            append(slot.protocols)
            // A custom provider may aggregate keys with disjoint protocol catalogs.
            // Its provider-wide union must not broaden an explicit per-key scope.
            if source == .custom, !slot.protocols.isEmpty { return ordered }
        }
        if protocols.contains(preferredProtocol) { append([preferredProtocol]) }
        append(protocols)
        if ordered.isEmpty { ordered.append(preferredProtocol) }
        return ordered
    }

    public func orderedKeyReferences(selectedKeySlotID: String?, model: String? = nil) -> [String] {
        guard !keySlots.isEmpty else { return [] }
        let selectedIndex = selectedKeySlotID.flatMap { value in keySlots.firstIndex(where: { $0.id == value }) } ?? 0
        let orderedSlots = (0..<keySlots.count).map { offset in
            keySlots[(selectedIndex + offset) % keySlots.count]
        }
        let requestedModel = model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let modelIsCatalogued = !requestedModel.isEmpty && models.contains(requestedModel)
        let scopedSlots = orderedSlots.filter { slot in
            guard !requestedModel.isEmpty else { return true }
            let slotModels = models(for: slot.id)
            if slotModels.contains(requestedModel) { return true }
            return customModelAllowed && !modelIsCatalogued
        }
        let effectiveSlots = scopedSlots.isEmpty ? orderedSlots.prefix(1).map { $0 } : scopedSlots
        return effectiveSlots.map { slot in
            keyReference(for: slot.id)
        }
    }

    public mutating func applyLiveModelCatalog(_ liveModels: [String], keySlotID: String, authoritative: Bool) {
        let discoveredModels = Self.unique(liveModels)
        guard let targetSlotIndex = keySlots.firstIndex(where: { $0.id == keySlotID }) else { return }
        if authoritative {
            // Match NativeCloud's selected-Key catalog semantics: a successful authenticated
            // /models response is the current source of truth. New models appear immediately and
            // models removed upstream disappear from this Key's picker. Static/catalog data is
            // retained only by the caller when a later live refresh itself fails.
            keySlots[targetSlotIndex].models = discoveredModels
            keySlots[targetSlotIndex].modelProtocols = keySlots[targetSlotIndex].modelProtocols.filter {
                discoveredModels.contains($0.key)
            }
            models = Self.unique(keySlots.flatMap(\.models))
        } else {
            // Some built-in compatible gateways expose partial/resource-pool-specific catalogs;
            // preserve the historical enrich-without-shrinking behavior for those providers.
            guard !discoveredModels.isEmpty else { return }
            models = Self.unique(models + discoveredModels)
            keySlots[targetSlotIndex].models = Self.unique(keySlots[targetSlotIndex].models + discoveredModels)
        }
    }

    public mutating func updateKeyFingerprint(
        _ fingerprint: String,
        keySlotID: String,
        status: ProviderKeyStatus? = nil
    ) {
        guard let targetSlotIndex = keySlots.firstIndex(where: { $0.id == keySlotID }) else { return }
        if keySlots[targetSlotIndex].fingerprint != fingerprint {
            // Exact protocol evidence and an authoritative live model catalog both belong to the
            // previous credential. Clear the former and, for built-in profiles, restore the bundled
            // selectable baseline instead of presenting the previous Key's live catalog as verified.
            keySlots[targetSlotIndex].modelProtocols = [:]
            if source != .custom,
               let baselineProfile = ProviderCatalog.desktopSnapshot.first(where: { $0.id == id }),
               let baselineSlot = baselineProfile.keySlots.first(where: { $0.id == keySlotID }) {
                keySlots[targetSlotIndex].models = baselineSlot.models
                keySlots[targetSlotIndex].protocols = baselineSlot.protocols
                models = Self.unique(baselineProfile.models + keySlots.flatMap(\.models))
            }
        }
        keySlots[targetSlotIndex].fingerprint = fingerprint
        if let status { keySlots[targetSlotIndex].status = status }
    }

    public mutating func applyDiscovery(_ discovery: ProviderDiscoveryResult, keySlotID: String) {
        let discoveredModels = Self.unique(discovery.models)
        // Empty/unverified discovery results must never erase last-known-good configuration.
        guard discovery.readiness == .ready, !discoveredModels.isEmpty else { return }
        guard let targetSlotIndex = keySlots.firstIndex(where: { $0.id == keySlotID }) else { return }

        authMode = discovery.authMode
        let authoritativeCatalog = id == ProviderCatalog.agentRouterID || source == .custom
        applyLiveModelCatalog(discoveredModels, keySlotID: keySlotID, authoritative: authoritativeCatalog)
        readiness = discovery.readiness
        if !discovery.protocols.isEmpty {
            protocols = Self.uniqueProtocols(protocols + discovery.protocols)
        }

        keySlots[targetSlotIndex].status = Self.keyStatus(for: discovery.readiness)
        if !discovery.protocols.isEmpty {
            keySlots[targetSlotIndex].protocols = Self.uniqueProtocols(keySlots[targetSlotIndex].protocols + discovery.protocols)
        }
    }

    private static func keyStatus(for readiness: ProviderReadiness) -> ProviderKeyStatus {
        switch readiness {
        case .ready:
            return .verified
        case .capacity:
            return .capacity
        case .authFailed:
            return .authFailed
        case .unavailable:
            return .unavailable
        case .partial, .needsValidation:
            return .needsValidation
        }
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private static func uniqueProtocols(_ values: [ProviderProtocol]) -> [ProviderProtocol] {
        var seen = Set<String>()
        return values.filter { seen.insert($0.rawValue).inserted }
    }
}

public struct ProviderLiveModelCatalogSnapshot: Codable, Equatable, Sendable {
    public var providerID: String
    public var keySlotID: String
    public var keyFingerprint: String
    public var models: [String]
    public var updatedAt: Date

    public init(providerID: String, keySlotID: String, keyFingerprint: String, models: [String], updatedAt: Date = Date()) {
        self.providerID = providerID
        self.keySlotID = keySlotID
        self.keyFingerprint = keyFingerprint
        self.models = models
        self.updatedAt = updatedAt
    }
}

/// Persists only non-secret, last-known-good model catalogs. This lets the picker retain a
/// successfully refreshed provider catalog across App restarts without touching Provider Keychain
/// during cold launch. A snapshot is applied only to the same provider/key slot/fingerprint and can
/// be excluded when that slot has a manual Key override.
public enum ProviderLiveModelCatalogCache {
    private static let maximumBytes = 512 * 1024
    private static let maximumAge: TimeInterval = 30 * 24 * 60 * 60

    public static func applyingCachedCatalogs(
        to profiles: [ProviderProfile],
        from url: URL,
        excludingKeyReferences: Set<String> = [],
        now: Date = Date()
    ) -> [ProviderProfile] {
        guard let snapshots = load(from: url) else { return profiles }
        var result = profiles
        for snapshot in snapshots where now.timeIntervalSince(snapshot.updatedAt) <= maximumAge {
            let reference = result.first(where: { $0.id == snapshot.providerID })?.keyReference(for: snapshot.keySlotID)
                ?? ProviderCatalog.keyReference(providerID: snapshot.providerID, keySlotID: snapshot.keySlotID)
            guard !excludingKeyReferences.contains(reference),
                  let providerIndex = result.firstIndex(where: { $0.id == snapshot.providerID }),
                  let slot = result[providerIndex].keySlots.first(where: { $0.id == snapshot.keySlotID }),
                  !snapshot.models.isEmpty,
                  !snapshot.keyFingerprint.isEmpty,
                  slot.fingerprint == snapshot.keyFingerprint else { continue }
            result[providerIndex].applyLiveModelCatalog(snapshot.models, keySlotID: snapshot.keySlotID, authoritative: true)
        }
        return result
    }

    public static func remove(providerID: String, from url: URL) throws {
        guard !providerID.isEmpty else { return }
        var snapshots = load(from: url) ?? []
        let originalCount = snapshots.count
        snapshots.removeAll { $0.providerID == providerID }
        guard snapshots.count != originalCount else { return }
        if snapshots.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(snapshots).write(to: url, options: .atomic)
    }

    public static func lastSuccessfulUpdate(providerID: String, keySlotID: String, from url: URL) -> Date? {
        load(from: url)?
            .filter { $0.providerID == providerID && $0.keySlotID == keySlotID }
            .map(\.updatedAt)
            .max()
    }

    private static func removeExpiredSnapshots(providerID: String, from url: URL, now: Date = Date()) throws {
        guard !providerID.isEmpty else { return }
        var snapshots = load(from: url) ?? []
        let originalCount = snapshots.count
        snapshots.removeAll { $0.providerID == providerID }
        guard snapshots.count != originalCount else { return }
        snapshots = snapshots
            .filter { now.timeIntervalSince($0.updatedAt) <= maximumAge }
            .sorted { $0.updatedAt > $1.updatedAt }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(snapshots).write(to: url, options: .atomic)
    }

    public static func persist(
        provider: ProviderProfile,
        keySlotID: String,
        to url: URL,
        now: Date = Date()
    ) throws {
        guard let slot = provider.keySlots.first(where: { $0.id == keySlotID }) else { return }
        let models = provider.selectableModels(for: keySlotID)
        guard !slot.fingerprint.isEmpty, !models.isEmpty else { return }
        var snapshots = load(from: url) ?? []
        snapshots.removeAll { $0.providerID == provider.id && $0.keySlotID == keySlotID }
        snapshots.append(ProviderLiveModelCatalogSnapshot(
            providerID: provider.id,
            keySlotID: keySlotID,
            keyFingerprint: slot.fingerprint,
            models: models,
            updatedAt: now
        ))
        snapshots = snapshots
            .filter { now.timeIntervalSince($0.updatedAt) <= maximumAge }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(128)
            .map { $0 }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(snapshots).write(to: url, options: .atomic)
    }

    private static func load(from url: URL) -> [ProviderLiveModelCatalogSnapshot]? {
        guard FileManager.default.fileExists(atPath: url.path),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              size.intValue >= 0,
              size.intValue <= maximumBytes,
              let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return nil }
        return try? JSONDecoder().decode([ProviderLiveModelCatalogSnapshot].self, from: data)
    }
}

public struct ProviderSelectionState: Codable, Equatable, Sendable {
    public var providerID: String
    public var keySlotID: String
    public var model: String

    public init(providerID: String = "", keySlotID: String = "", model: String = "") {
        self.providerID = providerID
        self.keySlotID = keySlotID
        self.model = model
    }
}

public enum ProviderSelectionResolver {
    public static func reconcile(_ state: ProviderSelectionState, profiles: [ProviderProfile]) -> ProviderSelectionState {
        let available = profiles.filter { $0.enabled }
        guard let profile = available.first(where: { $0.id == state.providerID }) ?? available.first else {
            return ProviderSelectionState()
        }
        let requestedSlot = profile.keySlots.first(where: { $0.id == state.keySlotID }) ?? profile.keySlots.first
        let selectedSlot: ProviderKeySlot?
        if let requestedSlot, !profile.selectableModels(for: requestedSlot.id).isEmpty || profile.customModelAllowed {
            selectedSlot = requestedSlot
        } else {
            selectedSlot = profile.keySlots.first(where: { !profile.selectableModels(for: $0.id).isEmpty }) ?? requestedSlot
        }
        let models = profile.selectableModels(for: selectedSlot?.id)
        let selectedModel = models.contains(state.model) ? state.model : (models.first ?? (profile.customModelAllowed ? state.model : ""))
        return ProviderSelectionState(
            providerID: profile.id,
            keySlotID: selectedSlot?.id ?? "",
            model: selectedModel
        )
    }
}

public enum ProviderCheckpointConfigurationError: Error, Equatable, CustomStringConvertible {
    case missingProvider
    case providerUnavailable(String)
    case endpointMismatch
    case invalidKeyReference
    case invalidModel(String)
    case crossProviderFallback(String)

    public var description: String {
        switch self {
        case .missingProvider: return "Checkpoint is missing a Provider identity"
        case .providerUnavailable(let id): return "Checkpoint Provider is unavailable: \(id)"
        case .endpointMismatch: return "Checkpoint Provider endpoint does not match the current Provider catalog"
        case .invalidKeyReference: return "Checkpoint Key reference is not owned by the checkpoint Provider"
        case .invalidModel(let model): return "Checkpoint model is not valid for the checkpoint Provider/Key: \(model)"
        case .crossProviderFallback(let reference): return "Checkpoint fallback Key reference is outside the checkpoint Provider: \(reference)"
        }
    }
}

public enum ProviderCheckpointConfigurationResolver {
    public static func resolve(payload: [String: String], profiles: [ProviderProfile]) throws -> ProviderConfiguration {
        guard let providerID = payload["provider.id"], !providerID.isEmpty else {
            throw ProviderCheckpointConfigurationError.missingProvider
        }
        guard let profile = profiles.first(where: { $0.id == providerID && $0.enabled }) else {
            throw ProviderCheckpointConfigurationError.providerUnavailable(providerID)
        }
        if let storedURL = payload["provider.baseURL"], !storedURL.isEmpty,
           !checkpointEndpointMatches(storedURL, profile: profile) {
            throw ProviderCheckpointConfigurationError.endpointMismatch
        }
        guard let primaryReference = payload["provider.keyReference"], !primaryReference.isEmpty,
              let slot = profile.keySlots.first(where: {
                  profile.keyReference(for: $0.id) == primaryReference
              }) else {
            throw ProviderCheckpointConfigurationError.invalidKeyReference
        }
        let model = payload["provider.model"] ?? ""
        let allowedModels = profile.selectableModels(for: slot.id)
        guard !model.isEmpty, allowedModels.contains(model) || profile.customModelAllowed else {
            throw ProviderCheckpointConfigurationError.invalidModel(model)
        }
        let providerReferences = Set(profile.keySlots.map {
            profile.keyReference(for: $0.id)
        })
        let storedFallbacks = (payload["provider.fallbackKeyReferences"] ?? "")
            .split(separator: ",")
            .map(String.init)
            .filter { !$0.isEmpty }
        for reference in storedFallbacks where !providerReferences.contains(reference) {
            throw ProviderCheckpointConfigurationError.crossProviderFallback(reference)
        }
        let ordered = profile.orderedKeyReferences(selectedKeySlotID: slot.id, model: model)
        let allowedFallbacks = storedFallbacks.filter { $0 != primaryReference && ordered.contains($0) }
        let allowFailover = profile.autoRotateKeys && payload["provider.sameProviderFailover"] == "true"
        let protocolNamesByKeyReference = Dictionary(uniqueKeysWithValues: profile.keySlots.map { candidateSlot in
            let reference = profile.keyReference(for: candidateSlot.id)
            return (reference, profile.protocolCandidates(for: model, keySlotID: candidateSlot.id).map(\.rawValue))
        })
        let reasoningEffort = ModelReasoningEffort(rawValue: payload["provider.reasoningEffort"] ?? ModelReasoningEffort.automatic.rawValue) ?? .automatic
        return ProviderConfiguration(
            name: profile.displayName,
            baseURL: profile.baseURL,
            model: model,
            apiKeyReference: primaryReference,
            providerID: profile.id,
            protocolName: profile.protocolFor(model: model, keySlotID: slot.id).rawValue,
            authModeName: profile.authMode.rawValue,
            fallbackAPIKeyReferences: allowFailover ? allowedFallbacks : [],
            fallbackProtocolNames: Array(profile.protocolCandidates(for: model, keySlotID: slot.id).dropFirst()).map(\.rawValue),
            protocolNamesByKeyReference: protocolNamesByKeyReference,
            allowSameProviderKeyFailover: allowFailover,
            reasoningEffort: reasoningEffort
        )
    }

    private static func checkpointEndpointMatches(_ storedURL: String, profile: ProviderProfile) -> Bool {
        if storedURL == profile.baseURL.absoluteString { return true }
        // AgentRouter has used both public origins over time. Keep checkpoint migration
        // provider-scoped so older sessions stored against agentrouter.org can resume on the
        // current documented co.agentrouter.org API origin without allowing arbitrary endpoint
        // substitution.
        guard profile.id == "https-agentrouter-org" else { return false }
        let allowedOrigins = Set(["https://agentrouter.org", "https://co.agentrouter.org"])
        return allowedOrigins.contains(storedURL) && allowedOrigins.contains(profile.baseURL.absoluteString)
    }
}

public enum ProviderFingerprint {
    public static func sha256(_ secret: String) -> String {
        sha256(Data(secret.utf8))
    }

    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

public struct ProviderBootstrapPayload: Codable, Equatable, Sendable {
    public struct ProviderKeys: Codable, Equatable, Sendable {
        public var providerID: String
        public var keys: [Key]

        public init(providerID: String, keys: [Key]) {
            self.providerID = providerID
            self.keys = keys
        }
    }

    public struct Key: Codable, Equatable, Sendable {
        public var slotID: String
        public var label: String
        public var secret: String
        public var fingerprint: String?

        public init(slotID: String, label: String, secret: String, fingerprint: String? = nil) {
            self.slotID = slotID
            self.label = label
            self.secret = secret
            self.fingerprint = fingerprint
        }
    }

    public var schemaVersion: Int
    public var generatedAt: Date
    public var providers: [ProviderKeys]

    public init(schemaVersion: Int = 1, generatedAt: Date = Date(), providers: [ProviderKeys]) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.providers = providers
    }

    public static func decodeBootstrap(from data: Data) throws -> ProviderBootstrapPayload {
        struct WirePayload: Decodable {
            var schemaVersion: Int
            var generatedAt: String?
            var providers: [ProviderKeys]
        }

        let wire = try JSONDecoder().decode(WirePayload.self, from: data)
        let generatedAt = wire.generatedAt.flatMap(parseBootstrapDate) ?? Date(timeIntervalSince1970: 0)
        return ProviderBootstrapPayload(schemaVersion: wire.schemaVersion, generatedAt: generatedAt, providers: wire.providers)
    }

    /// Stable across rebuild timestamps. Only actual provider/key material and schema identity
    /// participate so regenerating the same private bootstrap does not look like a key rotation.
    public var stableContentFingerprint: String {
        var canonical = "schema=\(schemaVersion)\n"
        for provider in providers.sorted(by: { $0.providerID < $1.providerID }) {
            canonical += "provider=\(provider.providerID)\n"
            for key in provider.keys.sorted(by: { $0.slotID < $1.slotID }) {
                canonical += "slot=\(key.slotID)\n"
                canonical += "secret=\(ProviderFingerprint.sha256(key.secret))\n"
            }
        }
        return ProviderFingerprint.sha256(canonical)
    }

    private static func parseBootstrapDate(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: value)
    }
}

public enum ProviderCatalog {
    public static let tabitokenID = "tabitoken"
    public static let agentRouterID = "https-agentrouter-org"

    public static func keyReference(providerID: String, keySlotID: String) -> String {
        "provider.\(providerID).key.\(keySlotID)"
    }

    public static let desktopSnapshot: [ProviderProfile] = {
        let profiles = [
            ProviderProfile(
                id: "https-api-justwoker-icu",
                displayName: "Just Worker",
                baseURL: URL(string: "https://api.justwoker.icu")!,
                protocols: [.anthropic, .openAIChat],
                preferredProtocol: .anthropic,
                authMode: .bearer,
                models: ["claude-opus-5", "claude-opus-5-thinking", "claude-opus-4-8", "claude-opus-4-8-thinking"],
                keySlots: [ProviderKeySlot(
                    id: "slot-1",
                    label: "Key 1",
                    fingerprint: "4b311d96d45555d663e567e0e82b8cddc46d90f02a834ea81a78ed716e690184",
                    models: ["claude-opus-5", "claude-opus-5-thinking", "claude-opus-4-8", "claude-opus-4-8-thinking"],
                    protocols: [.anthropic, .openAIChat],
                    modelProtocols: [
                        "claude-opus-5": [.anthropic],
                        "claude-opus-5-thinking": [.anthropic],
                        "claude-opus-4-8": [.anthropic],
                        "claude-opus-4-8-thinking": [.anthropic],
                    ]
                )],
                source: .desktopSnapshot,
                customModelAllowed: true
            ),
            ProviderProfile(
                id: agentRouterID,
                displayName: "Agent Router",
                baseURL: URL(string: "https://co.agentrouter.org")!,
                protocols: [.anthropic, .openAIChat],
                preferredProtocol: .anthropic,
                authMode: .bearer,
                models: [
                    "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6", "claude-opus-5",
                    "gpt-5.5", "gpt-5.6-sol", "kimi-k2.6", "glm-5.1", "glm-5.2", "glm-5.3",
                    "deepseek-v4-flash", "step3p5-code-alpha"
                ],
                keySlots: [ProviderKeySlot(
                    id: "slot-1",
                    label: "Key 1",
                    fingerprint: "105a3fce9a105c41472b926f6448a91be2f9726d5e074adbaaa2206f4d6dbf23",
                    models: [
                        "claude-opus-4-8", "claude-opus-4-7", "claude-opus-4-6", "claude-opus-5",
                        "gpt-5.5", "gpt-5.6-sol", "kimi-k2.6", "glm-5.1", "glm-5.2", "glm-5.3",
                        "deepseek-v4-flash", "step3p5-code-alpha"
                    ],
                    protocols: [.anthropic, .openAIChat],
                    modelProtocols: [
                        "claude-opus-4-8": [.anthropic],
                        "claude-opus-4-7": [.anthropic],
                        "claude-opus-4-6": [.anthropic],
                        "claude-opus-5": [.anthropic],
                        "gpt-5.5": [.openAIChat],
                        "gpt-5.6-sol": [.openAIChat, .anthropic],
                        "kimi-k2.6": [.openAIChat],
                        "glm-5.1": [.openAIChat],
                        "glm-5.2": [.openAIChat],
                        "glm-5.3": [.openAIChat, .anthropic],
                        "deepseek-v4-flash": [.openAIChat, .anthropic],
                        "step3p5-code-alpha": [.openAIChat],
                    ]
                )],
                source: .desktopSnapshot,
                customModelAllowed: true
            ),
        ]
        return profiles.map { profile in
            var candidate = profile
            candidate.readiness = .needsValidation
            for index in candidate.keySlots.indices {
                candidate.keySlots[index].fingerprint = ""
                candidate.keySlots[index].status = .needsValidation
                candidate.keySlots[index].modelProtocols = [:]
            }
            return candidate
        }
    }()
}
