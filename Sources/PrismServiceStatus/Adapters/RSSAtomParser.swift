import Foundation
import PrismCore

public enum RSSAtomParserError: Error, Sendable, Equatable {
    case malformedXML
    case notAFeed
}

public struct RSSAtomItem: Sendable, Hashable {
    public var title: String
    public var link: URL?
    public var rawLink: String?
    public var guid: String?
    public var publishedAt: Date?
    public var updatedAt: Date?
    /// Description (RSS) or summary/content fallback.
    public var summary: String
    /// Atom content or RSS content:encoded, when present.
    public var content: String

    public init(
        title: String,
        link: URL? = nil,
        rawLink: String? = nil,
        guid: String? = nil,
        publishedAt: Date? = nil,
        updatedAt: Date? = nil,
        summary: String = "",
        content: String = ""
    ) {
        self.title = title
        self.link = link
        self.rawLink = rawLink
        self.guid = guid
        self.publishedAt = publishedAt
        self.updatedAt = updatedAt
        self.summary = summary
        self.content = content
    }

    public var bodyText: String {
        if summary.isEmpty { return content }
        if content.isEmpty || content == summary { return summary }
        return summary + "\n" + content
    }
}

public struct RSSAtomFeed: Sendable, Hashable {
    public var title: String?
    public var items: [RSSAtomItem]

    public init(title: String? = nil, items: [RSSAtomItem] = []) {
        self.title = title
        self.items = items
    }
}

/// Zero-dependency RSS 2.0 / Atom parser built on Foundation XMLParser.
/// Link paths collapse repeated slashes, and only HTTPS URLs on the supplied
/// official host allowlist are accepted. External entity resolution is disabled.
public struct RSSAtomParser: Sendable {
    public init() {}

    public func parse(data: Data, allowedHTTPSHosts: Set<String>) throws -> RSSAtomFeed {
        guard !data.isEmpty else { throw RSSAtomParserError.malformedXML }
        let delegate = RSSAtomParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(), !delegate.parseFailed else {
            throw RSSAtomParserError.malformedXML
        }
        guard delegate.sawFeedContainer else {
            throw RSSAtomParserError.notAFeed
        }
        let normalizedHosts = Set(allowedHTTPSHosts.map { $0.lowercased() })
        let items = delegate.items.map { raw -> RSSAtomItem in
            let normalizedLink = raw.rawLink.flatMap {
                OfficialURLValidator.normalizedHTTPSLink($0, allowedHosts: normalizedHosts)
            }
            return RSSAtomItem(
                title: raw.title,
                link: normalizedLink,
                rawLink: raw.rawLink,
                guid: raw.guid,
                publishedAt: OfficialDateParser.parse(raw.published),
                updatedAt: OfficialDateParser.parse(raw.updated ?? raw.published),
                summary: raw.description.isEmpty ? raw.summary : raw.description,
                content: raw.content
            )
        }
        return RSSAtomFeed(title: delegate.feedTitle, items: items)
    }
}

// MARK: - Date parsing

enum OfficialDateParser {
    static func parse(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: raw) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: raw) { return date }

        let rfc822Formats = [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEE, d MMM yyyy HH:mm:ss Z",
            "EEE, d MMM yyyy HH:mm:ss zzz",
            "dd MMM yyyy HH:mm:ss Z",
            "yyyy-MM-dd",
        ]
        for format in rfc822Formats {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) { return date }
        }
        return nil
    }
}

// MARK: - URL normalization

enum OfficialURLValidator {
    static func normalizedHTTPSLink(_ raw: String, allowedHosts: Set<String>) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var components = URLComponents(string: trimmed) else { return nil }
        guard components.scheme?.lowercased() == "https" else { return nil }
        guard let host = components.host?.lowercased(), allowedHosts.contains(host) else { return nil }
        guard components.user == nil, components.password == nil else { return nil }
        if let port = components.port, port != 443 { return nil }
        var path = components.percentEncodedPath
        while path.contains("//") {
            path = path.replacingOccurrences(of: "//", with: "/")
        }
        components.percentEncodedPath = path
        return components.url
    }

    static func normalizedHTTPSURL(_ url: URL, allowedHosts: Set<String>) -> URL? {
        normalizedHTTPSLink(url.absoluteString, allowedHosts: allowedHosts)
    }
}

// MARK: - Statuspage / Statuspage-compatible mappings

