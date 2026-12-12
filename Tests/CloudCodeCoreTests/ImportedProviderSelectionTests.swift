import XCTest
@testable import CloudCodeCore

final class ImportedProviderSelectionTests: XCTestCase {
    func testSelectionTargetsTheRequestedImportedProviderAndItsFirstKeyAndModel() {
        let existing = profile(id: "existing", model: "old-model")
        let imported = profile(id: "imported-provider", model: "new-model")

        let selection = ProviderSelectionResolver.importedProviderSelection(
            providerID: imported.id,
            profiles: [existing, imported]
        )

        XCTAssertEqual(selection?.providerID, imported.id)
        XCTAssertEqual(selection?.keySlotID, "primary")
        XCTAssertEqual(selection?.model, "new-model")
    }

    func testSelectionRejectsMissingDisabledOrKeylessProviderInsteadOfFallingBack() {
        let existing = profile(id: "existing", model: "old-model")
        let disabled = profile(id: "disabled", model: "disabled-model", enabled: false)
        let keyless = profile(id: "keyless", model: "keyless-model", keySlots: [])

        XCTAssertNil(ProviderSelectionResolver.importedProviderSelection(providerID: "missing", profiles: [existing]))
        XCTAssertNil(ProviderSelectionResolver.importedProviderSelection(providerID: disabled.id, profiles: [existing, disabled]))
        XCTAssertNil(ProviderSelectionResolver.importedProviderSelection(providerID: keyless.id, profiles: [existing, keyless]))
    }

    private func profile(
        id: String,
        model: String,
        enabled: Bool = true,
        keySlots: [ProviderKeySlot]? = nil
    ) -> ProviderProfile {
        ProviderProfile(
            id: id,
            displayName: id,
            baseURL: URL(string: "https://example.test/v1")!,
            enabled: enabled,
            protocols: [.openAIChat],
            preferredProtocol: .openAIChat,
            authMode: .bearer,
            models: [model],
            keySlots: keySlots ?? [ProviderKeySlot(
                id: "primary",
                label: "Primary",
                fingerprint: "fingerprint",
                models: [model],
                protocols: [.openAIChat]
            )],
            source: .custom,
            customModelAllowed: false
        )
    }
}
