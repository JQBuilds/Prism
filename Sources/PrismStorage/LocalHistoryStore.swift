import Foundation
import PrismCore
import PrismMetrics
import SQLite3

public enum HistoryStoreError: Error, Sendable, CustomStringConvertible {
    case sqlite(code: Int32, message: String)
    case filesystem(String)

    public var description: String {
        switch self {
        case let .sqlite(code, message): "SQLite error \(code): \(message)"
        case let .filesystem(message): "History store filesystem error: \(message)"
        }
    }
}

public struct HistoryAggregateBucket: Sendable, Hashable {
    public let serviceID: ServiceID
    public let endpointID: String
    public let routeEpochID: RouteEpochID
    public let bucketStart: Date
    public let sampleCount: Int
    public let successCount: Int
    public let failureCount: Int
    public let timeoutCount: Int
    public let minLatencyMs: Double?
    public let p50LatencyMs: Double?
    public let p95LatencyMs: Double?
    public let maxLatencyMs: Double?

    public init(
        serviceID: ServiceID,
        endpointID: String,
        routeEpochID: RouteEpochID,
        bucketStart: Date,
        sampleCount: Int,
        successCount: Int,
        failureCount: Int,
        timeoutCount: Int,
        minLatencyMs: Double?,
        p50LatencyMs: Double?,
        p95LatencyMs: Double?,
        maxLatencyMs: Double?
    ) {
        self.serviceID = serviceID
        self.endpointID = endpointID
        self.routeEpochID = routeEpochID
        self.bucketStart = bucketStart
        self.sampleCount = sampleCount
        self.successCount = successCount
        self.failureCount = failureCount
        self.timeoutCount = timeoutCount
        self.minLatencyMs = minLatencyMs
        self.p50LatencyMs = p50LatencyMs
        self.p95LatencyMs = p95LatencyMs
        self.maxLatencyMs = maxLatencyMs
    }
}

