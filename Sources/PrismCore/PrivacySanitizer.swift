import CryptoKit
import Darwin
import Foundation
import OSLog

public enum PrivacySanitizer: Sendable {
    private static let replacement = "[已脱敏]"
    private static let ipv6Candidates = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])(?=[0-9A-Fa-f:.]*:)[0-9A-Fa-f:.]{2,}(?:%[A-Za-z0-9_.~-]+)?(?![A-Za-z0-9_])"#
    )

    private static let sensitivePatterns = [
        #"(?is)-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----.*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#,
        #"(?im)\b(?:authorization|proxy-authorization|cookie|set-cookie)\s*:[^\r\n]+"#,
        #"(?i)\b(?:bearer|basic)[ \t]+[A-Za-z0-9+/_.=-]+"#,
        #"(?i)\b(?:[a-z][a-z0-9+.-]*:)?//[^\s<>"'\\]+"#,
        #"(?i)["']?\b(?:user(?:name)?|pass(?:word|wd)?|token|(?:access|refresh|api|auth)[_-]?token|secret|client[_-]?secret|api[_-]?key|private[_-]?key|subscription[_-]?url|uuid|authorization|cookie)["']?\s*[:=]\s*(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s,;&}\]]+)"#,
        #"(?i)\b[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\b"#,
        #"(?i)\b(?:sk-[A-Za-z0-9_-]{8,}|AIza[A-Za-z0-9_-]{20,}|(?:gh[pousr]_|github_pat_)[A-Za-z0-9_]{8,}|eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)\b"#,
    ]

    /// Use the same installation-specific Keychain key for stable local IDs.
    /// Pass the normalized chain in hop order, including upstream dialers.
    public static func pathID(for normalizedChain: [String], key: SymmetricKey) -> String {
        var input = Data("com.jqbuilds.Prism.path.v1\0".utf8)
        for component in normalizedChain {
            let bytes = Data(component.utf8)
            var length = UInt64(bytes.count).bigEndian
            withUnsafeBytes(of: &length) { input.append(contentsOf: $0) }
            input.append(bytes)
        }
        let digest = HMAC<SHA256>.authenticationCode(for: input, using: key)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Redacts text intended for log messages, display labels and diagnostics.
    /// Controller bodies and traffic from unrelated apps must never be passed here.
    public static func redact(_ text: String) -> String {
        var output = text
        for pattern in sensitivePatterns {
            output = output.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }

        // IPv6 tokens are validated with inet_pton so clock times and other
        // colon-delimited diagnostics remain readable.
        let ipv6Redacted = NSMutableString(string: output)
        let wholeRange = NSRange(output.startIndex..., in: output)
        for match in ipv6Candidates.matches(in: output, range: wholeRange).reversed() {
            let candidate = ipv6Redacted.substring(with: match.range)
            let address = candidate.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if isIPv6Address(address) {
                let sanitized = candidate.replacingOccurrences(of: address, with: replacement)
                ipv6Redacted.replaceCharacters(in: match.range, with: sanitized)
            }
        }

        return (ipv6Redacted as String).replacingOccurrences(
            of: #"(?<![\w.])(?:[0-9]{1,3}\.){3}[0-9]{1,3}(?!\w|\.[0-9])"#,
            with: replacement,
            options: .regularExpression
        )
    }

    static func isIPv6Address(_ value: String) -> Bool {
        let address = String(value.prefix(while: { $0 != "%" }))
        var parsed = in6_addr()
        return address.withCString { inet_pton(AF_INET6, $0, &parsed) == 1 }
    }
}

public struct PrismLogger: Sendable {
    public enum Category: String, Sendable {
        case core, proxy, networking, metrics, storage, ui, app
    }

    public static let subsystem = "com.jqbuilds.Prism"

    private let logger: Logger

    public init(category: Category) {
        logger = Logger(subsystem: Self.subsystem, category: category.rawValue)
    }

    public func debug(_ summary: String) { log(.debug, summary) }
    public func info(_ summary: String) { log(.info, summary) }
    public func warning(_ summary: String) { log(.default, summary) }
    public func error(_ summary: String) { log(.error, summary) }

    private func log(_ level: OSLogType, _ summary: String) {
        logger.log(level: level, "\(PrivacySanitizer.redact(summary), privacy: .private)")
    }
}
