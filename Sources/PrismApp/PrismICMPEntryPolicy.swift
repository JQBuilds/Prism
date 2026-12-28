import Foundation
import PrismCore
import PrismProxy

/// Pure resolution of the ICMP target and measurement scope. It never guesses a
/// destination from node labels, exit IPs, or arbitrary connection metadata:
/// automatic mode only accepts a literal direct non-loopback hop or a mapping
/// supplied by read-only controller metadata; manual mode only uses the
/// explicitly authorized endpoint and labels it as configured-endpoint scope.
struct PrismICMPResolution: Sendable, Equatable {
    let mode: IcmpProbeMode
    let entryIPv4: String?
    let approvedIPv4: String?
    let scope: IcmpMeasurementScope?
    let entryID: String
    let unavailable: IcmpUnavailableReason?

    var isResolved: Bool {
        unavailable == nil && entryIPv4 != nil && approvedIPv4 != nil && scope != nil
    }

    /// In-memory only: used to reset samples when entry, scope, or authorization changes.
    var sampleKey: String {
        [
            mode.rawValue, scope?.rawValue ?? "none", entryIPv4 ?? "none",
            approvedIPv4 ?? "none", entryID, unavailable?.rawValue ?? "ready",
        ].joined(separator: "|")
    }
}

enum PrismICMPEntryPolicy {
    private enum TransportClass {
        case remote(String)
        case loopback
        case other
    }

    private enum TransportSummary {
        case remote(String)
        case needsController
        case ambiguous
    }

    static func resolve(
        mode: IcmpProbeMode,
        enabled: Bool,
        online: Bool,
        authorizedHost: String?,
        transports: [ProbeTransportRoute],
        controllerEntry: IcmpControllerEntry,
        trustLocalConfig: Bool = false,
        trustedConfigEntry: IcmpControllerEntry = .unavailable(.trustedConfigUnavailable)
    ) -> PrismICMPResolution {
        let approved = authorizedHost.flatMap(IcmpEntryAddress.normalizedRemoteIPv4)
        let fallbackEntryID = mode == .manualAuthorized ? "configured-endpoint" : "verified-entry"

        func failure(_ reason: IcmpUnavailableReason) -> PrismICMPResolution {
            PrismICMPResolution(
                mode: mode, entryIPv4: nil, approvedIPv4: approved, scope: nil,
                entryID: fallbackEntryID, unavailable: reason
            )
        }

        guard enabled else { return failure(.disabled) }
        guard online else { return failure(.localOffline) }

        switch mode {
        case .manualAuthorized:
            guard let approved else { return failure(.manualEndpointInvalid) }
            return PrismICMPResolution(
                mode: mode, entryIPv4: approved, approvedIPv4: approved, scope: .configuredEndpoint,
                entryID: "configured-endpoint", unavailable: nil
            )
        case .automatic:
            var identified: String?
            var configConfirms = false

            switch summarize(transports) {
            case .ambiguous:
                return failure(.entryMappingAmbiguous)
            case let .remote(address):
                identified = address
            case .needsController:
                switch controllerEntry {
                case let .resolved(address):
                    guard let normalized = IcmpEntryAddress.normalizedRemoteIPv4(address) else {
                        return failure(.entryHostUnidentified)
                    }
                    identified = normalized
                case let .unavailable(reason):
                    switch reason {
                    case .entryHostUnidentified:
                        if trustLocalConfig {
                            switch trustedConfigEntry {
                            case let .resolved(address):
                                guard let normalized = IcmpEntryAddress.normalizedRemoteIPv4(address) else {
                                    return failure(.trustedConfigUnavailable)
                                }
                                identified = normalized
                                configConfirms = true
                            case let .unavailable(configReason):
                                return failure(configReason)
                            }
                        } else {
                            return failure(reason)
                        }
                    case .entryMappingAmbiguous, .directRoute:
                        return failure(reason)
                    default:
                        return failure(.entryHostUnidentified)
                    }
                }
            }

            if trustLocalConfig {
                switch trustedConfigEntry {
                case let .resolved(address):
                    guard let normalized = IcmpEntryAddress.normalizedRemoteIPv4(address) else {
                        if identified == nil { return failure(.trustedConfigUnavailable) }
                        break
                    }
                    if let identified {
                        guard identified == normalized else { return failure(.entryMappingAmbiguous) }
                        configConfirms = true
                    } else {
                        identified = normalized
                        configConfirms = true
                    }
                case let .unavailable(reason):
                    if identified == nil { return failure(reason) }
                }
            }

            guard let identified else { return failure(.entryHostUnidentified) }
            if configConfirms {
                if let approved, approved != identified { return failure(.entryNotPermitted) }
                return PrismICMPResolution(
                    mode: mode, entryIPv4: identified, approvedIPv4: identified, scope: .verifiedEntry,
                    entryID: "verified-entry", unavailable: nil
                )
            }
            guard let approved else { return failure(.entryNotPermitted) }
            guard identified == approved else { return failure(.entryNotPermitted) }
            return PrismICMPResolution(
                mode: mode, entryIPv4: identified, approvedIPv4: approved, scope: .verifiedEntry,
                entryID: "verified-entry", unavailable: nil
            )
        }
    }

    private static func summarize(_ transports: [ProbeTransportRoute]) -> TransportSummary {
        guard !transports.isEmpty else { return .needsController }
        var remotes: Set<String> = []
        var nonRemote = 0
        for transport in transports {
            switch transport {
            case .systemObservation:
                nonRemote += 1
            case let .httpConnect(host, _), let .socks5(host, _):
                switch classify(host) {
                case let .remote(address): remotes.insert(address)
                case .loopback, .other: nonRemote += 1
                }
            }
        }
        if remotes.count > 1 { return .ambiguous }
        if let address = remotes.first {
            return nonRemote == 0 ? .remote(address) : .ambiguous
        }
        return .needsController
    }

    private static func classify(_ host: String) -> TransportClass {
        let normalized = host.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            .lowercased()
        if normalized == "localhost" || normalized == "::1" || normalized == "0:0:0:0:0:0:0:1" {
            return .loopback
        }
        if normalized.hasPrefix("127.") {
            return .loopback
        }
        if let address = IcmpEntryAddress.normalizedRemoteIPv4(normalized) {
            return .remote(address)
        }
        return .other
    }
}
