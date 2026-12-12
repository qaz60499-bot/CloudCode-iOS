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

        XCTAssertEqual(
            store.consumeResult(from: url, at: issuedAt.addingTimeInterval(SiriRequestHandoff.lifetime + 1)),
            .expired
        )
        XCTAssertEqual(store.consumeResult(from: url, at: issuedAt.addingTimeInterval(1)), .invalidOrMissingTicket)
    }

    func testPendingHandoffCanBeConsumedWithoutOpeningURLAndOnlyOnce() throws {
        let (store, suiteName) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let issuedAt = Date(timeIntervalSince1970: 1_800_000_000)

        _ = try store.stage("shortcut request", at: issuedAt)

        XCTAssertEqual(store.consumePendingResult(at: issuedAt.addingTimeInterval(1)), .request("shortcut request"))
        XCTAssertNil(store.consumePendingResult(at: issuedAt.addingTimeInterval(2)))
    }

    func testExpiredPendingHandoffIsReportedAndConsumed() throws {
        let (store, suiteName) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let issuedAt = Date(timeIntervalSince1970: 1_800_000_000)

        _ = try store.stage("shortcut request", at: issuedAt)

        XCTAssertEqual(
            store.consumePendingResult(at: issuedAt.addingTimeInterval(SiriRequestHandoff.lifetime + 1)),
            .expired
        )
        XCTAssertNil(store.consumePendingResult(at: issuedAt.addingTimeInterval(1)))
    }

    func testMalformedTicketIsReportedWithoutConsumingTheLegitimateRequest() throws {
        let (store, suiteName) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        let validURL = try store.stage("read-only request")
        var forgedComponents = URLComponents(url: validURL, resolvingAgainstBaseURL: false)!
        forgedComponents.queryItems = [URLQueryItem(name: "token", value: UUID().uuidString)]

        XCTAssertEqual(store.consumeResult(from: forgedComponents.url!), .invalidOrMissingTicket)
        XCTAssertEqual(store.consumeResult(from: validURL), .request("read-only request"))
    }

    func testUnrelatedURLIsIgnoredAndInvalidInputHasVisibleRecoveryText() throws {
        let (store, suiteName) = makeStore()
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(store.consumeResult(from: URL(string: "https://example.com")!), .ignored)
        XCTAssertEqual(
            SiriRequestHandoffError.invalidRequest.errorDescription,
            "请提供非空且不超过 4,000 个字符的任务内容。"
        )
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
