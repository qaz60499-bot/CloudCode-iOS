import Foundation

public enum ProviderProfileCatalogPersistenceError: Error, LocalizedError, Equatable {
    case sizeLimitExceeded

    public var errorDescription: String? {
        "自定义服务商配置累计数据超过 16 MiB 安全上限；本次未保存。请删除不再使用的配置后重试。"
    }
}

public enum ProviderProfileCatalogPersistence {
    public static let maximumBytes = 16 * 1024 * 1024

    public static func encode(
        _ profiles: [ProviderProfile],
        outputFormatting: JSONEncoder.OutputFormatting = []
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = outputFormatting
        let data = try encoder.encode(profiles)
        try validateByteCount(data.count)
        return data
    }

    public static func decode(_ data: Data) throws -> [ProviderProfile] {
        try validateByteCount(data.count)
        return try JSONDecoder().decode([ProviderProfile].self, from: data)
    }

    static func validateByteCount(_ count: Int, maximum: Int = maximumBytes) throws {
        guard count >= 0, maximum >= 0, count <= maximum else {
            throw ProviderProfileCatalogPersistenceError.sizeLimitExceeded
        }
    }
}
