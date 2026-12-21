import AppKit
import PrismCore

/// Uses the actual vendor app artwork at runtime instead of redistributing it.
@MainActor
enum PrismVendorIcon {
    static func image(for service: ServiceID) -> NSImage? { images[service] }

    private static let images: [ServiceID: NSImage] = {
        let ws = NSWorkspace.shared
        let names: [(ServiceID, String)] = [(.chatgpt, "ChatGPT"), (.claude, "Claude"), (.gemini, "Gemini")]
        return Dictionary(uniqueKeysWithValues: names.compactMap { service, name in
            let urls = [URL(fileURLWithPath: "/Applications", isDirectory: true),
                        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications")]
            for url in urls {
                let candidate = url.appending(path: name + ".app")
                if Bundle(url: candidate)?.bundleIdentifier != nil {
                    return (service, ws.icon(forFile: candidate.path))
                }
            }
            return nil
        })
    }()
}
