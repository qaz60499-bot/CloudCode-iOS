import Foundation
import XCTest
@testable import CloudCodeCore

final class ProviderConfigurationTransferTests: XCTestCase {
    private typealias Object = [String: Any]
    private let syntheticSecret = "synthetic-import-secret-only"

    func testNewProviderProducesReviewableUnverifiedPlanWithoutChangingOriginalProfiles() throws {
        let existing = profile(id: "unrelated")
        let data = try document([provider()])
        let plan = try ProviderConfigurationTransfer.plan(data: data, profiles: [existing])
        XCTAssertEqual(plan.originalProfiles, [existing])
        XCTAssertEqual(plan.profiles.first, existing)
        let imported = try XCTUnwrap(plan.profiles.last)
        XCTAssertEqual(imported.id, "imported-fixture")
        XCTAssertEqual(imported.source, .custom)
        XCTAssertEqual(imported.readiness, .needsValidation)
        XCTAssertEqual(imported.keySlots[0].status, .needsValidation)
        XCTAssertTrue(imported.keySlots[0].modelProtocols.isEmpty)
        XCTAssertFalse(imported.customModelAllowed)
        XCTAssertEqual(plan.mutations, [ProviderKeyMutation(
            reference: ProviderCatalog.keyReference(providerID: imported.id, keySlotID: "slot-1"), secret: syntheticSecret
        )])
        let summary = try XCTUnwrap(plan.summaries.first)
        XCTAssertEqual(summary.id, imported.id)
        XCTAssertEqual(summary.baseURL, imported.baseURL)
        XCTAssertEqual(summary.displayName, imported.displayName)
        XCTAssertEqual(summary.keyCount, 1)
        XCTAssertEqual(summary.modelCount, 1)
        XCTAssertTrue(summary.isNew)
        XCTAssertFalse(summary.endpointChanged)
    }

    func testTwoKeysKeepIndependentModelAndProtocolScopesThroughRouting() throws {
        let row = provider(models: ["alpha", "beta"], protocols: ["openai_chat", "anthropic"], keys: [
            key(models: ["alpha"], protocols: ["openai_chat"]),
            key(id: "slot-2", models: ["beta"], protocols: ["anthropic"])
        ])
        let imported = try plan([row]).profiles[0]
        XCTAssertEqual(imported.selectableModels(for: "slot-1"), ["alpha"])
        XCTAssertEqual(imported.selectableModels(for: "slot-2"), ["beta"])
        XCTAssertEqual(imported.safeProtocolCandidates(for: "alpha", keySlotID: "slot-1"), [.openAIChat])
        XCTAssertEqual(imported.protocolCandidates(for: "beta", keySlotID: "slot-2"), [.anthropic])
        XCTAssertEqual(imported.orderedKeyReferences(selectedKeySlotID: "slot-1", model: "beta"), [
            ProviderCatalog.keyReference(providerID: imported.id, keySlotID: "slot-2")
        ])
    }

    func testReplacingCustomKeyClearsPriorVerificationAndUpdatesFingerprint() throws {
        let original = profile()
        let result = try plan([provider()], profiles: [original])
        XCTAssertEqual(result.originalProfiles[0].keySlots[0].status, .verified)
        XCTAssertEqual(result.originalProfiles[0].keySlots[0].modelProtocols, ["alpha": [.openAIChat]])
        XCTAssertEqual(result.profiles.count, 1)
        XCTAssertEqual(result.profiles[0].keySlots[0].fingerprint, ProviderFingerprint.sha256(syntheticSecret))
        XCTAssertTrue(result.profiles[0].keySlots[0].modelProtocols.isEmpty)
        XCTAssertEqual(result.profiles[0].readiness, .needsValidation)
        XCTAssertFalse(result.summaries[0].isNew)
    }

