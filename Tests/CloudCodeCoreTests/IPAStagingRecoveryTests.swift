import XCTest
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
@testable import CloudCodeCore

final class IPAStagingRecoveryTests: XCTestCase {
    private func fixture() throws -> (URL, URL, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("source.ipa")
        try Data("archive".utf8).write(to: source)
        return (root, source, root.appendingPathComponent("staging"))
    }

    func testLiveSnapshotIsProtectedThenInterruptedSnapshotIsRecovered() throws {
        let (root, source, staging) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var snapshot: IPAInstallSnapshot? = try .stage(source, allowedRoot: root, stagingRoot: staging)
        let archive = try XCTUnwrap(snapshot).archiveURL
        let active = withExtendedLifetime(snapshot) { IPAInstallSnapshot.recoverInterrupted(stagingRoot: staging) }
        XCTAssertEqual(active.active, 1)
        XCTAssertEqual(active.removed, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))
        snapshot = nil // Models host termination: OS releases its descriptor, defer never runs.
        let recovered = IPAInstallSnapshot.recoverInterrupted(stagingRoot: staging)
        XCTAssertEqual(recovered.removed, 1)
        XCTAssertTrue(recovered.failures.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: archive.path))
        XCTAssertEqual(try Data(contentsOf: source), Data("archive".utf8))
    }

    func testRecoveryHasBoundedWorkAndPreservesUnknownEntries() throws {
        let (root, source, staging) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var snapshots = try (0..<3).map { _ in try IPAInstallSnapshot.stage(source, allowedRoot: root, stagingRoot: staging) }
        XCTAssertEqual(snapshots.count, 3)
        snapshots.removeAll()
        XCTAssertEqual(IPAInstallSnapshot.recoverInterrupted(stagingRoot: staging, limit: 1).removed, 1)
        XCTAssertEqual(IPAInstallSnapshot.recoverInterrupted(stagingRoot: staging).removed, 2)
        let unknown = staging.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: unknown, withIntermediateDirectories: false)
        try Data("preserve".utf8).write(to: unknown.appendingPathComponent("unknown"))
        let report = IPAInstallSnapshot.recoverInterrupted(stagingRoot: staging)
        XCTAssertEqual(report.removed, 0)
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: unknown.path))
    }

    func testIdentityMismatchAndSymlinkDirectoryCannotBeReclaimed() throws {
        let (root, source, staging) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var snapshot: IPAInstallSnapshot? = try .stage(source, allowedRoot: root, stagingRoot: staging)
        let directory = try XCTUnwrap(snapshot).archiveURL.deletingLastPathComponent()
        snapshot = nil
        let recordURL = directory.appendingPathComponent("transaction.json")
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: recordURL)) as? [String: Any])
        record["directoryIdentity"] = ["device": 0, "inode": 0, "fileType": 0]
        try JSONSerialization.data(withJSONObject: record).write(to: recordURL)
        XCTAssertEqual(IPAInstallSnapshot.recoverInterrupted(stagingRoot: staging).failures.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
        let outside = root.appendingPathComponent("outside")
        try FileManager.default.moveItem(at: directory, to: outside)
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: outside)
        XCTAssertEqual(IPAInstallSnapshot.recoverInterrupted(stagingRoot: staging).removed, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.appendingPathComponent("approved.ipa").path))
    }

    func testUnexpectedChildMakesCleanupFailureVisible() throws {
        let (root, source, staging) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var snapshot: IPAInstallSnapshot? = try .stage(source, allowedRoot: root, stagingRoot: staging)
        let directory = try XCTUnwrap(snapshot).archiveURL.deletingLastPathComponent()
        try Data("preserve".utf8).write(to: directory.appendingPathComponent("unowned"))
        XCTAssertThrowsError(try snapshot?.remove())
        snapshot = nil
        let report = IPAInstallSnapshot.recoverInterrupted(stagingRoot: staging)
        XCTAssertEqual(report.failures.count, 1)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("unowned")), Data("preserve".utf8))
    }

    func testStagingRootSymlinkIsRejectedBeforeCreatingOperation() throws {
        let (root, source, staging) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: staging, withDestinationURL: outside)
        XCTAssertThrowsError(try IPAInstallSnapshot.stage(source, allowedRoot: root, stagingRoot: staging))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    func testRecoveryReclaimsKilledSetupBeforePreparingRecordExists() throws {
        let (root, _, staging) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        for hasLease in [false, true] {
            let directory = staging.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                   attributes: [.posixPermissions: 0o700])
            if hasLease { try Data().write(to: directory.appendingPathComponent("lease")) }
        }
        let liveSetup = open(staging.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(liveSetup, 0)
        XCTAssertEqual(flock(liveSetup, LOCK_SH | LOCK_NB), 0)
        XCTAssertEqual(IPAInstallSnapshot.recoverInterrupted(stagingRoot: staging).active, 2)
        close(liveSetup) // Simulate process death before it could write the preparing record.
        let report = IPAInstallSnapshot.recoverInterrupted(stagingRoot: staging)
        XCTAssertEqual(report.removed, 2)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
    }
}