/// Native SQLite history. Only an allowlisted projection is persisted: no
/// display node names, no public IP literals, no raw controller payloads and no
/// unrelated traffic. The database uses WAL mode and 5-minute aggregates for
/// details older than 24 hours.
public actor LocalHistoryStore: HistoryStoreProtocol {
    public static let databaseFilename = "history.sqlite3"
    public static let aggregateBucketSeconds: TimeInterval = 300
    public static let rawDetailRetentionSeconds: TimeInterval = 86_400

    public nonisolated let directoryURL: URL
    public nonisolated let databaseURL: URL

    private let database: SQLiteConnection
    private let fileManager = FileManager.default
    private var isHistoryDisabled = false

    public nonisolated static var defaultDirectoryURL: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Prism", isDirectory: true)
    }

    /// Inject `directoryURL` in tests so the user's real Application Support
    /// directory is never touched.
    public init(directoryURL: URL? = nil) throws {
        let directory = directoryURL ?? Self.defaultDirectoryURL
        try Self.prepareDirectory(directory)
        let databaseURL = directory.appendingPathComponent(Self.databaseFilename)

        let database = try SQLiteConnection(url: databaseURL)
        try database.execute("PRAGMA journal_mode=WAL;")
        try database.execute("PRAGMA synchronous=NORMAL;")
        try database.execute("PRAGMA busy_timeout=5000;")
        try database.execute("""
            CREATE TABLE IF NOT EXISTS samples (
                id TEXT PRIMARY KEY,
                timestamp REAL NOT NULL,
                service_id TEXT NOT NULL,
                endpoint_id TEXT NOT NULL,
                endpoint_role TEXT NOT NULL,
                route_epoch_id TEXT NOT NULL,
                path_id TEXT NOT NULL,
                evidence_level TEXT NOT NULL,
                http_status INTEGER,
                category TEXT NOT NULL,
                total_duration_ms REAL,
                dns_ms REAL,
                dns_origin TEXT NOT NULL,
                tcp_ms REAL,
                tcp_origin TEXT NOT NULL,
                tls_ms REAL,
                tls_origin TEXT NOT NULL,
                ttfb_ms REAL,
                is_connection_reused INTEGER NOT NULL,
                connection_mode TEXT NOT NULL,
                retry_after_seconds REAL,
                failure_reason_summary TEXT
            );
            CREATE INDEX IF NOT EXISTS idx_samples_lookup
                ON samples(service_id, endpoint_id, route_epoch_id, timestamp);
            CREATE INDEX IF NOT EXISTS idx_samples_timestamp ON samples(timestamp);
            CREATE TABLE IF NOT EXISTS sample_aggregates (
                service_id TEXT NOT NULL,
                endpoint_id TEXT NOT NULL,
                route_epoch_id TEXT NOT NULL,
                bucket_start REAL NOT NULL,
                sample_count INTEGER NOT NULL,
                success_count INTEGER NOT NULL,
                failure_count INTEGER NOT NULL,
                timeout_count INTEGER NOT NULL,
                min_latency_ms REAL,
                p50_latency_ms REAL,
                p95_latency_ms REAL,
                max_latency_ms REAL,
                PRIMARY KEY (service_id, endpoint_id, route_epoch_id, bucket_start)
            );
            CREATE INDEX IF NOT EXISTS idx_aggregates_lookup
                ON sample_aggregates(service_id, bucket_start);
            CREATE TABLE IF NOT EXISTS store_state (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            );
            """)

        self.directoryURL = directory
        self.databaseURL = databaseURL
        self.database = database
        if Self.readDisabledState(database) {
            self.isHistoryDisabled = true
            try database.execute("DELETE FROM samples;")
            try database.execute("DELETE FROM sample_aggregates;")
        }
        try Self.applyPermissions(directory: directory, databaseURL: databaseURL)
    }

    public func append(_ sample: ProbeSample) async throws {
        guard !isHistoryDisabled else { return }
        let sql = """
            INSERT OR REPLACE INTO samples (
                id, timestamp, service_id, endpoint_id, endpoint_role, route_epoch_id,
                path_id, evidence_level, http_status, category, total_duration_ms,
                dns_ms, dns_origin, tcp_ms, tcp_origin, tls_ms, tls_origin, ttfb_ms,
                is_connection_reused, connection_mode, retry_after_seconds,
                failure_reason_summary
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13,
                      ?14, ?15, ?16, ?17, ?18, ?19, ?20, ?21, ?22)
            """
        let statement = try database.prepare(sql)
        defer { sqlite3_finalize(statement) }

        bindText(statement, 1, sample.id.uuidString)
        bindDouble(statement, 2, sample.timestamp.timeIntervalSince1970)
        bindText(statement, 3, sample.serviceID.rawValue)
        bindText(statement, 4, sample.endpointID)
        bindText(statement, 5, sample.endpointRole.rawValue)
        bindText(statement, 6, sample.routeEpochID.rawValue.uuidString)
        bindText(statement, 7, PrivacySanitizer.redact(sample.pathID))
        bindText(statement, 8, sample.evidenceLevel.rawValue)
        bindInt(statement, 9, sample.httpStatusCode)
        bindText(statement, 10, sample.category.rawValue)
        bindDouble(statement, 11, sample.timing.totalDurationMs)
        bindDouble(statement, 12, sample.timing.dnsMs)
        bindText(statement, 13, sample.timing.dnsOrigin.rawValue)
        bindDouble(statement, 14, sample.timing.tcpMs)
        bindText(statement, 15, sample.timing.tcpOrigin.rawValue)
        bindDouble(statement, 16, sample.timing.tlsMs)
        bindText(statement, 17, sample.timing.tlsOrigin.rawValue)
        bindDouble(statement, 18, sample.timing.ttfbMs)
        bindInt(statement, 19, sample.timing.isConnectionReused ? 1 : 0)
        bindText(statement, 20, sample.connectionMode.rawValue)
        bindDouble(statement, 21, sample.retryAfterSeconds)
        bindText(
            statement, 22,
            sample.failureReasonSummary.map(PrivacySanitizer.redact)
        )
        _ = try database.step(statement)
        try Self.applyPermissions(directory: directoryURL, databaseURL: databaseURL)
    }

    public func samples(
        for serviceID: ServiceID,
        endpointID: String?,
        routeEpochID: RouteEpochID?,
        in range: ClosedRange<Date>
    ) async throws -> [ProbeSample] {
        let sql = """
            SELECT id, timestamp, service_id, endpoint_id, endpoint_role,
                   route_epoch_id, path_id, evidence_level, http_status, category,
                   total_duration_ms, dns_ms, dns_origin, tcp_ms, tcp_origin,
                   tls_ms, tls_origin, ttfb_ms, is_connection_reused,
                   connection_mode, retry_after_seconds, failure_reason_summary
            FROM samples
            WHERE service_id = ?1
              AND timestamp >= ?2
              AND timestamp <= ?3
              AND (?4 IS NULL OR endpoint_id = ?4)
              AND (?5 IS NULL OR route_epoch_id = ?5)
            ORDER BY timestamp ASC
            """
        let statement = try database.prepare(sql)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, serviceID.rawValue)
        bindDouble(statement, 2, range.lowerBound.timeIntervalSince1970)
        bindDouble(statement, 3, range.upperBound.timeIntervalSince1970)
        bindText(statement, 4, endpointID)
        bindText(statement, 5, routeEpochID?.rawValue.uuidString)

        var results: [ProbeSample] = []
        while try database.step(statement) {
            guard let sample = decodeSample(statement) else { continue }
            results.append(sample)
        }
        return results
    }

    public func aggregates(
        for serviceID: ServiceID,
        endpointID: String? = nil,
        routeEpochID: RouteEpochID? = nil,
        in range: ClosedRange<Date>
    ) async throws -> [HistoryAggregateBucket] {
        let sql = """
            SELECT service_id, endpoint_id, route_epoch_id, bucket_start,
                   sample_count, success_count, failure_count, timeout_count,
                   min_latency_ms, p50_latency_ms, p95_latency_ms, max_latency_ms
            FROM sample_aggregates
            WHERE service_id = ?1
              AND bucket_start <= ?2
              AND (bucket_start + ?3) > ?4
              AND (?5 IS NULL OR endpoint_id = ?5)
              AND (?6 IS NULL OR route_epoch_id = ?6)
            ORDER BY bucket_start ASC
            """
        let statement = try database.prepare(sql)
        defer { sqlite3_finalize(statement) }
        bindText(statement, 1, serviceID.rawValue)
        bindDouble(statement, 2, range.upperBound.timeIntervalSince1970)
        bindDouble(statement, 3, Self.aggregateBucketSeconds)
        bindDouble(statement, 4, range.lowerBound.timeIntervalSince1970)
        bindText(statement, 5, endpointID)
        bindText(statement, 6, routeEpochID?.rawValue.uuidString)

        var results: [HistoryAggregateBucket] = []
        while try database.step(statement) {
            guard let serviceRaw = readText(statement, 0),
                  let service = ServiceID(rawValue: serviceRaw),
                  let endpoint = readText(statement, 1),
                  let epochRaw = readText(statement, 2),
                  let epochUUID = UUID(uuidString: epochRaw),
                  let bucketStart = readDouble(statement, 3),
                  let sampleCount = readInt(statement, 4),
                  let successCount = readInt(statement, 5),
                  let failureCount = readInt(statement, 6),
                  let timeoutCount = readInt(statement, 7) else { continue }
            results.append(HistoryAggregateBucket(
                serviceID: service,
                endpointID: endpoint,
                routeEpochID: RouteEpochID(rawValue: epochUUID),
                bucketStart: Date(timeIntervalSince1970: bucketStart),
                sampleCount: sampleCount,
                successCount: successCount,
                failureCount: failureCount,
                timeoutCount: timeoutCount,
                minLatencyMs: readDouble(statement, 8),
                p50LatencyMs: readDouble(statement, 9),
                p95LatencyMs: readDouble(statement, 10),
                maxLatencyMs: readDouble(statement, 11)
            ))
        }
        return results
    }

    public func applyRetention(_ policy: RetentionPolicy, now: Date = Date()) async throws {
        guard let duration = policy.duration else {
            isHistoryDisabled = true
            try setDisabledState(true)
            try await clear()
            return
        }
        if isHistoryDisabled {
            isHistoryDisabled = false
            try setDisabledState(false)
        }

        let durationSeconds = Self.seconds(of: duration)
        let nowSeconds = now.timeIntervalSince1970
        let cutoff = nowSeconds - durationSeconds
        try database.execute("BEGIN IMMEDIATE;")
        do {
            let deleteSamples = try database.prepare("DELETE FROM samples WHERE timestamp < ?1;")
            bindDouble(deleteSamples, 1, cutoff)
            _ = try database.step(deleteSamples)
            sqlite3_finalize(deleteSamples)

            let deleteAggregates = try database.prepare(
                "DELETE FROM sample_aggregates WHERE bucket_start < ?1;"
            )
            bindDouble(deleteAggregates, 1, cutoff)
            _ = try database.step(deleteAggregates)
            sqlite3_finalize(deleteAggregates)

            if durationSeconds > Self.rawDetailRetentionSeconds {
                // Align the raw-detail cutoff down to a complete bucket start.
                // A bucket straddling the 24-hour boundary stays raw until it is
                // entirely old enough, so a later `INSERT OR REPLACE` can never
                // overwrite a previously truncated aggregate with only half of
                // the bucket's rows.
                let rawCutoff = nowSeconds - Self.rawDetailRetentionSeconds
                let alignedUpperBound = (rawCutoff / Self.aggregateBucketSeconds)
                    .rounded(.down) * Self.aggregateBucketSeconds
                try downsample(lowerBound: cutoff, upperBound: alignedUpperBound)
            }
            try database.execute("COMMIT;")
        } catch {
            _ = try? database.execute("ROLLBACK;")
            throw error
        }
        _ = try? database.execute("PRAGMA wal_checkpoint(TRUNCATE);")
        try Self.applyPermissions(directory: directoryURL, databaseURL: databaseURL)
    }

    public func clear() async throws {
        try database.execute("BEGIN IMMEDIATE;")
        do {
            try database.execute("DELETE FROM samples;")
            try database.execute("DELETE FROM sample_aggregates;")
            try database.execute("COMMIT;")
        } catch {
            _ = try? database.execute("ROLLBACK;")
            throw error
        }
        _ = try? database.execute("PRAGMA wal_checkpoint(TRUNCATE);")
        _ = try? database.execute("VACUUM;")
        try Self.applyPermissions(directory: directoryURL, databaseURL: databaseURL)
    }

    private static func seconds(of duration: Duration) -> TimeInterval {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    private func setDisabledState(_ disabled: Bool) throws {
        if disabled {
            let statement = try database.prepare(
                "INSERT OR REPLACE INTO store_state (key, value) VALUES ('history_disabled', '1');"
            )
            _ = try database.step(statement)
            sqlite3_finalize(statement)
        } else {
            let statement = try database.prepare(
                "DELETE FROM store_state WHERE key = 'history_disabled';"
            )
            _ = try database.step(statement)
            sqlite3_finalize(statement)
        }
    }

    private static func readDisabledState(_ database: SQLiteConnection) -> Bool {
        guard let statement = try? database.prepare(
            "SELECT value FROM store_state WHERE key = 'history_disabled' LIMIT 1;"
        ) else { return false }
        defer { sqlite3_finalize(statement) }
        guard (try? database.step(statement)) == true else { return false }
        return readText(statement, 0) == "1"
    }

    // MARK: - Downsampling

    private struct AggregateKey: Hashable {
        let serviceID: String
        let endpointID: String
        let routeEpochID: String
        let bucketStart: TimeInterval
    }

    private struct AggregateAccumulator {
        var sampleCount = 0
        var successCount = 0
        var failureCount = 0
        var timeoutCount = 0
        var latencies: [Double] = []
    }

    /// Buckets details older than 24 hours into 5-minute aggregates and removes
    /// the raw rows. Peak and failure counts are preserved in the aggregate.
    private func downsample(lowerBound: TimeInterval, upperBound: TimeInterval) throws {
        guard lowerBound < upperBound else { return }
        let sql = """
            SELECT service_id, endpoint_id, route_epoch_id, timestamp,
                   total_duration_ms, category
            FROM samples
            WHERE timestamp >= ?1 AND timestamp < ?2
            ORDER BY timestamp ASC
            """
        let statement = try database.prepare(sql)
        bindDouble(statement, 1, lowerBound)
        bindDouble(statement, 2, upperBound)

        var accumulators: [AggregateKey: AggregateAccumulator] = [:]
        while try database.step(statement) {
            guard let serviceRaw = readText(statement, 0),
                  let endpoint = readText(statement, 1),
                  let epochRaw = readText(statement, 2),
                  let timestamp = readDouble(statement, 3),
                  let categoryRaw = readText(statement, 5),
                  let category = ProbeOutcomeCategory(rawValue: categoryRaw) else { continue }
            let bucketStart = (timestamp / Self.aggregateBucketSeconds)
                .rounded(.down) * Self.aggregateBucketSeconds
            let key = AggregateKey(
                serviceID: serviceRaw,
                endpointID: endpoint,
                routeEpochID: epochRaw,
                bucketStart: bucketStart
            )
            var accumulator = accumulators[key] ?? AggregateAccumulator()
            if category.countsAsValidCompletedSample {
                accumulator.sampleCount += 1
                if category.countsAsSuccess {
                    accumulator.successCount += 1
                    // Aggregated latency percentiles use successful completions
                    // only, matching PrismMetricsCalculator's latency window. A
                    // 5xx or other failure duration must never inflate them.
                    if let latency = readDouble(statement, 4), latency.isFinite, latency >= 0 {
                        accumulator.latencies.append(latency)
                    }
                } else if category.countsAsNonTimeoutFailure {
                    accumulator.failureCount += 1
                } else if category.countsAsTimeout {
                    accumulator.timeoutCount += 1
                }
            }
            accumulators[key] = accumulator
        }
        sqlite3_finalize(statement)

        let insertSQL = """
            INSERT OR REPLACE INTO sample_aggregates (
                service_id, endpoint_id, route_epoch_id, bucket_start,
                sample_count, success_count, failure_count, timeout_count,
                min_latency_ms, p50_latency_ms, p95_latency_ms, max_latency_ms
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)
            """
        for (key, accumulator) in accumulators where accumulator.sampleCount > 0 {
            let insert = try database.prepare(insertSQL)
            bindText(insert, 1, key.serviceID)
            bindText(insert, 2, key.endpointID)
            bindText(insert, 3, key.routeEpochID)
            bindDouble(insert, 4, key.bucketStart)
            bindInt(insert, 5, accumulator.sampleCount)
            bindInt(insert, 6, accumulator.successCount)
            bindInt(insert, 7, accumulator.failureCount)
            bindInt(insert, 8, accumulator.timeoutCount)
            bindDouble(insert, 9, accumulator.latencies.min())
            bindDouble(
                insert, 10,
                PrismMetricsCalculator.percentile(accumulator.latencies, p: 0.5)
            )
            bindDouble(
                insert, 11,
                PrismMetricsCalculator.percentile(accumulator.latencies, p: 0.95)
            )
            bindDouble(insert, 12, accumulator.latencies.max())
            _ = try database.step(insert)
            sqlite3_finalize(insert)
        }

        let deleteSQL = "DELETE FROM samples WHERE timestamp >= ?1 AND timestamp < ?2;"
        let delete = try database.prepare(deleteSQL)
        bindDouble(delete, 1, lowerBound)
        bindDouble(delete, 2, upperBound)
        _ = try database.step(delete)
        sqlite3_finalize(delete)
    }

    // MARK: - Row decoding

    private func decodeSample(_ statement: OpaquePointer) -> ProbeSample? {
        guard let idRaw = readText(statement, 0),
              let id = UUID(uuidString: idRaw),
              let timestamp = readDouble(statement, 1),
              let serviceRaw = readText(statement, 2),
              let service = ServiceID(rawValue: serviceRaw),
              let endpointID = readText(statement, 3),
              let roleRaw = readText(statement, 4),
              let role = EndpointRole(rawValue: roleRaw),
              let epochRaw = readText(statement, 5),
              let epochUUID = UUID(uuidString: epochRaw),
              let pathID = readText(statement, 6),
              let evidenceRaw = readText(statement, 7),
              let evidence = RouteEvidenceLevel(rawValue: evidenceRaw),
              let categoryRaw = readText(statement, 9),
              let category = ProbeOutcomeCategory(rawValue: categoryRaw),
              let connectionModeRaw = readText(statement, 19),
              let connectionMode = ProbeConnectionMode(rawValue: connectionModeRaw),
              let dnsOriginRaw = readText(statement, 12),
              let dnsOrigin = TimingOriginNote(rawValue: dnsOriginRaw),
              let tcpOriginRaw = readText(statement, 14),
              let tcpOrigin = TimingOriginNote(rawValue: tcpOriginRaw),
              let tlsOriginRaw = readText(statement, 16),
              let tlsOrigin = TimingOriginNote(rawValue: tlsOriginRaw) else {
            return nil
        }
        return ProbeSample(
            id: id,
            timestamp: Date(timeIntervalSince1970: timestamp),
            serviceID: service,
            endpointID: endpointID,
            endpointRole: role,
            routeEpochID: RouteEpochID(rawValue: epochUUID),
            pathID: pathID,
            displayNodeName: nil,
            evidenceLevel: evidence,
            httpStatusCode: readInt(statement, 8),
            category: category,
            timing: ProbeTimingBreakdown(
                totalDurationMs: readDouble(statement, 10),
                dnsMs: readDouble(statement, 11),
                dnsOrigin: dnsOrigin,
                tcpMs: readDouble(statement, 13),
                tcpOrigin: tcpOrigin,
                tlsMs: readDouble(statement, 15),
                tlsOrigin: tlsOrigin,
                ttfbMs: readDouble(statement, 17),
                isConnectionReused: readInt(statement, 18) == 1
            ),
            connectionMode: connectionMode,
            retryAfterSeconds: readDouble(statement, 20),
            failureReasonSummary: readText(statement, 21)
        )
    }

    // MARK: - Permissions

    private static func prepareDirectory(_ directory: URL) throws {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw HistoryStoreError.filesystem("Path exists and is not a directory")
            }
        } else {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        try fileManager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directory.path
        )
    }

    private static func applyPermissions(directory: URL, databaseURL: URL) throws {
        let fileManager = FileManager.default
        try? fileManager.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directory.path
        )
        for path in [
            databaseURL.path,
            databaseURL.path + "-wal",
            databaseURL.path + "-shm",
        ] where fileManager.fileExists(atPath: path) {
            try? fileManager.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: path
            )
        }
    }
}

