import Foundation
import CryptoKit
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public struct IPAStagingCleanupReport: Sendable {
    public var removed = 0
    public var active = 0
    public var failures: [String] = []
}

private final class IPAStagingLease: @unchecked Sendable {
    let descriptor: Int32
    init(_ url: URL) throws {
        descriptor = open(url.path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw SecureFileMutationError.posix(errno) }
        guard flock(descriptor, LOCK_SH | LOCK_NB) == 0 else {
            let code = errno
            close(descriptor)
            throw SecureFileMutationError.posix(code)
        }
    }
    deinit { close(descriptor) }
}

/// A private copy is inspected and approved; the original pathname is never installed.
public struct IPAInstallSnapshot: Sendable {
    public let archiveURL: URL
    public let sha256: String
    public let operationID: String
    public let identity: SecureFileIdentity
    private let directory: URL
    private let directoryIdentity: SecureFileIdentity
    private let lease: IPAStagingLease
    private let maxBytes: Int

    public static var defaultStagingRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("CloudCodeIPAInstall", isDirectory: true)
    }

    private struct Record: Codable {
        let version: Int
        let operationID: String
        let ownerUID: UInt32
        let phase: String
        let sha256: String
        let archiveIdentity: SecureFileIdentity
        let directoryIdentity: SecureFileIdentity
    }

    public static func stage(
        _ source: URL,
        allowedRoot: URL?,
        stagingRoot: URL = defaultStagingRoot,
        maxBytes: Int = 4 * 1024 * 1024 * 1024
    ) throws -> IPAInstallSnapshot {
        let files = SecureFileMutation()
        let safeSource = try PathGuard().validate(target: source, allowedRoot: allowedRoot, rejectSymlink: true)
        let sourceIdentity = try files.identity(of: safeSource, allowedRoot: allowedRoot)
        guard maxBytes > 0,
              let size = try safeSource.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= maxBytes else { throw SecureFileMutationError.invalidPath }
        let manager = FileManager.default
        _ = try PathGuard().validate(target: stagingRoot, allowedRoot: nil, rejectSymlink: true)
        try manager.createDirectory(at: stagingRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let root = try PathGuard().validate(target: stagingRoot, allowedRoot: nil, rejectSymlink: true)
        try validateOwnedRoot(root)
        let setupLock = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard setupLock >= 0 else { throw SecureFileMutationError.posix(errno) }
        defer { close(setupLock) }
        guard flock(setupLock, LOCK_SH | LOCK_NB) == 0 else { throw SecureFileMutationError.posix(errno) }
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var committed = false
        let lease = try IPAStagingLease(directory.appendingPathComponent("lease"))
        let directoryIdentity = try files.identity(of: directory, allowedRoot: root)
        defer {
            if !committed {
                do { try removeOwnedDirectory(directory, expectedIdentity: directoryIdentity) }
                catch { NSLog("IPA staging prepare cleanup failed: %@", String(describing: error)) }
            }
        }
        let preparing = Record(version: 1, operationID: directory.lastPathComponent, ownerUID: getuid(),
                               phase: "preparing", sha256: "",
                               archiveIdentity: SecureFileIdentity(device: 0, inode: 0, fileType: 0),
                               directoryIdentity: directoryIdentity)
        try JSONEncoder().encode(preparing).write(to: directory.appendingPathComponent("transaction.json"), options: .atomic)
        _ = flock(setupLock, LOCK_UN)
        let archive = directory.appendingPathComponent("approved.ipa")
        try files.copyFile(from: safeSource, sourceAllowedRoot: allowedRoot,
                           to: archive, destinationAllowedRoot: directory,
                           createDestinationIntermediates: false, expectedSourceIdentity: sourceIdentity,
                           maxBytes: maxBytes)
        let identity = try files.identity(of: archive, allowedRoot: directory)
        let digest = try hash(archive, maxBytes: maxBytes)
        try manager.setAttributes([.posixPermissions: 0o400], ofItemAtPath: archive.path)
        let record = Record(version: 1, operationID: directory.lastPathComponent, ownerUID: getuid(),
                            phase: "prepared", sha256: digest, archiveIdentity: identity,
                            directoryIdentity: directoryIdentity)
        try JSONEncoder().encode(record).write(to: directory.appendingPathComponent("transaction.json"), options: .atomic)
        let snapshot = IPAInstallSnapshot(archiveURL: archive, sha256: digest,
                                          operationID: directory.lastPathComponent, identity: identity,
                                          directory: directory, directoryIdentity: directoryIdentity,
                                          lease: lease, maxBytes: maxBytes)
        try snapshot.verify()
        committed = true
        return snapshot
    }

    public func verify() throws {
        let files = SecureFileMutation()
        guard try files.identity(of: directory, allowedRoot: directory.deletingLastPathComponent()) == directoryIdentity,
              try files.identity(of: archiveURL, allowedRoot: directory) == identity,
              try Self.hash(archiveURL, maxBytes: maxBytes) == sha256,
              try files.identity(of: archiveURL, allowedRoot: directory) == identity else {
            throw PathSafetyError.targetChangedAfterApproval
        }
    }

    public func remove() throws {
        // Upgrade our lease atomically; a helper/installer holding its own shared lease
        // prevents deletion even if the host timed out waiting for the install result.
        guard flock(lease.descriptor, LOCK_EX | LOCK_NB) == 0 else { throw SecureFileMutationError.posix(errno) }
        defer { _ = flock(lease.descriptor, LOCK_SH | LOCK_NB) }
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        try Self.removeOwnedDirectory(directory, expectedIdentity: directoryIdentity)
    }

    /// Called once on host startup and after installation. Only this app's staging
    /// root is inspected; active file locks, unknown entries and failed cleanup remain visible.
    public static func recoverInterrupted(stagingRoot: URL = defaultStagingRoot, limit: Int = 128) -> IPAStagingCleanupReport {
        var report = IPAStagingCleanupReport()
        guard FileManager.default.fileExists(atPath: stagingRoot.path) else { return report }
        do {
            let root = try PathGuard().validate(target: stagingRoot, allowedRoot: nil, rejectSymlink: true)
            try validateOwnedRoot(root)
            guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                                                               options: [.skipsSubdirectoryDescendants]) else { return report }
            var visited = 0
            for case let directory as URL in entries {
                guard visited < max(0, min(limit, 128)) else { break }
                visited += 1
                guard UUID(uuidString: directory.lastPathComponent) != nil else { continue }
                do {
                    _ = try PathGuard().validate(target: directory, allowedRoot: root, rejectSymlink: true)
                    let recordURL = directory.appendingPathComponent("transaction.json")
                    if !FileManager.default.fileExists(atPath: recordURL.path) {
                        // Setup holds the root's shared lock until its preparing record
                        // exists. Exclusive access proves no live stage is in this gap.
                        let setupLock = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                        guard setupLock >= 0 else { throw SecureFileMutationError.posix(errno) }
                        defer { close(setupLock) }
                        guard flock(setupLock, LOCK_EX | LOCK_NB) == 0 else { report.active += 1; continue }
                        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
                        guard (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                              let mode = (attributes[.posixPermissions] as? NSNumber)?.uint16Value,
                              mode & 0o077 == 0 else { throw SecureFileMutationError.invalidPath }
                        let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
                        guard Set(entries).isSubset(of: Set(["lease"])) else { throw SecureFileMutationError.invalidPath }
                        let identity = try SecureFileMutation().identity(of: directory, allowedRoot: root)
                        var leaseFD: Int32 = -1
                        if entries.contains("lease") {
                            leaseFD = open(directory.appendingPathComponent("lease").path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
                            guard leaseFD >= 0 else { throw SecureFileMutationError.posix(errno) }
                        }
                        defer { if leaseFD >= 0 { close(leaseFD) } }
                        if leaseFD >= 0, flock(leaseFD, LOCK_EX | LOCK_NB) != 0 { report.active += 1; continue }
                        try removeOwnedDirectory(directory, expectedIdentity: identity)
                        report.removed += 1
                        continue
                    }
                    _ = try PathGuard().validate(target: recordURL, allowedRoot: directory, rejectSymlink: true)
                    let size = try recordURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size > 0, size <= 4096 else { throw SecureFileMutationError.invalidPath }
                    let record = try JSONDecoder().decode(Record.self, from: Data(contentsOf: recordURL))
                    guard record.version == 1, record.operationID == directory.lastPathComponent,
                          record.ownerUID == getuid() else { throw SecureFileMutationError.invalidPath }
                    let fd = open(directory.appendingPathComponent("lease").path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
                    guard fd >= 0 else { throw SecureFileMutationError.posix(errno) }
                    defer { close(fd) }
                    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { report.active += 1; continue }
                    try removeOwnedDirectory(directory, expectedIdentity: record.directoryIdentity)
                    report.removed += 1
                } catch { report.failures.append("\(directory.lastPathComponent): \(error)") }
            }
        } catch { report.failures.append(String(describing: error)) }
        return report
    }

    private static func removeOwnedDirectory(_ directory: URL, expectedIdentity: SecureFileIdentity) throws {
        let files = SecureFileMutation()
        guard try files.identity(of: directory, allowedRoot: directory.deletingLastPathComponent()) == expectedIdentity else {
            throw PathSafetyError.targetChangedAfterApproval
        }
        let known = Set(["approved.ipa", "transaction.json", "transaction.pending", "lease"])
        let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        guard Set(entries).isSubset(of: known) else { throw SecureFileMutationError.invalidPath }
        // File deletion is descriptor-anchored and rejects symbolic links. Never recursively remove a directory.
        for name in ["approved.ipa", "transaction.pending", "transaction.json", "lease"] where entries.contains(name) {
            try files.removeFile(at: directory.appendingPathComponent(name), allowedRoot: directory)
        }
        guard rmdir(directory.path) == 0 else { throw SecureFileMutationError.posix(errno) }
    }

    private static func validateOwnedRoot(_ root: URL) throws {
        _ = try SecureFileMutation().identity(of: root, allowedRoot: nil)
        let attributes = try FileManager.default.attributesOfItem(atPath: root.path)
        guard (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let mode = (attributes[.posixPermissions] as? NSNumber)?.uint16Value,
              mode & 0o077 == 0 else { throw SecureFileMutationError.invalidPath }
    }

    private static func hash(_ url: URL, maxBytes: Int) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        var total = 0
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            guard chunk.count <= maxBytes - total else { throw SecureFileMutationError.invalidPath }
            total += chunk.count
            digest.update(data: chunk)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
