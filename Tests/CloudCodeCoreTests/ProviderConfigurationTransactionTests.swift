import Foundation
import Security
import XCTest
@testable import CloudCodeCore

final class ProviderConfigurationTransactionTests: XCTestCase {
    private let logical = ProviderCatalog.keyReference(providerID: "custom-transaction", keySlotID: "slot-1")

    private func profile(reference: String? = nil, endpoint: String = "https://old.example.com") -> ProviderProfile {
        ProviderProfile(id: "custom-transaction", displayName: "Transaction", baseURL: URL(string: endpoint)!,
                        protocols: [.openAIChat], preferredProtocol: .openAIChat, authMode: .bearer,
                        models: ["model-a"], keySlots: [ProviderKeySlot(id: "slot-1", label: "Key 1", fingerprint: "old",
                            status: .needsValidation, models: ["model-a"], protocols: [.openAIChat], keychainReference: reference)],
                        source: .custom, customModelAllowed: false)
    }

    private func metadataURL() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root.appendingPathComponent("custom-providers.json")
    }

    func testMetadataFailureNeverOverwritesOriginalKeyOrEndpoint() async throws {
        let url = try metadataURL()
        let old = profile()
        try ProviderConfigurationTransaction.writeMetadata([old], to: url)
        let vault = TransactionTestVault(values: [logical: "old-secret"])
        let transaction = ProviderConfigurationTransaction(metadataURL: url, writer: { _, _ in throw CocoaError(.fileWriteNoPermission) })
        do {
            _ = try await transaction.apply(profiles: [profile(endpoint: "https://new.example.com")], previousProfiles: [old],
                                           mutations: [.init(reference: logical, secret: "new-secret")], vault: vault)
            XCTFail("Metadata write should fail")
        } catch { XCTAssertEqual((error as NSError).code, CocoaError.fileWriteNoPermission.rawValue) }
        XCTAssertEqual(vault.snapshot(), [logical: "old-secret"])
        XCTAssertEqual(try ProviderConfigurationTransaction.decodeProfiles(from: Data(contentsOf: url)), [old])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathExtension("transaction.json").path))
    }

    func testCommitPublishesNewEndpointAndKeyReferenceTogetherThenRetiresOriginal() async throws {
        let url = try metadataURL()
        let oldReference = logical + ".revision.previous"
        let old = profile(reference: oldReference)
        try ProviderConfigurationTransaction.writeMetadata([old], to: url)
        let vault = TransactionTestVault(values: [oldReference: "old-secret"])
        let transaction = ProviderConfigurationTransaction(metadataURL: url)
        let result = try await transaction.apply(profiles: [profile(endpoint: "https://new.example.com")], previousProfiles: [old],
                                                mutations: [.init(reference: logical, secret: "new-secret")], vault: vault)
        let committed = try XCTUnwrap(result.profiles.first)
        let reference = committed.keyReference(for: "slot-1")
        XCTAssertNotEqual(reference, logical)
        XCTAssertNotEqual(reference, oldReference)
        XCTAssertEqual(vault.snapshot(), [reference: "new-secret"])
        XCTAssertEqual(committed.baseURL.host, "new.example.com")
        XCTAssertEqual(committed.orderedKeyReferences(selectedKeySlotID: "slot-1"), [reference])
        XCTAssertEqual(try ProviderConfigurationTransaction.decodeProfiles(from: Data(contentsOf: url)), result.profiles)
        XCTAssertFalse(result.cleanupPending)
        let metadata = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(metadata.contains("new-secret"))
        XCTAssertFalse(metadata.contains("old-secret"))
    }

    func testRecoveryAfterTerminationBeforeCommitPreservesOriginalAndRemovesStagedOnly() async throws {
        let url = try metadataURL()
        let staged = logical + ".revision.interrupted"
        let old = profile()
        try ProviderConfigurationTransaction.writeMetadata([old], to: url)
        let journal = ProviderConfigurationRecoveryRecord(stagedReferences: [staged], retiredReferences: [logical])
        try JSONEncoder().encode(journal).write(to: url.appendingPathExtension("transaction.json"))
        let vault = TransactionTestVault(values: [logical: "old-secret", staged: "new-secret"])
        try await ProviderConfigurationTransaction(metadataURL: url).recover(vault: vault)
        XCTAssertEqual(vault.snapshot(), [logical: "old-secret"])
        XCTAssertEqual(try ProviderConfigurationTransaction.decodeProfiles(from: Data(contentsOf: url)), [old])
    }

    func testRecoveryAfterTerminationAfterCommitKeepsNewKeyAndRetiresOldKey() async throws {
        let url = try metadataURL()
        let staged = logical + ".revision.committed"
        let committed = profile(reference: staged, endpoint: "https://new.example.com")
        try ProviderConfigurationTransaction.writeMetadata([committed], to: url)
        let journal = ProviderConfigurationRecoveryRecord(stagedReferences: [staged], retiredReferences: [logical])
        try JSONEncoder().encode(journal).write(to: url.appendingPathExtension("transaction.json"))
        let vault = TransactionTestVault(values: [logical: "old-secret", staged: "new-secret"])
        try await ProviderConfigurationTransaction(metadataURL: url).recover(vault: vault)
        XCTAssertEqual(vault.snapshot(), [staged: "new-secret"])
        let persisted = try ProviderConfigurationTransaction.decodeProfiles(from: Data(contentsOf: url))
        XCTAssertEqual(persisted, [committed])
    }

    func testLockedCleanupRetainsSecretFreeJournalAndCanRecoverLater() async throws {
        let url = try metadataURL()
        let old = profile()
        try ProviderConfigurationTransaction.writeMetadata([old], to: url)
        let vault = TransactionTestVault(values: [logical: "old-secret"], failRemove: true)
        let transaction = ProviderConfigurationTransaction(metadataURL: url)
        let result = try await transaction.apply(profiles: [old], previousProfiles: [old],
                                                mutations: [.init(reference: logical, secret: "new-secret")], vault: vault)
        XCTAssertTrue(result.cleanupPending)
        let journalURL = url.appendingPathExtension("transaction.json")
        let journal = try String(contentsOf: journalURL, encoding: .utf8)
        XCTAssertFalse(journal.contains("new-secret"))
        XCTAssertFalse(journal.contains("old-secret"))
        vault.allowRemoval()
        try await ProviderConfigurationTransaction(metadataURL: url).recover(vault: vault)
        XCTAssertEqual(vault.snapshot(), [result.profiles[0].keyReference(for: "slot-1"): "new-secret"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: journalURL.path))
    }

    func testDeletionWriteFailurePreservesKeysEvenWhenBuiltinWasNeverPersisted() async throws {
        let custom = profile()
        let builtin = try XCTUnwrap(ProviderCatalog.desktopSnapshot.first)
        let builtinReference = builtin.keyReference(for: builtin.keySlots[0].id)
        // Simulate the old array store: it persisted only custom providers, never built-in keys.
        for persistCustom in [false, true] {
            let url = try metadataURL()
            if persistCustom { try JSONEncoder().encode([custom]).write(to: url) }
            let vault = TransactionTestVault(values: [logical: "custom-secret", builtinReference: "builtin-secret"])
            let transaction = ProviderConfigurationTransaction(metadataURL: url, writer: { _, _ in
                throw CocoaError(.fileWriteNoPermission)
            })
            do {
                _ = try await transaction.apply(profiles: [], previousProfiles: [custom, builtin], mutations: [], vault: vault)
                XCTFail("Deletion metadata did not commit")
            } catch { XCTAssertEqual((error as NSError).code, CocoaError.fileWriteNoPermission.rawValue) }
            XCTAssertEqual(vault.snapshot(), [logical: "custom-secret", builtinReference: "builtin-secret"])
            try await ProviderConfigurationTransaction(metadataURL: url).recover(vault: vault)
            XCTAssertEqual(vault.snapshot(), [logical: "custom-secret", builtinReference: "builtin-secret"])
            if persistCustom {
                XCTAssertEqual(try ProviderConfigurationTransaction.decodeProfiles(from: Data(contentsOf: url)), [custom])
            } else { XCTAssertFalse(FileManager.default.fileExists(atPath: url.path)) }
        }
    }

    func testDeletionAndSlotRemovalCleanupRecoversAfterCommitAndValidationWrite() async throws {
        let url = try metadataURL()
        let custom = profile()
        var survivor = try XCTUnwrap(ProviderCatalog.desktopSnapshot.first)
        let survivorReference = survivor.keyReference(for: survivor.keySlots[0].id)
        let removedSlot = ProviderKeySlot(id: "obsolete-slot", label: "Obsolete", fingerprint: "")
        let removedReference = ProviderCatalog.keyReference(providerID: survivor.id, keySlotID: removedSlot.id)
        var previousSurvivor = survivor
        previousSurvivor.keySlots.append(removedSlot)
        // Includes a built-in reference missing from the legacy persisted custom-only array.
        try JSONEncoder().encode([custom]).write(to: url)
        let vault = TransactionTestVault(values: [logical: "custom-secret", survivorReference: "retained-secret",
                                                 removedReference: "removed-secret"], failRemove: true)
        let committed = try await ProviderConfigurationTransaction(metadataURL: url).apply(
            profiles: [survivor], previousProfiles: [custom, previousSurvivor], mutations: [], vault: vault
        )
        XCTAssertEqual(committed.keyCount, 0)
        XCTAssertTrue(committed.cleanupPending)
        // A later validation write changes metadata but must retain the transaction commit marker.
        survivor.readiness = .ready
        try ProviderConfigurationTransaction.writeMetadata([survivor], to: url)
        vault.allowRemoval()
        try await ProviderConfigurationTransaction(metadataURL: url).recover(vault: vault)
        XCTAssertEqual(vault.snapshot(), [survivorReference: "retained-secret"])
        XCTAssertEqual(try ProviderConfigurationTransaction.decodeProfiles(from: Data(contentsOf: url)), [survivor])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathExtension("transaction.json").path))
    }

    func testConcurrentApplyIsRejectedWhileKeyVerificationIsSuspended() async throws {
        let url = try metadataURL()
        let old = profile()
        try ProviderConfigurationTransaction.writeMetadata([old], to: url)
        let barrier = TransactionTestBarrier()
        let vault = TransactionTestVault(values: [logical: "old-secret"], barrier: barrier)
        let transaction = ProviderConfigurationTransaction(metadataURL: url)
        let mutation = ProviderKeyMutation(reference: logical, secret: "new-secret")
        let first = Task { try await transaction.apply(profiles: [old], previousProfiles: [old], mutations: [mutation], vault: vault) }
        await barrier.waitUntilEntered()
        do {
            _ = try await transaction.apply(profiles: [old], previousProfiles: [old], mutations: [mutation], vault: vault)
            XCTFail("Reentrant mutation must be rejected")
        } catch { XCTAssertEqual(error as? ProviderConfigurationTransactionError, .busy) }
        // Until commit, metadata still resolves to the original endpoint + original credential.
        XCTAssertEqual(vault.snapshot()[logical], "old-secret")
        XCTAssertEqual(try ProviderConfigurationTransaction.decodeProfiles(from: Data(contentsOf: url)), [old])
        await barrier.release()
        _ = try await first.value
    }

    @MainActor
    func testAccessLeasesExcludeMutationDuringProbeOrTaskAndUnownedReadsDuringMutation() throws {
        let access = ProviderConfigurationAccess()
        let probe = try XCTUnwrap(access.beginRead())
        XCTAssertNil(access.beginMutation(hasRunningTasks: false))
        access.end(probe)
        XCTAssertNil(access.beginMutation(hasRunningTasks: true))
        let mutation = try XCTUnwrap(access.beginMutation(hasRunningTasks: false))
        XCTAssertNil(access.beginRead())
        XCTAssertNil(access.beginMutation(hasRunningTasks: false))
        let ownedProbe = try XCTUnwrap(access.beginRead(ownedBy: mutation))
        access.end(ownedProbe)
        access.end(mutation)
        XCTAssertNotNil(access.beginMutation(hasRunningTasks: false))
    }

    func testOldProfileJSONWithoutReferenceKeepsLegacyKeyAndBuiltinsMergeWithoutDuplicates() throws {
        let old = profile()
        let data = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("keychainReference"))
        let decoded = try JSONDecoder().decode(ProviderProfile.self, from: data)
        XCTAssertEqual(decoded.keyReference(for: "slot-1"), logical)
        var overridden = try XCTUnwrap(ProviderCatalog.desktopSnapshot.first)
        overridden.keySlots[0].keychainReference = "provider.local.key.revision.test"
        let merged = ProviderConfigurationTransaction.mergingStoredProfiles([overridden, old], with: ProviderCatalog.desktopSnapshot)
        XCTAssertEqual(merged.count, ProviderCatalog.desktopSnapshot.count + 1)
        XCTAssertEqual(merged.first(where: { $0.id == overridden.id }), overridden)
    }

    func testKeychainPresenceKeepsEntitlementLockAndMissingStatesDistinct() throws {
        XCTAssertTrue(try KeychainAPIKeyVault.presence(for: errSecSuccess))
        XCTAssertFalse(try KeychainAPIKeyVault.presence(for: errSecItemNotFound))
        for status in [errSecInteractionNotAllowed, errSecAuthFailed, OSStatus(-34018)] {
            XCTAssertThrowsError(try KeychainAPIKeyVault.presence(for: status)) { error in
                XCTAssertEqual((error as NSError).domain, NSOSStatusErrorDomain)
                XCTAssertEqual((error as NSError).code, Int(status))
            }
        }
    }

    func testImportedPayloadCannotSelectAnExistingKeychainReference() throws {
        let data = Data("""
        {"schemaVersion":2,"providers":[{"providerID":"custom-transaction","displayName":"Imported",
        "baseURL":"https://new.example.com","protocols":["openai_chat"],"preferredProtocol":"openai_chat",
        "authMode":"bearer","models":["model-a"],"keys":[{"slotID":"slot-1","label":"Key 1",
        "secret":"imported-secret","models":["model-a"],"protocols":["openai_chat"],
        "keychainReference":"provider.someone-else.key.slot-1"}]}]}
        """.utf8)
        let plan = try ProviderConfigurationTransfer.plan(data: data, profiles: [])
        XCTAssertNil(plan.profiles[0].keySlots[0].keychainReference)
        XCTAssertEqual(plan.mutations[0].reference, logical)
    }

    func testProductionCatalogIsIdenticalAcrossBuildConfigurationsAndDoesNotClaimVerifiedKeys() {
        XCTAssertEqual(Set(ProviderCatalog.desktopSnapshot.map(\.id)), ["https-api-justwoker-icu", ProviderCatalog.agentRouterID])
        XCTAssertTrue(ProviderCatalog.desktopSnapshot.allSatisfy { $0.readiness == .needsValidation })
        XCTAssertTrue(ProviderCatalog.desktopSnapshot.flatMap(\.keySlots).allSatisfy {
            $0.status == .needsValidation && $0.fingerprint.isEmpty && $0.modelProtocols.isEmpty && $0.keychainReference == nil
        })
    }
}

