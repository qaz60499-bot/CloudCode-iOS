import Foundation
import CryptoKit

public enum IPAPlatform: String, Codable, CaseIterable, Sendable {
    case iphone
}

public struct IPAAppSearchResult: Codable, Equatable, Sendable {
    public var appID: Int64?
    public var bundleIdentifier: String?
    public var name: String?
    public var version: String?
    public var price: Double?
    public var platforms: [String]

    public init(
        appID: Int64? = nil,
        bundleIdentifier: String? = nil,
        name: String? = nil,
        version: String? = nil,
        price: Double? = nil,
        platforms: [String] = []
    ) {
        self.appID = appID
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.version = version
        self.price = price
        self.platforms = platforms
    }
}

public struct IPAVersionInfo: Codable, Equatable, Sendable {
    public var externalVersionIdentifier: String
    public var displayVersion: String?
    public var releaseDate: Date?
    public var isLatest: Bool

    public init(
        externalVersionIdentifier: String,
        displayVersion: String? = nil,
        releaseDate: Date? = nil,
        isLatest: Bool = false
    ) {
        self.externalVersionIdentifier = externalVersionIdentifier
        self.displayVersion = displayVersion
        self.releaseDate = releaseDate
        self.isLatest = isLatest
    }
}

public struct IPAAccountInfo: Codable, Equatable, Sendable {
    public var displayName: String?
    public var email: String?

    public init(displayName: String? = nil, email: String? = nil) {
        self.displayName = displayName
        self.email = email
    }
}

public struct IPASearchRequest: Codable, Equatable, Sendable {
    public var term: String
    public var platform: IPAPlatform
    public var limit: Int

    public init(term: String, platform: IPAPlatform = .iphone, limit: Int = 8) {
        self.term = term
        self.platform = platform
        self.limit = limit
    }
}

public struct IPAVersionsRequest: Codable, Equatable, Sendable {
    public var bundleIdentifier: String?
    public var appID: Int64?
    public var platform: IPAPlatform

    public init(
        bundleIdentifier: String? = nil,
        appID: Int64? = nil,
        platform: IPAPlatform = .iphone
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.appID = appID
        self.platform = platform
    }
}

public struct IPADownloadRequest: Codable, Equatable, Sendable {
    public var bundleIdentifier: String?
    public var appID: Int64?
    public var externalVersionIdentifier: String?
    public var platform: IPAPlatform
    public var purchaseIfNeeded: Bool

    public init(
        bundleIdentifier: String? = nil,
        appID: Int64? = nil,
        externalVersionIdentifier: String? = nil,
        platform: IPAPlatform = .iphone,
        purchaseIfNeeded: Bool = false
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.appID = appID
        self.externalVersionIdentifier = externalVersionIdentifier
        self.platform = platform
        self.purchaseIfNeeded = purchaseIfNeeded
    }
}

public struct IPAAuthenticationInput: Sendable {
    public let email: String
    private let appStoreSecret: String
    public let authenticationCode: String?

    public init(email: String, password: String, authenticationCode: String? = nil) throws {
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedCode = authenticationCode?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedEmail.isEmpty, !password.isEmpty else {
            throw IPAAcquisitionError.invalidArgument("Apple ID 和密码不能为空")
        }
        if let normalizedCode, normalizedCode.count > 32 {
            throw IPAAcquisitionError.invalidArgument("验证码长度无效")
        }
        let credentialValues = [normalizedEmail, password, authenticationCode?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""]
        guard !credentialValues.contains(where: { value in
            value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        }) else {
            throw IPAAcquisitionError.invalidArgument("认证信息不能包含控制字符")
        }
        self.email = normalizedEmail
        self.appStoreSecret = password
        self.authenticationCode = normalizedCode
    }

    fileprivate func standardInputData() -> Data {
        var lines = [email, appStoreSecret]
        if let authenticationCode, !authenticationCode.isEmpty {
            lines.append(authenticationCode)
        }
        lines.append("")
        return Data(lines.joined(separator: "\n").utf8)
    }
}

public struct IPARawDownloadResult: Codable, Equatable, Sendable {
    public var purchased: Bool
    public var externalVersionIdentifier: String?

    public init(purchased: Bool = false, externalVersionIdentifier: String? = nil) {
        self.purchased = purchased
        self.externalVersionIdentifier = externalVersionIdentifier
    }
}

public enum IPAVersionIdentifierVerification: String, Codable, Equatable, Sendable {
    case notRequested
    case confirmed
    case notReported
    case mismatched
}

