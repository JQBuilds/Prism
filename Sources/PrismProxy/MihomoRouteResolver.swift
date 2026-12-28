import CryptoKit
import Foundation
import PrismCore

struct MihomoRoutePath: Sendable {
    enum Kind: String, Sendable { case group, node, direct, reject }

    struct Component: Sendable {
        let kind: Kind
        let name: String

        var identity: [String] { [kind.rawValue, safeLabel(name)] }
    }

    static let unknown = Self(components: [], isComplete: false)
    static let direct = Self(components: [.init(kind: .direct, name: "DIRECT")], isComplete: true)

    let components: [Component]
    let isComplete: Bool

    var terminal: Component? {
        guard isComplete else { return nil }
        return components.last { $0.kind != .group }
    }

    var terminalIdentity: [Data]? { terminal?.identity.map { Data($0.utf8) } }
    var isMultiHop: Bool { components.lazy.filter { $0.kind == .node }.prefix(2).count > 1 }

    func pathID(key: SymmetricKey) -> String {
        PrivacySanitizer.pathID(
            for: [isComplete ? "path" : "unresolved"] + components.flatMap(\.identity), key: key
        )
    }

    func prepending(_ group: String) -> Self {
        Self(components: [.init(kind: .group, name: group)] + components, isComplete: isComplete)
    }

    func resolved(
        service: ServiceID, epoch: RouteEpochID, key: SymmetricKey, mode: ProxyMode,
        source: ProxySourceKind, verified: Bool = false, upstreamInferred: Bool = false, at time: Date = Date()
    ) -> ResolvedRoute {
        let evidence: RouteEvidenceLevel = isComplete ? (verified ? .verifiedConnection : .inferredRule) : .unknown
        return ResolvedRoute(
            serviceID: service, routeEpochID: epoch, pathID: pathID(key: key),
            displayNodeName: terminal.map { safeLabel($0.name) } ?? "路径未知",
            displayGroupChain: components.dropLast(isComplete ? 1 : 0).map { safeLabel($0.name) },
            mode: mode, sourceKind: source, evidenceLevel: evidence, isDirect: terminal?.kind == .direct,
            isMultiHop: isMultiHop, resolvedAt: time,
            note: verified ? (upstreamInferred ? "Prism 探测路径（上游拨号由配置推断）" : "Prism 探测路径") : nil
        )
    }
}

struct MihomoRouteResolver {
    private let state: MihomoState
    private static let nodeTypes: Set<String> = [
        "shadowsocks", "shadowsocksr", "ss", "ssr", "socks5", "socks4", "http", "https",
        "vmess", "vless", "trojan", "snell", "wireguard", "hysteria", "hysteria2",
        "tuic", "ssh", "mieru", "anytls", "masque", "trusttunnel",
    ]

    init(state: MihomoState) { self.state = state }

    func infer(host: String, port: UInt16) -> MihomoRoutePath {
        var budget = 1_024
        switch state.config.mode {
        case .direct:
            return .direct
        case .global:
            // GLOBAL is the controller API's built-in group identifier.
            return resolve("GLOBAL", visiting: [], budget: &budget)
        case .rule:
            let host = normalizedHost(host)
            for rule in state.rules.rules where rule.extra?.disabled != true {
                guard let matches = matches(rule, host: host, port: port) else { return .unknown }
                if matches { return resolve(rule.proxy, visiting: [], budget: &budget) }
            }
            return .unknown
        case .unknown:
            return .unknown
        }
    }

    func verified(chains: [String]) -> (path: MihomoRoutePath, upstreamInferred: Bool)? {
        guard !chains.isEmpty else { return nil }
        // Mihomo emits its tracker chain with the terminal outbound first.
        let ordered = Array(chains.reversed())
        var components = ordered.map { name in
            MihomoRoutePath.Component(kind: observedKind(name), name: displayIdentity(name))
        }
        guard let outbound = ordered.last, components.last?.kind != .group else { return nil }
        var upstreamInferred = false
        if components.lazy.filter({ $0.kind == .node }).prefix(2).count == 1,
           let dialer = state.proxies[outbound]?.dialer, !dialer.isEmpty {
            var budget = 1_024
            let upstream = resolve(dialer, visiting: [Data(outbound.utf8)], budget: &budget)
            if upstream.isComplete {
                components.insert(contentsOf: upstream.components, at: components.count - 1)
                upstreamInferred = true
            }
        }
        return (.init(components: components, isComplete: true), upstreamInferred)
    }

