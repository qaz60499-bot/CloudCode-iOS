import Foundation
import CryptoKit

/// A private copy is inspected and approved; the original pathname is never installed.
public struct IPAInstallSnapshot: Sendable {
    public let archiveURL: URL
    public let sha256: String
    private let directory: URL
    private let identity: SecureFileIdentity
    private let maxBytes: Int

    public static func stage(
        _ source: URL,
        allowedRoot: URL?,
        stagingRoot: URL = FileManager.default.temporaryDirectory.appendingPathComponent("CloudCodeIPAInstall", isDirectory: true),
        maxBytes: Int = 4 * 1024 * 1024 * 1024
    ) throws -> IPAInstallSnapshot {
        let files = SecureFileMutation()
        let safeSource = try PathGuard().validate(target: source, allowedRoot: allowedRoot, rejectSymlink: true)
        let sourceIdentity = try files.identity(of: safeSource, allowedRoot: allowedRoot)
        guard maxBytes > 0,
              let size = try safeSource.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= maxBytes else { throw SecureFileMutationError.invalidPath }
        let manager = FileManager.default
        try manager.createDirectory(at: stagingRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let root = try PathGuard().validate(target: stagingRoot, allowedRoot: nil, rejectSymlink: true)
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var committed = false
        defer { if !committed { try? manager.removeItem(at: directory) } }
        let archive = directory.appendingPathComponent("approved.ipa")
        try files.copyFile(from: safeSource, sourceAllowedRoot: allowedRoot,
                           to: archive, destinationAllowedRoot: directory,
                           createDestinationIntermediates: false, expectedSourceIdentity: sourceIdentity,
                           maxBytes: maxBytes)
        let identity = try files.identity(of: archive, allowedRoot: directory)
        let digest = try hash(archive, maxBytes: maxBytes)
        try manager.setAttributes([.posixPermissions: 0o400], ofItemAtPath: archive.path)
        let snapshot = IPAInstallSnapshot(archiveURL: archive, sha256: digest, directory: directory,
                                          identity: identity, maxBytes: maxBytes)
        try snapshot.verify()
        committed = true
        return snapshot
    }

    public func verify() throws {
        let files = SecureFileMutation()
        guard try files.identity(of: archiveURL, allowedRoot: directory) == identity,
              try Self.hash(archiveURL, maxBytes: maxBytes) == sha256,
              try files.identity(of: archiveURL, allowedRoot: directory) == identity else {
            throw PathSafetyError.targetChangedAfterApproval
        }
    }

    public func remove() throws {
        // Delete only the generated private operation directory, never the user's IPA.
        try FileManager.default.removeItem(at: directory)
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