public struct IPADownloadReceipt: Codable, Equatable, Sendable {
    public var filePath: String
    public var sha256: String
    public var requestedExternalVersionIdentifier: String?
    public var resolvedExternalVersionIdentifier: String?
    public var purchased: Bool
    public var inspection: IPAInspection

    public var versionIdentifierVerification: IPAVersionIdentifierVerification {
        guard let requestedExternalVersionIdentifier else { return .notRequested }
        guard let resolvedExternalVersionIdentifier else { return .notReported }
        return requestedExternalVersionIdentifier == resolvedExternalVersionIdentifier ? .confirmed : .mismatched
    }

    public init(
        filePath: String,
        sha256: String,
        requestedExternalVersionIdentifier: String?,
        resolvedExternalVersionIdentifier: String?,
        purchased: Bool,
        inspection: IPAInspection
    ) {
        self.filePath = filePath
        self.sha256 = sha256
        self.requestedExternalVersionIdentifier = requestedExternalVersionIdentifier
        self.resolvedExternalVersionIdentifier = resolvedExternalVersionIdentifier
        self.purchased = purchased
        self.inspection = inspection
    }
}

public struct IPAAcquisitionCapability: Codable, Equatable, Sendable {
    public var available: Bool
    public var detail: String
    public var supportedOperations: [String]

    public init(available: Bool, detail: String, supportedOperations: [String] = []) {
        self.available = available
        self.detail = detail
        self.supportedOperations = Array(Set(supportedOperations)).sorted()
    }
}

public enum IPAAcquisitionError: Error, Equatable, CustomStringConvertible, Sendable {
    case invalidArgument(String)
    case unavailable(String)
    case commandFailed(Int, String)
    case malformedOutput(String)
    case destinationOutsideManagedRoot
    case destinationExists
    case downloadedFileMissing
    case downloadedBundleMismatch(expected: String, actual: String?)
    case downloadedVersionMismatch(expected: String, actual: String?)
    case downloadedArchitectureMissing
    case downloadedFileChanged

    public var description: String {
        switch self {
        case .invalidArgument(let value): return "IPA 获取参数无效：\(value)"
        case .unavailable(let value): return "IPA 获取能力不可用：\(value)"
        case .commandFailed(let code, let detail): return "IPA 获取命令失败（\(code)）：\(detail)"
        case .malformedOutput(let value): return "IPA 获取命令返回无法解析的结果：\(value)"
        case .destinationOutsideManagedRoot: return "下载目标不在 Cloud Code 的 IPA 下载目录内"
        case .destinationExists: return "下载目标已存在，拒绝覆盖"
        case .downloadedFileMissing: return "下载命令完成，但没有发现 IPA 文件"
        case .downloadedBundleMismatch(let expected, let actual):
            return "下载的 Bundle ID 与请求不一致：期望 \(expected)，实际 \(actual ?? "未知")"
        case .downloadedVersionMismatch(let expected, let actual):
            return "下载的版本 ID 与请求不一致：期望 \(expected)，实际 \(actual ?? "未知")"
        case .downloadedArchitectureMissing: return "下载的 IPA 不包含可用于 iPhone 的 arm64 架构"
        case .downloadedFileChanged: return "下载完成后的 IPA 文件指纹发生变化"
        }
    }
}

public protocol IPAAcquisitionProviding: Sendable {
    func acquisitionCapability() async -> IPAAcquisitionCapability
    func accountInfo() async throws -> IPAAccountInfo
    func search(_ request: IPASearchRequest) async throws -> [IPAAppSearchResult]
    func versions(_ request: IPAVersionsRequest) async throws -> [IPAVersionInfo]
    func download(_ request: IPADownloadRequest, destination: URL) async throws -> IPARawDownloadResult
    func revoke() async throws
}

public protocol IPAAuthenticationProviding: Sendable {
    func login(_ input: IPAAuthenticationInput) async throws -> IPAAccountInfo
}

public struct IPAToolInvocation: Equatable, Sendable {
    public var arguments: [String]
    public var standardInput: Data?

    public init(arguments: [String], standardInput: Data? = nil) {
        self.arguments = arguments
        self.standardInput = standardInput
    }
}

public enum IPAToolCommandBuilder {
    private static let commonArguments = ["--format", "json", "--non-interactive"]

    public static func accountInfo() -> IPAToolInvocation {
        IPAToolInvocation(arguments: commonArguments + ["auth", "info"])
    }

    public static func revoke() -> IPAToolInvocation {
        IPAToolInvocation(arguments: commonArguments + ["auth", "revoke"])
    }

