import Foundation

public enum ProviderConfigurationTransactionError: Error, Equatable {
    case busy, invalidMutation, invalidRecoveryRecord
}

/// Only reference names are journaled. Credentials exist exclusively in memory and Keychain.
struct ProviderConfigurationRecoveryRecord: Codable {
    var stagedReferences: [String]
    var retiredReferences: [String]
    var transactionID: UUID? = nil
}

private struct ProviderConfigurationMetadata: Codable {
    var schemaVersion = 1
    var transactionID: UUID?
    var profiles: [ProviderProfile]
}

public struct ProviderConfigurationCommit: Sendable {
    public let profiles: [ProviderProfile]
    public let keyCount: Int
    /// A committed transaction remains successful if deferred Keychain cleanup is unavailable.
    public let cleanupPending: Bool
}

/// Reuses custom-providers.json. Its atomic replacement is the sole commit point for endpoints,
/// scopes and versioned Key references. No pre-commit operation overwrites an existing credential.
public actor ProviderConfigurationTransaction {
    public typealias MetadataWriter = @Sendable (Data, URL) throws -> Void
    private let metadataURL: URL
    private let journalURL: URL
    private let writer: MetadataWriter
    private var applying = false

    public init(metadataURL: URL, writer: @escaping MetadataWriter = ProviderConfigurationTransaction.writeMetadataData) {
        self.metadataURL = metadataURL
        self.journalURL = metadataURL.appendingPathExtension("transaction.json")
        self.writer = writer
    }

    public static func writeMetadata(_ profiles: [ProviderProfile], to url: URL) throws {
        // Subsequent validation writes must preserve the durable commit marker until deferred
        // cleanup succeeds. An empty profile array cannot by itself prove a deletion committed.
        let transactionID: UUID?
        if FileManager.default.fileExists(atPath: url.path) { transactionID = try readMetadata(at: url).transactionID }
        else { transactionID = nil }
        try writeMetadataData(encodeMetadata(profiles, transactionID: transactionID), to: url)
    }

    public static func decodeProfiles(from data: Data) throws -> [ProviderProfile] {
        try decodeMetadata(data).profiles
    }

    private static func encodeMetadata(_ profiles: [ProviderProfile], transactionID: UUID?) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(ProviderConfigurationMetadata(transactionID: transactionID, profiles: profiles))
    }

    public static func writeMetadataData(_ data: Data, to url: URL) throws {
        guard data.count <= 2 * 1024 * 1024 else { throw ProviderConfigurationImportError.limitExceeded }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private static func decodeMetadata(_ data: Data) throws -> ProviderConfigurationMetadata {
        if let legacy = try? JSONDecoder().decode([ProviderProfile].self, from: data) {
            return ProviderConfigurationMetadata(transactionID: nil, profiles: legacy)
        }
        let metadata = try JSONDecoder().decode(ProviderConfigurationMetadata.self, from: data)
        guard metadata.schemaVersion == 1 else { throw ProviderConfigurationTransactionError.invalidRecoveryRecord }
        return metadata
    }

    private static func readMetadata(at url: URL) throws -> ProviderConfigurationMetadata {
        try decodeMetadata(boundedRead(url, maximum: 2 * 1024 * 1024))
    }

    public static func mergingStoredProfiles(_ stored: [ProviderProfile], with catalog: [ProviderProfile]) -> [ProviderProfile] {
        let storedIDs = Set(stored.map(\.id))
        return catalog.filter { !storedIDs.contains($0.id) } + stored
    }

    public func apply(profiles: [ProviderProfile], previousProfiles: [ProviderProfile], mutations: [ProviderKeyMutation], vault: MutableAPIKeyVault) async throws -> ProviderConfigurationCommit {
        guard !applying else { throw ProviderConfigurationTransactionError.busy }
        applying = true
        defer { applying = false }
        // Retry unfinished cleanup before creating another journal; never overwrite recovery state.
        try recoverNow(vault: vault)

        var updated = profiles
        var seen = Set<String>()
        var staged: [ProviderKeyMutation] = []
        var retired: [String] = []
        for mutation in mutations {
            guard !mutation.secret.isEmpty, seen.insert(mutation.reference).inserted else {
                throw ProviderConfigurationTransactionError.invalidMutation
            }
            let matches = updated.indices.flatMap { providerIndex in
                updated[providerIndex].keySlots.indices.compactMap { slotIndex -> (Int, Int)? in
                    let slot = updated[providerIndex].keySlots[slotIndex]
                    return ProviderCatalog.keyReference(providerID: updated[providerIndex].id, keySlotID: slot.id) == mutation.reference
                        ? (providerIndex, slotIndex) : nil
                }
            }
            guard matches.count == 1, let (providerIndex, slotIndex) = matches.first else {
                throw ProviderConfigurationTransactionError.invalidMutation
            }
            let slot = updated[providerIndex].keySlots[slotIndex]
            let previous = previousProfiles.first(where: { $0.id == updated[providerIndex].id })
            retired.append(previous?.keyReference(for: slot.id) ?? updated[providerIndex].keyReference(for: slot.id))
            let reference = mutation.reference + ".revision." + UUID().uuidString.lowercased()
            updated[providerIndex].keySlots[slotIndex].keychainReference = reference
            staged.append(ProviderKeyMutation(reference: reference, secret: mutation.secret))
        }
        let survivingReferences = Set(updated.flatMap { profile in profile.keySlots.map { profile.keyReference(for: $0.id) } })
        // Includes removed providers/slots, even when this operation does not install any new Key.
        retired += previousProfiles.flatMap { profile in profile.keySlots.map { profile.keyReference(for: $0.id) } }
            .filter { !survivingReferences.contains($0) }
        let transactionID = UUID()
        let record = ProviderConfigurationRecoveryRecord(stagedReferences: staged.map(\.reference), retiredReferences: retired,
                                                        transactionID: transactionID)
        try FileManager.default.createDirectory(at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: journalURL, options: .atomic)
        do {
            for item in staged {
                try Task.checkCancellation()
                try vault.set(item.secret, for: item.reference)
                guard try await vault.key(for: item.reference) == item.secret else {
                    throw ProviderKeyProvisioningError.verificationFailed(item.reference)
                }
            }
            try Task.checkCancellation()
            try writer(Self.encodeMetadata(updated, transactionID: transactionID), metadataURL)
        } catch {
            // Recovery consults the actual atomic metadata file, including after a failed write.
            // If cleanup is locked/unavailable, the journal is retained for the next explicit write.
            try? recoverNow(vault: vault)
            throw error
        }
        var cleanupPending = false
        do { try recoverNow(vault: vault) } catch { cleanupPending = true }
        return ProviderConfigurationCommit(profiles: updated, keyCount: staged.count, cleanupPending: cleanupPending)
    }

    public func recover(vault: MutableAPIKeyVault) throws {
        guard !applying else { throw ProviderConfigurationTransactionError.busy }
        try recoverNow(vault: vault)
    }

    private func recoverNow(vault: MutableAPIKeyVault) throws {
        guard FileManager.default.fileExists(atPath: journalURL.path) else { return }
        let recordData = try Self.boundedRead(journalURL, maximum: 1024 * 1024)
        let record = try JSONDecoder().decode(ProviderConfigurationRecoveryRecord.self, from: recordData)
        // A damaged journal cannot ask cleanup to delete arbitrary legacy credentials.
        guard record.stagedReferences.allSatisfy({ $0.hasPrefix("provider.") && $0.contains(".revision.") }),
              record.retiredReferences.allSatisfy({ $0.hasPrefix("provider.") }) else {
            throw ProviderConfigurationTransactionError.invalidRecoveryRecord
        }
        let metadata: ProviderConfigurationMetadata
        if FileManager.default.fileExists(atPath: metadataURL.path) {
            metadata = try Self.readMetadata(at: metadataURL)
        } else { metadata = ProviderConfigurationMetadata(transactionID: nil, profiles: []) }
        let reachable = Set(metadata.profiles.flatMap { profile in profile.keySlots.map { profile.keyReference(for: $0.id) } })
        let committed: Bool
        if let transactionID = record.transactionID { committed = metadata.transactionID == transactionID }
        else { committed = !record.stagedReferences.isEmpty && record.stagedReferences.allSatisfy(reachable.contains) }
        let garbage = committed ? record.retiredReferences : record.stagedReferences
        for reference in Set(garbage) where !reachable.contains(reference) { try vault.remove(reference) }
        try FileManager.default.removeItem(at: journalURL)
    }

    private static func boundedRead(_ url: URL, maximum: Int) throws -> Data {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber, size.intValue >= 0, size.intValue <= maximum else {
            throw ProviderConfigurationTransactionError.invalidRecoveryRecord
        }
        let data = try Data(contentsOf: url)
        guard data.count <= maximum else { throw ProviderConfigurationTransactionError.invalidRecoveryRecord }
        return data
    }
}
