import Foundation

/// One owner for configuration mutation and discovery leases. MainActor callers acquire before
/// their first suspension, so an async probe cannot publish into a replacement configuration.
@MainActor
public final class ProviderConfigurationAccess {
    public struct Lease: Equatable, Sendable {
        fileprivate let id = UUID()
    }

    private var mutation: Lease?
    private var readers: Set<UUID> = []

    public init() {}
    public var isMutating: Bool { mutation != nil }

    public func beginMutation(hasRunningTasks: Bool) -> Lease? {
        guard !hasRunningTasks, mutation == nil, readers.isEmpty else { return nil }
        let lease = Lease()
        mutation = lease
        return lease
    }

    public func beginRead(ownedBy owner: Lease? = nil) -> Lease? {
        guard mutation == nil || (owner != nil && mutation == owner) else { return nil }
        let lease = Lease()
        readers.insert(lease.id)
        return lease
    }

    public func end(_ lease: Lease) {
        if mutation == lease { mutation = nil }
        readers.remove(lease.id)
    }
}
