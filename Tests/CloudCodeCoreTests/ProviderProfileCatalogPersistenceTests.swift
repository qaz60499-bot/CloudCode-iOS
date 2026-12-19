import XCTest
@testable import CloudCodeCore

final class ProviderProfileCatalogPersistenceTests: XCTestCase {
    func testCustomProviderMetadataAboveLegacyLimitRoundTrips() throws {
        var profile = try XCTUnwrap(ProviderCatalog.desktopSnapshot.first)
        profile.source = .custom
        profile.displayName = String(repeating: "x", count: 2 * 1024 * 1024)
        let data = try ProviderProfileCatalogPersistence.encode(
            [profile],
            outputFormatting: [.prettyPrinted, .sortedKeys]
        )

        XCTAssertGreaterThan(data.count, 2 * 1024 * 1024)
        XCTAssertLessThanOrEqual(data.count, ProviderProfileCatalogPersistence.maximumBytes)
        XCTAssertEqual(try ProviderProfileCatalogPersistence.decode(data), [profile])
    }

    func testStorageLimitAcceptsBoundaryAndRejectsOverflow() throws {
        try ProviderProfileCatalogPersistence.validateByteCount(8, maximum: 8)

        XCTAssertThrowsError(try ProviderProfileCatalogPersistence.validateByteCount(9, maximum: 8)) { error in
            XCTAssertEqual(error as? ProviderProfileCatalogPersistenceError, .sizeLimitExceeded)
        }
    }

    func testDecoderRejectsOversizedCatalogBeforeParsing() {
        let oversizedData = Data(repeating: 0, count: ProviderProfileCatalogPersistence.maximumBytes + 1)

        XCTAssertThrowsError(try ProviderProfileCatalogPersistence.decode(oversizedData)) { error in
            XCTAssertEqual(error as? ProviderProfileCatalogPersistenceError, .sizeLimitExceeded)
        }
    }
}
