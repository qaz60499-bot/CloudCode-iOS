import XCTest
import Foundation
@testable import CloudCodeCore

final class IPAInstallSnapshotTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testOriginalReplacementDuringApprovalDoesNotChangeApprovedBytes() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.ipa")
        let approved = Data("approved-archive".utf8)
        try approved.write(to: source)
        let snapshot = try IPAInstallSnapshot.stage(source, allowedRoot: root, stagingRoot: root.appendingPathComponent("staging"))
        defer { try? snapshot.remove() }
        try Data("replacement-archive".utf8).write(to: source, options: .atomic)
        try snapshot.verify()
        XCTAssertEqual(try Data(contentsOf: snapshot.archiveURL), approved)
        XCTAssertNotEqual(snapshot.archiveURL, source)
    }

    func testInPlaceStagedContentChangeFailsEvenWhenInodeIsUnchanged() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.ipa")
        try Data("original".utf8).write(to: source)
        let snapshot = try IPAInstallSnapshot.stage(source, allowedRoot: root, stagingRoot: root.appendingPathComponent("staging"))
        defer { try? snapshot.remove() }
        let files = SecureFileMutation()
        let before = try files.identity(of: snapshot.archiveURL, allowedRoot: root)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: snapshot.archiveURL.path)
        let handle = try FileHandle(forWritingTo: snapshot.archiveURL)
        try handle.write(contentsOf: Data("tampered".utf8))
        try handle.close()
        XCTAssertEqual(try files.identity(of: snapshot.archiveURL, allowedRoot: root), before)
        XCTAssertThrowsError(try snapshot.verify())
    }

    func testStagedPathReplacementFailsEvenWithTheSameBytes() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.ipa")
        let data = Data("archive".utf8)
        try data.write(to: source)
        let snapshot = try IPAInstallSnapshot.stage(source, allowedRoot: root, stagingRoot: root.appendingPathComponent("staging"))
        defer { try? snapshot.remove() }
        try data.write(to: snapshot.archiveURL, options: .atomic)
        XCTAssertThrowsError(try snapshot.verify())
    }

    func testCleanupPreservesOriginalAndSizeLimitRejectsBeforeStaging() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.ipa")
        try Data("archive".utf8).write(to: source)
        let staging = root.appendingPathComponent("staging")
        XCTAssertThrowsError(try IPAInstallSnapshot.stage(source, allowedRoot: root, stagingRoot: staging, maxBytes: 3))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        let snapshot = try IPAInstallSnapshot.stage(source, allowedRoot: root, stagingRoot: staging)
        try snapshot.remove()
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshot.archiveURL.path))
        XCTAssertEqual(try Data(contentsOf: source), Data("archive".utf8))
    }

    func testSymlinkSourceIsRejected() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("real.ipa")
        try Data("archive".utf8).write(to: source)
        let link = root.appendingPathComponent("link.ipa")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        XCTAssertThrowsError(try IPAInstallSnapshot.stage(link, allowedRoot: root, stagingRoot: root.appendingPathComponent("staging")))
    }

    func testSourceGrowthDuringCopyCannotExceedBoundOrLeavePartialCopy() throws {
        let root = try directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.ipa")
        let destination = root.appendingPathComponent("copy.ipa")
        try Data("small".utf8).write(to: source)
        let files = SecureFileMutation(beforeFinalMutation: {
            guard let handle = try? FileHandle(forWritingTo: source) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data("grown".utf8))
        })
        XCTAssertThrowsError(try files.copyFile(from: source, sourceAllowedRoot: root,
                                               to: destination, destinationAllowedRoot: root, maxBytes: 5))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }
}

final class CurrentContainerResolutionTests: XCTestCase {
    func testExternalReinstallResolvesNewDirectoryWhileOldDirectoryStillExists() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = root.appendingPathComponent("old-uuid", isDirectory: true)
        let new = root.appendingPathComponent("new-uuid", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: true)
        let apps = ChangingContainerResolver(path: old.path)
        let resolver = ResourceResolver(appResolver: apps)
        let id = ResourceID("container://com.example.test/Documents")
        let first = try await resolver.resolve(id)
        XCTAssertEqual(first.resolvedPath, old.appendingPathComponent("Documents").path)
        await apps.replace(with: new.path)
        let second = try await resolver.resolve(id)
        XCTAssertEqual(second.resolvedPath, new.appendingPathComponent("Documents").path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
    }

    func testMissingContainerRootDoesNotProduceUsableResource() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        let resolver = ResourceResolver(appResolver: ChangingContainerResolver(path: path))
        do {
            _ = try await resolver.resolve(ResourceID("container://com.example.test/Documents"))
            XCTFail("A missing root must not resolve")
        } catch {
            XCTAssertEqual(error as? ResourceResolverError, .containerUnavailable("com.example.test"))
        }
    }
}

private actor ChangingContainerResolver: AppContainerResolving {
    private var path: String
    init(path: String) { self.path = path }
    func replace(with path: String) { self.path = path }
    func installedApps() async -> [ResourceNode] { [] }
    func bundlePath(for bundleID: String) async -> String? { nil }
    func dataContainerPath(for bundleID: String) async -> String? { path }
}
