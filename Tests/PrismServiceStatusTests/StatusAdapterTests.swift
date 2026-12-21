import Foundation
import PrismCore
import PrismServiceStatus
import Testing

// MARK: - Shared test doubles

enum PBTestTransportError: Error, Sendable {
    case timeout
}

struct PBRecordedRequest: Sendable, Hashable {
    let url: URL
    let providerID: StatusProviderID
    let resource: StatusSourceResourceKind
    let conditionalHeaders: StatusConditionalHeaders?
    let transport: ProbeTransportRoute
}

enum PBMockReply: Sendable {
    case payload(Data, StatusConditionalHeaders)
    case notModified(StatusConditionalHeaders)
    case httpError(StatusSourceHTTPError)
    case timeout
}

actor PBTestHTTPClient: StatusSourceHTTPClientProtocol {
    private var queues: [String: [PBMockReply]]
    private let defaultReply: PBMockReply?
    private(set) var requests: [PBRecordedRequest] = []

    init(replies: [URL: PBMockReply] = [:], defaultReply: PBMockReply? = nil) {
        var mapped: [String: [PBMockReply]] = [:]
        for (url, reply) in replies { mapped[url.absoluteString] = [reply] }
        self.queues = mapped
        self.defaultReply = defaultReply
    }

    init(sequences: [URL: [PBMockReply]], defaultReply: PBMockReply? = nil) {
        var mapped: [String: [PBMockReply]] = [:]
        for (url, replies) in sequences { mapped[url.absoluteString] = replies }
        self.queues = mapped
        self.defaultReply = defaultReply
    }

    func fetch(
        _ url: URL,
        providerID: StatusProviderID,
        resource: StatusSourceResourceKind,
        conditionalHeaders: StatusConditionalHeaders?,
        transport: ProbeTransportRoute
    ) async throws -> StatusSourceHTTPResponse {
        requests.append(
            PBRecordedRequest(
                url: url, providerID: providerID, resource: resource,
                conditionalHeaders: conditionalHeaders, transport: transport
            )
        )
        let key = url.absoluteString
        let reply: PBMockReply?
        if var queue = queues[key], !queue.isEmpty {
            let first = queue.removeFirst()
            if queue.isEmpty {
                queues[key] = [first]
            } else {
                queues[key] = queue
            }
            reply = first
        } else {
            reply = defaultReply
        }
        guard let reply else {
            throw StatusSourceHTTPError.httpStatus(404, retryAfter: nil)
        }
        switch reply {
        case let .payload(data, validators):
            return .payload(data, validators: validators)
        case let .notModified(validators):
            return .notModified(validators: validators)
        case let .httpError(error):
            throw error
        case .timeout:
            throw PBTestTransportError.timeout
        }
    }
}

// MARK: - Shared helpers

func pbJSON(_ object: Any) -> Data {
    // swiftlint:disable:next force_try
    try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
}

func pbDate(_ string: String) -> Date {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    if let date = formatter.date(from: string) { return date }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: string) { return date }
    fatalError("Invalid test date: \(string)")
}

var pbUTC: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

var pbLosAngeles: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    return calendar
}

func pbCaptureError<T>(_ operation: () async throws -> T) async -> Error? {
    do {
        _ = try await operation()
        return nil
    } catch {
        return error
    }
}

// MARK: - OpenAI fixtures (36 official components)

struct PBOpenAIComponentFixture {
    let id: String
    let name: String
    let position: Int
}

let pbOpenAIComponents: [PBOpenAIComponentFixture] = [
    .init(id: "01JMXBRMFE6N2NNT7DG6XZQ6PW", name: "Chat Completions", position: 0),
    .init(id: "01JP8CD9JR3HR6Y7G4Q75N4DVW", name: "Responses", position: 1),
    .init(id: "01M3Q6W0264T1RJS1YEM47CAQJ", name: "Agents", position: 2),
    .init(id: "01M3Q6W0262E8VW5DE1MJMMN0T", name: "Decisions", position: 3),
    .init(id: "01JMXBRMFEMZK0HPK19RYET250", name: "Fine-tuning", position: 4),
    .init(id: "01JMXBRMFEV0AJ0VVS68N9CD6R", name: "Embeddings", position: 5),
    .init(id: "01JMXBRMFE4MAP2BHSJNZ787WX", name: "Images", position: 6),
    .init(id: "01JMXBRMFE5ESNNV8JDHVCGSRD", name: "Batch", position: 7),
    .init(id: "01JMXBRMFEKVBWKK82B44QFMCE", name: "Audio", position: 8),
    .init(id: "01JMXBRMFEVZ7E0X9GD9FWR9WX", name: "Moderations", position: 9),
    .init(id: "01JMXBRMFEQW613TFE89F45035", name: "Realtime", position: 10),
    .init(id: "01JMXBRMFESJCBGJR10PDD3WCQ", name: "Files", position: 11),
    .init(id: "01JSM5RTJWHRWDTS6Q604VEW3B", name: "Login", position: 12),
    .init(id: "01M534EG9N1SYV22NNJPRGYESP", name: "Live", position: 13),
    .init(id: "01JMXBNJXGV1T5GT2M9XA83XNG", name: "Conversations", position: 14),
    .init(id: "01JMXBNJXG1S2D9V65P1ZZTD94", name: "Login", position: 15),
    .init(id: "01KX45G1SH21AX5DT93D4HMF0P", name: "ChatGPT Work", position: 16),
    .init(id: "01KMKFAMWKQ81YWSE1Z18R6VHR", name: "Codex in ChatGPT Desktop", position: 17),
    .init(id: "01JNKS9D9S72PMP1938PVFFQN4", name: "Compliance API", position: 18),
    .init(id: "01JMXBNJXGKKP51D4DEJ2HZJ8Q", name: "Search", position: 19),
    .init(id: "01JMXBNJXG1YMQPPCPCQX3MPA2", name: "File uploads", position: 20),
    .init(id: "01JMXBNJXGGT5SR5DB9J7GYY48", name: "Voice mode", position: 21),
    .init(id: "01JQ7EKW990MSPSWVXC7VPV2ZJ", name: "Image Generation", position: 22),
    .init(id: "01JSYVYQSWMJ9QG35XHP08BHA7", name: "Deep Research", position: 23),
    .init(id: "01JSG1XMJ9RVJJQ0E85NVSJ2AZ", name: "Agent", position: 24),
    .init(id: "01M3Q6NERHVE2WPPAQRHBAC6XB", name: "Dots", position: 25),
    .init(id: "01M3Q6NERHS4BG0HQ85VAR1SRH", name: "Space", position: 26),
    .init(id: "01KX45G1SHQQ9DTAX9S4W7FV8G", name: "Sites", position: 27),
    .init(id: "01K6TVGGGDCP0PPGCHXAG3AQX8", name: "Plugins", position: 28),
    .init(id: "01JVCV8YSWZFRSM1G5CVP253SK", name: "Codex on Web", position: 29),
    .init(id: "01KMP3KP5MGE23B80K1EK4S8PV", name: "Codex API", position: 30),
    .init(id: "01KMKFAMWKNQ84Z1766MV08ZDE", name: "CLI", position: 31),
    .init(id: "01KMP3KP5M8X0EBTVW6KN327EE", name: "VS Code extension", position: 32),
    .init(id: "01KKAD7C71MCCH3FTREMJH4AAS", name: "FedRAMP", position: 33),
    .init(id: "01KTQBYVARFJ5KMCSECM06VKCF", name: "Ads Manager", position: 34),
    .init(id: "01KVR95C58GGWHV7RYBT32NP11", name: "Ads API", position: 35),
]

func pbOpenAIComponentDict(
    _ entry: PBOpenAIComponentFixture,
    status: String,
    includePosition: Bool = true,
    includeUpdatedAt: Bool = true
) -> [String: Any] {
    var dict: [String: Any] = [
        "id": entry.id,
        "name": entry.name,
        "status": status,
        "created_at": "2025-01-01T00:00:00Z",
        "page_id": "test-page-openai",
    ]
    if includePosition { dict["position"] = entry.position }
    if includeUpdatedAt { dict["updated_at"] = "2026-12-14T12:00:00Z" }
    return dict
}

func pbOpenAIComponentsJSON(
    statusOverrides: [String: String] = [:],
    extra: [[String: Any]] = [],
    omitPositionFor: Set<String> = [],
    omitUpdatedAtFor: Set<String> = []
) -> Data {
    var components: [[String: Any]] = pbOpenAIComponents.map { entry in
        pbOpenAIComponentDict(
            entry,
            status: statusOverrides[entry.id] ?? "operational",
            includePosition: !omitPositionFor.contains(entry.id),
            includeUpdatedAt: !omitUpdatedAtFor.contains(entry.id)
        )
    }
    components.append(contentsOf: extra)
    return pbJSON(["components": components])
}

func pbOpenAIComponentList(statusOverrides: [String: String] = [:], limit: Int? = nil) -> [[String: Any]] {
    let entries = limit.map { Array(pbOpenAIComponents.prefix($0)) } ?? pbOpenAIComponents
    return entries.map { pbOpenAIComponentDict($0, status: statusOverrides[$0.id] ?? "operational") }
}

func pbOpenAISummaryJSON(
    components: [[String: Any]]? = nil,
    indicator: String? = "none",
    description: String = "All Systems Operational",
    incidents: [[String: Any]] = [],
    includeComponents: Bool = true
) -> Data {
    var root: [String: Any] = [
        "page": [
            "id": "test-page-openai",
            "name": "OpenAI",
            "url": "https://status.openai.com/",
            "updated_at": "2026-12-14T12:00:00Z",
        ],
        "incidents": incidents,
    ]
    if let indicator {
        root["status"] = ["indicator": indicator, "description": description]
    }
    if includeComponents {
        root["components"] = components ?? pbOpenAIComponentList(limit: 24)
    }
    return pbJSON(root)
}

func pbEmptyIncidentsJSON() -> Data {
    pbJSON([
        "page": ["id": "test-page-openai", "name": "OpenAI", "url": "https://status.openai.com/"],
        "incidents": [],
    ])
}

func pbOpenAIIncidentJSON(
    id: String = "01M9RNR3B60NGC52DM88NQ673R",
    name: String = "Elevated error rates in ChatGPT, Codex",
    status: String = "monitoring",
    impact: String = "minor",
    createdAt: String = "2026-12-13T21:43:07Z",
    updatedAt: String = "2026-12-13T21:56:13Z",
    resolvedAt: String? = nil,
    updates: [[String: Any]]? = nil
) -> [String: Any] {
    var dict: [String: Any] = [
        "id": id,
        "name": name,
        "status": status,
        "impact": impact,
        "created_at": createdAt,
        "updated_at": updatedAt,
        "incident_updates": updates ?? [
            [
                "id": "\(id)-u1",
                "status": status,
                "body": "We are monitoring recovery.",
                "created_at": createdAt,
                "updated_at": updatedAt,
            ],
        ],
    ]
    if let resolvedAt { dict["resolved_at"] = resolvedAt }
    return dict
}

// MARK: - Claude fixtures (nested group)

struct PBClaudeComponentFixture {
    let id: String
    let name: String
    let position: Int
    let isGroup: Bool
    let groupID: String?
}