// MARK: - SQLite bridge

private final class SQLiteConnection: @unchecked Sendable {
    private var handle: OpaquePointer?

    init(url: URL) throws {
        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let status = sqlite3_open_v2(url.path, &connection, flags, nil)
        guard status == SQLITE_OK, let connection else {
            let message = connection.map { String(cString: sqlite3_errmsg($0)) }
                ?? "unable to open database"
            if let connection { sqlite3_close(connection) }
            throw HistoryStoreError.sqlite(code: status, message: message)
        }
        handle = connection
        sqlite3_busy_timeout(connection, 5_000)
    }

    deinit {
        if let handle { sqlite3_close(handle) }
    }

    func execute(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<CChar>?
        let status = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        guard status == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) }
                ?? String(cString: sqlite3_errmsg(handle))
            sqlite3_free(errorMessage)
            throw HistoryStoreError.sqlite(code: status, message: message)
        }
    }

    func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        let status = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard status == SQLITE_OK, let statement else {
            throw HistoryStoreError.sqlite(
                code: status,
                message: String(cString: sqlite3_errmsg(handle))
            )
        }
        return statement
    }

    func step(_ statement: OpaquePointer) throws -> Bool {
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default:
            throw HistoryStoreError.sqlite(
                code: sqlite3_errcode(handle),
                message: String(cString: sqlite3_errmsg(handle))
            )
        }
    }
}

private func bindText(_ statement: OpaquePointer, _ index: Int32, _ value: String?) {
    if let value {
        sqlite3_bind_text(
            statement, index, value, -1,
            unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        )
    } else {
        sqlite3_bind_null(statement, index)
    }
}

private func bindDouble(_ statement: OpaquePointer, _ index: Int32, _ value: Double?) {
    if let value {
        sqlite3_bind_double(statement, index, value)
    } else {
        sqlite3_bind_null(statement, index)
    }
}

private func bindInt(_ statement: OpaquePointer, _ index: Int32, _ value: Int?) {
    if let value {
        sqlite3_bind_int64(statement, index, Int64(value))
    } else {
        sqlite3_bind_null(statement, index)
    }
}

private func readText(_ statement: OpaquePointer, _ index: Int32) -> String? {
    guard let value = sqlite3_column_text(statement, index) else { return nil }
    return String(cString: value)
}

private func readDouble(_ statement: OpaquePointer, _ index: Int32) -> Double? {
    guard sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
    return sqlite3_column_double(statement, index)
}

private func readInt(_ statement: OpaquePointer, _ index: Int32) -> Int? {
    guard sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
    return Int(sqlite3_column_int64(statement, index))
}
