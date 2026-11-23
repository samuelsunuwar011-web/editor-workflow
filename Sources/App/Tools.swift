import SwiftUI
import AppKit
import IOKit.pwr_mgt
import CoreAudio
import AudioToolbox
import Vision
@preconcurrency import UserNotifications

/// Tools tab: one grid of round buttons for the small everyday things, plus the bigger pages (Activity, AI Usage, Cleaning).

enum ToolPage { case activity, ai, cleaning, timer }

struct ToolsPage: View {
    @ObservedObject private var awake = KeepAwake.shared
    @ObservedObject private var timer = QuickTimer.shared
    @ObservedObject private var ai = AIUsageModel.shared
    @Local private var page: ToolPage?
    @Local private var volume: Float = SystemVolume.get() ?? 0.5

    var body: some View {
        if let p = page {
            VStack(alignment: .leading, spacing: 10) {
                Button { page = nil } label: { Label("Tools", systemImage: "chevron.left") }.buttonStyle(.borderless)
                switch p {
                case .activity: ProcessMonitorView().frame(height: 420)
                case .ai: AIUsageView().frame(height: 520)
                case .cleaning: CleaningPage()
                case .timer: TimerPage()
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Image(systemName: volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 22).accessibilityHidden(true)
                    Slider(value: Binding(get: { volume }, set: { volume = $0; SystemVolume.set($0) }), in: 0...1)
                        .accessibilityLabel("Volume")
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 5), spacing: 16) {
                    round("cup.and.saucer.fill", "Keep Awake", on: awake.on) { awake.toggle() }
                    round("timer", timer.end == nil ? "Timer" : timer.remainingText, on: timer.end != nil) { page = .timer }
                    round("text.viewfinder", "Copy Text\nfrom Screen") { ScreenText.capture() }
                    round("record.circle", "Screen\nRecording") { ScreenText.openScreenshotToolbar() }
                    round("note.text", "Scratchpad") { ScratchpadController.shared.open() }
                    round("gauge.with.needle", "Activity") { page = .activity }
                    round("sparkles", ai.working.isEmpty ? "AI Usage" : "AI working", on: !ai.working.isEmpty) { page = .ai }
                    round("keyboard", "Clean\nKeyboard") { page = .cleaning }
                }
            }
            .padding(.vertical, 6)
            .onAppear { volume = SystemVolume.get() ?? volume; AIUsageModel.shared.startWatching() }
        }
    }

    func round(_ icon: String, _ title: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 22))
                    .frame(width: 56, height: 56)
                    .background(on ? Theme.accent.opacity(0.85) : Color.secondary.opacity(0.15), in: Circle())
                    .foregroundStyle(on ? Color.black : Color.primary)
                Text(title).font(.caption.weight(.medium)).multilineTextAlignment(.center).lineLimit(2).frame(height: 30, alignment: .top)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title.replacingOccurrences(of: "\n", with: " "))
        .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
    }
}

// MARK: Keep awake

@MainActor
final class KeepAwake: ObservableObject {
    static let shared = KeepAwake()
    @Published private(set) var on = false
    private var assertion: IOPMAssertionID = 0

    /// Stops the display (and so the Mac) from sleeping while on; released the moment it is switched off or the app quits.
    func toggle() {
        if on {
            IOPMAssertionRelease(assertion); on = false
        } else if IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                              "Keep Awake (Editor Workflow)" as CFString, &assertion) == kIOReturnSuccess {
            on = true
        }
    }
}

// MARK: Timer

@MainActor
final class QuickTimer: ObservableObject {
    static let shared = QuickTimer()
    @Published private(set) var end: Date?
    @Published private(set) var now = Date()
    private var tick: Timer?

    var remaining: TimeInterval { max(0, (end ?? now).timeIntervalSince(now)) }
    var remainingText: String { let s = Int(remaining.rounded()); return String(format: "%d:%02d", s / 60, s % 60) }

    func start(minutes: Double) {
        end = Date().addingTimeInterval(minutes * 60); now = Date()
        tick?.invalidate()
        tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in Task { @MainActor in self?.step() } }
    }
    func cancel() { end = nil; tick?.invalidate(); tick = nil }

    private func step() {
        now = Date()
        guard let e = end, now >= e else { return }
        cancel()
        NSSound(named: "Glass")?.play()
        AppModel.shared.postNotification(id: "timer-\(Int(e.timeIntervalSince1970))", title: "Timer done", body: "Your timer has finished.", category: nil)
    }
}

struct TimerPage: View {
    @ObservedObject private var t = QuickTimer.shared
    @Local private var custom = 15.0

    var body: some View {
        VStack(spacing: 16) {
            Text(t.end == nil ? "Set a timer" : t.remainingText).font(Theme.number(44)).monospacedDigit()
            if t.end == nil {
                HStack(spacing: 10) {
                    ForEach([1.0, 5, 10, 25, 45, 60], id: \.self) { m in Button("\(Int(m)) min") { t.start(minutes: m) } }
                }
                HStack {
                    Stepper("\(Int(custom)) min", value: $custom, in: 1...240, step: 1).fixedSize()
                    Button("Start") { t.start(minutes: custom) }.buttonStyle(.borderedProminent).tint(Theme.accent)
                }
            } else {
                Button("Cancel Timer", role: .destructive) { t.cancel() }
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 20)
    }
}

// MARK: Copy text from screen, screen recording

@MainActor
enum ScreenText {
    /// Drag over any part of the screen; the text in it is read on this Mac (Vision) and put on the clipboard.
    static func capture() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ew-ocr-\(UUID().uuidString).png")
        Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-i", "-x", file.path]          // interactive selection, no shutter sound
            try? p.run(); p.waitUntilExit()
            defer { try? FileManager.default.removeItem(at: file) }
            guard let img = NSImage(contentsOf: file)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }  // cancelled
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.usesLanguageCorrection = true
            try? VNImageRequestHandler(cgImage: img).perform([req])
            let text = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            await MainActor.run {
                if text.isEmpty {
                    AppModel.shared.postNotification(id: "ocr", title: "No text found", body: "Try a larger area, or allow Screen Recording for Editor Workflow in System Settings.", category: nil)
                } else {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    AppModel.shared.postNotification(id: "ocr", title: "Text copied", body: String(text.prefix(120)), category: nil)
                }
            }
        }
    }

    /// macOS's own screenshot and recording toolbar (record the whole screen or a part, with or without the mic).
    static func openScreenshotToolbar() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Screenshot.app"))
    }
}

// MARK: Volume (default output device)

enum SystemVolume {
    private static func device() -> AudioDeviceID? {
        var id = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr ? id : nil
    }
    private static var address = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                                            mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    static func get() -> Float? {
        guard let d = device() else { return nil }
        var v = Float32(0), size = UInt32(MemoryLayout<Float32>.size), a = address
        return AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr ? v : nil
    }
    static func set(_ v: Float) {
        guard let d = device() else { return }
        var value = Float32(min(max(v, 0), 1)), a = address
        AudioObjectSetPropertyData(d, &a, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
    }
}