let pbClaudeTopLevelPositions: [PBClaudeComponentFixture] = [
    .init(id: "rwppv331jlwc", name: "claude.ai", position: 1, isGroup: false, groupID: nil),
    .init(id: "0qbwn08sd68x", name: "Claude Console (platform.claude.com)", position: 2, isGroup: false, groupID: nil),
    .init(id: "k8w3r06qmzrp", name: "Claude API (api.anthropic.com)", position: 3, isGroup: false, groupID: nil),
    .init(id: "yyzkbfz2thpt", name: "Claude Code", position: 4, isGroup: false, groupID: nil),
    .init(id: "bpp5gb3hpjcl", name: "Claude Cowork", position: 5, isGroup: false, groupID: nil),
    .init(id: "0scnb50nvy53", name: "Claude for Government", position: 6, isGroup: false, groupID: nil),
]

let pbClaudeGroupID = "60k546tlxqz7"
let pbClaudeChildFixtures: [PBClaudeComponentFixture] = [
    .init(id: "w14q5j51spbm", name: "Claude Platform on AWS", position: 1, isGroup: false, groupID: pbClaudeGroupID),
    .init(id: "69zh8pryjjgp", name: "Claude in Microsoft Foundry", position: 2, isGroup: false, groupID: pbClaudeGroupID),
    .init(id: "csth13wtqbd6", name: "Claude Models on Google Cloud (Anthropic managed)", position: 3, isGroup: false, groupID: pbClaudeGroupID),
]

func pbClaudeComponentDict(_ entry: PBClaudeComponentFixture, status: String) -> [String: Any] {
    [
        "id": entry.id,
        "name": entry.name,
        "status": status,
        "position": entry.position,
        "group": entry.isGroup,
        "group_id": entry.groupID ?? NSNull(),
        "showcase": !entry.isGroup,
    ]
}

func pbClaudeComponentsArray(statusOverrides: [String: String] = [:]) -> [[String: Any]] {
    var array: [[String: Any]] = []
    // Interleave top-level and child entries just like the official API does.
    for (index, top) in pbClaudeTopLevelPositions.enumerated() {
        array.append(pbClaudeComponentDict(top, status: statusOverrides[top.id] ?? "operational"))
        if index < pbClaudeChildFixtures.count {
            let child = pbClaudeChildFixtures[index]
            array.append(pbClaudeComponentDict(child, status: statusOverrides[child.id] ?? "operational"))
        }
    }
    var groupDict = pbClaudeComponentDict(
        PBClaudeComponentFixture(id: pbClaudeGroupID, name: "Claude on Cloud Platforms", position: 7, isGroup: true, groupID: nil),
        status: statusOverrides[pbClaudeGroupID] ?? "operational"
    )
    groupDict["components"] = pbClaudeChildFixtures.map(\.id)
    array.append(groupDict)
    return array
}

func pbClaudeComponentsJSON(statusOverrides: [String: String] = [:], includeGroup: Bool = true) -> Data {
    var array = pbClaudeComponentsArray(statusOverrides: statusOverrides)
    if !includeGroup {
        array.removeAll { ($0["id"] as? String) == pbClaudeGroupID }
    }
    return pbJSON(["components": array])
}

func pbClaudeSummaryJSON(
    statusOverrides: [String: String] = [:],
    indicator: String? = "none",
    description: String = "All Systems Operational",
    incidents: [[String: Any]] = [],
    scheduledMaintenances: [[String: Any]] = [],
    components: [[String: Any]]? = nil
) -> Data {
    var root: [String: Any] = [
        "page": [
            "id": "tymt9n04zgry",
            "name": "Claude",
            "url": "https://status.claude.com",
            "time_zone": "Etc/UTC",
            "updated_at": "2026-12-14T12:03:19.868Z",
        ],
        "components": components ?? pbClaudeComponentsArray(statusOverrides: statusOverrides),
        "incidents": incidents,
        "scheduled_maintenances": scheduledMaintenances,
    ]
    if let indicator {
        root["status"] = ["indicator": indicator, "description": description]
    }
    return pbJSON(root)
}

func pbClaudeEmptyIncidentsJSON() -> Data {
    pbJSON([
        "page": ["id": "tymt9n04zgry", "name": "Claude", "url": "https://status.claude.com"],
        "incidents": [],
    ])
}

// MARK: - Google fixtures

func pbGoogleProductsJSON(_ products: [(id: String, title: String, currentTitle: String?)]) -> Data {
    let dicts: [[String: Any]] = products.map { product in
        var dict: [String: Any] = ["id": product.id, "title": product.title]
        if let current = product.currentTitle { dict["current_title"] = current }
        return dict
    }
    return pbJSON(["products": dicts])
}

func pbGoogleIncidentDict(
    id: String,
    begin: String,
    end: String? = nil,
    modified: String = "2026-12-14T12:00:00Z",
    statusImpact: String? = "SERVICE_DISRUPTION",
    severity: String? = "medium",
    affected: [(String, String)],
    updates: [[String: Any]] = [],
    mostRecentUpdate: [String: Any]? = nil,
    uri: String? = nil,
    description: String = "Elevated error rates for some customers."
) -> [String: Any] {
    var dict: [String: Any] = [
        "id": id,
        "begin": begin,
        "created": begin,
        "modified": modified,
        "external_desc": description,
        "affected_products": affected.map { ["id": $0.0, "title": $0.1] },
        "updates": updates,
    ]
    if let end { dict["end"] = end }
    if let statusImpact { dict["status_impact"] = statusImpact }
    if let severity { dict["severity"] = severity }
    if let mostRecentUpdate { dict["most_recent_update"] = mostRecentUpdate }
    if let uri { dict["uri"] = uri }
    return dict
}

var pbOpenAIURL: URL { URL(string: "https://status.openai.com/api/v2/components.json")! }
var pbOpenAISummaryURL: URL { URL(string: "https://status.openai.com/api/v2/summary.json")! }
var pbOpenAIIncidentsURL: URL { URL(string: "https://status.openai.com/api/v2/incidents.json")! }
var pbOpenAIRSSURL: URL { URL(string: "https://status.openai.com/history.rss")! }

var pbClaudeSummaryURL: URL { URL(string: "https://status.claude.com/api/v2/summary.json")! }
var pbClaudeComponentsURL: URL { URL(string: "https://status.claude.com/api/v2/components.json")! }
var pbClaudeIncidentsURL: URL { URL(string: "https://status.claude.com/api/v2/incidents.json")! }
var pbClaudeRSSURL: URL { URL(string: "https://status.claude.com/history.rss")! }

var pbGoogleWorkspaceProductsURL: URL { URL(string: "https://www.google.com/appsstatus/dashboard/products.json")! }
var pbGoogleWorkspaceIncidentsURL: URL { URL(string: "https://www.google.com/appsstatus/dashboard/incidents.json")! }
var pbGoogleCloudProductsURL: URL { URL(string: "https://status.cloud.google.com/products.json")! }
var pbGoogleCloudIncidentsURL: URL { URL(string: "https://status.cloud.google.com/incidents.json")! }

let pbGoogleWorkspaceCatalog: [(id: String, title: String, currentTitle: String?)] = [
    ("npdyhgECDJ6tB66MxXyo", "Gemini", nil),
    ("sqTm5ZmzCmb66kvyzcNS", "Gemini Notebook", nil),
    ("rs5bhEXXzCTQPv7BsspY", "Gemini Admin Console", nil),
    ("TKCGxL5V9653G1XwH6nw", "Google Sign In", nil),
    ("prPt2Yra2CbGsbEm9cpC", "Gmail", nil),
    ("VHNA7p3Z5p3iakj5sA8V", "Google Drive", nil),
    ("wNHuVFtZEWU5Mmj2eRCK", "Google Docs", nil),
]

let pbGoogleCloudCatalog: [(id: String, title: String, currentTitle: String?)] = [
    ("Z0FZJAMvEB4j3NbCJs6B", "Vertex Gemini API", "Gemini on Agent Platform"),
    ("hZpxrZf6wIdajCN6y30V", "Google Antigravity for enterprises", "Google Antigravity for enterprises"),
    ("cxUh24jPxEXgyRlaVhuk", "Gemini Enterprise", "Gemini Enterprise"),
    ("deUeOEPYanfJ9w8cpyBJ", "Gemini Code Assist", "Gemini Code Assist"),
    ("31MAJAj2bIaPSuXmLUQ1", "Gemini Notebook Enterprise", "Gemini Notebook for business"),
    ("adnGEDEt9zWzs8uF1oKA", "Identity and Access Management", "Identity and Access Management"),
    ("LE1X2BHYANNsHtG1NM1M", "Identity Platform", "Identity Platform"),
    ("tgA7cGBbPQWAbzVdyixN", "Google Cloud Identity-Aware Proxy", "Google Cloud Identity-Aware Proxy"),
    ("uAWwkob8rYyzVKgQ8jCH", "Firebase Authentication", "Firebase Authentication"),
    ("fakeComputeEngine00001", "Compute Engine", "Compute Engine"),
]

func pbGoogleMock(
    workspaceProducts: Data? = nil,
    workspaceIncidents: Data? = nil,
    cloudProducts: Data? = nil,
    cloudIncidents: Data? = nil,
    validators: StatusConditionalHeaders = StatusConditionalHeaders(),
    defaultError: PBTestHTTPError = .init()
) -> PBTestHTTPClient {
    var replies: [URL: PBMockReply] = [:]
    if let workspaceProducts {
        replies[pbGoogleWorkspaceProductsURL] = .payload(workspaceProducts, validators)
    }
    if let workspaceIncidents {
        replies[pbGoogleWorkspaceIncidentsURL] = .payload(workspaceIncidents, validators)
    }
    if let cloudProducts {
        replies[pbGoogleCloudProductsURL] = .payload(cloudProducts, validators)
    }
    if let cloudIncidents {
        replies[pbGoogleCloudIncidentsURL] = .payload(cloudIncidents, validators)
    }
    return PBTestHTTPClient(replies: replies)
}

struct PBTestHTTPError: Error, Sendable {}

// MARK: - F-01 .. F-17 adapter tests

@Test func f01_openAIComponentsAuthoritativeOverSummary() async throws {
    let client = PBTestHTTPClient(replies: [
        pbOpenAIURL: .payload(pbOpenAIComponentsJSON(), StatusConditionalHeaders()),
        pbOpenAISummaryURL: .payload(
            pbOpenAISummaryJSON(components: pbOpenAIComponentList(limit: 24)),
            StatusConditionalHeaders()
        ),
        pbOpenAIIncidentsURL: .payload(pbEmptyIncidentsJSON(), StatusConditionalHeaders()),
    ])
    let adapter = OpenAIStatusAdapter()
    let now = pbDate("2026-12-14T12:00:00Z")
    let entry = try await adapter.fetch(
        purpose: .routine, cached: nil, client: client, transport: .systemObservation, now: now
    )
    let snapshot = entry.snapshot
    let allComponents = snapshot.productGroups.flatMap(\.components)
    #expect(allComponents.count == 36)
    let expectedSummaryMissing: Set<String> = [
        "01JSG1XMJ9RVJJQ0E85NVSJ2AZ", "01M3Q6NERHVE2WPPAQRHBAC6XB",
        "01M3Q6NERHS4BG0HQ85VAR1SRH", "01KX45G1SHQQ9DTAX9S4W7FV8G",
        "01K6TVGGGDCP0PPGCHXAG3AQX8", "01JVCV8YSWZFRSM1G5CVP253SK",
        "01KMP3KP5MGE23B80K1EK4S8PV", "01KMKFAMWKNQ84Z1766MV08ZDE",
        "01KMP3KP5M8X0EBTVW6KN327EE", "01KKAD7C71MCCH3FTREMJH4AAS",
        "01KTQBYVARFJ5KMCSECM06VKCF", "01KVR95C58GGWHV7RYBT32NP11",
    ]
    #expect(Set(snapshot.schemaDiagnostics?.summaryMissingIDs ?? []) == expectedSummaryMissing)
    #expect(snapshot.schemaDiagnostics?.unknownComponentIDs.isEmpty == true)
    #expect(snapshot.productGroups.map(\.displayName) == ["APIs", "ChatGPT", "Codex", "FedRAMP", "Ads Platform"])
    #expect(snapshot.productGroups.first { $0.displayName == "APIs" }?.components.count == 14)
    #expect(snapshot.productGroups.first { $0.displayName == "ChatGPT" }?.components.count == 15)
    #expect(snapshot.productGroups.first { $0.displayName == "Codex" }?.components.count == 4)
    #expect(snapshot.productGroups.first { $0.displayName == "FedRAMP" }?.components.count == 1)
    #expect(snapshot.productGroups.first { $0.displayName == "Ads Platform" }?.components.count == 2)
    #expect(snapshot.overallStatus == .operational)
    #expect(snapshot.isIncidentSummaryUnavailable == false)
    #expect(snapshot.sourceConfidence == .componentLevelVerified)
    let requests = await client.requests
    #expect(requests.allSatisfy { !$0.url.absoluteString.contains("unresolved") })
    #expect(requests.allSatisfy { $0.conditionalHeaders == nil })
}

