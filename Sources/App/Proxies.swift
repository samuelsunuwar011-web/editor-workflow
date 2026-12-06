import AppKit

/// Hands a finished, checked folder to Blackmagic Proxy Generator. That app watches folders you give it,
/// so this opens it with the copied folder; the footage itself is not touched.
enum Proxies {
    static let appPath = "/Applications/Blackmagic Proxy Generator.app"
    static var installed: Bool { FileManager.default.fileExists(atPath: appPath) }

    static func open(_ folder: URL) {
        guard installed else { return }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.open([folder], withApplicationAt: URL(fileURLWithPath: appPath), configuration: cfg) { _, error in
            if let error {
                Task { @MainActor in
                    AppModel.shared.errorMessage = "Blackmagic Proxy Generator could not open \(folder.lastPathComponent): \(error.localizedDescription)"
                }
            }
        }
    }
}
