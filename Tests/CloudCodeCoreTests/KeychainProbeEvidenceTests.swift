import XCTest
@testable import CloudCodeCore

final class KeychainProbeEvidenceTests: XCTestCase {
    func testAllFourStepsAreRecordedAfterEntitlementFailure() {
        var calls: [String] = []
        let result = KeychainProbeEvidence.run(
            add: { calls.append("add"); return -34018 },
            read: { calls.append("read"); return (-34018, false) },
            delete: { calls.append("delete"); return -34018 },
            absence: { calls.append("absence"); return -34018 })
        XCTAssertEqual(calls, ["add", "read", "delete", "absence"])
        XCTAssertEqual(result.status, .unavailable)
        XCTAssertEqual(result.metadata["addOSStatus"], "-34018")
        XCTAssertEqual(result.metadata["deleteOSStatus"], "-34018")
    }

    func testReadMismatchStillDeletesAndVerifiesAbsence() {
        let result = KeychainProbeEvidence.run(add: { 0 }, read: { (0, false) }, delete: { 0 }, absence: { -25300 })
        XCTAssertEqual(result.status, .unavailable)
        XCTAssertEqual(result.deleteStatus, 0)
        XCTAssertEqual(result.absenceStatus, -25300)
    }

    func testAbsenceAndDeletionMustBothBeProven() {
        XCTAssertEqual(KeychainProbeEvidence.run(add: { 0 }, read: { (0, true) }, delete: { 0 }, absence: { 0 }).status, .unavailable)
        XCTAssertEqual(KeychainProbeEvidence.run(add: { 0 }, read: { (0, true) }, delete: { -25308 }, absence: { -25308 }).status, .unknown)
        XCTAssertEqual(KeychainProbeEvidence.run(add: { 0 }, read: { (0, true) }, delete: { 0 }, absence: { -25300 }).status, .available)
    }
}