@Test func f02_openAIDuplicateLoginNamesKeepStableIDsAndGroups() async throws {
    let loginAPIs = PBOpenAIComponentFixture(id: "01JSM5RTJWHRWDTS6Q604VEW3B", name: "Login", position: 12)
    let loginChatGPT = PBOpenAIComponentFixture(id: "01JMXBNJXG1S2D9V65P1ZZTD94", name: "Login", position: 15)
    let componentsJSON = pbJSON([
        "components": [
            pbOpenAIComponentDict(loginAPIs, status: "operational"),
            pbOpenAIComponentDict(loginChatGPT, status: "degraded_performance"),
        ],
    ])
    let summaryJSON = pbOpenAISummaryJSON(components: [
        pbOpenAIComponentDict(loginAPIs, status: "operational"),
        pbOpenAIComponentDict(loginChatGPT, status: "degraded_performance"),
    ])
    let client = PBTestHTTPClient(replies: [
        pbOpenAIURL: .payload(componentsJSON, StatusConditionalHeaders()),
        pbOpenAISummaryURL: .payload(summaryJSON, StatusConditionalHeaders()),
        pbOpenAIIncidentsURL: .payload(pbEmptyIncidentsJSON(), StatusConditionalHeaders()),
    ])
    let entry = try await OpenAIStatusAdapter().fetch(
        purpose: .routine, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:00:00Z")
    )
    let components = entry.snapshot.productGroups.flatMap(\.components)
    let apisLogin = components.first { $0.id == loginAPIs.id }
    let chatGPTLogin = components.first { $0.id == loginChatGPT.id }
    #expect(components.filter { $0.officialName == "Login" }.count == 2)
    #expect(apisLogin?.groupID == "openai.apis")
    #expect(chatGPTLogin?.groupID == "openai.chatgpt")
    #expect(apisLogin?.currentStatus == .operational)
    #expect(chatGPTLogin?.currentStatus == .degradedPerformance)
    #expect(entry.snapshot.overallStatus == .degradedPerformance)
}

@Test func f03_openAIChatGPTWorkIndependentDegradation() async throws {
    let workID = "01KX45G1SH21AX5DT93D4HMF0P"
    let client = PBTestHTTPClient(replies: [
        pbOpenAIURL: .payload(pbOpenAIComponentsJSON(statusOverrides: [workID: "degraded_performance"]), StatusConditionalHeaders()),
        pbOpenAISummaryURL: .payload(
            pbOpenAISummaryJSON(
                components: pbOpenAIComponentList(statusOverrides: [workID: "degraded_performance"], limit: 24),
                indicator: "minor"
            ),
            StatusConditionalHeaders()
        ),
        pbOpenAIIncidentsURL: .payload(pbEmptyIncidentsJSON(), StatusConditionalHeaders()),
    ])
    let entry = try await OpenAIStatusAdapter().fetch(
        purpose: .routine, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:00:00Z")
    )
    let components = entry.snapshot.productGroups.flatMap(\.components)
    let degraded = components.filter { $0.currentStatus == .degradedPerformance }
    #expect(degraded.map(\.id) == [workID])
    #expect(entry.snapshot.productGroups.first { $0.displayName == "ChatGPT" }?.aggregateStatus == .degradedPerformance)
    #expect(entry.snapshot.productGroups.first { $0.displayName == "APIs" }?.aggregateStatus == .operational)
    #expect(entry.snapshot.overallStatus == .degradedPerformance)
}

@Test func f04_openAIDotsDegradedWhileSummaryMissingIt() async throws {
    let dotsID = "01M3Q6NERHVE2WPPAQRHBAC6XB"
    let client = PBTestHTTPClient(replies: [
        pbOpenAIURL: .payload(pbOpenAIComponentsJSON(statusOverrides: [dotsID: "degraded_performance"]), StatusConditionalHeaders()),
        pbOpenAISummaryURL: .payload(
            // Summary only returns positions 0...23, all operational, so Dots is absent.
            pbOpenAISummaryJSON(components: pbOpenAIComponentList(limit: 24), indicator: "minor"),
            StatusConditionalHeaders()
        ),
        pbOpenAIIncidentsURL: .payload(pbEmptyIncidentsJSON(), StatusConditionalHeaders()),
    ])
    let entry = try await OpenAIStatusAdapter().fetch(
        purpose: .routine, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:00:00Z")
    )
    let components = entry.snapshot.productGroups.flatMap(\.components)
    let dots = components.first { $0.id == dotsID }
    #expect(dots?.currentStatus == .degradedPerformance)
    #expect(dots?.groupID == "openai.chatgpt")
    #expect(entry.snapshot.productGroups.first { $0.displayName == "ChatGPT" }?.aggregateStatus == .degradedPerformance)
    #expect(entry.snapshot.overallStatus == .degradedPerformance)
    #expect(entry.snapshot.schemaDiagnostics?.summaryMissingIDs.contains(dotsID) == true)
    #expect(entry.snapshot.activeIncidents.isEmpty)
}

@Test func f05_openAIUnknownComponentFallsIntoOtherGroup() async throws {
    let unknownID = "01ZZZZZZZZZZZZZZZZZZZZZZZZ"
    let extra: [[String: Any]] = [
        [
            "id": unknownID,
            "name": "Quantum Widgets",
            "status": "operational",
            "position": 36,
            "page_id": "test-page-openai",
        ],
    ]
    let client = PBTestHTTPClient(replies: [
        pbOpenAIURL: .payload(pbOpenAIComponentsJSON(extra: extra), StatusConditionalHeaders()),
        pbOpenAISummaryURL: .payload(pbOpenAISummaryJSON(), StatusConditionalHeaders()),
        pbOpenAIIncidentsURL: .payload(pbEmptyIncidentsJSON(), StatusConditionalHeaders()),
    ])
    let entry = try await OpenAIStatusAdapter().fetch(
        purpose: .routine, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:00:00Z")
    )
    let all = entry.snapshot.productGroups.flatMap(\.components)
    #expect(all.count == 37)
    let other = entry.snapshot.productGroups.first { $0.isOtherFallbackGroup }
    #expect(other?.displayName == "其他组件")
    let widget = other?.components.first
    #expect(widget?.id == unknownID)
    #expect(widget?.officialName == "Quantum Widgets")
    #expect(widget?.currentStatus == .operational)
    #expect(widget?.position == 36)
    #expect(entry.snapshot.schemaDiagnostics?.unknownComponentIDs == [unknownID])
    #expect(entry.snapshot.productGroups.count == 6)
    #expect(entry.snapshot.overallStatus == .operational)
}

@Test func f06_openAIUnknownEnumsAndMissingOptionalFieldsNeverDefaultGreen() async throws {
    let componentID = "01JMXBRMFE6N2NNT7DG6XZQ6PW"
    let componentsJSON = pbJSON([
        "components": [
            [
                "id": componentID,
                "name": "Chat Completions",
                "status": "paused",
                "created_at": "2025-01-01T00:00:00Z",
                "page_id": "test-page-openai",
            ],
        ],
    ])
    let incident = pbOpenAIIncidentJSON(
        id: "inc-postmortem",
        name: "Unrecognized incident",
        status: "postmortem",
        impact: "catastrophic",
        createdAt: "2026-12-13T21:43:07Z",
        updatedAt: "2026-12-13T21:56:13Z"
    )
    let summaryJSON = pbOpenAISummaryJSON(
        components: [
            [
                "id": componentID,
                "name": "Chat Completions",
                "status": "paused",
            ],
        ],
        indicator: "emergency",
        description: "Unrecognized state",
        incidents: [incident]
    )
    let client = PBTestHTTPClient(replies: [
        pbOpenAIURL: .payload(componentsJSON, StatusConditionalHeaders()),
        pbOpenAISummaryURL: .payload(summaryJSON, StatusConditionalHeaders()),
    ])
    let entry = try await OpenAIStatusAdapter().fetch(
        purpose: .routine, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:00:00Z")
    )
    let component = entry.snapshot.productGroups.flatMap(\.components).first
    #expect(component?.currentStatus == .unknown)
    #expect(component?.position == nil)
    #expect(component?.lastUpdated == nil)
    #expect(component?.statusDescription == "paused")
    #expect(entry.snapshot.schemaDiagnostics?.unknownComponentIDs == [])
    #expect(entry.snapshot.officialReportedOverallStatus == .unknown)
    #expect(entry.snapshot.overallStatus == .unknown)
    let active = entry.snapshot.activeIncidents.first
    #expect(active?.lifecycleStage == .unknown)
    #expect(active?.severity == .unknown)
    #expect(active?.healthImpact == .unknown)
    #expect(entry.snapshot.overallStatus != .operational)
}

@Test func f07_claudeNestedGroupTreeAndLeafCounting() async throws {
    let client = PBTestHTTPClient(replies: [
        pbClaudeSummaryURL: .payload(pbClaudeSummaryJSON(), StatusConditionalHeaders(eTag: "W/\"summary\"")),
        pbClaudeComponentsURL: .payload(pbClaudeComponentsJSON(), StatusConditionalHeaders(eTag: "W/\"components\"")),
        pbClaudeIncidentsURL: .payload(pbClaudeEmptyIncidentsJSON(), StatusConditionalHeaders(eTag: "W/\"incidents\"")),
    ])
    let entry = try await AnthropicStatusAdapter().fetch(
        purpose: .startup, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:30:00Z")
    )
    let snapshot = entry.snapshot
    let nested = snapshot.productGroups.first { $0.id == pbClaudeGroupID }
    let root = snapshot.productGroups.first { $0.id == "anthropic.root" }
    #expect(root?.components.count == 7)
    #expect(nested?.displayName == "Claude on Cloud Platforms")
    #expect(nested?.components.count == 3)
    #expect(nested?.components.map(\.id) == ["w14q5j51spbm", "69zh8pryjjgp", "csth13wtqbd6"])
    #expect(nested?.components.allSatisfy { $0.parentGroupComponentID == pbClaudeGroupID && $0.groupID == pbClaudeGroupID } == true)
    let wrapper = root?.components.first { $0.id == pbClaudeGroupID }
    #expect(wrapper?.isLeaf == false)
    #expect(wrapper?.currentStatus == .operational)
    let all = snapshot.productGroups.flatMap(\.components)
    #expect(all.count == 10)
    #expect(Set(all.map(\.id)).count == 10)
    #expect(all.filter(\.isLeaf).count == 9)
    #expect(snapshot.productGroups.flatMap(\.components).filter { $0.id != pbClaudeGroupID }.allSatisfy { $0.isLeaf })
    // Top-level order by position; children ordered by position inside the group.
    #expect(root?.components.map(\.id) == [
        "rwppv331jlwc", "0qbwn08sd68x", "k8w3r06qmzrp", "yyzkbfz2thpt",
        "bpp5gb3hpjcl", "0scnb50nvy53", pbClaudeGroupID,
    ])
    #expect(snapshot.overallStatus == .operational)
    #expect(snapshot.productGroups.flatMap(\.components).contains { $0.id == "60k546tlxqz7" })
}