    /// Resolves the actual first upstream hop for ICMP entry probing using only
    /// controller-reported proxy metadata. Group selections, relay order, dialer
    /// chains and load-balancing are handled by the same conservative resolver:
    /// ambiguous or incomplete paths never produce an entry candidate.
    func entryResolution(for path: MihomoRoutePath) -> IcmpControllerEntry {
        guard path.isComplete else {
            return path.components.isEmpty
                ? .unavailable(.entryHostUnidentified) : .unavailable(.entryMappingAmbiguous)
        }
        guard let terminal = path.terminal else { return .unavailable(.entryHostUnidentified) }
        switch terminal.kind {
        case .direct: return .unavailable(.directRoute)
        case .reject: return .unavailable(.entryHostUnidentified)
        case .group: return .unavailable(.entryMappingAmbiguous)
        case .node:
            guard let entryNode = path.components.first(where: { $0.kind == .node }),
                  let proxy = state.proxies[entryNode.name],
                  let server = proxy.server,
                  let address = IcmpEntryAddress.normalizedRemoteIPv4(server) else {
                return .unavailable(.entryHostUnidentified)
            }
            return .resolved(entryIPv4: address)
        }
    }

    /// Matches the controller-selected effective first hop against the
    /// explicitly trusted local config. Only an exact node name match (or an
    /// exact config dialer-proxy chain) yields a server; provider/group
    /// selections, duplicates, hostnames and loopback literals stay unavailable.
    func trustedConfigEntry(for path: MihomoRoutePath, config: MihomoTrustedConfig) -> IcmpControllerEntry {
        guard path.isComplete else {
            return path.components.isEmpty
                ? .unavailable(.entryHostUnidentified) : .unavailable(.entryMappingAmbiguous)
        }
        guard let terminal = path.terminal else { return .unavailable(.entryHostUnidentified) }
        switch terminal.kind {
        case .direct: return .unavailable(.directRoute)
        case .reject: return .unavailable(.entryHostUnidentified)
        case .group: return .unavailable(.entryMappingAmbiguous)
        case .node:
            guard let entryNode = path.components.first(where: { $0.kind == .node }) else {
                return .unavailable(.directRoute)
            }
            return config.entryResolution(forNodeName: entryNode.name)
        }
    }