    func testOmittedKeyRetainsOldScopeWithoutGainingNewModelsOrProtocols() throws {
        var original = profile()
        original.keySlots.append(ProviderKeySlot(id: "retained", label: "Retained", fingerprint: "old-fingerprint"))
        let row = provider(models: ["beta"], protocols: ["anthropic"], keys: [
            key(models: ["beta"], protocols: ["anthropic"])
        ])
        let result = try plan([row], profiles: [original])
        let retained = try XCTUnwrap(result.profiles[0].keySlots.first { $0.id == "retained" })
        XCTAssertEqual(retained.fingerprint, "old-fingerprint")
        XCTAssertEqual(retained.models, ["alpha"])
        XCTAssertEqual(retained.protocols, [.openAIChat])
        XCTAssertEqual(retained.status, .needsValidation)
        XCTAssertEqual(result.profiles[0].models, ["beta", "alpha"])
        XCTAssertEqual(result.mutations.count, 1)
        XCTAssertEqual(result.summaries[0].keyCount, 1)
    }

    func testEndpointOrAuthChangeCannotCarryOmittedOldKeys() throws {
        var original = profile()
        original.keySlots.append(ProviderKeySlot(id: "retained", label: "Retained", fingerprint: "old"))
        var changedURL = provider()
        changedURL["baseURL"] = "https://different.example.com/v1"
        assertFailure([changedURL], profiles: [original], equals: .retainedKeyConflict)
        var changedAuth = provider()
        changedAuth["authMode"] = "both"
        assertFailure([changedAuth], profiles: [original], equals: .retainedKeyConflict)
    }

    func testExplicitReplacementOfAllKeysAllowsEndpointChangeButNeverRetainsVerification() throws {
        var row = provider()
        row["baseURL"] = "https://different.example.com/v1"
        let result = try plan([row], profiles: [profile()])
        XCTAssertTrue(result.summaries[0].endpointChanged)
        XCTAssertEqual(result.profiles[0].baseURL.host, "different.example.com")
        XCTAssertTrue(result.profiles[0].keySlots[0].modelProtocols.isEmpty)
        XCTAssertEqual(result.mutations.count, 1)
    }

    func testV2RejectsEveryExistingNonCustomProfileSource() {
        for source in [ProviderSource.builtIn, .bootstrap, .desktopSnapshot] {
            assertFailure([provider()], profiles: [profile(source: source)], equals: .profileConflict)
        }
    }

    func testDuplicateProviderSlotAndCurrentProfileIDsFailClosed() {
        assertFailure([provider(), provider()], equals: .duplicateIdentifier)
        assertFailure([provider(keys: [key(), key()])], equals: .duplicateIdentifier)
        assertFailure([provider()], profiles: [profile(), profile()], equals: .duplicateIdentifier)
    }

    func testSafeIdentifiersAreStrictAndBounded() throws {
        for identifier in ["", " space", "bad/id", "bad:key", "bad\nvalue", "中文", String(repeating: "a", count: 129)] {
            assertFailure([provider(id: identifier)], equals: .invalidIdentifier)
            assertFailure([provider(keys: [key(id: identifier)])], equals: .invalidIdentifier)
        }
        _ = try plan([provider(id: String(repeating: "a", count: 128), keys: [key(id: "A.b_c-1")])])
    }

    func testDistinctIDsCannotAliasTheSameKeychainReference() {
        let first = provider(id: "a", keys: [key(id: "b.key.c")])
        let second = provider(id: "a.key.b", keys: [key(id: "c")])
        assertFailure([first, second], equals: .duplicateIdentifier)
    }

    func testRejectsUnsafeOrAmbiguousEndpoints() {
        let endpoints = [
            "http://api.example.com", "/v1", "https:///v1", "https://user:synthetic@api.example.com",
            "https://api.example.com?token=synthetic", "https://api.example.com#fragment",
            "https://localhost/v1", "https://LOCALHOST./v1", "https://sub.localhost/v1",
            "https://localhost.localdomain", "https://127.0.0.1", "https://127.123.45.6", "https://0.0.0.0",
            "https://127.1", "https://2130706433", "https://0x7f000001", "https://0x7f.0.0.1", "https://0177.0.0.1",
            "https://[::1]", "https://[0:0:0:0:0:0:0:1]", "https://[::]",
            "https://[::ffff:127.0.0.1]", "https://[::ffff:7f00:1]", "https://[::127.0.0.1]",
            "https://[::ffff:0.0.0.0]", "https://api.example.com:0", "https://api.example.com:65536",
            " https://api.example.com", "https://api.example.com\\@localhost", "https://api.example.com/with space"
        ]
        for endpoint in endpoints {
            var row = provider()
            row["baseURL"] = endpoint
            assertFailure([row], equals: .invalidEndpoint)
        }
    }

