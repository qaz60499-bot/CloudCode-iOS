import Foundation

public enum ProviderConfigurationTransactionError: Error, Equatable {
    case busy, invalidMutation, invalidRecoveryRecord
}

/// Only reference names are journaled. Credentials exist exclusively in memory and Keychain.
struct ProviderConfigurationRecoveryRecord: Codable {
    var stagedReferences: [String]
    var retiredReferences: [String]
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
    public typealias MetadataWriter = @Sendable ([ProviderProfile], URL) throws -> Void
    private let metadataURL: URL
    private let journalURL: URL
    private let writer: MetadataWriter
    private var applying = false

    public init(metadataURL: URL, writer: @escaping MetadataWriter = ProviderConfigurationTransaction.writeMetadata) {
        self.metadataURL = metadataURL
        self.journalURL = metadataURL.appendingPathExtension("transaction.json")
        self.writer = writer
    }

    public static func writeMetadata(_ profiles: [ProviderProfile], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(profiles)
        guard data.count <= 2 * 1024 * 1024 else { throw ProviderConfigurationImportError.limitExceeded }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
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
        let record = ProviderConfigurationRecoveryRecord(stagedReferences: staged.map(\.reference), retiredReferences: retired)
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
            try writer(updated, metadataURL)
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
        let recordData = try boundedRead(journalURL, maximum: 1024 * 1024)
        let record = try JSONDecoder().decode(ProviderConfigurationRecoveryRecord.self, from: recordData)
        // A damaged journal cannot ask cleanup to delete arbitrary legacy credentials.
        guard record.stagedReferences.allSatisfy({ $0.hasPrefix("provider.") && $0.contains(".revision.") }),
              record.retiredReferences.allSatisfy({ $0.hasPrefix("provider.") }) else {
            throw ProviderConfigurationTransactionError.invalidRecoveryRecord
        }
        let stored: [ProviderProfile]
        if FileManager.default.fileExists(atPath: metadataURL.path) {
            stored = try JSONDecoder().decode([ProviderProfile].self, from: boundedRead(metadataURL, maximum: 2 * 1024 * 1024))
        } else { stored = [] }
        let reachable = Set(stored.flatMap { profile in profile.keySlots.map { profile.keyReference(for: $0.id) } })
        let committed = !record.stagedReferences.isEmpty && record.stagedReferences.allSatisfy(reachable.contains)
        let garbage = committed ? record.retiredReferences : record.stagedReferences
        for reference in Set(garbage) where !reachable.contains(reference) { try vault.remove(reference) }
        try FileManager.default.removeItem(at: journalURL)
    }

    private func boundedRead(_ url: URL, maximum: Int) throws -> Data {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber, size.intValue >= 0, size.intValue <= maximum else {
            throw ProviderConfigurationTransactionError.invalidRecoveryRecord
        }
        let data = try Data(contentsOf: url)
        guard data.count <= maximum else { throw ProviderConfigurationTransactionError.invalidRecoveryRecord }
        return data
    }
}
