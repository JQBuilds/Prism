import Darwin
import Foundation
import PrismCore
import SQLite3

public actor LocalOfficialStatusStore: OfficialStatusStoreProtocol {
    public static let databaseFilename = "official-status.sqlite3"
    public nonisolated let directoryURL: URL
    public nonisolated let databaseURL: URL

    private static let retentionSeconds = TimeInterval(OfficialStatusContract.retainedHistoryDays * 86_400)
    private let now: @Sendable () -> Date
    private var retentionPolicy: RetentionPolicy
    private var database: OfficialStatusDatabase?

    public init(
        directoryURL: URL? = nil,
        retentionPolicy: RetentionPolicy = .sevenDays,
        now: @escaping @Sendable () -> Date = { .now }
    ) throws {
        let directory = directoryURL ?? LocalHistoryStore.defaultDirectoryURL
        self.directoryURL = directory
        self.databaseURL = directory.appendingPathComponent(Self.databaseFilename)
        self.retentionPolicy = retentionPolicy
        self.now = now

        if retentionPolicy == .disabled {
            try Self.removeDatabaseFiles(at: databaseURL)
        } else {
            try Self.prepareDirectory(directory)
        }
    }

    public func cachedEntry(for providerID: StatusProviderID) async throws -> OfficialStatusCacheEntry? {
        guard retentionPolicy != .disabled else { return nil }
        let cutoff = now().addingTimeInterval(-Self.retentionSeconds)
        return try withDatabase { database in
            try Self.prune(database, before: cutoff)
            return try database.statement("SELECT projection FROM provider_cache WHERE provider = ?1") { statement in
                try database.bind(providerID.rawValue, at: 1, to: statement)
                guard try database.step(statement) else { return nil }
                var entry = try database.decode(OfficialStatusCacheEntry.self, from: statement)
                Self.removeExpiredIncidents(from: &entry.snapshot, before: cutoff)
                Self.sanitizeDescriptions(in: &entry.snapshot)
                return entry
            }
        }
    }

    public func save(_ entry: OfficialStatusCacheEntry, observation: OfficialObservationEvent?) async throws {
        guard retentionPolicy != .disabled else { return }
        let cutoff = now().addingTimeInterval(-Self.retentionSeconds)
        let projection = Self.project(entry, cutoff: cutoff)
        try withDatabase { database in
            try database.execute("BEGIN IMMEDIATE")
            do {
                try database.statement("""
                    INSERT INTO provider_cache(provider, projection) VALUES (?1, ?2)
                    ON CONFLICT(provider) DO UPDATE SET projection = excluded.projection
                    """) { statement in
                    try database.bind(projection.snapshot.id.rawValue, at: 1, to: statement)
                    try database.bindEncoded(projection, at: 2, to: statement)
                    _ = try database.step(statement)
                }
                if let observation, observation.timestamp >= cutoff {
                    try Self.insert(observation, into: database)
                }
                try Self.prune(database, before: cutoff)
                try database.execute("COMMIT")
            } catch {
                try? database.execute("ROLLBACK")
                throw error
            }
        }
    }

    public func append(_ event: OfficialObservationEvent) async throws {
        guard retentionPolicy != .disabled else { return }
        let cutoff = now().addingTimeInterval(-Self.retentionSeconds)
        try withDatabase { database in
            if event.timestamp >= cutoff { try Self.insert(event, into: database) }
            try Self.prune(database, before: cutoff)
        }
    }

    public func observations(
        for providerID: StatusProviderID, from start: Date, to end: Date
    ) async throws -> [OfficialObservationEvent] {
        guard retentionPolicy != .disabled, start < end else { return [] }
        let cutoff = now().addingTimeInterval(-Self.retentionSeconds)
        return try withDatabase { database in
            try Self.prune(database, before: cutoff)
            return try database.statement("""
                WITH preceding_snapshot AS (
                    SELECT rowid FROM observations WHERE provider = ?1 AND boundary = 0 AND timestamp < ?2
                    ORDER BY timestamp DESC, rowid DESC LIMIT 1
                ), preceding_boundary AS (
                    SELECT rowid FROM observations WHERE (provider = ?1 OR provider IS NULL)
                        AND boundary = 1 AND timestamp < ?2
                    ORDER BY timestamp DESC, rowid DESC LIMIT 1
                )
                SELECT projection FROM observations
                WHERE ((provider = ?1 OR provider IS NULL) AND timestamp >= ?2 AND timestamp < ?3)
                    OR rowid IN (SELECT rowid FROM preceding_snapshot)
                    OR rowid IN (SELECT rowid FROM preceding_boundary)
                ORDER BY timestamp, rowid
                """) { statement in
                try database.bind(providerID.rawValue, at: 1, to: statement)
                try database.check(sqlite3_bind_double(statement, 2, start.timeIntervalSince1970))
                try database.check(sqlite3_bind_double(statement, 3, end.timeIntervalSince1970))
                var events: [OfficialObservationEvent] = []
                while try database.step(statement) {
                    events.append(try database.decode(OfficialObservationEvent.self, from: statement))
                }
                return events
            }
        }
    }

    public func applyRetention(_ policy: RetentionPolicy, now: Date) async throws {
        retentionPolicy = policy
        if policy == .disabled {
            try await clear()
        } else if database != nil || FileManager.default.fileExists(atPath: databaseURL.path) {
            try withDatabase { try Self.prune($0, before: now.addingTimeInterval(-Self.retentionSeconds)) }
        }
    }

    public func clear() async throws {
        database = nil
        try Self.removeDatabaseFiles(at: databaseURL)
    }

    private func withDatabase<Value>(_ operation: (OfficialStatusDatabase) throws -> Value) throws -> Value {
        do {
            return try operation(openDatabase())
        } catch let error where OfficialStatusDatabase.isCorruption(error) {
            database = nil
            try Self.removeDatabaseFiles(at: databaseURL)
            return try operation(openDatabase())
        }
    }

    private func openDatabase() throws -> OfficialStatusDatabase {
        if let database { return database }
        try Self.prepareDirectory(directoryURL)
        // SQLite's no-follow check covers parent directories, including macOS's
        // /var alias. Resolve the parent while retaining the final file check.
        guard let physicalPath = realpath(directoryURL.path, nil) else {
            throw HistoryStoreError.filesystem("Unable to resolve official status storage directory")
        }
        defer { free(physicalPath) }
        let canonicalDirectory = URL(fileURLWithPath: String(cString: physicalPath), isDirectory: true)
        let opened = try OfficialStatusDatabase(url: canonicalDirectory.appendingPathComponent(Self.databaseFilename))
        database = opened
        return opened
    }

    private static func prepareDirectory(_ directory: URL) throws {
        let files = FileManager.default
        try files.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let attributes = try files.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else {
            throw HistoryStoreError.filesystem("Official status storage requires a directory")
        }
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    private static func removeDatabaseFiles(at url: URL) throws {
        for suffix in ["", "-wal", "-shm", "-journal"] {
            guard unlink(url.path + suffix) == 0 || errno == ENOENT else {
                throw HistoryStoreError.filesystem("Unable to remove official status database files")
            }
        }
    }

    private static func prune(_ database: OfficialStatusDatabase, before cutoff: Date) throws {
        try database.statement("DELETE FROM observations WHERE timestamp < ?1") { statement in
            try database.check(sqlite3_bind_double(statement, 1, cutoff.timeIntervalSince1970))
            _ = try database.step(statement)
        }
    }

    private static func insert(_ event: OfficialObservationEvent, into database: OfficialStatusDatabase) throws {
        var projection = event
        let providerID: StatusProviderID?
        let isBoundary: Bool
        switch event.kind {
        case let .snapshot(provider, states, source):
            providerID = provider
            isBoundary = false
            projection.boundaryProviderID = nil
            projection.kind = .snapshot(
                providerID: provider, componentStates: states.filter { isPublicID($0.key) }, sourceKind: source
            )
        case .sessionBoundary:
            providerID = event.boundaryProviderID
            isBoundary = true
        }
        try database.statement("""
            INSERT INTO observations (id, timestamp, provider, boundary, projection)
            VALUES (?1, ?2, ?3, ?4, ?5) ON CONFLICT(id) DO NOTHING
            """) { statement in
            try database.bind(event.id.uuidString, at: 1, to: statement)
            try database.check(sqlite3_bind_double(statement, 2, event.timestamp.timeIntervalSince1970))
            try database.bind(providerID?.rawValue, at: 3, to: statement)
            try database.check(sqlite3_bind_int(statement, 4, isBoundary ? 1 : 0))
            try database.bindEncoded(projection, at: 5, to: statement)
            _ = try database.step(statement)
        }
    }

    private static func project(_ entry: OfficialStatusCacheEntry, cutoff: Date) -> OfficialStatusCacheEntry {
        var snapshot = entry.snapshot
        snapshot.displayName = snapshot.id.displayName
        snapshot.officialURL = safeURL(snapshot.officialURL, provider: snapshot.id) ?? snapshot.id.officialURL
        snapshot.lastFailureSummary = snapshot.lastFailureSummary.map(shortText)
        removeExpiredIncidents(from: &snapshot, before: cutoff)
        snapshot.activeIncidents = snapshot.activeIncidents.compactMap(projectIncident)
        snapshot.recentResolvedIncidents = snapshot.recentResolvedIncidents.compactMap(projectIncident)
        snapshot.scheduledMaintenances = snapshot.scheduledMaintenances.compactMap(projectIncident)
        snapshot.productGroups = snapshot.productGroups.filter { isPublicID($0.id) }.map { group in
            var group = group
            group.displayName = shortText(group.displayName)
            group.localizedName = group.localizedName.map(shortText)
            group.components = group.components.filter { isPublicID($0.id) }.map { component in
                var component = component
                component.groupID = isPublicID(component.groupID) ? component.groupID : group.id
                component.displayName = shortText(component.displayName)
                component.localizedName = component.localizedName.map(shortText)
                component.officialName = shortText(component.officialName)
                component.statusDescription = sanitizedDescription(component.statusDescription)
                component.relatedIncidentIDs = component.relatedIncidentIDs.filter(isPublicID)
                component.parentGroupComponentID = component.parentGroupComponentID.flatMap { isPublicID($0) ? $0 : nil }
                component.history30d = []
                component.history90d = []
                return component
            }
            return group
        }
        if var diagnostics = snapshot.schemaDiagnostics {
            diagnostics.summaryMissingIDs = diagnostics.summaryMissingIDs.filter(isPublicID)
            diagnostics.unknownComponentIDs = diagnostics.unknownComponentIDs.filter(isPublicID)
            diagnostics.missingWhitelistProductIDs = diagnostics.missingWhitelistProductIDs.filter(isPublicID)
            snapshot.schemaDiagnostics = diagnostics
        }
        let headers = entry.conditionalHeaders.compactMapValues { validators -> StatusConditionalHeaders? in
            let eTag = cleanValidator(validators.eTag)
            let lastModified = cleanValidator(validators.lastModified)
            guard eTag != nil || lastModified != nil else { return nil }
            return StatusConditionalHeaders(eTag: eTag, lastModified: lastModified)
        }.filter { url, _ in safeURL(url, provider: snapshot.id) == url }
        return OfficialStatusCacheEntry(snapshot: snapshot, conditionalHeaders: headers)
    }

    private static func removeExpiredIncidents(from snapshot: inout StatusProviderSnapshot, before cutoff: Date) {
        snapshot.recentResolvedIncidents.removeAll { ($0.resolvedAt ?? $0.updatedAt ?? $0.startedAt) < cutoff }
    }

    private static func projectIncident(_ incident: ServiceIncident) -> ServiceIncident? {
        guard isPublicID(incident.id) else { return nil }
        var incident = incident
        incident.title = shortText(incident.title)
        let remaining = OfficialStatusContract.persistedSummaryCharacterLimit - incident.title.count
        incident.summary = String(shortText(incident.summary).prefix(remaining))
        incident.affectedComponentIDs = incident.affectedComponentIDs.filter(isPublicID)
        incident.affectedComponentNames = incident.affectedComponentNames.map(shortText)
        incident.officialURL = incident.officialURL.flatMap { safeURL($0, provider: incident.providerID) }
        incident.updates = []
        return incident
    }

    private static func shortText(_ value: String) -> String {
        let plainText = value.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
        let redacted = PrivacySanitizer.redact(plainText)
        return String(redacted.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .prefix(OfficialStatusContract.persistedSummaryCharacterLimit))
    }

    private static let redactionPlaceholder = "[已脱敏]"

    /// Descriptions are public subtitles. Drop bare public links and redaction-only
    /// remnants instead of surfacing the sanitizer placeholder in the UI.
    private static func sanitizedDescription(_ value: String?) -> String? {
        guard let value else { return nil }
        let plainText = value.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
        let withoutLinks = plainText
            .replacingOccurrences(of: #"(?i)\b(?:https?:)?//[^\s<>"']+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)\bwww\.[^\s<>"']+"#, with: " ", options: .regularExpression)
        let redacted = shortText(withoutLinks)
        let withoutPlaceholder = redacted
            .replacingOccurrences(of: redactionPlaceholder, with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard withoutPlaceholder.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        return withoutPlaceholder
    }

    private static func sanitizeDescriptions(in snapshot: inout StatusProviderSnapshot) {
        for groupIndex in snapshot.productGroups.indices {
            for componentIndex in snapshot.productGroups[groupIndex].components.indices {
                let description = snapshot.productGroups[groupIndex].components[componentIndex].statusDescription
                snapshot.productGroups[groupIndex].components[componentIndex].statusDescription =
                    sanitizedDescription(description)
            }
        }
    }

    nonisolated static func isPublicID(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128
            && value.utf8.allSatisfy { byte in
                (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                    || [45, 46, 58, 95].contains(byte)
            }
            && PrivacySanitizer.redact(value) == value
    }

    private static func cleanValidator(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value.utf8.count <= 512,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              PrivacySanitizer.redact(value) == value else { return nil }
        return value
    }

    private static func safeURL(_ url: URL, provider: StatusProviderID) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443,
              let host = parts.encodedHost?.lowercased() else { return nil }
        let allowed = switch provider {
        case .openai: host == "status.openai.com"
        case .anthropic: host == "status.anthropic.com" || host == "status.claude.com"
        case .googleGemini, .googleAntigravity:
            host == "status.cloud.google.com" ||
            (host == "www.google.com" && parts.percentEncodedPath.hasPrefix("/appsstatus/dashboard/"))
        }
        guard allowed, !parts.percentEncodedPath.contains("%"), !parts.path.contains("\\"),
              !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              PrivacySanitizer.redact(parts.path) == parts.path else { return nil }
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }
}

/// Owned by the store actor. SQLite never receives adapters' source bodies.
private final class OfficialStatusDatabase: @unchecked Sendable {
    private let handle: OpaquePointer
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private enum DataError: Error { case corruptRecord }

    init(url: URL) throws {
        let fd = open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw HistoryStoreError.filesystem("Unable to open official status database") }
        var info = stat()
        let secured = fstat(fd, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_nlink == 1
            && fchmod(fd, 0o600) == 0
        close(fd)
        guard secured else { throw HistoryStoreError.filesystem("Unable to secure official status database") }

        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW
        let status = sqlite3_open_v2(url.path, &connection, flags, nil)
        guard status == SQLITE_OK, let connection else {
            if let connection { sqlite3_close(connection) }
            throw HistoryStoreError.sqlite(code: status, message: "Unable to open official status database")
        }
        handle = connection
        try check(sqlite3_busy_timeout(connection, 5_000))
        try execute("""
            PRAGMA journal_mode=WAL;
            PRAGMA synchronous=NORMAL;
            PRAGMA secure_delete=ON;
            CREATE TABLE IF NOT EXISTS provider_cache (
                provider TEXT PRIMARY KEY, projection BLOB NOT NULL
            );
            CREATE TABLE IF NOT EXISTS observations (
                id TEXT NOT NULL UNIQUE, timestamp REAL NOT NULL,
                provider TEXT, boundary INTEGER NOT NULL, projection BLOB NOT NULL
            );
            CREATE INDEX IF NOT EXISTS observation_time ON observations(timestamp);
            CREATE INDEX IF NOT EXISTS observation_scope ON observations(provider, boundary, timestamp);
            """)
    }

    deinit { sqlite3_close(handle) }

    static func isCorruption(_ error: any Error) -> Bool {
        if error is DataError { return true }
        if case let HistoryStoreError.sqlite(code, _) = error {
            return [SQLITE_CORRUPT, SQLITE_NOTADB].contains(code & 0xFF)
        }
        return false
    }

    func check(_ code: Int32) throws {
        guard code == SQLITE_OK else {
            throw HistoryStoreError.sqlite(code: code, message: "Official status storage operation failed")
        }
    }

    func execute(_ sql: String) throws { try check(sqlite3_exec(handle, sql, nil, nil, nil)) }

    func statement<Value>(_ sql: String, _ body: (OpaquePointer) throws -> Value) throws -> Value {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(handle, sql, -1, &statement, nil))
        guard let statement else { throw DataError.corruptRecord }
        defer { sqlite3_finalize(statement) }
        return try body(statement)
    }

    func step(_ statement: OpaquePointer) throws -> Bool {
        let result = sqlite3_step(statement)
        if result == SQLITE_ROW { return true }
        if result == SQLITE_DONE { return false }
        try check(result)
        return false
    }

    func bind(_ value: String?, at index: Int32, to statement: OpaquePointer) throws {
        if let value {
            try check(sqlite3_bind_text(statement, index, value, -1, Self.transient))
        } else {
            try check(sqlite3_bind_null(statement, index))
        }
    }

    func bindEncoded<Value: Encodable>(_ value: Value, at index: Int32, to statement: OpaquePointer) throws {
        let data = try JSONEncoder().encode(value)
        try data.withUnsafeBytes { bytes in
            try check(sqlite3_bind_blob64(statement, index, bytes.baseAddress, UInt64(bytes.count), Self.transient))
        }
    }

    func decode<Value: Decodable>(_ type: Value.Type, from statement: OpaquePointer) throws -> Value {
        guard let bytes = sqlite3_column_blob(statement, 0),
              let value = try? JSONDecoder().decode(
                type, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
              ) else { throw DataError.corruptRecord }
        return value
    }
}