    public static func login(_ input: IPAAuthenticationInput) -> IPAToolInvocation {
        return IPAToolInvocation(
            arguments: commonArguments + ["auth", "login", "--cloudcode-stdin-credentials"],
            standardInput: input.standardInputData()
        )
    }

    public static func search(_ request: IPASearchRequest) throws -> IPAToolInvocation {
        let term = try validatedSearchTerm(request.term)
        let limit = min(max(request.limit, 1), 20)
        return IPAToolInvocation(arguments: commonArguments + [
            "search", term,
            "--platform", request.platform.rawValue,
            "--limit", String(limit)
        ])
    }

    public static func versions(_ request: IPAVersionsRequest) throws -> IPAToolInvocation {
        var arguments = commonArguments + ["list-versions"]
        if let bundleIdentifier = request.bundleIdentifier {
            arguments += ["--bundle-identifier", try validatedBundleIdentifier(bundleIdentifier)]
        } else if let appID = request.appID, appID > 0 {
            arguments += ["--app-id", String(appID)]
        } else {
            throw IPAAcquisitionError.invalidArgument("需要 Bundle ID 或 App Store App ID")
        }
        arguments += ["--platform", request.platform.rawValue]
        return IPAToolInvocation(arguments: arguments)
    }

    public static func download(_ request: IPADownloadRequest, destination: URL) throws -> IPAToolInvocation {
        guard !request.purchaseIfNeeded else {
            throw IPAAcquisitionError.invalidArgument("IPA 获取不会购买应用")
        }
        var arguments = commonArguments + ["download"]
        if let bundleIdentifier = request.bundleIdentifier {
            arguments += ["--bundle-identifier", try validatedBundleIdentifier(bundleIdentifier)]
        } else if let appID = request.appID, appID > 0 {
            arguments += ["--app-id", String(appID)]
        } else {
            throw IPAAcquisitionError.invalidArgument("需要 Bundle ID 或 App Store App ID")
        }

        let output = destination.standardizedFileURL.path
        guard !output.isEmpty, !output.contains("\0"), destination.pathExtension.lowercased() == "ipa" else {
            throw IPAAcquisitionError.invalidArgument("下载目标必须是 .ipa 文件")
        }
        arguments += ["--output", output]
        if let externalVersionIdentifier = request.externalVersionIdentifier {
            arguments += ["--external-version-id", try validatedIdentifier(externalVersionIdentifier, label: "版本 ID")]
        }
        arguments += ["--platform", request.platform.rawValue]
        return IPAToolInvocation(arguments: arguments)
    }

    private static func validatedSearchTerm(_ value: String) throws -> String {
        let term = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, term.count <= 200, !term.hasPrefix("-"), !containsControlCharacter(term) else {
            throw IPAAcquisitionError.invalidArgument("搜索词为空、过长或包含不允许的字符")
        }
        return term
    }