enum StatuspageMapping {
    static func health(fromRawStatus raw: String?) -> OfficialHealthState {
        let token = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch token {
        case "operational":
            return .operational
        case "degraded_performance":
            return .degradedPerformance
        case "partial_outage":
            return .partialOutage
        case "major_outage", "full_outage":
            return .majorOutage
        case "under_maintenance":
            return .underMaintenance
        default:
            return .unknown
        }
    }

    static func indicatorHealth(_ raw: String?) -> OfficialHealthState? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        switch raw.lowercased() {
        case "none":
            return .operational
        case "minor":
            return .degradedPerformance
        case "major":
            return .partialOutage
        case "critical":
            return .majorOutage
        case "maintenance":
            return .underMaintenance
        default:
            return .unknown
        }
    }

    static func lifecycleStage(_ raw: String?) -> IncidentLifecycleStage {
        let token = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch token {
        case "investigating":
            return .investigating
        case "identified":
            return .identified
        case "monitoring":
            return .monitoring
        case "resolved":
            return .resolved
        case "scheduled":
            return .scheduled
        case "in_progress", "in progress", "inprogress":
            return .inProgress
        case "completed":
            return .completed
        default:
            return .unknown
        }
    }

    static func severity(fromImpact raw: String?) -> IncidentSeverity {
        let token = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch token {
        case "none":
            return .none
        case "minor":
            return .minor
        case "major":
            return .major
        case "critical":
            return .critical
        case "maintenance":
            return .maintenance
        default:
            return .unknown
        }
    }

    static func incidentHealth(fromImpact raw: String?) -> (state: OfficialHealthState, isInformational: Bool) {
        let token = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch token {
        case "none":
            // An active "none" impact notice is informational blue, not a fault and not green.
            return (.underMaintenance, true)
        case "minor":
            return (.degradedPerformance, false)
        case "major":
            return (.partialOutage, false)
        case "critical":
            return (.majorOutage, false)
        case "maintenance":
            return (.underMaintenance, false)
        default:
            return (.unknown, false)
        }
    }
}

// MARK: - RSS HTML content helpers

enum RSSContentInterpreter {
    static func firstStatusLabel(in html: String) -> String? {
        guard let match = firstMatch(
            pattern: "(?i)<b>\\s*Status\\s*:\\s*([^<]+?)\\s*</b>",
            in: html
        ) ?? firstMatch(
            pattern: "(?i)Status\\s*:\\s*([A-Za-z_ ]+)",
            in: html
        ) else { return nil }
        return sanitizeLabel(match)
    }

    static func firstStrongStage(in html: String) -> String? {
        guard let match = firstMatch(
            pattern: "(?i)<strong>\\s*([^<]+?)\\s*</strong>",
            in: html
        ) else { return nil }
        return sanitizeLabel(match)
    }