@Test func f08_claudeChildDegradedDerivesGroupHintWithoutTamperingOfficialStatus() async throws {
    let childID = "w14q5j51spbm"
    let client = PBTestHTTPClient(replies: [
        pbClaudeSummaryURL: .payload(
            pbClaudeSummaryJSON(statusOverrides: [childID: "degraded_performance"]),
            StatusConditionalHeaders()
        ),
        pbClaudeComponentsURL: .payload(
            pbClaudeComponentsJSON(statusOverrides: [childID: "degraded_performance"]),
            StatusConditionalHeaders()
        ),
        pbClaudeIncidentsURL: .payload(pbClaudeEmptyIncidentsJSON(), StatusConditionalHeaders()),
    ])
    let entry = try await AnthropicStatusAdapter().fetch(
        purpose: .startup, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:30:00Z")
    )
    let snapshot = entry.snapshot
    let nested = snapshot.productGroups.first { $0.id == pbClaudeGroupID }
    let root = snapshot.productGroups.first { $0.id == "anthropic.root" }
    let child = nested?.components.first { $0.id == childID }
    let wrapper = root?.components.first { $0.id == pbClaudeGroupID }
    #expect(child?.currentStatus == .degradedPerformance)
    #expect(nested?.aggregateStatus == .degradedPerformance)
    #expect(nested?.officialGroupStatus == .operational)
    #expect(wrapper?.currentStatus == .operational)
    #expect(wrapper?.statusDescription?.contains("派生") == true)
    #expect(root?.components.filter { $0.id != pbClaudeGroupID }.allSatisfy { $0.currentStatus == .operational } == true)
    #expect(snapshot.overallStatus == .degradedPerformance)
}

@Test func f09_openAIRSSFallbackNormalizesLinkAndKeepsIncidentConfidence() async throws {
    let xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <rss version="2.0"><channel><title>OpenAI status</title><link>https://status.openai.com/</link>
    <item>
      <title>Elevated error rates in ChatGPT, Codex</title>
      <link>https://status.openai.com//incidents/01M9RNR3B60NGC52DM88NQ673R</link>
      <guid>https://status.openai.com//incidents/01M9RNR3B60NGC52DM88NQ673R</guid>
      <pubDate>Sun, 13 Dec 2026 21:56:13 GMT</pubDate>
      <description><![CDATA[<b>Status: Monitoring</b><br/><br/><b>Affected components</b><ul><li>Codex on Web (Degraded performance)</li><li>Dots (Degraded performance)</li></ul>]]></description>
    </item>
    <item>
      <title>Resolved incident</title>
      <link>https://status.openai.com//incidents/01M9RESOLVED0000000000000</link>
      <guid>https://status.openai.com//incidents/01M9RESOLVED0000000000000</guid>
      <pubDate>Sat, 12 Dec 2026 10:00:00 GMT</pubDate>
      <description><![CDATA[<b>Status: Resolved</b><br/>We have fixed the issue.]]></description>
    </item>
    <item>
      <title>Unsafe link item</title>
      <link>http://evil.example/incidents/bad</link>
      <pubDate>Fri, 11 Dec 2026 10:00:00 GMT</pubDate>
      <description><![CDATA[<b>Status: Resolved</b>]]></description>
    </item>
    </channel></rss>
    """
    let client = PBTestHTTPClient(replies: [
        pbOpenAIURL: .httpError(.httpStatus(503, retryAfter: nil)),
        pbOpenAISummaryURL: .httpError(.httpStatus(503, retryAfter: nil)),
        pbOpenAIRSSURL: .payload(Data(xml.utf8), StatusConditionalHeaders()),
    ])
    let entry = try await OpenAIStatusAdapter().fetch(
        purpose: .routine, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:00:00Z")
    )
    let snapshot = entry.snapshot
    #expect(snapshot.statusSource == .officialRSSFallback)
    #expect(snapshot.sourceConfidence == .incidentFeedOnly)
    #expect(snapshot.productGroups.isEmpty)
    #expect(snapshot.activeIncidents.count == 1)
    let active = try #require(snapshot.activeIncidents.first)
    #expect(active.id == "01M9RNR3B60NGC52DM88NQ673R")
    #expect(active.lifecycleStage == .monitoring)
    #expect(active.healthImpact == .degradedPerformance)
    #expect(active.startedAt == pbDate("2026-12-13T21:56:13Z"))
    #expect(active.affectedComponentNames == ["Codex on Web", "Dots"])
    #expect(active.affectedComponentIDs.isEmpty)
    #expect(active.officialURL?.absoluteString == "https://status.openai.com/incidents/01M9RNR3B60NGC52DM88NQ673R")
    #expect(snapshot.recentResolvedIncidents.contains { $0.id == "01M9RESOLVED0000000000000" })
    #expect(snapshot.overallStatus == .degradedPerformance)
    // Unsafe http link is rejected, not retained as a clickable URL.
    let unsafe = snapshot.recentResolvedIncidents.first { $0.title == "Unsafe link item" }
    #expect(unsafe?.officialURL == nil)
    let requests = await client.requests
    #expect(requests.allSatisfy { $0.conditionalHeaders == nil })
    #expect(requests.allSatisfy { !$0.url.absoluteString.contains("unresolved") })
}

@Test func f10_claudeRSSFallbackUsesExplicitStageNotNarrativeKeyword() async throws {
    let xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <rss version="2.0"><channel><title>Claude Status - Incident History</title><link>https://status.claude.com</link>
    <item>
      <title>Example Claude incident</title>
      <description><![CDATA[<p><small>Dec <var data-var='date'>11</var>, <var data-var='time'>01:17</var> UTC</small><br><strong>Investigating</strong> - The issue is being investigated; some users reported a resolved-looking warning.</p>]]></description>
      <pubDate>Fri, 11 Dec 2026 01:17:31 +0000</pubDate>
      <link>https://status.claude.com/incidents/testincident</link>
      <guid>https://status.claude.com/incidents/testincident</guid>
    </item>
    <item>
      <title>Resolved Claude incident</title>
      <description><![CDATA[<p><small>Dec 10, 2026</small><br><strong>Resolved</strong> - Fixed the issue.</p>]]></description>
      <pubDate>Thu, 10 Dec 2026 01:17:31 +0000</pubDate>
      <link>https://status.claude.com/incidents/resolvedincident</link>
      <guid>https://status.claude.com/incidents/resolvedincident</guid>
    </item>
    </channel></rss>
    """
    let client = PBTestHTTPClient(replies: [
        pbClaudeSummaryURL: .httpError(.httpStatus(503, retryAfter: nil)),
        pbClaudeComponentsURL: .httpError(.httpStatus(503, retryAfter: nil)),
        pbClaudeRSSURL: .payload(Data(xml.utf8), StatusConditionalHeaders(eTag: "W/\"rss\"")),
    ])
    let entry = try await AnthropicStatusAdapter().fetch(
        purpose: .routine, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:30:00Z")
    )
    let snapshot = entry.snapshot
    #expect(snapshot.statusSource == .officialRSSFallback)
    #expect(snapshot.sourceConfidence == .incidentFeedOnly)
    #expect(snapshot.productGroups.isEmpty)
    let trap = snapshot.activeIncidents.first { $0.id == "testincident" }
    #expect(trap?.lifecycleStage == .investigating)
    #expect(trap?.lifecycleStage.isTerminal == false)
    #expect(trap?.startedAt == pbDate("2026-12-11T01:17:31Z"))
    #expect(trap?.healthImpact != .operational)
    #expect(trap?.officialURL?.absoluteString == "https://status.claude.com/incidents/testincident")
    let resolved = snapshot.recentResolvedIncidents.first { $0.id == "resolvedincident" }
    #expect(resolved?.lifecycleStage == .resolved)
    #expect(resolved?.startedAt == pbDate("2026-12-10T01:17:31Z"))
    #expect(snapshot.overallStatus == .degradedPerformance)
}

@Test func f11_malformedRSSFailsWithoutDefaultingOperational() async throws {
    let truncated = Data("<rss><channel><item><title>Broken".utf8)
    let parserError = await pbCaptureError {
        try RSSAtomParser().parse(data: truncated, allowedHTTPSHosts: ["status.openai.com"])
    }
    #expect(parserError is RSSAtomParserError)

    let client = PBTestHTTPClient(replies: [
        pbOpenAIURL: .httpError(.httpStatus(503, retryAfter: nil)),
        pbOpenAISummaryURL: .httpError(.httpStatus(503, retryAfter: nil)),
        pbOpenAIRSSURL: .payload(truncated, StatusConditionalHeaders()),
    ])
    let error = await pbCaptureError {
        try await OpenAIStatusAdapter().fetch(
            purpose: .routine, cached: nil, client: client, transport: .systemObservation,
            now: pbDate("2026-12-14T12:00:00Z")
        )
    }
    #expect(error != nil)
}

@Test func f12_claude304ReusesCacheAndAdvancesValidationOnly() async throws {
    let summary = pbClaudeSummaryJSON()
    let components = pbClaudeComponentsJSON()
    let incidents = pbClaudeEmptyIncidentsJSON()
    let firstNow = pbDate("2026-12-14T12:00:00Z")
    let secondNow = pbDate("2026-12-14T12:05:00Z")
    let etag = StatusConditionalHeaders(eTag: "W/\"70fd2639a0d9b289711e260714de1888\"")
    let firstClient = PBTestHTTPClient(replies: [
        pbClaudeSummaryURL: .payload(summary, etag),
        pbClaudeComponentsURL: .payload(components, StatusConditionalHeaders(eTag: "W/\"components\"")),
        pbClaudeIncidentsURL: .payload(incidents, StatusConditionalHeaders(eTag: "W/\"incidents\"")),
    ])
    let adapter = AnthropicStatusAdapter()
    let first = try await adapter.fetch(
        purpose: .startup, cached: nil, client: firstClient, transport: .systemObservation, now: firstNow
    )
    #expect(first.conditionalHeaders[pbClaudeSummaryURL]?.eTag == etag.eTag)
    let changedAt = first.snapshot.lastPayloadChangedAt
    #expect(changedAt == firstNow)

    let secondClient = PBTestHTTPClient(replies: [
        pbClaudeSummaryURL: .notModified(StatusConditionalHeaders(eTag: etag.eTag)),
    ])
    let second = try await adapter.fetch(
        purpose: .routine, cached: first, client: secondClient, transport: .systemObservation, now: secondNow
    )
    #expect(second.snapshot.lastValidatedAt == secondNow)
    #expect(second.snapshot.lastSuccessfulFetch == firstNow)
    #expect(second.snapshot.lastPayloadChangedAt == changedAt)
    #expect(second.snapshot.freshness == .fresh)
    #expect(second.snapshot.productGroups.flatMap(\.components).count == 10)
    let requests = await secondClient.requests
    #expect(requests.count == 1)
    #expect(requests.first?.url == pbClaudeSummaryURL)
    #expect(requests.first?.conditionalHeaders?.eTag == etag.eTag)

    // Unusable cache cannot validate a 304; retry without validators.
    var brokenCache = first
    brokenCache.snapshot.productGroups = []
    let retryClient = PBTestHTTPClient(sequences: [
        pbClaudeSummaryURL: [
            .notModified(StatusConditionalHeaders(eTag: etag.eTag)),
            .payload(summary, etag),
        ],
        pbClaudeIncidentsURL: [.payload(incidents, StatusConditionalHeaders())],
    ])
    let retried = try await adapter.fetch(
        purpose: .routine, cached: brokenCache, client: retryClient, transport: .systemObservation, now: secondNow
    )
    #expect(retried.snapshot.productGroups.flatMap(\.components).count == 10)
    let retryRequests = await retryClient.requests
    let summaryRequests = retryRequests.filter { $0.url == pbClaudeSummaryURL }
    #expect(summaryRequests.count == 2)
    #expect(summaryRequests.allSatisfy { $0.conditionalHeaders == nil })

    // OpenAI never sends meaningless conditional headers even if cached validators exist.
    let openAIClient = PBTestHTTPClient(replies: [
        pbOpenAIURL: .payload(pbOpenAIComponentsJSON(), StatusConditionalHeaders()),
        pbOpenAISummaryURL: .payload(pbOpenAISummaryJSON(), StatusConditionalHeaders()),
        pbOpenAIIncidentsURL: .payload(pbEmptyIncidentsJSON(), StatusConditionalHeaders()),
    ])
    let cachedOpenAI = OfficialStatusCacheEntry(
        snapshot: first.snapshot,
        conditionalHeaders: [pbOpenAIURL: StatusConditionalHeaders(eTag: "W/\"bogus\"")]
    )
    _ = try await OpenAIStatusAdapter().fetch(
        purpose: .routine, cached: cachedOpenAI, client: openAIClient, transport: .systemObservation, now: secondNow
    )
    let openAIRequests = await openAIClient.requests
    #expect(openAIRequests.allSatisfy { $0.conditionalHeaders == nil })
}

