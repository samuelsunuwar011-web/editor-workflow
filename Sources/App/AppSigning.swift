import Foundation

/// How this build is signed. It matters because macOS ties permissions (Accessibility, Screen Recording,
/// Full Disk Access) to the signature: an ad-hoc signature changes on every build, so every update looks
/// like a different app and the permissions have to be granted again.
enum AppSigning {
    /// True when the build carries a real (non ad-hoc) certificate, so permissions survive updates.
    static let isStable: Bool = {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        p.arguments = ["-dv", Bundle.main.bundlePath]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let out = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return out.contains("Authority=") && !out.contains("flags=0x2(adhoc)")
    }()

    static var describe: String {
        isStable ? "Signed; permissions survive updates" : "Ad-hoc; permissions reset on every update"
    }
}