    func testValidHTTPSPathsPortsAndPublicIPAddressesAreAcceptedWithoutRequests() throws {
        for endpoint in ["https://api.example.com/v1", "https://api.example.com:8443/api", "https://8.8.8.8/v1",
                         "https://[2606:4700:4700::1111]/v1", "https://0x-gateway.example.com/v1", "https://0xbeef.example.com/v1"] {
            var row = provider()
            row["baseURL"] = endpoint
            XCTAssertEqual(try plan([row]).profiles[0].baseURL.absoluteString, endpoint)
        }
    }

    func testEachV2ProviderFieldAndEachKeyScopeAreRequired() {
        for field in ["providerID", "displayName", "baseURL", "protocols", "preferredProtocol", "authMode", "models", "keys"] {
            var row = provider()
            row.removeValue(forKey: field)
            assertFailure([row], equals: .invalidDocument)
        }
        for field in ["slotID", "label", "secret", "models", "protocols"] {
            var item = key()
            item.removeValue(forKey: field)
            assertFailure([provider(keys: [item])], equals: .invalidDocument)
        }
    }

    func testUnknownProtocolAuthModeAndUnsupportedSchemaAreRejected() throws {
        var row = provider()
        row["protocols"] = ["unknown-protocol"]
        assertFailure([row], equals: .invalidDocument)
        row = provider()
        row["authMode"] = "query-token"
        assertFailure([row], equals: .invalidDocument)
        XCTAssertThrowsError(try ProviderConfigurationTransfer.plan(data: document([provider()], version: 3), profiles: [])) {
            XCTAssertEqual($0 as? ProviderConfigurationImportError, .unsupportedVersion)
        }
    }

    func testModelAndProtocolScopeCannotExceedDeclaredOrCoveredCatalog() {
        assertFailure([provider(keys: [key(models: ["beta"])])], equals: .invalidCatalog)
        assertFailure([provider(keys: [key(protocols: ["anthropic"])])], equals: .invalidCatalog)
        assertFailure([provider(models: ["alpha", "unscoped"])], equals: .invalidCatalog)
        assertFailure([provider(protocols: ["openai_chat", "anthropic"])], equals: .invalidCatalog)
        assertFailure([provider(models: ["alpha", "alpha"])], equals: .invalidCatalog)
        assertFailure([provider(protocols: ["openai_chat", "openai_chat"])], equals: .invalidCatalog)
        var row = provider()
        row["preferredProtocol"] = "anthropic"
        assertFailure([row], equals: .invalidCatalog)
        assertFailure([provider(keys: [key(protocols: [])])], equals: .invalidCatalog)
        assertFailure([provider(keys: [key(models: [])])], equals: .invalidDocument)
    }

    func testFingerprintChecksDeclaredSecretAndDoesNotTrustClaimedStatus() throws {
        var item = key()
        item["fingerprint"] = ProviderFingerprint.sha256(syntheticSecret).uppercased()
        item["status"] = "verified"
        item["modelProtocols"] = ["alpha": ["anthropic"]]
        var row = provider(keys: [item])
        row["readiness"] = "READY"
        row["source"] = "built_in"
        let imported = try plan([row]).profiles[0]
        XCTAssertEqual(imported.keySlots[0].status, .needsValidation)
        XCTAssertEqual(imported.source, .custom)
        XCTAssertTrue(imported.keySlots[0].modelProtocols.isEmpty)
        item["fingerprint"] = String(repeating: "0", count: 64)
        assertFailure([provider(keys: [item])], equals: .fingerprintMismatch)
    }

    func testEmptyWhitespaceControlAndOversizedCredentialsAreRejected() throws {
        for secret in ["", " ", "fake key", "fake\nkey", "fake\u{0000}key"] {
            assertFailure([provider(keys: [key(secret: secret)])], equals: .invalidCredential)
        }
        _ = try plan([provider(keys: [key(secret: String(repeating: "x", count: 16_384))])])
        assertFailure([provider(keys: [key(secret: String(repeating: "x", count: 16_385))])], equals: .limitExceeded)
    }