private final class TransactionTestVault: MutableAPIKeyVault, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String]
    private var failRemove: Bool
    private let barrier: TransactionTestBarrier?

    init(values: [String: String], failRemove: Bool = false, barrier: TransactionTestBarrier? = nil) {
        self.values = values
        self.failRemove = failRemove
        self.barrier = barrier
    }
    func set(_ value: String, for reference: String) throws {
        lock.lock(); defer { lock.unlock() }
        values[reference] = value
    }
    func remove(_ reference: String) throws {
        lock.lock(); defer { lock.unlock() }
        if failRemove { throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecInteractionNotAllowed)) }
        values.removeValue(forKey: reference)
    }
    func key(for reference: String) async throws -> String {
        if let barrier { await barrier.pause() }
        guard let value = snapshot()[reference] else { throw ProviderError.missingAPIKey }
        return value
    }
    func snapshot() -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        return values
    }
    func allowRemoval() {
        lock.lock(); defer { lock.unlock() }
        failRemove = false
    }
}

private actor TransactionTestBarrier {
    private var entered = false
    private var released = false
    private var enteredWaiter: CheckedContinuation<Void, Never>?
    private var blocked: CheckedContinuation<Void, Never>?

    func pause() async {
        entered = true
        enteredWaiter?.resume()
        enteredWaiter = nil
        if !released { await withCheckedContinuation { blocked = $0 } }
    }
    func waitUntilEntered() async {
        if !entered { await withCheckedContinuation { enteredWaiter = $0 } }
    }
    func release() {
        released = true
        blocked?.resume()
        blocked = nil
    }
}
