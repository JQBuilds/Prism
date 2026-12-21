import Foundation
import ServiceManagement

@MainActor
protocol PrismLoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: PrismLoginItemService {}

@MainActor
struct PrismLoginItemManager {
    struct State: Equatable {
        var isEnabled: Bool
        var notice: Notice?
    }

    enum Notice {
        case requiresPackagedApp, requiresApproval, couldNotUpdate
    }

    private let service: any PrismLoginItemService
    private let launchAgentsDirectoryURL: URL
    private let executablePath: String?
    private let files = FileManager.default

    init(
        service: any PrismLoginItemService = SMAppService.mainApp,
        launchAgentsDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/LaunchAgents", directoryHint: .isDirectory),
        executablePath: String? = PrismApplicationBundle.isPackaged ? Bundle.main.executablePath : nil
    ) {
        self.service = service
        self.launchAgentsDirectoryURL = launchAgentsDirectoryURL
        self.executablePath = executablePath
    }

    private var agentURL: URL {
        launchAgentsDirectoryURL.appending(path: PrismApplicationBundle.identifier + ".plist")
    }

    func currentState() -> State {
        guard executablePath != nil else { return State(isEnabled: false) }
        if service.status == .enabled { return State(isEnabled: true) }
        if let data = try? Data(contentsOf: agentURL),
           let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
           plist["Label"] as? String == PrismApplicationBundle.identifier {
            return State(isEnabled: true)
        }
        return State(isEnabled: false, notice: service.status == .requiresApproval ? .requiresApproval : nil)
    }

    func setEnabled(_ enabled: Bool) -> State {
        guard let executablePath else {
            return State(isEnabled: false, notice: enabled ? .requiresPackagedApp : nil)
        }
        do {
            if enabled {
                if service.status != .enabled { try? service.register() }
                switch service.status {
                case .enabled, .requiresApproval:
                    try removeAgent()
                default:
                    try writeAgent(executablePath: executablePath)
                }
            } else {
                if service.status == .enabled || service.status == .requiresApproval { try? service.unregister() }
                try removeAgent()
                return State(isEnabled: currentState().isEnabled)
            }
            return currentState()
        } catch {
            return State(isEnabled: currentState().isEnabled, notice: .couldNotUpdate)
        }
    }

    private func writeAgent(executablePath: String) throws {
        try files.createDirectory(at: launchAgentsDirectoryURL, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "Label": PrismApplicationBundle.identifier,
            "ProgramArguments": [executablePath],
            "RunAtLoad": true,
            "KeepAlive": false,
            "LimitLoadToSessionType": "Aqua",
            "ProcessType": "Interactive",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let temporary = launchAgentsDirectoryURL.appending(path: ".\(UUID().uuidString).tmp")
        defer { try? files.removeItem(at: temporary) }
        try data.write(to: temporary, options: .withoutOverwriting)
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: temporary.path)
        guard rename(temporary.path, agentURL.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func removeAgent() throws {
        do { try files.removeItem(at: agentURL) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { }
    }
}