    func testProviderAndKeyCountBounds() throws {
        _ = try plan((0..<64).map { provider(id: "fixture-\($0)") })
        assertFailure((0..<65).map { provider(id: "fixture-\($0)") }, equals: .limitExceeded)
        _ = try plan([provider(keys: (0..<32).map { key(id: "slot-\($0)") })])
        assertFailure([provider(keys: (0..<33).map { key(id: "slot-\($0)") })], equals: .limitExceeded)
        assertFailure([], equals: .invalidDocument)
        assertFailure([provider(keys: [])], equals: .invalidDocument)
    }

    func testModelCountBounds() throws {
        let models = (0..<4_096).map { "model-\($0)" }
        _ = try plan([provider(models: models, keys: [key(models: models)])])
        let oversized = models + ["model-overflow"]
        assertFailure([provider(models: oversized, keys: [key(models: oversized)])], equals: .limitExceeded)
    }

    func testInputByteLimitIsCheckedBeforeParsing() throws {
        var data = try document([provider()])
        data.append(Data(repeating: 0x20, count: 1_048_576 - data.count))
        _ = try ProviderConfigurationTransfer.plan(data: data, profiles: [])
        data.append(0x20)
        XCTAssertThrowsError(try ProviderConfigurationTransfer.plan(data: data, profiles: [])) {
            XCTAssertEqual($0 as? ProviderConfigurationImportError, .limitExceeded)
        }
    }

    func testMalformedDocumentErrorsNeverExposeParserContextOrCredentials() {
        for input in ["", "{\"secret\":\"synthetic-sensitive-parser-marker\"", "null", "[]", "{\"schemaVersion\":\"synthetic-sensitive-parser-marker\"}"] {
            XCTAssertThrowsError(try ProviderConfigurationTransfer.plan(data: Data(input.utf8), profiles: [])) { error in
                XCTAssertEqual(error as? ProviderConfigurationImportError, .invalidDocument)
                XCTAssertFalse(error.localizedDescription.contains("synthetic-sensitive-parser-marker"))
                XCTAssertFalse(String(describing: error).contains("synthetic-sensitive-parser-marker"))
            }
        }
    }

    func testLegacyImportRetainsProviderAndModelMetadataButRequiresRevalidation() throws {
        let original = profile(source: .builtIn)
        let data = try document([legacyProvider()], version: 1)
        let result = try ProviderConfigurationTransfer.plan(data: data, profiles: [original])
        let imported = result.profiles[0]
        XCTAssertEqual(imported.source, .builtIn)
        XCTAssertEqual(imported.baseURL, original.baseURL)
        XCTAssertEqual(imported.models, original.models)
        XCTAssertEqual(imported.keySlots[0].models, original.keySlots[0].models)
        XCTAssertEqual(imported.keySlots[0].protocols, original.keySlots[0].protocols)
        XCTAssertEqual(imported.keySlots[0].label, original.keySlots[0].label)
        XCTAssertEqual(imported.keySlots[0].status, .needsValidation)
        XCTAssertEqual(imported.readiness, .needsValidation)
        XCTAssertTrue(imported.keySlots[0].modelProtocols.isEmpty)
        XCTAssertEqual(result.mutations[0].secret, syntheticSecret)
    }

    func testLegacyImportNeverSilentlySkipsUnknownOrDisabledTargets() throws {
        var disabled = profile()
        disabled.enabled = false
        for (rows, profiles) in [
            ([legacyProvider(id: "unknown")], [profile()]),
            ([legacyProvider()], [disabled]),
            ([legacyProvider(keys: [key(id: "unknown")])], [profile()]),
            ([legacyProvider(), legacyProvider(id: "unknown")], [profile()])
        ] {
            XCTAssertThrowsError(try ProviderConfigurationTransfer.plan(data: document(rows, version: 1), profiles: profiles)) {
                XCTAssertEqual($0 as? ProviderConfigurationImportError, .unknownLegacyTarget)
            }
        }
    }