@Test func f13_rateLimitPropagatesRetryAfterWithoutRetryStorm() async throws {
    let retryDate = pbDate("2026-12-14T12:02:00Z")
    let client = PBTestHTTPClient(replies: [
        pbClaudeSummaryURL: .httpError(.httpStatus(429, retryAfter: retryDate)),
        pbClaudeComponentsURL: .httpError(.httpStatus(429, retryAfter: retryDate)),
        pbClaudeRSSURL: .httpError(.httpStatus(429, retryAfter: retryDate)),
    ])
    let error = await pbCaptureError {
        try await AnthropicStatusAdapter().fetch(
            purpose: .routine, cached: nil, client: client, transport: .systemObservation,
            now: pbDate("2026-12-14T12:00:00Z")
        )
    }
    if let httpError = error as? StatusSourceHTTPError,
       case let .httpStatus(code, retryAfter) = httpError {
        #expect(code == 429)
        #expect(retryAfter == retryDate)
    } else {
        Issue.record("Expected 429 with Retry-After, got \(String(describing: error))")
    }
    let requests = await client.requests
    #expect(requests.filter { $0.url == pbClaudeSummaryURL }.count == 1)
    #expect(requests.filter { $0.url == pbClaudeComponentsURL }.count == 1)
    #expect(requests.filter { $0.url == pbClaudeRSSURL }.count == 1)

    let openAIClient = PBTestHTTPClient(replies: [
        pbOpenAIURL: .httpError(.httpStatus(429, retryAfter: retryDate)),
        pbOpenAISummaryURL: .httpError(.httpStatus(429, retryAfter: retryDate)),
        pbOpenAIRSSURL: .httpError(.httpStatus(429, retryAfter: retryDate)),
    ])
    let openAIError = await pbCaptureError {
        try await OpenAIStatusAdapter().fetch(
            purpose: .routine, cached: nil, client: openAIClient, transport: .systemObservation,
            now: pbDate("2026-12-14T12:00:00Z")
        )
    }
    if let httpError = openAIError as? StatusSourceHTTPError,
       case let .httpStatus(code, retryAfter) = httpError {
        #expect(code == 429)
        #expect(retryAfter == retryDate)
    } else {
        Issue.record("Expected OpenAI 429 with Retry-After")
    }
}

@Test func f14_fiveHundredAndPartialFailurePreserveUsableData() async throws {
    let serverError = StatusSourceHTTPError.httpStatus(503, retryAfter: nil)
    let client = PBTestHTTPClient(replies: [
        pbClaudeSummaryURL: .httpError(serverError),
        pbClaudeComponentsURL: .httpError(serverError),
        pbClaudeRSSURL: .httpError(serverError),
    ])
    let error = await pbCaptureError {
        try await AnthropicStatusAdapter().fetch(
            purpose: .routine, cached: nil, client: client, transport: .systemObservation,
            now: pbDate("2026-12-14T12:30:00Z")
        )
    }
    if let httpError = error as? StatusSourceHTTPError,
       case let .httpStatus(code, _) = httpError {
        #expect(code == 503)
    } else {
        Issue.record("Expected 503 error")
    }

    // OpenAI loses summary but keeps the full component tree with summary-unavailable flag.
    let partialClient = PBTestHTTPClient(replies: [
        pbOpenAIURL: .payload(pbOpenAIComponentsJSON(), StatusConditionalHeaders()),
        pbOpenAISummaryURL: .httpError(.httpStatus(503, retryAfter: nil)),
        pbOpenAIIncidentsURL: .httpError(.httpStatus(503, retryAfter: nil)),
    ])
    let now = pbDate("2026-12-14T12:00:00Z")
    let partial = try await OpenAIStatusAdapter().fetch(
        purpose: .routine, cached: nil, client: partialClient, transport: .systemObservation, now: now
    )
    #expect(partial.snapshot.productGroups.flatMap(\.components).count == 36)
    #expect(partial.snapshot.isIncidentSummaryUnavailable == true)
    #expect(partial.snapshot.lastFailureSummary == nil)
    #expect(partial.snapshot.overallStatus == .operational)
    #expect(partial.snapshot.liveHealth(at: now) == .operational)

    // Conversely, when components fail but summary succeeds, summary components degrade gracefully.
    let summaryOnlyClient = PBTestHTTPClient(replies: [
        pbOpenAIURL: .httpError(.httpStatus(503, retryAfter: nil)),
        pbOpenAISummaryURL: .payload(pbOpenAISummaryJSON(), StatusConditionalHeaders()),
        pbOpenAIIncidentsURL: .payload(pbEmptyIncidentsJSON(), StatusConditionalHeaders()),
    ])
    let summaryOnly = try await OpenAIStatusAdapter().fetch(
        purpose: .routine, cached: nil, client: summaryOnlyClient, transport: .systemObservation, now: now
    )
    #expect(summaryOnly.snapshot.productGroups.flatMap(\.components).count == 24)
    #expect(summaryOnly.snapshot.overallStatus == .operational)
}

@Test func f15_corruptJSONAndHTML404AreRejected() async throws {
    let html = Data("<!doctype html><html><body>404 Not Found</body></html>".utf8)
    let truncated = Data("{\"components\":[".utf8)
    let client = PBTestHTTPClient(replies: [
        pbOpenAIURL: .payload(truncated, StatusConditionalHeaders()),
        pbOpenAISummaryURL: .payload(html, StatusConditionalHeaders()),
        pbOpenAIRSSURL: .payload(truncated, StatusConditionalHeaders()),
    ])
    let error = await pbCaptureError {
        try await OpenAIStatusAdapter().fetch(
            purpose: .routine, cached: nil, client: client, transport: .systemObservation,
            now: pbDate("2026-12-14T12:00:00Z")
        )
    }
    #expect(error != nil)

    let htmlClient = PBTestHTTPClient(replies: [
        pbClaudeSummaryURL: .payload(html, StatusConditionalHeaders()),
        pbClaudeComponentsURL: .payload(html, StatusConditionalHeaders()),
        pbClaudeRSSURL: .payload(html, StatusConditionalHeaders()),
    ])
    let claudeError = await pbCaptureError {
        try await AnthropicStatusAdapter().fetch(
            purpose: .routine, cached: nil, client: htmlClient, transport: .systemObservation,
            now: pbDate("2026-12-14T12:00:00Z")
        )
    }
    #expect(claudeError != nil)
    let requests = await htmlClient.requests
    #expect(requests.allSatisfy { !$0.url.absoluteString.contains("unresolved") })

    // OpenAI unresolved endpoint is never requested even when JSON fails and RSS is tried.
    let openAIClient = PBTestHTTPClient(replies: [
        pbOpenAIURL: .payload(html, StatusConditionalHeaders()),
        pbOpenAISummaryURL: .payload(html, StatusConditionalHeaders()),
        pbOpenAIRSSURL: .payload(html, StatusConditionalHeaders()),
    ])
    _ = await pbCaptureError {
        try await OpenAIStatusAdapter().fetch(
            purpose: .routine, cached: nil, client: openAIClient, transport: .systemObservation,
            now: pbDate("2026-12-14T12:00:00Z")
        )
    }
    let openAIRequests = await openAIClient.requests
    #expect(openAIRequests.allSatisfy { !$0.url.absoluteString.contains("unresolved") })
}

@Test func f16_emptyComponentCatalogIsAnomalyNotHealthy() async throws {
    let emptyComponents = pbJSON(["components": []])
    let emptySummary = pbOpenAISummaryJSON(components: [], indicator: "none", incidents: [])
    let client = PBTestHTTPClient(replies: [
        pbOpenAIURL: .payload(emptyComponents, StatusConditionalHeaders()),
        pbOpenAISummaryURL: .payload(emptySummary, StatusConditionalHeaders()),
        pbOpenAIRSSURL: .httpError(.httpStatus(503, retryAfter: nil)),
    ])
    let error = await pbCaptureError {
        try await OpenAIStatusAdapter().fetch(
            purpose: .routine, cached: nil, client: client, transport: .systemObservation,
            now: pbDate("2026-12-14T12:00:00Z")
        )
    }
    #expect(error != nil)

    let claudeEmptyComponents = pbJSON(["components": []])
    let claudeEmptySummary = pbClaudeSummaryJSON(indicator: "none", incidents: [], components: [])
    let claudeClient = PBTestHTTPClient(replies: [
        pbClaudeSummaryURL: .payload(claudeEmptySummary, StatusConditionalHeaders()),
        pbClaudeComponentsURL: .payload(claudeEmptyComponents, StatusConditionalHeaders()),
        pbClaudeRSSURL: .httpError(.httpStatus(503, retryAfter: nil)),
    ])
    let claudeError = await pbCaptureError {
        try await AnthropicStatusAdapter().fetch(
            purpose: .startup, cached: nil, client: claudeClient, transport: .systemObservation,
            now: pbDate("2026-12-14T12:00:00Z")
        )
    }
    #expect(claudeError != nil)

    // Empty components.json with a usable summary degrades to summary's 24 components, never zero.
    let summaryFallbackClient = PBTestHTTPClient(replies: [
        pbOpenAIURL: .payload(emptyComponents, StatusConditionalHeaders()),
        pbOpenAISummaryURL: .payload(
            pbOpenAISummaryJSON(components: pbOpenAIComponentList(limit: 24)),
            StatusConditionalHeaders()
        ),
        pbOpenAIIncidentsURL: .payload(pbEmptyIncidentsJSON(), StatusConditionalHeaders()),
    ])
    let fallback = try await OpenAIStatusAdapter().fetch(
        purpose: .routine, cached: nil, client: summaryFallbackClient, transport: .systemObservation,
        now: pbDate("2026-12-14T12:00:00Z")
    )
    #expect(fallback.snapshot.productGroups.flatMap(\.components).count == 24)
}