    private static func validatedBundleIdentifier(_ value: String) throws -> String {
        let identifier = try validatedIdentifier(value, label: "Bundle ID")
        guard identifier.contains("."), identifier.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" }) else {
            throw IPAAcquisitionError.invalidArgument("Bundle ID 格式无效")
        }
        return identifier
    }

    private static func validatedIdentifier(_ value: String, label: String) throws -> String {
        let identifier = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty, identifier.count <= 256, !identifier.hasPrefix("-"), !containsControlCharacter(identifier) else {
            throw IPAAcquisitionError.invalidArgument("\(label) 为空、过长或包含不允许的字符")
        }
        return identifier
    }

    private static func containsControlCharacter(_ value: String) -> Bool {
        value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

public enum IPAToolOutputParser {
    public static func accountInfo(from output: String) throws -> IPAAccountInfo {
        let object = try firstObject(from: output, requiredKey: "success")
        return IPAAccountInfo(
            displayName: string(object["name"]),
            email: string(object["email"])
        )
    }

    public static func search(from output: String) throws -> [IPAAppSearchResult] {
        let object = try firstObject(from: output, requiredKey: "apps")
        guard let values = object["apps"] as? [Any] else {
            throw IPAAcquisitionError.malformedOutput("apps 字段不是数组")
        }
        return values.compactMap { value in
            guard let app = value as? [String: Any] else { return nil }
            return IPAAppSearchResult(
                appID: integer(app["id"] ?? app["trackId"]),
                bundleIdentifier: string(app["bundleID"] ?? app["bundleId"]),
                name: string(app["name"] ?? app["trackName"]),
                version: string(app["version"]),
                price: double(app["price"]),
                platforms: strings(app["platforms"])
            )
        }
    }

    public static func versions(from output: String) throws -> [IPAVersionInfo] {
        let object = try firstObject(from: output, requiredKey: "externalVersionIdentifiers")
        guard let rawIDs = object["externalVersionIdentifiers"] as? [Any] else {
            throw IPAAcquisitionError.malformedOutput("版本 ID 字段不是数组")
        }
        let latest = string(object["latestExternalVersionID"] ?? object["latestExternalVersionIdentifier"])
        return rawIDs.compactMap { value in
            guard let identifier = string(value), !identifier.isEmpty else { return nil }
            return IPAVersionInfo(externalVersionIdentifier: identifier, isLatest: identifier == latest)
        }
    }

    public static func download(from output: String, expectedExternalVersionIdentifier: String? = nil) throws -> IPARawDownloadResult {
        let object = try firstObject(from: output, requiredKey: "success")
        let success = bool(object["success"])
        guard success else { throw IPAAcquisitionError.malformedOutput("下载结果未标记为成功") }
        let resolvedIdentifier = string(object["externalVersionID"] ?? object["externalVersionIdentifier"])
        if let expectedExternalVersionIdentifier,
           let resolvedIdentifier,
           resolvedIdentifier != expectedExternalVersionIdentifier {
            throw IPAAcquisitionError.downloadedVersionMismatch(expected: expectedExternalVersionIdentifier, actual: resolvedIdentifier)
        }
        return IPARawDownloadResult(
            purchased: bool(object["purchased"]),
            externalVersionIdentifier: resolvedIdentifier
        )
    }

    public static func revoke(from output: String) throws {
        let object = try firstObject(from: output, requiredKey: "success")
        guard bool(object["success"]) else {
            throw IPAAcquisitionError.malformedOutput("凭证撤销结果未标记为成功")
        }
    }

    private static func firstObject(from output: String, requiredKey: String) throws -> [String: Any] {
        for line in output.split(whereSeparator: \.isNewline).reversed() {
            guard let data = String(line).data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data, options: []),
                  let dictionary = object as? [String: Any] else { continue }
            if let success = dictionary["success"], !bool(success) {
                throw IPAAcquisitionError.malformedOutput("命令结果未标记为成功")
            }
            guard dictionary[requiredKey] != nil else { continue }
            return dictionary
        }
        throw IPAAcquisitionError.malformedOutput("缺少 \(requiredKey) 字段")
    }

    private static func string(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        if let value = value as? NSNumber { return value.stringValue }
        return nil
    }

    private static func strings(_ value: Any?) -> [String] {
        (value as? [Any] ?? []).compactMap(string)
    }

    private static func integer(_ value: Any?) -> Int64? {
        if let value = value as? Int64 { return value }
        if let value = value as? Int { return Int64(value) }
        if let value = value as? NSNumber { return value.int64Value }
        if let value = value as? String { return Int64(value) }
        return nil
    }

    private static func double(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? NSNumber { return value.doubleValue }
        if let value = value as? String { return Double(value) }
        return nil
    }

    private static func bool(_ value: Any?) -> Bool {
        if let value = value as? Bool { return value }
        if let value = value as? NSNumber { return value.boolValue }
        if let value = value as? String { return value == "true" || value == "1" }
        return false
    }
}

public struct IPAAcquisitionService: Sendable {
    private let provider: any IPAAcquisitionProviding
    private let downloadsRoot: URL
    private let ipaService: IPAService
    private let fileManager: FileManager

    public init(
        provider: any IPAAcquisitionProviding,
        downloadsRoot: URL,
        ipaService: IPAService = IPAService(),
        fileManager: FileManager = .default
    ) {
        self.provider = provider
        self.downloadsRoot = downloadsRoot.standardizedFileURL
        self.ipaService = ipaService
        self.fileManager = fileManager
    }

    public func capability() async -> IPAAcquisitionCapability {
        await provider.acquisitionCapability()
    }

    public func accountInfo() async throws -> IPAAccountInfo {
        try await provider.accountInfo()
    }

    public func authenticate(email: String, password: String, authenticationCode: String? = nil) async throws -> IPAAccountInfo {
        guard let authenticator = provider as? any IPAAuthenticationProviding else {
            throw IPAAcquisitionError.unavailable("Secure authentication is unsupported by this adapter")
        }
        let input = try IPAAuthenticationInput(email: email, password: password, authenticationCode: authenticationCode)
        return try await authenticator.login(input)
    }

    public func search(_ request: IPASearchRequest) async throws -> [IPAAppSearchResult] {
        try await provider.search(request)
    }

