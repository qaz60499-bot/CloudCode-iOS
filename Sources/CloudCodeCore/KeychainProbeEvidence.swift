import Foundation

/// OSStatus values from all four calls made by the host's own Security framework.
/// No key material or access-group credentials are included in this diagnostic.
public struct KeychainProbeEvidence: Codable, Equatable, Sendable {
    public let addStatus: Int32
    public let readStatus: Int32
    public let deleteStatus: Int32
    public let absenceStatus: Int32
    public let readMatches: Bool

    static func run(add: () -> Int32, read: () -> (Int32, Bool), delete: () -> Int32,
                    absence: () -> Int32) -> KeychainProbeEvidence {
        let added = add()
        let (readStatus, matches) = read()
        // Always delete the unique probe account, including a failed read or add.
        let deleted = delete()
        let absent = absence()
        return KeychainProbeEvidence(addStatus: added, readStatus: readStatus, deleteStatus: deleted,
                                     absenceStatus: absent, readMatches: matches)
    }

    public var status: CapabilityStatus {
        if addStatus == 0, readStatus == 0, deleteStatus == 0, absenceStatus == -25300, readMatches {
            return .available
        }
        if [addStatus, readStatus, deleteStatus, absenceStatus].contains(-25308) { return .unknown }
        return .unavailable
    }

    public var detail: String {
        "Host Keychain probe OSStatus add=\(addStatus), read=\(readStatus), delete=\(deleteStatus), absence=\(absenceStatus); readMatches=\(readMatches)."
    }

    public var metadata: [String: String] {
        ["scope": "host", "addOSStatus": String(addStatus), "readOSStatus": String(readStatus),
         "deleteOSStatus": String(deleteStatus), "absenceOSStatus": String(absenceStatus),
         "readMatches": String(readMatches)]
    }
}