@Test func f17_timeoutsDoNotRetryStormAndCacheHeadersRoundTrip() async throws {
    let timeoutClient = PBTestHTTPClient(replies: [
        pbOpenAIURL: .timeout,
        pbOpenAISummaryURL: .timeout,
        pbOpenAIRSSURL: .timeout,
    ])
    let timeoutError = await pbCaptureError {
        try await OpenAIStatusAdapter().fetch(
            purpose: .routine, cached: nil, client: timeoutClient, transport: .systemObservation,
            now: pbDate("2026-12-14T12:00:00Z")
        )
    }
    #expect(timeoutError is PBTestTransportError)
    let timeoutRequests = await timeoutClient.requests
    #expect(timeoutRequests.count == 3)
    #expect(Set(timeoutRequests.map(\.url)).count == 3)

    let claudeTimeoutClient = PBTestHTTPClient(replies: [
        pbClaudeSummaryURL: .timeout,
        pbClaudeComponentsURL: .timeout,
        pbClaudeRSSURL: .timeout,
    ])
    let claudeError = await pbCaptureError {
        try await AnthropicStatusAdapter().fetch(
            purpose: .routine, cached: nil, client: claudeTimeoutClient, transport: .systemObservation,
            now: pbDate("2026-12-14T12:00:00Z")
        )
    }
    #expect(claudeError is PBTestTransportError)
    let claudeRequests = await claudeTimeoutClient.requests
    #expect(claudeRequests.count == 3)

    // Cache-Control / partial OpenAI components degrade cleanly with ETag retained for Claude.
    let validators = StatusConditionalHeaders(eTag: "W/\"weak-etag\"", lastModified: "Mon, 14 Dec 2026 12:00:00 GMT")
    let client = PBTestHTTPClient(replies: [
        pbClaudeSummaryURL: .payload(pbClaudeSummaryJSON(), validators),
        pbClaudeComponentsURL: .payload(pbClaudeComponentsJSON(), validators),
        pbClaudeIncidentsURL: .payload(pbClaudeEmptyIncidentsJSON(), validators),
    ])
    let entry = try await AnthropicStatusAdapter().fetch(
        purpose: .startup, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:30:00Z")
    )
    #expect(entry.conditionalHeaders[pbClaudeSummaryURL] == validators)
    #expect(entry.conditionalHeaders[pbClaudeComponentsURL] == validators)
}

// MARK: - Google tests

@Test func googleGeminiFiltersWhitelistAndNeverImportsAllProducts() async throws {
    let workspaceIncidents = pbJSON([
        pbGoogleIncidentDict(
            id: "ws-gmail-only",
            begin: "2026-12-13T10:00:00Z",
            end: "2026-12-13T11:00:00Z",
            statusImpact: "SERVICE_OUTAGE",
            severity: "high",
            affected: [("prPt2Yra2CbGsbEm9cpC", "Gmail")],
            uri: "incidents/ws-gmail-only"
        ),
    ])
    let cloudIncidents = pbJSON([] as [Any])
    let client = pbGoogleMock(
        workspaceProducts: pbGoogleProductsJSON(pbGoogleWorkspaceCatalog),
        workspaceIncidents: workspaceIncidents,
        cloudProducts: pbGoogleProductsJSON(pbGoogleCloudCatalog),
        cloudIncidents: cloudIncidents
    )
    let entry = try await GoogleStatusAdapter(providerID: .googleGemini).fetch(
        purpose: .routine, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:00:00Z")
    )
    let snapshot = entry.snapshot
    let all = snapshot.productGroups.flatMap(\.components)
    let ids = Set(all.map(\.id))
    #expect(ids.count == 6)
    #expect(ids.contains("npdyhgECDJ6tB66MxXyo"))
    #expect(ids.contains("sqTm5ZmzCmb66kvyzcNS"))
    #expect(ids.contains("Z0FZJAMvEB4j3NbCJs6B"))
    #expect(ids.contains("cxUh24jPxEXgyRlaVhuk"))
    #expect(ids.contains("deUeOEPYanfJ9w8cpyBJ"))
    #expect(ids.contains("31MAJAj2bIaPSuXmLUQ1"))
    #expect(!ids.contains("prPt2Yra2CbGsbEm9cpC"))
    #expect(!ids.contains("VHNA7p3Z5p3iakj5sA8V"))
    #expect(!ids.contains("wNHuVFtZEWU5Mmj2eRCK"))
    #expect(!ids.contains("fakeComputeEngine00001"))
    #expect(all.allSatisfy { $0.currentStatus == .noActiveIncident })
    #expect(all.allSatisfy { $0.currentStatus.indicator == .greenRing })
    #expect(all.allSatisfy { $0.statusDescription == "未发现官方活动事件" })
    #expect(snapshot.overallStatus == .noActiveIncident)
    #expect(snapshot.sourceConfidence == .incidentFeedOnly)
    #expect(snapshot.officialReportedOverallStatus == nil)
    #expect(snapshot.schemaDiagnostics?.missingWhitelistProductIDs.isEmpty == true)
    // Gmail-only incident is excluded from AI snapshot incidents.
    #expect(snapshot.activeIncidents.isEmpty)
    #expect(snapshot.recentResolvedIncidents.isEmpty)
    // Vertex Gemini API displays both current and legacy titles.
    let vertex = all.first { $0.id == "Z0FZJAMvEB4j3NbCJs6B" }
    #expect(vertex?.officialName == "Vertex Gemini API")
    #expect(vertex?.displayName == "Gemini on Agent Platform (Vertex Gemini API)")
}

@Test func googleGeminiMapsActiveIncidentsAndImpactPriority() async throws {
    let workspaceIncidents = pbJSON([
        pbGoogleIncidentDict(
            id: "ws-gemini-info",
            begin: "2026-12-14T08:00:00Z",
            statusImpact: "SERVICE_INFORMATION",
            severity: "low",
            affected: [("npdyhgECDJ6tB66MxXyo", "Gemini")],
            uri: "incidents/ws-gemini-info"
        ),
    ])
    let cloudIncidents = pbJSON([
        pbGoogleIncidentDict(
            id: "cloud-vertex-disruption",
            begin: "2026-12-14T09:00:00Z",
            statusImpact: "SERVICE_DISRUPTION",
            severity: "high",
            affected: [("Z0FZJAMvEB4j3NbCJs6B", "Vertex Gemini API")],
            uri: "incidents/cloud-vertex-disruption"
        ),
        pbGoogleIncidentDict(
            id: "cloud-unknown-impact",
            begin: "2026-12-14T09:30:00Z",
            statusImpact: "SOMETHING_NEW",
            severity: "high",
            affected: [("cxUh24jPxEXgyRlaVhuk", "Gemini Enterprise")],
            uri: "incidents/cloud-unknown-impact"
        ),
    ])
    let client = pbGoogleMock(
        workspaceProducts: pbGoogleProductsJSON(pbGoogleWorkspaceCatalog),
        workspaceIncidents: workspaceIncidents,
        cloudProducts: pbGoogleProductsJSON(pbGoogleCloudCatalog),
        cloudIncidents: cloudIncidents
    )
    let snapshot = try await GoogleStatusAdapter(providerID: .googleGemini).fetch(
        purpose: .routine, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:00:00Z")
    ).snapshot
    let all = snapshot.productGroups.flatMap(\.components)
    let gemini = all.first { $0.id == "npdyhgECDJ6tB66MxXyo" }
    let vertex = all.first { $0.id == "Z0FZJAMvEB4j3NbCJs6B" }
    let enterprise = all.first { $0.id == "cxUh24jPxEXgyRlaVhuk" }
    #expect(gemini?.currentStatus == .underMaintenance)
    #expect(gemini?.currentStatus.indicator == .solidBlue)
    #expect(vertex?.currentStatus == .degradedPerformance)
    // Unknown status_impact is never overwritten by severity=high; remains unknown.
    #expect(enterprise?.currentStatus == .unknown)
    #expect(snapshot.activeIncidents.count == 3)
    let infoIncident = snapshot.activeIncidents.first { $0.id == "ws-gemini-info" }
    #expect(infoIncident?.isInformational == true)
    #expect(infoIncident?.healthImpact == .underMaintenance)
    // Worst component fault wins over unknown component.
    #expect(snapshot.overallStatus == .degradedPerformance)
    #expect(snapshot.activeIncidents.first { $0.id == "cloud-vertex-disruption" }?.officialURL?.absoluteString
        == "https://status.cloud.google.com/incidents/cloud-vertex-disruption")
}

