import Foundation
import PrismCore

/// Minimal read-only view of a user-authorized Clash Verge YAML configuration.
/// Only node name/type/server/dialer-proxy and group name/type/use fields are
/// extracted. Raw configuration text, credentials, UUIDs, and node details are
/// never stored in snapshots, logs, diagnostics, errors, or persisted state.
struct MihomoTrustedConfig: Sendable {
    struct Node: Sendable {
        let name: String
        let type: String
        let server: String?
        let dialer: String?
    }

    struct Group: Sendable {
        let name: String
        let type: String
        let usesProvider: Bool
    }

    private let nodesByName: [Data: [Node]]
    private let groupsByName: [Data: [Group]]
    let hasProxyProviders: Bool

    static func load(from url: URL) -> MihomoTrustedConfig? {
        let files = FileManager.default
        guard let attributes = try? files.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              size.intValue > 0, size.intValue <= 8 * 1_024 * 1_024,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return parse(text)
    }

    static func parse(_ text: String) -> MihomoTrustedConfig {
        enum Section { case proxies, groups, other }
        enum ItemKind { case node, group }

        var section = Section.other
        var nodes: [Data: [Node]] = [:]
        var groups: [Data: [Group]] = [:]
        var hasProviders = false
        var fields: [String: String]?
        var kind: ItemKind?
        var itemIndent = 0
        var fieldIndent: Int?

        func flush() {
            defer {
                fields = nil
                kind = nil
                fieldIndent = nil
            }
            guard let fields, let kind, let name = fields["name"], !name.isEmpty else { return }
            switch kind {
            case .node:
                let node = Node(
                    name: name, type: fields["type"] ?? "", server: fields["server"],
                    dialer: fields["dialer-proxy"] ?? fields["dialer"]
                )
                nodes[Data(name.utf8), default: []].append(node)
            case .group:
                let group = Group(
                    name: name, type: fields["type"] ?? "", usesProvider: fields["use"] != nil
                )
                groups[Data(name.utf8), default: []].append(group)
            }
        }

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).replacingOccurrences(of: "\t", with: "  ")
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let indent = line.prefix { $0 == " " }.count

            if indent == 0, !trimmed.hasPrefix("- ") {
                flush()
                let key = trimmed.split(separator: ":", maxSplits: 1).first
                    .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                switch key {
                case "proxies": section = .proxies
                case "proxy-groups": section = .groups
                case "proxy-providers":
                    hasProviders = true
                    section = .other
                default: section = .other
                }
                continue
            }
            guard section == .proxies || section == .groups else { continue }

            let isListItem = trimmed == "-" || trimmed.hasPrefix("- ")
            if isListItem, fields == nil || indent <= itemIndent {
                flush()
                itemIndent = indent
                let rest = trimmed == "-" ? "" : String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                guard !rest.hasPrefix("{"), let (key, value) = parseKeyValue(rest) else { continue }
                fields = [key: value]
                kind = section == .proxies ? .node : .group
                fieldIndent = indent + 2
                continue
            }
            // Nested block lists/maps under a field (e.g. group proxies, reality-opts) are ignored.
            guard fields != nil else { continue }
            if let base = fieldIndent {
                if indent < base { continue }
                if indent > base { continue }
            } else {
                fieldIndent = indent
            }
            guard let (key, value) = parseKeyValue(trimmed) else { continue }
            fields?[key] = value
        }
        flush()
        return MihomoTrustedConfig(nodesByName: nodes, groupsByName: groups, hasProxyProviders: hasProviders)
    }

    /// Resolves the effective first hop for an exact controller-selected node
    /// name. Duplicate names, provider-backed nodes, cycles, direct/reject
    /// nodes, missing metadata, hostnames and loopback literals are conservative
    /// failures rather than guesses.
    func entryResolution(forNodeName name: String) -> IcmpControllerEntry {
        var visiting = Set<Data>()
        var budget = 32
        return resolve(name: name, visiting: &visiting, budget: &budget)
    }

    private func resolve(name: String, visiting: inout Set<Data>, budget: inout Int) -> IcmpControllerEntry {
        guard budget > 0 else { return .unavailable(.trustedConfigAmbiguous) }
        budget -= 1
        let id = Data(name.utf8)
        guard visiting.insert(id).inserted else { return .unavailable(.trustedConfigAmbiguous) }
        defer { visiting.remove(id) }

        let nodes = nodesByName[id] ?? []
        let groups = groupsByName[id] ?? []
        if nodes.isEmpty, groups.isEmpty {
            return .unavailable(.trustedConfigUnavailable)
        }
        guard nodes.count + groups.count == 1 else { return .unavailable(.trustedConfigAmbiguous) }
        if let node = nodes.first {
            switch normalized(node.type) {
            case "direct", "compatible": return .unavailable(.directRoute)
            case "reject", "rejectdrop": return .unavailable(.entryHostUnidentified)
            default: break
            }
            if let dialer = node.dialer?.trimmingCharacters(in: .whitespacesAndNewlines), !dialer.isEmpty {
                return resolve(name: unquote(dialer), visiting: &visiting, budget: &budget)
            }
            guard let server = node.server,
                  let address = IcmpEntryAddress.normalizedRemoteIPv4(unquote(server)) else {
                return .unavailable(.trustedConfigUnavailable)
            }
            return .resolved(entryIPv4: address)
        }
        if let group = groups.first {
            return .unavailable(group.usesProvider ? .trustedConfigUnavailable : .trustedConfigAmbiguous)
        }
        return .unavailable(.trustedConfigUnavailable)
    }

    private func normalized(_ type: String) -> String {
        type.lowercased().filter { $0 != "-" && $0 != "_" }
    }

    private func unquote(_ value: String) -> String {
        Self.scalar(value)
    }

    private static func parseKeyValue(_ text: String) -> (String, String)? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let key = text[..<colon].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty else { return nil }
        let raw = String(text[text.index(after: colon)...])
        return (key, scalar(raw))
    }

    private static func scalar(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("\"") {
            var result = ""
            var escaped = false
            var closed = false
            for character in value.dropFirst() {
                if escaped {
                    result.append(character == "n" ? "\n" : character)
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    closed = true
                    break
                } else {
                    result.append(character)
                }
            }
            return closed ? result : value
        }
        if value.hasPrefix("'") {
            let body = value.dropFirst()
            var result = ""
            var index = body.startIndex
            while index < body.endIndex {
                if body[index] == "'" {
                    let next = body.index(after: index)
                    if next < body.endIndex, body[next] == "'" {
                        result.append("'")
                        index = body.index(after: next)
                        continue
                    }
                    return result
                }
                result.append(body[index])
                index = body.index(after: index)
            }
            return value
        }
        if let comment = value.range(of: " #") {
            return String(value[..<comment.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        return value
    }
}
