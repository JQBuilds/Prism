import Darwin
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


public enum IcmpProbeMode: String, Sendable, Codable, CaseIterable {
    /// Only probe an entry that Prism can establish from a direct non-loopback
    /// transport hop or from reliable read-only controller metadata.
    case automatic
    /// Probe an explicitly user-authorized endpoint IPv4. This measures the
    /// configured endpoint and does not verify the actual proxy route.
    case manualAuthorized
}

public enum IcmpMeasurementScope: String, Sendable, Codable {
    /// The measured IPv4 was resolved as the actual upstream entry.
    case verifiedEntry
    /// The measured IPv4 is the user-configured endpoint; the actual route is not verified.
    case configuredEndpoint
}

public enum IcmpUnavailableReason: String, Sendable, Codable {
    case entryHostUnidentified, entryMappingAmbiguous, directRoute, entryNotPermitted
    case manualEndpointInvalid, trustedConfigUnavailable, trustedConfigAmbiguous
    case socketPermissionDenied, icmpFilteredOrRateLimited, localOffline, disabled
}

public enum PrismTrustedConfig {
    /// Fixed, user-authorized local Clash Verge configuration path. Prism only
    /// reads minimal node name/server/chain fields after explicit opt-in and
    /// never writes, modifies, logs, or projects private configuration data.
    public static var clashVergeConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/io.github.clash-verge-rev.clash-verge-rev/clash-verge.yaml")
    }
}

/// In-memory resolution of the current upstream entry from read-only controller
/// metadata. The IPv4 literal is never persisted, logged, or displayed.
public enum IcmpControllerEntry: Sendable, Equatable {
    case resolved(entryIPv4: String)
    case unavailable(IcmpUnavailableReason)
}

/// Validation for an explicitly authorized ICMP endpoint. Loopback, unspecified,
/// link-local and multicast/broadcast literals are never accepted as a remote entry.
public enum IcmpEntryAddress {
    public static func normalizedRemoteIPv4(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var octets: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            if part.count > 1 && part.first == "0" { return nil }
            guard let number = Int(part), (0...255).contains(number) else { return nil }
            octets.append(number)
        }
        guard let first = octets.first else { return nil }
        guard first > 0, first < 224, first != 127 else { return nil }
        if first == 169, octets[1] == 254 { return nil }
        return octets.map(String.init).joined(separator: ".")
    }

    public static func isValidRemoteIPv4(_ raw: String) -> Bool {
        normalizedRemoteIPv4(raw) != nil
    }
}

public enum IcmpLinkStatus: Sendable, Hashable, Codable {
    public static let minimumSampleCount = 5
    public static let defaultProbeInterval: Duration = .seconds(30)

    case available(entryID: String, lossRate: Double, rttP50Ms: Double?, sampleCount: Int, updatedAt: Date)
    case sampling(entryID: String, sentCount: Int, minSamples: Int)
    case unavailable(IcmpUnavailableReason)
}
