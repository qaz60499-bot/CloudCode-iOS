import XCTest
@testable import CloudCodeCore

final class SiriRequestHandoffTests: XCTestCase {
    func testOneShotHandoffRoundTripsUnicodeRequest() throws {
        let (store, suiteName) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let issuedAt = Date(timeIntervalSince1970: 1_800_000_000)

        let url = try store.stage("  查一下本机可用的文件工具  ", at: issuedAt)

        XCTAssertEqual(store.consume(from: url, at: issuedAt.addingTimeInterval(1)), "查一下本机可用的文件工具")
        XCTAssertNil(store.consume(from: url, at: issuedAt.addingTimeInterval(2)))
    }

    func testForgedTokenDoesNotConsumePendingRequest() throws {
        let (store, suiteName) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let issuedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let validURL = try store.stage("read-only request", at: issuedAt)
        var forgedComponents = URLComponents(url: validURL, resolvingAgainstBaseURL: false)!
        forgedComponents.queryItems = [URLQueryItem(name: "token", value: UUID().uuidString)]

        XCTAssertNil(store.consume(from: forgedComponents.url!, at: issuedAt))
        XCTAssertEqual(store.consume(from: validURL, at: issuedAt), "read-only request")
    }

    func testExpiredHandoffIsRejectedAndConsumed() throws {
        let (store, suiteName) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let issuedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let url = try store.stage("read-only request", at: issuedAt)

        XCTAssertNil(store.consume(from: url, at: issuedAt.addingTimeInterval(SiriRequestHandoff.lifetime + 1)))
        XCTAssertNil(store.consume(from: url, at: issuedAt.addingTimeInterval(1)))
    }

    func testExpiredHandoffReturnsAVisibleFailureReason() throws {
        let (store, suiteName) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let issuedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let url = try store.stage("read-only request", at: issuedAt)

        XCTAssertEqual(
            store.consumeResult(from: url, at: issuedAt.addingTimeInterval(SiriRequestHandoff.lifetime + 1)),
            .failure(.expired)
        )
        XCTAssertTrue(SiriRequestHandoffFailure.expired.localizedDescription.contains("未发送"))
        XCTAssertNil(store.consume(from: url, at: issuedAt.addingTimeInterval(1)))
    }

    func testMalformedTokenDoesNotConsumePendingRequest() throws {
        let (store, suiteName) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let validURL = try store.stage("read-only request")
        var malformed = URLComponents(url: validURL, resolvingAgainstBaseURL: false)!
        malformed.queryItems = [URLQueryItem(name: "token", value: "not-a-uuid")]

        XCTAssertEqual(store.consumeResult(from: malformed.url!), .failure(.invalidURL))
        XCTAssertEqual(store.consume(from: validURL), "read-only request")
    }

    func testRejectsEmptyAndOversizedRequests() {
        let (store, suiteName) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        XCTAssertThrowsError(try store.stage(" \n\t "))
        XCTAssertThrowsError(try store.stage(String(repeating: "a", count: SiriRequestHandoff.maximumRequestCharacters + 1)))
    }

    private func makeStore() -> (SiriRequestHandoffStore, String) {
        let suiteName = "SiriRequestHandoffTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (SiriRequestHandoffStore(defaults: defaults), suiteName)
    }
}