    private func resolve(_ name: String, visiting: Set<Data>, budget: inout Int) -> MihomoRoutePath {
        let id = Data(name.utf8)
        guard budget > 0, !name.isEmpty, visiting.count < 32, !visiting.contains(id) else { return .unknown }
        budget -= 1
        let seen = visiting.union([id])
        let entry = state.proxies[name]
        let type = normalizedType(entry?.type ?? name)
        let unknownGroup = MihomoRoutePath.unknown.prepending(name)
        switch type {
        case "selector", "urltest", "fallback":
            guard let entry, let members = entry.all else { return unknownGroup }
            if members.isEmpty, let fallback = entry.emptyFallback, !fallback.isEmpty {
                return resolve(fallback, visiting: seen, budget: &budget).prepending(name)
            }
            guard let selected = entry.now, members.contains(where: { $0.utf8.elementsEqual(selected.utf8) })
            else { return unknownGroup }
            return resolve(selected, visiting: seen, budget: &budget).prepending(name)
        case "loadbalance":
            guard let entry, let members = entry.all else { return unknownGroup }
            if members.isEmpty, let fallback = entry.emptyFallback, !fallback.isEmpty {
                return resolve(fallback, visiting: seen, budget: &budget).prepending(name)
            }
            guard let first = members.first else { return unknownGroup }
            let candidate = resolve(first, visiting: seen, budget: &budget)
            guard candidate.isComplete else { return unknownGroup }
            let candidateHops = hopIdentities(candidate)
            for member in members.dropFirst() {
                let other = resolve(member, visiting: seen, budget: &budget)
                guard other.isComplete, candidateHops == hopIdentities(other) else { return unknownGroup }
            }
            let common = members.count == 1 ? candidate.components : candidate.components.filter { $0.kind != .group }
            return MihomoRoutePath(components: common, isComplete: true).prepending(name)
        case "relay":
            guard let members = entry?.all, !members.isEmpty else { return unknownGroup }
            var components: [MihomoRoutePath.Component] = []
            for member in members {
                let path = resolve(member, visiting: seen, budget: &budget)
                components.append(contentsOf: path.components)
                if !path.isComplete { return MihomoRoutePath(components: components, isComplete: false).prepending(name) }
            }
            return MihomoRoutePath(components: components, isComplete: true).prepending(name)
        case "direct", "compatible":
            return .direct
        case "reject", "rejectdrop":
            return .init(components: [.init(kind: .reject, name: displayIdentity(name))], isComplete: true)
        default:
            guard let entry, Self.nodeTypes.contains(type) else { return .unknown }
            let node = MihomoRoutePath.Component(kind: .node, name: name)
            guard let dialer = entry.dialer, !dialer.isEmpty else {
                return .init(components: [node], isComplete: true)
            }
            let upstream = resolve(dialer, visiting: seen, budget: &budget)
            guard upstream.isComplete else { return upstream }
            return .init(components: upstream.components + [node], isComplete: true)
        }
    }

    private func hopIdentities(_ path: MihomoRoutePath) -> [Data] {
        path.components.filter { $0.kind != .group }.map { Data($0.name.utf8) }
    }

    private func observedKind(_ name: String) -> MihomoRoutePath.Kind {
        switch normalizedType(state.proxies[name]?.type ?? name) {
        case "selector", "urltest", "fallback", "loadbalance", "relay": .group
        case "direct", "compatible": .direct
        case "reject", "rejectdrop": .reject
        default: .node
        }
    }

    private func displayIdentity(_ name: String) -> String {
        switch normalizedType(state.proxies[name]?.type ?? name) {
        case "direct", "compatible": "DIRECT"
        case "reject": "REJECT"
        case "rejectdrop": "REJECT-DROP"
        default: name
        }
    }

    private func matches(_ rule: MihomoRules.Rule, host: String, port: UInt16) -> Bool? {
        switch normalizedType(rule.type) {
        case "match", "final": true
        case "domain": rule.payload.map { host == normalizedHost($0) }
        case "domainsuffix": rule.payload.map {
            let suffix = normalizedHost($0)
            return host == suffix || host.hasSuffix("." + suffix)
        }
        case "domainkeyword": rule.payload.map { host.contains($0.lowercased()) }
        case "network": rule.payload.flatMap {
            switch $0.lowercased() {
            case "tcp": true
            case "udp": false
            default: nil
            }
        }
        case "dstport": rule.payload.flatMap { matchesPort(port, payload: $0) }
        default: nil
        }
    }

    private func matchesPort(_ port: UInt16, payload: String) -> Bool? {
        let ranges = payload.split(separator: "/", omittingEmptySubsequences: false)
        var matching = false
        for range in ranges {
            let ends = range.split(separator: "-", omittingEmptySubsequences: false)
            guard let first = ends.first.flatMap({ UInt16($0) }), ends.count <= 2,
                  let last = ends.last.flatMap({ UInt16($0) }), first <= last else { return nil }
            matching = matching || (first...last).contains(port)
        }
        return ranges.isEmpty ? nil : matching
    }

    private func normalizedType(_ type: String) -> String {
        type.lowercased().filter { $0 != "-" && $0 != "_" }
    }
}