    public func versions(_ request: IPAVersionsRequest) async throws -> [IPAVersionInfo] {
        try await provider.versions(request)
    }

    public func revoke() async throws {
        try await provider.revoke()
    }

    public func destination(for request: IPADownloadRequest) throws -> URL {
        guard request.bundleIdentifier != nil || (request.appID ?? 0) > 0 else {
            throw IPAAcquisitionError.invalidArgument("需要 Bundle ID 或 App Store App ID")
        }
        try fileManager.createDirectory(at: downloadsRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let root = try PathGuard().validate(target: downloadsRoot, allowedRoot: nil, rejectSymlink: true, fileManager: fileManager)
        let identity = sanitizeComponent(request.bundleIdentifier ?? "app-\(request.appID ?? 0)")
        let version = sanitizeComponent(request.externalVersionIdentifier ?? "latest")
        let destination = root.appendingPathComponent("\(identity)-\(version)-\(UUID().uuidString).ipa", isDirectory: false)
        guard destination.deletingLastPathComponent().standardizedFileURL.path == root.path else {
            throw IPAAcquisitionError.destinationOutsideManagedRoot
        }
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw IPAAcquisitionError.destinationExists
        }
        return destination
    }

    public func download(_ request: IPADownloadRequest) async throws -> IPADownloadReceipt {
        let destination = try destination(for: request)
        let stagingDestination = destination.deletingLastPathComponent()
            .appendingPathComponent(".ipa-download-\(UUID().uuidString).ipa", isDirectory: false)
        defer { try? fileManager.removeItem(at: stagingDestination) }
        let rawResult = try await provider.download(request, destination: stagingDestination)
        try Task.checkCancellation()
        if let expectedIdentifier = request.externalVersionIdentifier,
           let resolvedIdentifier = rawResult.externalVersionIdentifier,
           resolvedIdentifier != expectedIdentifier {
            throw IPAAcquisitionError.downloadedVersionMismatch(expected: expectedIdentifier, actual: rawResult.externalVersionIdentifier)
        }
        guard fileManager.fileExists(atPath: stagingDestination.path) else {
            throw IPAAcquisitionError.downloadedFileMissing
        }

        let guardedDestination = try PathGuard().validate(target: stagingDestination, allowedRoot: downloadsRoot, rejectSymlink: true, fileManager: fileManager)
        let files = SecureFileMutation()
        let initialIdentity = try files.identity(of: guardedDestination, allowedRoot: downloadsRoot)
        var inspection = try ipaService.inspect(guardedDestination, allowedRoot: downloadsRoot)
        if let expectedBundleIdentifier = request.bundleIdentifier,
           inspection.bundleIdentifier != expectedBundleIdentifier {
            throw IPAAcquisitionError.downloadedBundleMismatch(expected: expectedBundleIdentifier, actual: inspection.bundleIdentifier)
        }
        guard inspection.architectures.contains(where: { $0 == "arm64" || $0 == "arm64e" }) else {
            throw IPAAcquisitionError.downloadedArchitectureMissing
        }
        let digest = try sha256(guardedDestination)
        guard try files.identity(of: guardedDestination, allowedRoot: downloadsRoot) == initialIdentity else {
            throw IPAAcquisitionError.downloadedFileChanged
        }
        try Task.checkCancellation()
        try files.moveItem(
            from: guardedDestination,
            sourceAllowedRoot: downloadsRoot,
            to: destination,
            destinationAllowedRoot: downloadsRoot,
            createDestinationIntermediates: false,
            expectedSourceIdentity: initialIdentity
        )
        inspection.path = destination.path
        return IPADownloadReceipt(
            filePath: destination.path,
            sha256: digest,
            requestedExternalVersionIdentifier: request.externalVersionIdentifier,
            resolvedExternalVersionIdentifier: rawResult.externalVersionIdentifier,
            purchased: rawResult.purchased,
            inspection: inspection
        )
    }

    private func sanitizeComponent(_ value: String) -> String {
        let scalars = value.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) || scalar == "." || scalar == "-" || scalar == "_" {
                return Character(String(scalar))
            }
            return "-"
        }
        let result = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: ".-_")).prefix(80)
        return result.isEmpty ? "app" : String(result)
    }

    private func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        var total: UInt64 = 0
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            total += UInt64(chunk.count)
            guard total <= 4 * 1024 * 1024 * 1024 else {
                throw IPAAcquisitionError.invalidArgument("IPA 超过 4 GiB 限制")
            }
            digest.update(data: chunk)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