@Test func googleIncidentNormalizerEffectiveEndAndDirtyDataRules() throws {
    let normalizer = GoogleIncidentNormalizer()
    let now = pbDate("2026-12-14T12:00:00Z")
    let base = URL(string: "https://status.cloud.google.com/")!

    // status_impact strictly wins; absent impact falls back to severity.
    let impactWins = normalizer.classify(statusImpact: "SERVICE_DISRUPTION", severity: "high")
    #expect(impactWins.health == .degradedPerformance)
    let unknownImpact = normalizer.classify(statusImpact: "NEW_TOKEN", severity: "high")
    #expect(unknownImpact.health == .unknown)
    #expect(unknownImpact.severity == .unknown)
    let fallbackHigh = normalizer.classify(statusImpact: nil, severity: "high")
    #expect(fallbackHigh.health == .majorOutage)
    let fallbackMedium = normalizer.classify(statusImpact: "", severity: "medium")
    #expect(fallbackMedium.health == .degradedPerformance)
    let fallbackLow = normalizer.classify(statusImpact: nil, severity: "low")
    #expect(fallbackLow.health == .underMaintenance)
    #expect(fallbackLow.isInformational == true)
    let info = normalizer.classify(statusImpact: "SERVICE_INFORMATION", severity: nil)
    #expect(info.health == .underMaintenance)
    #expect(info.isInformational == true)
    let unknownSeverity = normalizer.classify(statusImpact: nil, severity: "weird")
    #expect(unknownSeverity.health == .unknown)

    // Explicit end wins.
    let explicit = GoogleIncidentDTO(
        id: "explicit-end",
        begin: "2026-12-14T10:00:00Z",
        end: "2026-12-14T10:30:00Z",
        modified: "2026-12-14T10:35:00Z",
        statusImpact: "SERVICE_OUTAGE",
        severity: "high",
        externalDesc: "Explicit outage",
        affectedProducts: [.init(id: "hZpxrZf6wIdajCN6y30V", title: "Google Antigravity for enterprises")],
        uri: "incidents/explicit-end"
    )
    // Missing end with most_recent_update AVAILABLE closes at the update timestamp.
    let available = GoogleIncidentDTO(
        id: "available-closes",
        begin: "2026-12-14T09:00:00Z",
        end: nil,
        modified: "2026-12-14T09:40:00Z",
        statusImpact: "SERVICE_DISRUPTION",
        severity: "medium",
        externalDesc: "Recovered via update",
        affectedProducts: [.init(id: "hZpxrZf6wIdajCN6y30V", title: "Google Antigravity for enterprises")],
        updates: [
            .init(created: "2026-12-14T09:20:00Z", modified: "2026-12-14T09:20:00Z", when: "2026-12-14T09:20:00Z", text: "still", status: "SERVICE_DISRUPTION"),
            .init(created: "2026-12-14T09:35:00Z", modified: "2026-12-14T09:35:00Z", when: "2026-12-14T09:35:00Z", text: "fixed", status: "AVAILABLE"),
        ],
        mostRecentUpdate: .init(created: "2026-12-14T09:35:00Z", modified: "2026-12-14T09:35:00Z", when: "2026-12-14T09:35:00Z", text: "fixed", status: "AVAILABLE"),
        uri: "incidents/available-closes"
    )
    // Still open: truncated to now.
    let open = GoogleIncidentDTO(
        id: "still-open",
        begin: "2026-12-14T11:30:00Z",
        end: nil,
        modified: "2026-12-14T11:45:00Z",
        statusImpact: "SERVICE_OUTAGE",
        severity: "high",
        externalDesc: "Ongoing outage",
        affectedProducts: [.init(id: "hZpxrZf6wIdajCN6y30V", title: "Google Antigravity for enterprises")],
        uri: "incidents/still-open"
    )
    // Dirty end < begin is rejected.
    let dirty = GoogleIncidentDTO(
        id: "dirty-end",
        begin: "2026-12-14T11:00:00Z",
        end: "2026-12-14T10:00:00Z",
        modified: "2026-12-14T11:05:00Z",
        statusImpact: "SERVICE_OUTAGE",
        severity: "high",
        externalDesc: "Bad data",
        affectedProducts: [.init(id: "hZpxrZf6wIdajCN6y30V", title: "Google Antigravity for enterprises")]
    )
    // Duplicate id keeps the latest modified version.
    let duplicateOld = GoogleIncidentDTO(
        id: "dupe",
        begin: "2026-12-14T08:00:00Z",
        end: "2026-12-14T08:10:00Z",
        modified: "2026-12-14T08:15:00Z",
        statusImpact: "SERVICE_DISRUPTION",
        severity: "medium",
        externalDesc: "old",
        affectedProducts: [.init(id: "hZpxrZf6wIdajCN6y30V", title: "Google Antigravity for enterprises")]
    )
    let duplicateNew = GoogleIncidentDTO(
        id: "dupe",
        begin: "2026-12-14T08:00:00Z",
        end: "2026-12-14T08:45:00Z",
        modified: "2026-12-14T08:50:00Z",
        statusImpact: "SERVICE_DISRUPTION",
        severity: "medium",
        externalDesc: "new",
        affectedProducts: [.init(id: "hZpxrZf6wIdajCN6y30V", title: "Google Antigravity for enterprises")]
    )

    let normalized = normalizer.normalize(
        incidents: [explicit, available, open, dirty, duplicateOld, duplicateNew],
        providerID: .googleAntigravity,
        baseURL: base,
        now: now
    )
    #expect(normalized.count == 4)
    let explicitIncident = try #require(normalized.first { $0.id == "explicit-end" })
    #expect(explicitIncident.resolvedAt == pbDate("2026-12-14T10:30:00Z"))
    #expect(explicitIncident.healthImpact == .majorOutage)
    #expect(explicitIncident.officialURL?.absoluteString == "https://status.cloud.google.com/incidents/explicit-end")
    let availableIncident = try #require(normalized.first { $0.id == "available-closes" })
    #expect(availableIncident.resolvedAt == pbDate("2026-12-14T09:35:00Z"))
    #expect(availableIncident.lifecycleStage == .resolved)
    let openIncident = try #require(normalized.first { $0.id == "still-open" })
    #expect(openIncident.resolvedAt == nil)
    #expect(openIncident.lifecycleStage == .monitoring)
    #expect(!normalized.contains { $0.id == "dirty-end" })
    let dupe = try #require(normalized.first { $0.id == "dupe" })
    #expect(dupe.resolvedAt == pbDate("2026-12-14T08:45:00Z"))
    #expect(dupe.summary == "new")

    let effectiveExplicit = normalizer.effectiveEnd(
        begin: pbDate("2026-12-14T10:00:00Z"), explicitEnd: "2026-12-14T10:30:00Z",
        updates: [], mostRecentUpdate: nil, modified: nil, now: now
    )
    #expect(effectiveExplicit == pbDate("2026-12-14T10:30:00Z"))
    let effectiveDirty = normalizer.effectiveEnd(
        begin: pbDate("2026-12-14T11:00:00Z"), explicitEnd: "2026-12-14T10:00:00Z",
        updates: [], mostRecentUpdate: nil, modified: nil, now: now
    )
    #expect(effectiveDirty == nil)
    let effectiveOpen = normalizer.effectiveEnd(
        begin: pbDate("2026-12-14T11:30:00Z"), explicitEnd: nil,
        updates: [], mostRecentUpdate: nil, modified: nil, now: now
    )
    #expect(effectiveOpen == now)
}

@Test func googleAntigravitySeparatesPersonalUnsupportedFromEnterpriseIncidentSource() async throws {
    let workspaceIncidents = pbJSON([] as [Any])
    let cloudIncidents = pbJSON([] as [Any])
    let client = pbGoogleMock(
        workspaceProducts: pbGoogleProductsJSON(pbGoogleWorkspaceCatalog),
        workspaceIncidents: workspaceIncidents,
        cloudProducts: pbGoogleProductsJSON(pbGoogleCloudCatalog),
        cloudIncidents: cloudIncidents
    )
    let snapshot = try await GoogleStatusAdapter(providerID: .googleAntigravity).fetch(
        purpose: .routine, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:00:00Z")
    ).snapshot
    let all = snapshot.productGroups.flatMap(\.components)
    let personal = all.first { $0.id == GoogleStatusAdapter.personalComponentID }
    let enterprise = all.first { $0.id == "hZpxrZf6wIdajCN6y30V" }
    #expect(personal?.isPersonalScopeUnavailable == true)
    #expect(personal?.currentStatus == .unsupportedSource)
    #expect(personal?.currentStatus.indicator == .grayRing)
    #expect(personal?.statusDescription == "个人版暂无独立官方状态源")
    #expect(personal?.dataSource == .unsupported)
    #expect(enterprise?.currentStatus == .noActiveIncident)
    #expect(enterprise?.currentStatus.indicator == .greenRing)
    #expect(enterprise?.statusDescription == "未发现官方活动事件")
    #expect(enterprise?.isPersonalScopeUnavailable == false)
    // Dependency candidates are explicitly marked and still incident-only.
    let dependencies = all.filter { $0.id == "TKCGxL5V9653G1XwH6nw" || $0.id == "adnGEDEt9zWzs8uF1oKA" || $0.id == "uAWwkob8rYyzVKgQ8jCH" }
    #expect(dependencies.count == 3)
    #expect(dependencies.allSatisfy { $0.currentStatus == .noActiveIncident })
    #expect(dependencies.allSatisfy { $0.statusDescription?.contains("依赖候选") == true })
    #expect(!all.contains { $0.id == "prPt2Yra2CbGsbEm9cpC" || $0.id == "fakeComputeEngine00001" })
    let groups = Dictionary(uniqueKeysWithValues: snapshot.productGroups.map { ($0.id, $0) })
    #expect(snapshot.overallStatus == .unsupportedSource)
    #expect(groups["google.antigravity.personal"]?.aggregateStatus == .unsupportedSource)
    #expect(groups["google.antigravity.enterprise"]?.aggregateStatus == .noActiveIncident)
    #expect(groups["google.antigravity.dependencies"]?.aggregateStatus == .noActiveIncident)
    #expect(snapshot.sourceConfidence == .mixedWithEnterpriseOrDependencies)
}

@Test func googleAntigravityEnterpriseOutageDoesNotTaintPersonalRow() async throws {
    let cloudIncidents = pbJSON([
        pbGoogleIncidentDict(
            id: "antigravity-outage",
            begin: "2026-12-14T11:00:00Z",
            end: nil,
            statusImpact: "SERVICE_OUTAGE",
            severity: "high",
            affected: [("hZpxrZf6wIdajCN6y30V", "Google Antigravity for enterprises")],
            uri: "incidents/antigravity-outage"
        ),
    ])
    let client = pbGoogleMock(
        workspaceProducts: pbGoogleProductsJSON(pbGoogleWorkspaceCatalog),
        workspaceIncidents: pbJSON([] as [Any]),
        cloudProducts: pbGoogleProductsJSON(pbGoogleCloudCatalog),
        cloudIncidents: cloudIncidents
    )
    let snapshot = try await GoogleStatusAdapter(providerID: .googleAntigravity).fetch(
        purpose: .routine, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:00:00Z")
    ).snapshot
    let all = snapshot.productGroups.flatMap(\.components)
    let personal = all.first { $0.id == GoogleStatusAdapter.personalComponentID }
    let enterprise = all.first { $0.id == "hZpxrZf6wIdajCN6y30V" }
    #expect(enterprise?.currentStatus == .majorOutage)
    #expect(personal?.currentStatus == .unsupportedSource)
    #expect(snapshot.overallStatus == .unsupportedSource)
    let groups = Dictionary(uniqueKeysWithValues: snapshot.productGroups.map { ($0.id, $0) })
    #expect(groups["google.antigravity.enterprise"]?.aggregateStatus == .majorOutage)
    #expect(groups["google.antigravity.dependencies"]?.aggregateStatus == .noActiveIncident)
    #expect(groups["google.antigravity.personal"]?.aggregateStatus == .unsupportedSource)
    #expect(snapshot.activeIncidents.map(\.id) == ["antigravity-outage"])
}

@Test func googleAntigravityDependencyOutageKeepsPersonalTopLevelUnsupported() async throws {
    let workspaceIncidents = pbJSON([
        pbGoogleIncidentDict(
            id: "sign-in-outage",
            begin: "2026-12-14T11:00:00Z",
            end: nil,
            statusImpact: "SERVICE_OUTAGE",
            severity: "high",
            affected: [("TKCGxL5V9653G1XwH6nw", "Google Sign In")],
            uri: "incidents/sign-in-outage"
        ),
    ])
    let client = pbGoogleMock(
        workspaceProducts: pbGoogleProductsJSON(pbGoogleWorkspaceCatalog),
        workspaceIncidents: workspaceIncidents,
        cloudProducts: pbGoogleProductsJSON(pbGoogleCloudCatalog),
        cloudIncidents: pbJSON([] as [Any])
    )
    let snapshot = try await GoogleStatusAdapter(providerID: .googleAntigravity).fetch(
        purpose: .routine, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:00:00Z")
    ).snapshot
    let groups = Dictionary(uniqueKeysWithValues: snapshot.productGroups.map { ($0.id, $0) })
    #expect(snapshot.overallStatus == .unsupportedSource)
    #expect(groups["google.antigravity.dependencies"]?.aggregateStatus == .majorOutage)
    #expect(groups["google.antigravity.enterprise"]?.aggregateStatus == .noActiveIncident)
    #expect(groups["google.antigravity.personal"]?.aggregateStatus == .unsupportedSource)
}

@Test func googleMissingWhitelistProductIsUnknownWithDiagnostics() async throws {
    let cloudCatalogWithoutEnterprise = pbGoogleCloudCatalog.filter { $0.id != "hZpxrZf6wIdajCN6y30V" }
    let client = pbGoogleMock(
        workspaceProducts: pbGoogleProductsJSON(pbGoogleWorkspaceCatalog),
        workspaceIncidents: pbJSON([] as [Any]),
        cloudProducts: pbGoogleProductsJSON(cloudCatalogWithoutEnterprise),
        cloudIncidents: pbJSON([] as [Any])
    )
    let snapshot = try await GoogleStatusAdapter(providerID: .googleAntigravity).fetch(
        purpose: .routine, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:00:00Z")
    ).snapshot
    let enterprise = snapshot.productGroups.flatMap(\.components).first { $0.id == "hZpxrZf6wIdajCN6y30V" }
    #expect(enterprise?.currentStatus == .unknown)
    #expect(snapshot.schemaDiagnostics?.missingWhitelistProductIDs.contains("hZpxrZf6wIdajCN6y30V") == true)
    #expect(snapshot.overallStatus == .unsupportedSource)
    let enterpriseGroup = snapshot.productGroups.first { $0.id == "google.antigravity.enterprise" }
    #expect(enterpriseGroup?.aggregateStatus == .unknown)
    let personal = snapshot.productGroups.flatMap(\.components).first { $0.id == GoogleStatusAdapter.personalComponentID }
    #expect(personal?.currentStatus == .unsupportedSource)
}