    func testLegacyDuplicateTargetsAndFingerprintMismatchAreRejected() throws {
        for rows in [[legacyProvider(), legacyProvider()], [legacyProvider(keys: [key(), key()])]] {
            XCTAssertThrowsError(try ProviderConfigurationTransfer.plan(data: document(rows, version: 1), profiles: [profile()])) {
                XCTAssertEqual($0 as? ProviderConfigurationImportError, .duplicateIdentifier)
            }
        }
        var item = key()
        item["fingerprint"] = "invalid-synthetic-fingerprint"
        XCTAssertThrowsError(try ProviderConfigurationTransfer.plan(data: document([legacyProvider(keys: [item])], version: 1), profiles: [profile()])) {
            XCTAssertEqual($0 as? ProviderConfigurationImportError, .fingerprintMismatch)
        }
    }

    func testProfileSerializationContainsOnlyNonsecretMetadata() throws {
        let result = try plan([provider()])
        let encoded = try JSONEncoder().encode(result.profiles)
        let json = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertFalse(json.contains(syntheticSecret))
        XCTAssertFalse(json.contains("\"secret\""))
        XCTAssertTrue(json.contains(ProviderFingerprint.sha256(syntheticSecret)))
        XCTAssertEqual(result.mutations[0].secret, syntheticSecret)
    }

    func testSourceFingerprintIdentifiesExactImportedBytesIncludingContentChanges() throws {
        let data = try document([provider()])
        let first = try ProviderConfigurationTransfer.plan(data: data, profiles: [])
        let second = try ProviderConfigurationTransfer.plan(data: data, profiles: [])
        XCTAssertEqual(first.sourceFingerprint, ProviderFingerprint.sha256(data))
        XCTAssertEqual(first.sourceFingerprint, second.sourceFingerprint)
        let reformatted = try ProviderConfigurationTransfer.plan(data: data + Data("\n".utf8), profiles: [])
        XCTAssertNotEqual(first.sourceFingerprint, reformatted.sourceFingerprint)
        let changed = try plan([provider(keys: [key(secret: "synthetic-second-secret")])])
        XCTAssertNotEqual(first.sourceFingerprint, changed.sourceFingerprint)
    }

    private func key(id: String = "slot-1", models: [String] = ["alpha"], protocols: [String] = ["openai_chat"], secret: String? = nil) -> Object {
        ["slotID": id, "label": "Fixture Key", "secret": secret ?? syntheticSecret, "models": models, "protocols": protocols]
    }

    private func provider(id: String = "imported-fixture", models: [String] = ["alpha"], protocols: [String] = ["openai_chat"], keys: [Object]? = nil) -> Object {
        ["providerID": id, "displayName": "Fixture Provider", "baseURL": "https://api.example.com/v1",
         "protocols": protocols, "preferredProtocol": protocols.first ?? "openai_chat", "authMode": "bearer",
         "models": models, "keys": keys ?? [key()]]
    }

    private func legacyProvider(id: String = "imported-fixture", keys: [Object]? = nil) -> Object {
        ["providerID": id, "keys": keys ?? [key()]]
    }

    private func document(_ rows: [Object], version: Int = 2) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["schemaVersion": version, "providers": rows], options: [.sortedKeys])
    }

    private func plan(_ rows: [Object], profiles: [ProviderProfile] = []) throws -> ProviderConfigurationImportPlan {
        try ProviderConfigurationTransfer.plan(data: document(rows), profiles: profiles)
    }

    private func assertFailure(_ rows: [Object], profiles: [ProviderProfile] = [], equals expected: ProviderConfigurationImportError, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try plan(rows, profiles: profiles), file: file, line: line) {
            XCTAssertEqual($0 as? ProviderConfigurationImportError, expected, file: file, line: line)
        }
    }

    private func profile(id: String = "imported-fixture", source: ProviderSource = .custom) -> ProviderProfile {
        ProviderProfile(
            id: id, displayName: "Existing Fixture", baseURL: URL(string: "https://api.example.com/v1")!,
            protocols: [.openAIChat], preferredProtocol: .openAIChat, authMode: .bearer, models: ["alpha"],
            keySlots: [ProviderKeySlot(id: "slot-1", label: "Original Label", fingerprint: ProviderFingerprint.sha256("synthetic-original"),
                                       models: ["alpha"], protocols: [.openAIChat], modelProtocols: ["alpha": [.openAIChat]])],
            source: source, customModelAllowed: false
        )
    }
}
