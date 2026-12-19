import XCTest
@testable import CloudCodeCore

final class IPAAcquisitionTests: XCTestCase {
    func testLoginPassesSecretsOnlyThroughStandardInput() throws {
        let email = "owner@example.com"
        let password = "test-password-not-for-argv"
        let code = "123456"
        let input = try IPAAuthenticationInput(email: email, password: password, authenticationCode: code)
        let invocation = IPAToolCommandBuilder.login(input)
        let arguments = invocation.arguments.joined(separator: " ")
        let standardInput = try XCTUnwrap(invocation.standardInput)
        let inputText = try XCTUnwrap(String(data: standardInput, encoding: .utf8))
        let values = inputText
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)

        XCTAssertTrue(invocation.arguments.contains("--non-interactive"))
        XCTAssertEqual(Array(invocation.arguments.suffix(3)), ["auth", "login", "--cloudcode-stdin-credentials"])
        XCTAssertFalse(arguments.contains(email))
        XCTAssertFalse(arguments.contains(password))
        XCTAssertFalse(arguments.contains(code))
        XCTAssertEqual(values, [email, password, code])
    }

    func testLoginRejectsLineBreaksInLineDelimitedCredentials() {
        XCTAssertThrowsError(try IPAAuthenticationInput(email: "owner@example.com", password: "line1\nline2"))
        XCTAssertThrowsError(try IPAAuthenticationInput(email: "owner@example.com", password: "valid", authenticationCode: "123\n456"))
    }

    func testVersionParserPreservesExternalIdentifiers() throws {
        let versions = try IPAToolOutputParser.versions(
            from: #"{"externalVersionIdentifiers":["91000123","91000122"]}"#
        )

        XCTAssertEqual(versions.map(\.externalVersionIdentifier), ["91000123", "91000122"])
    }

    func testParsersRejectExplicitFailureResponses() {
        XCTAssertThrowsError(try IPAToolOutputParser.accountInfo(from: #"{"success":false}"#))
        XCTAssertThrowsError(try IPAToolOutputParser.search(from: #"{"success":false,"apps":[]}"#))
        XCTAssertThrowsError(try IPAToolOutputParser.versions(from: #"{"success":false,"externalVersionIdentifiers":[]}"#))
        XCTAssertThrowsError(try IPAToolOutputParser.download(from: #"{"success":false}"#))
    }

    func testDownloadParserValidatesResolvedVersionWhenPresent() throws {
        let output = #"{"success":true,"externalVersionID":"91000123"}"#
        let result = try IPAToolOutputParser.download(
            from: output,
            expectedExternalVersionIdentifier: "91000123"
        )

        XCTAssertEqual(result.externalVersionIdentifier, "91000123")
        XCTAssertThrowsError(
            try IPAToolOutputParser.download(
                from: output,
                expectedExternalVersionIdentifier: "91000122"
            )
        ) { error in
            XCTAssertEqual(error as? IPAAcquisitionError, .downloadedVersionMismatch(expected: "91000122", actual: "91000123"))
        }
        let resultWithoutResolvedID = try IPAToolOutputParser.download(
            from: #"{"success":true}"#,
            expectedExternalVersionIdentifier: "91000123"
        )
        XCTAssertNil(resultWithoutResolvedID.externalVersionIdentifier)
    }

    func testDownloadBuilderKeepsOriginalVersionIDAndRejectsFlagInjection() throws {
        let destination = URL(fileURLWithPath: "/tmp/app.ipa")
        let request = IPADownloadRequest(
            bundleIdentifier: "com.example.app",
            externalVersionIdentifier: "91000123"
        )
        let invocation = try IPAToolCommandBuilder.download(request, destination: destination)
        let versionFlagIndex = try XCTUnwrap(invocation.arguments.firstIndex(of: "--external-version-id"))

        XCTAssertEqual(invocation.arguments[versionFlagIndex + 1], "91000123")
        XCTAssertThrowsError(
            try IPAToolCommandBuilder.download(
                IPADownloadRequest(
                    bundleIdentifier: "com.example.app",
                    externalVersionIdentifier: "--output=/tmp/escape"
                ),
                destination: destination
            )
        )
    }

    func testDownloadBuilderRejectsPurchases() {
        XCTAssertThrowsError(
            try IPAToolCommandBuilder.download(
                IPADownloadRequest(bundleIdentifier: "com.example.app", purchaseIfNeeded: true),
                destination: URL(fileURLWithPath: "/tmp/app.ipa")
            )
        )
    }

    func testDownloadDestinationStaysInsideManagedRoot() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudCode-IPATests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = IPAAcquisitionService(provider: StubProvider(), downloadsRoot: root)
        let destination = try service.destination(
            for: IPADownloadRequest(
                bundleIdentifier: "com.example.app",
                externalVersionIdentifier: "91000123"
            )
        )

        XCTAssertEqual(destination.deletingLastPathComponent().standardizedFileURL, root.standardizedFileURL)
        XCTAssertEqual(destination.pathExtension, "ipa")
        XCTAssertNotEqual(
            try service.destination(for: IPADownloadRequest(bundleIdentifier: "com.example.app", externalVersionIdentifier: "91000123")),
            destination
        )
    }

    func testFailedDownloadRemovesPartialFileAndLeavesTheVersionRetryable() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudCode-IPATests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = IPAAcquisitionService(
            provider: StubProvider(downloadFailure: .malformedOutput("test failure")),
            downloadsRoot: root
        )
        let request = IPADownloadRequest(
            bundleIdentifier: "com.example.app",
            externalVersionIdentifier: "91000123"
        )
        let destination = try service.destination(for: request)

        do {
            _ = try await service.download(request)
            XCTFail("Expected the simulated download to fail")
        } catch {
            XCTAssertEqual(error as? IPAAcquisitionError, .malformedOutput("test failure"))
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
        XCTAssertNoThrow(try service.destination(for: request))
    }

    func testDownloadServiceRejectsMismatchedResolvedVersionID() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudCode-IPATests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = IPAAcquisitionService(
            provider: StubProvider(resolvedVersionIdentifier: "91000999"),
            downloadsRoot: root
        )
        let request = IPADownloadRequest(
            bundleIdentifier: "com.example.app",
            externalVersionIdentifier: "91000123"
        )

        do {
            _ = try await service.download(request)
            XCTFail("A selected historical version must not accept a different resolved ID")
        } catch {
            XCTAssertEqual(error as? IPAAcquisitionError, .downloadedVersionMismatch(expected: "91000123", actual: "91000999"))
        }

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
        XCTAssertNoThrow(try service.destination(for: request))
    }
    func testSuccessfulDownloadValidatesAndMovesIPAOutOfStaging() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CloudCode-IPATests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceRoot = root.appendingPathComponent("source", isDirectory: true)
        let appBundle = sourceRoot.appendingPathComponent("Payload/Test.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appBundle, withIntermediateDirectories: true)
        let infoPlist: [String: Any] = [
            "CFBundleIdentifier": "com.example.test",
            "CFBundleDisplayName": "Test",
            "CFBundleExecutable": "Test",
            "CFBundleVersion": "1",
            "CFBundleShortVersionString": "1.0"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
        try plistData.write(to: appBundle.appendingPathComponent("Info.plist"))
        var executable = Data([0xcf, 0xfa, 0xed, 0xfe, 0x0c, 0x00, 0x00, 0x01])
        executable.append(Data(repeating: 0, count: 64))
        try executable.write(to: appBundle.appendingPathComponent("Test"))
        let sourceIPA = root.appendingPathComponent("source.ipa")
        try IPAService().repack(sourceRoot: sourceRoot, to: sourceIPA)

        let downloadsRoot = root.appendingPathComponent("downloads", isDirectory: true)
        let service = IPAAcquisitionService(
            provider: StubProvider(archiveURL: sourceIPA),
            downloadsRoot: downloadsRoot
        )
        let request = IPADownloadRequest(
            bundleIdentifier: "com.example.test",
            externalVersionIdentifier: "91000123"
        )
        let receipt = try await service.download(request)
        let destination = URL(fileURLWithPath: receipt.filePath)

        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(receipt.inspection.bundleIdentifier, "com.example.test")
        XCTAssertTrue(receipt.inspection.architectures.contains("arm64"))
        XCTAssertEqual(receipt.sha256.count, 64)
        XCTAssertEqual(receipt.versionIdentifierVerification, .notReported)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: downloadsRoot.path), [destination.lastPathComponent])
    }
}

private struct StubProvider: IPAAcquisitionProviding {
    let downloadFailure: IPAAcquisitionError?
    let resolvedVersionIdentifier: String?
    let archiveURL: URL?

    init(downloadFailure: IPAAcquisitionError? = nil, resolvedVersionIdentifier: String? = nil, archiveURL: URL? = nil) {
        self.downloadFailure = downloadFailure
        self.resolvedVersionIdentifier = resolvedVersionIdentifier
        self.archiveURL = archiveURL
    }

    func acquisitionCapability() async -> IPAAcquisitionCapability {
        IPAAcquisitionCapability(available: false, detail: "test")
    }

    func accountInfo() async throws -> IPAAccountInfo {
        IPAAccountInfo()
    }

    func search(_ request: IPASearchRequest) async throws -> [IPAAppSearchResult] {
        []
    }

    func versions(_ request: IPAVersionsRequest) async throws -> [IPAVersionInfo] {
        []
    }

    func download(_ request: IPADownloadRequest, destination: URL) async throws -> IPARawDownloadResult {
        if let archiveURL {
            try FileManager.default.copyItem(at: archiveURL, to: destination)
        } else {
            try Data("partial download".utf8).write(to: destination)
        }
        if let downloadFailure { throw downloadFailure }
        return IPARawDownloadResult(externalVersionIdentifier: resolvedVersionIdentifier)
    }

    func revoke() async throws { }
}