@Test func googlePartialSourceFailureDegradesOnlyThatSource() async throws {
    let workspaceError = StatusSourceHTTPError.httpStatus(503, retryAfter: nil)
    let client = PBTestHTTPClient(replies: [
        pbGoogleWorkspaceProductsURL: .httpError(workspaceError),
        pbGoogleWorkspaceIncidentsURL: .httpError(workspaceError),
        pbGoogleCloudProductsURL: .payload(pbGoogleProductsJSON(pbGoogleCloudCatalog), StatusConditionalHeaders()),
        pbGoogleCloudIncidentsURL: .payload(pbJSON([] as [Any]), StatusConditionalHeaders()),
    ])
    let snapshot = try await GoogleStatusAdapter(providerID: .googleGemini).fetch(
        purpose: .routine, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:00:00Z")
    ).snapshot
    let all = snapshot.productGroups.flatMap(\.components)
    let workspaceComponents = all.filter { $0.groupID == "google.gemini.workspace" }
    let cloudComponents = all.filter { $0.groupID == "google.gemini.cloud" }
    #expect(workspaceComponents.count == 2)
    #expect(workspaceComponents.allSatisfy { $0.currentStatus == .unknown })
    #expect(cloudComponents.count == 4)
    #expect(cloudComponents.allSatisfy { $0.currentStatus == .noActiveIncident })
    #expect(snapshot.overallStatus == .unknown)
    #expect(snapshot.schemaDiagnostics?.missingWhitelistProductIDs.contains("npdyhgECDJ6tB66MxXyo") == true)

    let totalFailureClient = PBTestHTTPClient(replies: [
        pbGoogleWorkspaceProductsURL: .httpError(workspaceError),
        pbGoogleWorkspaceIncidentsURL: .httpError(workspaceError),
        pbGoogleCloudProductsURL: .httpError(workspaceError),
        pbGoogleCloudIncidentsURL: .httpError(workspaceError),
    ])
    let error = await pbCaptureError {
        try await GoogleStatusAdapter(providerID: .googleGemini).fetch(
            purpose: .routine, cached: nil, client: totalFailureClient,
            transport: .systemObservation, now: pbDate("2026-12-14T12:00:00Z")
        )
    }
    #expect(error != nil)
}

@Test func googleConditional304ReusesCachedSnapshot() async throws {
    let lastModified = StatusConditionalHeaders(lastModified: "Mon, 14 Dec 2026 12:00:00 GMT")
    let productJSON = pbGoogleProductsJSON(pbGoogleCloudCatalog)
    let incidentJSON = pbJSON([] as [Any])
    let firstNow = pbDate("2026-12-14T12:00:00Z")
    let secondNow = pbDate("2026-12-14T12:10:00Z")
    let adapter = GoogleStatusAdapter(providerID: .googleAntigravity)
    let firstClient = PBTestHTTPClient(replies: [
        pbGoogleWorkspaceProductsURL: .payload(pbGoogleProductsJSON(pbGoogleWorkspaceCatalog), lastModified),
        pbGoogleWorkspaceIncidentsURL: .payload(incidentJSON, lastModified),
        pbGoogleCloudProductsURL: .payload(productJSON, lastModified),
        pbGoogleCloudIncidentsURL: .payload(incidentJSON, lastModified),
    ])
    let first = try await adapter.fetch(
        purpose: .routine, cached: nil, client: firstClient, transport: .systemObservation, now: firstNow
    )
    let secondClient = PBTestHTTPClient(replies: [
        pbGoogleWorkspaceProductsURL: .notModified(lastModified),
        pbGoogleWorkspaceIncidentsURL: .notModified(lastModified),
        pbGoogleCloudProductsURL: .notModified(lastModified),
        pbGoogleCloudIncidentsURL: .notModified(lastModified),
    ])
    let second = try await adapter.fetch(
        purpose: .history, cached: first, client: secondClient, transport: .systemObservation, now: secondNow
    )
    #expect(second.snapshot.lastValidatedAt == secondNow)
    #expect(second.snapshot.lastSuccessfulFetch == firstNow)
    #expect(second.snapshot.lastPayloadChangedAt == first.snapshot.lastPayloadChangedAt)
    #expect(second.snapshot.productGroups == first.snapshot.productGroups)
    let requests = await secondClient.requests
    #expect(requests.count == 4)
    #expect(requests.allSatisfy { $0.conditionalHeaders == lastModified })
}

@Test func rssParserNormalizesDoubleSlashPathAndRejectsUnsafeHosts() throws {
    let xml = """
    <?xml version="1.0"?>
    <feed xmlns="http://www.w3.org/2005/Atom">
      <title>Atom Feed</title>
      <entry>
        <title>Atom incident</title>
        <link rel="alternate" href="https://status.openai.com//incidents/atom-1"/>
        <id>tag:example,2026:1</id>
        <updated>2026-12-14T12:00:00Z</updated>
        <summary>Body text</summary>
      </entry>
    </feed>
    """
    let feed = try RSSAtomParser().parse(data: Data(xml.utf8), allowedHTTPSHosts: ["status.openai.com"])
    #expect(feed.title == "Atom Feed")
    #expect(feed.items.count == 1)
    #expect(feed.items.first?.link?.absoluteString == "https://status.openai.com/incidents/atom-1")
    #expect(feed.items.first?.updatedAt == pbDate("2026-12-14T12:00:00Z"))
    let unsafe = try RSSAtomParser().parse(
        data: Data("<rss><channel><item><title>x</title><link>https://evil.example//a</link></item></channel></rss>".utf8),
        allowedHTTPSHosts: ["status.openai.com"]
    )
    #expect(unsafe.items.first?.link == nil)
    let http = try RSSAtomParser().parse(
        data: Data("<rss><channel><item><title>x</title><link>http://status.openai.com/a</link></item></channel></rss>".utf8),
        allowedHTTPSHosts: ["status.openai.com"]
    )
    #expect(http.items.first?.link == nil)
}

@Test func openAIStatusTokenMappingNeverDefaultsUnknownToGreen() async throws {
    let statuses: [String: String] = [
        "01JMXBRMFE6N2NNT7DG6XZQ6PW": "full_outage",
        "01JP8CD9JR3HR6Y7G4Q75N4DVW": "under_maintenance",
        "01M3Q6W0264T1RJS1YEM47CAQJ": "partial_outage",
        "01M3Q6W0262E8VW5DE1MJMMN0T": "degraded_performance",
        "01JMXBRMFEMZK0HPK19RYET250": "totally_new_token",
    ]
    let client = PBTestHTTPClient(replies: [
        pbOpenAIURL: .payload(pbOpenAIComponentsJSON(statusOverrides: statuses), StatusConditionalHeaders()),
        pbOpenAISummaryURL: .payload(
            pbOpenAISummaryJSON(components: pbOpenAIComponentList(statusOverrides: statuses, limit: 24)),
            StatusConditionalHeaders()
        ),
        pbOpenAIIncidentsURL: .payload(pbEmptyIncidentsJSON(), StatusConditionalHeaders()),
    ])
    let snapshot = try await OpenAIStatusAdapter().fetch(
        purpose: .routine, cached: nil, client: client, transport: .systemObservation,
        now: pbDate("2026-12-14T12:00:00Z")
    ).snapshot
    let components = snapshot.productGroups.flatMap(\.components)
    func state(_ id: String) -> OfficialHealthState? { components.first { $0.id == id }?.currentStatus }
    #expect(state("01JMXBRMFE6N2NNT7DG6XZQ6PW") == .majorOutage)
    #expect(state("01JP8CD9JR3HR6Y7G4Q75N4DVW") == .underMaintenance)
    #expect(state("01M3Q6W0264T1RJS1YEM47CAQJ") == .partialOutage)
    #expect(state("01M3Q6W0262E8VW5DE1MJMMN0T") == .degradedPerformance)
    #expect(state("01JMXBRMFEMZK0HPK19RYET250") == .unknown)
    #expect(state("01JMXBRMFEMZK0HPK19RYET250") != .operational)
    #expect(components.first { $0.id == "01JMXBRMFEMZK0HPK19RYET250" }?.statusDescription == "totally_new_token")
    #expect(snapshot.overallStatus == .majorOutage)
}

@Test func openAI304ReusesValidCacheAndRetriesUnusableCacheWithoutValidators() async throws {
    let firstNow = pbDate("2026-12-14T12:00:00Z")
    let secondNow = pbDate("2026-12-14T12:05:00Z")
    let firstClient = PBTestHTTPClient(replies: [
        pbOpenAIURL: .payload(pbOpenAIComponentsJSON(), StatusConditionalHeaders()),
        pbOpenAISummaryURL: .payload(pbOpenAISummaryJSON(), StatusConditionalHeaders()),
        pbOpenAIIncidentsURL: .payload(pbEmptyIncidentsJSON(), StatusConditionalHeaders()),
    ])
    let adapter = OpenAIStatusAdapter()
    let first = try await adapter.fetch(
        purpose: .routine, cached: nil, client: firstClient, transport: .systemObservation, now: firstNow
    )
    let secondClient = PBTestHTTPClient(replies: [
        pbOpenAIURL: .notModified(StatusConditionalHeaders()),
        pbOpenAISummaryURL: .notModified(StatusConditionalHeaders()),
    ])
    let second = try await adapter.fetch(
        purpose: .routine, cached: first, client: secondClient, transport: .systemObservation, now: secondNow
    )
    #expect(second.snapshot.lastValidatedAt == secondNow)
    #expect(second.snapshot.lastSuccessfulFetch == firstNow)
    #expect(second.snapshot.lastPayloadChangedAt == first.snapshot.lastPayloadChangedAt)
    #expect(second.snapshot.productGroups == first.snapshot.productGroups)
    let secondRequests = await secondClient.requests
    #expect(secondRequests.allSatisfy { $0.conditionalHeaders == nil })

    // No usable cache: 304 must not validate; adapter retries without validators and succeeds.
    let retryClient = PBTestHTTPClient(sequences: [
        pbOpenAIURL: [
            .notModified(StatusConditionalHeaders()),
            .payload(pbOpenAIComponentsJSON(), StatusConditionalHeaders()),
        ],
        pbOpenAISummaryURL: [.payload(pbOpenAISummaryJSON(), StatusConditionalHeaders())],
        pbOpenAIIncidentsURL: [.payload(pbEmptyIncidentsJSON(), StatusConditionalHeaders())],
    ])
    let retried = try await adapter.fetch(
        purpose: .routine, cached: nil, client: retryClient, transport: .systemObservation, now: secondNow
    )
    #expect(retried.snapshot.productGroups.flatMap(\.components).count == 36)
    let retryRequests = await retryClient.requests
    let componentRequests = retryRequests.filter { $0.url == pbOpenAIURL }
    #expect(componentRequests.count == 2)
    #expect(componentRequests.allSatisfy { $0.conditionalHeaders == nil })
}