    static func affectedComponents(in html: String) -> [(name: String, status: String?)] {
        guard let markerRange = html.range(of: "Affected components", options: .caseInsensitive) else {
            return []
        }
        let tail = String(html[markerRange.lowerBound...])
        guard let listRange = tail.range(of: "<ul", options: .caseInsensitive) else { return [] }
        let listStart = tail[listRange.lowerBound...]
        let listEnd: Substring
        if let closing = listStart.range(of: "</ul>", options: .caseInsensitive) {
            listEnd = listStart[..<closing.lowerBound]
        } else {
            listEnd = listStart
        }
        let listHTML = String(listEnd)
        guard let regex = try? NSRegularExpression(pattern: "(?is)<li[^>]*>(.*?)</li>") else {
            return []
        }
        let nsRange = NSRange(listHTML.startIndex..<listHTML.endIndex, in: listHTML)
        let matches = regex.matches(in: listHTML, range: nsRange)
        var results: [(String, String?)] = []
        for match in matches {
            guard match.numberOfRanges >= 2,
                  let range = Range(match.range(at: 1), in: listHTML) else { continue }
            let rawItem = strippedText(String(listHTML[range]))
            guard !rawItem.isEmpty else { continue }
            if let open = rawItem.lastIndex(of: "("), rawItem.hasSuffix(")") {
                let name = rawItem[..<open].trimmingCharacters(in: .whitespacesAndNewlines)
                let statusStart = rawItem.index(after: open)
                let statusEnd = rawItem.index(before: rawItem.endIndex)
                let status = rawItem[statusStart..<statusEnd].trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    results.append((name, status.isEmpty ? nil : status))
                }
            } else {
                results.append((rawItem, nil))
            }
        }
        return results
    }

    static func health(fromComponentStatus raw: String?) -> OfficialHealthState {
        let token = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch token {
        case "operational", "available":
            return .operational
        case "degraded performance", "degraded_performance", "degraded":
            return .degradedPerformance
        case "partial outage", "partial_outage":
            return .partialOutage
        case "major outage", "major_outage", "full outage", "full_outage":
            return .majorOutage
        case "under maintenance", "under_maintenance", "maintenance":
            return .underMaintenance
        default:
            return .unknown
        }
    }

    static func strippedText(_ html: String) -> String {
        var text = html
        if let regex = try? NSRegularExpression(pattern: "(?is)<[^>]+>") {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
        }
        let entities: [(String, String)] = [
            ("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
        ]
        for (entity, replacement) in entities {
            text = text.replacingOccurrences(of: entity, with: replacement)
        }
        return text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstMatch(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges >= 2,
              let capture = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[capture])
    }

    private static func sanitizeLabel(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - XMLParser delegate

private final class RSSAtomParserDelegate: NSObject, XMLParserDelegate {
    struct RawItem {
        var title: String = ""
        var rawLink: String?
        var guid: String?
        var published: String?
        var updated: String?
        var description: String = ""
        var summary: String = ""
        var content: String = ""
    }

    var feedTitle: String?
    var items: [RawItem] = []
    var parseFailed = false
    var sawFeedContainer = false

    private var builder: RawItem?
    private var currentField: Field?
    private var currentText = ""
    private var capturingFeedTitle = false

    private enum Field {
        case title, link, guid, pubDate, published, updated, date, description, summary, content
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = localName(elementName)
        if local == "rss" || local == "feed" || local == "channel" {
            sawFeedContainer = true
        }
        if local == "item" || local == "entry" {
            builder = RawItem()
            currentField = nil
            currentText = ""
            return
        }
        if var item = builder {
            if local == "link" {
                if let href = attributeDict["href"], !href.isEmpty {
                    let rel = attributeDict["rel"]?.lowercased()
                    if item.rawLink == nil || rel == "alternate" {
                        item.rawLink = href
                    }
                }
                builder = item
            }
            if currentField == nil || currentField == .title || currentField == .link {
                currentField = field(for: local)
                currentText = ""
            }
            return
        }
        if local == "title" && feedTitle == nil {
            capturingFeedTitle = true
            currentText = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentField != nil || capturingFeedTitle {
            currentText.append(string)
        }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        guard currentField != nil || capturingFeedTitle else { return }
        if let string = String(data: CDATABlock, encoding: .utf8) {
            currentText.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = localName(elementName)
        if local == "item" || local == "entry" {
            if let item = builder {
                items.append(item)
            }
            builder = nil
            currentField = nil
            currentText = ""
            return
        }
        if local == "title" && capturingFeedTitle {
            let value = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { feedTitle = value }
            capturingFeedTitle = false
            currentText = ""
            return
        }
        guard var item = builder, let field = currentField, matches(field: field, local: local) else {
            return
        }
        let value = currentText
        switch field {
        case .title:
            item.title = value.trimmingCharacters(in: .whitespacesAndNewlines)
        case .link:
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { item.rawLink = trimmed }
        case .guid:
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { item.guid = trimmed }
        case .pubDate, .date:
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { item.published = trimmed }
        case .published:
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { item.published = trimmed }
        case .updated:
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { item.updated = trimmed }
        case .description:
            item.description = value
        case .summary:
            item.summary = value
        case .content:
            item.content = value
        }
        builder = item
        currentField = nil
        currentText = ""
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: any Error) {
        parseFailed = true
    }

    private func localName(_ elementName: String) -> String {
        let suffix = elementName.split(separator: ":").last.map(String.init) ?? elementName
        return suffix.lowercased()
    }

    private func field(for local: String) -> Field? {
        switch local {
        case "title": return .title
        case "link": return .link
        case "guid", "id": return .guid
        case "pubdate": return .pubDate
        case "published": return .published
        case "updated": return .updated
        case "date": return .date
        case "description": return .description
        case "summary": return .summary
        case "content", "encoded": return .content
        default: return nil
        }
    }

    private func matches(field: Field, local: String) -> Bool {
        switch (field, local) {
        case (.title, "title"), (.link, "link"):
            return true
        case (.guid, "guid"), (.guid, "id"):
            return true
        case (.pubDate, "pubdate"), (.published, "published"), (.updated, "updated"), (.date, "date"):
            return true
        case (.description, "description"), (.summary, "summary"):
            return true
        case (.content, "content"), (.content, "encoded"):
            return true
        default:
            return false
        }
    }
}
