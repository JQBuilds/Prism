import Foundation
import ServiceManagement
import Testing
@testable import PrismApp

@MainActor
private final class LoginServiceStub: PrismLoginItemService {
    var status: SMAppService.Status
    var afterRegistration: SMAppService.Status?
    var registrationThrows = false
    var registerCalls = 0
    var unregisterCalls = 0

    init(_ status: SMAppService.Status) { self.status = status }

    func register() throws {
        registerCalls += 1
        if registrationThrows { throw CocoaError(.featureUnsupported) }
        if let afterRegistration { status = afterRegistration }
    }

    func unregister() throws {
        unregisterCalls += 1
        status = .notRegistered
    }
}

@MainActor
@Test(arguments: [true, false])
func loginItemFallsBackForNotFoundOrRegistrationError(throwsOnRegister: Bool) throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let launchAgents = directory.appending(path: "Library/LaunchAgents")
    let executable = directory.appending(path: "Prism.app/Contents/MacOS/Prism").path
    let service = LoginServiceStub(.notFound)
    service.registrationThrows = throwsOnRegister
    let manager = PrismLoginItemManager(
        service: service, launchAgentsDirectoryURL: launchAgents, executablePath: executable
    )
    #expect(!manager.currentState().isEnabled)
    #expect(manager.setEnabled(true) == .init(isEnabled: true))
    #expect(service.registerCalls == 1)
    #expect(manager.currentState().isEnabled)

    let plistURL = launchAgents.appending(path: "com.jqbuilds.Prism.plist")
    let data = try Data(contentsOf: plistURL)
    var format = PropertyListSerialization.PropertyListFormat.binary
    let plist = try #require(PropertyListSerialization.propertyList(from: data, format: &format) as? [String: Any])
    #expect(format == .xml)
    #expect(plist["Label"] as? String == "com.jqbuilds.Prism")
    #expect(plist["ProgramArguments"] as? [String] == [executable])
    #expect(plist["RunAtLoad"] as? Bool == true)
    #expect(plist["KeepAlive"] as? Bool == false)
    #expect(plist["LimitLoadToSessionType"] as? String == "Aqua")
    #expect(plist["ProcessType"] as? String == "Interactive")
    let attributes = try FileManager.default.attributesOfItem(atPath: plistURL.path)
    #expect(attributes[.posixPermissions] as? Int == 0o644)

    #expect(manager.setEnabled(false) == .init(isEnabled: false))
    #expect(!FileManager.default.fileExists(atPath: plistURL.path))
    #expect(!manager.currentState().isEnabled)
    #expect(manager.setEnabled(false) == .init(isEnabled: false))
    #expect(service.unregisterCalls == 0)
}

@MainActor
@Test func nativeLoginItemClearsFallbackAndRequiresApprovalWhenRequested() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let service = LoginServiceStub(.notFound)
    let manager = PrismLoginItemManager(
        service: service, launchAgentsDirectoryURL: directory, executablePath: "/tmp/Prism.app/Contents/MacOS/Prism"
    )
    #expect(manager.setEnabled(true).isEnabled)
    let plist = directory.appending(path: "com.jqbuilds.Prism.plist")
    #expect(FileManager.default.fileExists(atPath: plist.path))

    service.afterRegistration = .enabled
    #expect(manager.setEnabled(true) == .init(isEnabled: true))
    #expect(!FileManager.default.fileExists(atPath: plist.path))
    #expect(manager.setEnabled(false) == .init(isEnabled: false))
    #expect(service.unregisterCalls == 1)

    service.afterRegistration = .requiresApproval
    #expect(manager.setEnabled(true) == .init(isEnabled: false, notice: .requiresApproval))
    #expect(!FileManager.default.fileExists(atPath: plist.path))
    #expect(manager.setEnabled(false) == .init(isEnabled: false))
    #expect(service.unregisterCalls == 2)
}

@MainActor
@Test func unpackagedAppDoesNotTouchLoginServicesOrDisk() {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let service = LoginServiceStub(.notFound)
    let manager = PrismLoginItemManager(service: service, launchAgentsDirectoryURL: directory, executablePath: nil)
    #expect(manager.setEnabled(true) == .init(isEnabled: false, notice: .requiresPackagedApp))
    #expect(!FileManager.default.fileExists(atPath: directory.path))
    #expect(service.registerCalls == 0)
}

