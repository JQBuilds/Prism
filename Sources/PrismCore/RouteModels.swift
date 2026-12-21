import Foundation

public struct RouteEpochID: RawRepresentable, Sendable, Hashable, Codable {
    public let rawValue: UUID

    public init(rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }
}

public enum ProxySourceKind: String, Sendable, Codable {
    case mihomoUnixSocket, manualController, systemProxy, manualProxyPort, systemObservationDegraded
}

public enum ProxyMode: String, Sendable, Codable {
    case rule, global, direct, unknown
}

public enum RouteEvidenceLevel: String, Sendable, Codable {
    case verifiedConnection, inferredRule, unknown
}

public enum ProxyGroupType: String, Sendable, Codable {
    case selector, urlTest, fallback, loadBalance, relay, compatible, direct, reject, other
}

/// Socket identity used only to correlate a live Prism connection in memory.
public enum ProbeEndpointAddress: Sendable, Hashable {
    case loopbackIPv4
    case loopbackIPv6
    case interfaceIP(String)
}

public struct ProbeRouteContext: Sendable, Hashable {
    public let targetHost: String
    public let targetPort: UInt16
    public let localAddress: ProbeEndpointAddress
    public let localPort: UInt16
    public let inboundAddress: ProbeEndpointAddress?
    public let inboundPort: UInt16?
    public let startedAt: Date

    public init(
        targetHost: String,
        targetPort: UInt16,
        localAddress: ProbeEndpointAddress,
        localPort: UInt16,
        inboundAddress: ProbeEndpointAddress? = nil,
        inboundPort: UInt16? = nil,
        startedAt: Date
    ) {
        self.targetHost = targetHost
        self.targetPort = targetPort
        self.localAddress = localAddress
        self.localPort = localPort
        self.inboundAddress = inboundAddress
        self.inboundPort = inboundPort
        self.startedAt = startedAt
    }
}


/// A projection suitable for history. Use a keyed pathID and sanitized labels.
public struct ResolvedRoute: Sendable, Hashable, Codable {
    public let serviceID: ServiceID
    public let routeEpochID: RouteEpochID
    public let pathID: String
    public let displayNodeName: String
    public let displayGroupChain: [String]
    public let mode: ProxyMode
    public let sourceKind: ProxySourceKind
    public let evidenceLevel: RouteEvidenceLevel
    public let isDirect: Bool
    public let isMultiHop: Bool
    public let resolvedAt: Date
    public let note: String?

    public init(
        serviceID: ServiceID,
        routeEpochID: RouteEpochID,
        pathID: String,
        displayNodeName: String,
        displayGroupChain: [String],
        mode: ProxyMode,
        sourceKind: ProxySourceKind,
        evidenceLevel: RouteEvidenceLevel,
        isDirect: Bool,
        isMultiHop: Bool,
        resolvedAt: Date,
        note: String? = nil
    ) {
        self.serviceID = serviceID
        self.routeEpochID = routeEpochID
        self.pathID = pathID
        self.displayNodeName = displayNodeName
        self.displayGroupChain = displayGroupChain
        self.mode = mode
        self.sourceKind = sourceKind
        self.evidenceLevel = evidenceLevel
        self.isDirect = isDirect
        self.isMultiHop = isMultiHop
        self.resolvedAt = resolvedAt
        self.note = note
    }
}


public struct ProxySnapshot: Sendable, Hashable, Codable {
    public let capturedAt: Date
    public let sourceKind: ProxySourceKind
    public let controllerVersion: String?
    public let mode: ProxyMode
    public let mixedPort: UInt16?
    public let httpPort: UInt16?
    public let socksPort: UInt16?
    public let tunEnabled: Bool?
    public let tunStack: String?
    public let isControllerReachable: Bool
    public let isProxyPortConfigured: Bool
    public let primaryDisplayNode: String?
    public let isMultiNodeSplit: Bool
    public let serviceRoutes: [ServiceID: ResolvedRoute]
    public let statusSummary: String

    public init(
        capturedAt: Date,
        sourceKind: ProxySourceKind,
        controllerVersion: String? = nil,
        mode: ProxyMode,
        mixedPort: UInt16? = nil,
        httpPort: UInt16? = nil,
        socksPort: UInt16? = nil,
        tunEnabled: Bool? = nil,
        tunStack: String? = nil,
        isControllerReachable: Bool,
        isProxyPortConfigured: Bool,
        primaryDisplayNode: String? = nil,
        isMultiNodeSplit: Bool,
        serviceRoutes: [ServiceID: ResolvedRoute],
        statusSummary: String
    ) {
        self.capturedAt = capturedAt
        self.sourceKind = sourceKind
        self.controllerVersion = controllerVersion
        self.mode = mode
        self.mixedPort = mixedPort
        self.httpPort = httpPort
        self.socksPort = socksPort
        self.tunEnabled = tunEnabled
        self.tunStack = tunStack
        self.isControllerReachable = isControllerReachable
        self.isProxyPortConfigured = isProxyPortConfigured
        self.primaryDisplayNode = primaryDisplayNode
        self.isMultiNodeSplit = isMultiNodeSplit
        self.serviceRoutes = serviceRoutes
        self.statusSummary = statusSummary
    }
}


public enum IcmpUnavailableReason: String, Sendable, Codable {
    case entryHostUnidentified, entryNotPermitted, socketPermissionDenied
    case icmpFilteredOrRateLimited, localOffline, disabled
}

public enum IcmpLinkStatus: Sendable, Hashable, Codable {
    public static let minimumSampleCount = 5
    public static let defaultProbeInterval: Duration = .seconds(30)

    case available(entryID: String, lossRate: Double, rttP50Ms: Double?, sampleCount: Int, updatedAt: Date)
    case sampling(entryID: String, sentCount: Int, minSamples: Int)
    case unavailable(IcmpUnavailableReason)
}
