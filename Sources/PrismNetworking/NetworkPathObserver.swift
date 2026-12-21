import Foundation
import Network

public struct NetworkPathState: Sendable, Equatable {
    public let isOnline: Bool
    public let interfaces: [String]
    public let supportsIPv4: Bool
    public let supportsIPv6: Bool
    public let isExpensive: Bool
    public let isConstrained: Bool

    public init(isOnline: Bool, interfaces: [String] = [], supportsIPv4: Bool = false,
                supportsIPv6: Bool = false, isExpensive: Bool = false, isConstrained: Bool = false) {
        self.isOnline = isOnline
        self.interfaces = Array(Set(interfaces)).sorted()
        self.supportsIPv4 = supportsIPv4
        self.supportsIPv6 = supportsIPv6
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }

    fileprivate init(_ path: NWPath) {
        self.init(isOnline: path.status == .satisfied,
                  interfaces: path.availableInterfaces.filter { path.usesInterfaceType($0.type) }.map(\.name),
                  supportsIPv4: path.supportsIPv4, supportsIPv6: path.supportsIPv6,
                  isExpensive: path.isExpensive, isConstrained: path.isConstrained)
    }
}

public final class NetworkPathObserver: Sendable {
    public let updates: AsyncStream<NetworkPathState>
    private let monitor: NWPathMonitor
    private let continuation: AsyncStream<NetworkPathState>.Continuation

    public init() {
        let monitor = NWPathMonitor()
        let (updates, continuation) = AsyncStream<NetworkPathState>.makeStream(bufferingPolicy: .bufferingNewest(1))
        self.monitor = monitor
        self.updates = updates
        self.continuation = continuation
        monitor.pathUpdateHandler = { continuation.yield(NetworkPathState($0)) }
        monitor.start(queue: DispatchQueue(label: "com.jqbuilds.Prism.network-path"))
    }

    public func cancel() {
        monitor.cancel()
        continuation.finish()
    }

    public var currentState: NetworkPathState { NetworkPathState(monitor.currentPath) }

    deinit { cancel() }
}
