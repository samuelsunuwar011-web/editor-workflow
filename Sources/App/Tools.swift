import SwiftUI
import AppKit
import IOKit.pwr_mgt
import CoreAudio
import AudioToolbox
import Vision
@preconcurrency import UserNotifications

/// Tools tab: one grid of round buttons for the small everyday things, plus the bigger pages (Activity, AI Usage, Cleaning).

enum ToolPage { case activity, ai, cleaning, timer, downloads }

/// Every tool once: its look, and what it does (open a page, or act right away).
enum ToolKind: String, CaseIterable, Identifiable, Codable {
    case downloads, keepAwake, timer, copyText, recording, scratchpad, activity, ai, cleaning
    var id: String { rawValue }
    var title: String {
        switch self {
        case .downloads: return "Downloads"
        case .keepAwake: return "Keep Awake"
        case .timer: return "Timer"
        case .copyText: return "Copy Text\nfrom Screen"
        case .recording: return "Screen\nRecording"
        case .scratchpad: return "Scratchpad"
        case .activity: return "Activity"
        case .ai: return "AI Usage"
        case .cleaning: return "Clean\nKeyboard"
        }
    }
    var icon: String {
        switch self {
        case .downloads: return "arrow.down.circle"
        case .keepAwake: return "cup.and.saucer.fill"
        case .timer: return "timer"
        case .copyText: return "text.viewfinder"
        case .recording: return "record.circle"
        case .scratchpad: return "note.text"
        case .activity: return "gauge.with.needle"
        case .ai: return "sparkles"
        case .cleaning: return "keyboard"
        }
    }
    var page: ToolPage? {
        switch self {
        case .timer: return .timer
        case .downloads: return .downloads
        case .activity: return .activity
        case .ai: return .ai
        case .cleaning: return .cleaning
        default: return nil
        }
    }
    @MainActor func run() {
        switch self {
        case .keepAwake: KeepAwake.shared.toggle()
        case .copyText: ScreenText.capture()
        case .recording: ScreenText.openScreenshotToolbar()
        case .scratchpad: ScratchpadController.shared.open()
        default: break
        }
    }
}

/// Tools moved into the top bar (next to Notes). A pinned tool no longer shows in the Tools grid.
@MainActor
final class PinnedTools: ObservableObject {
    static let shared = PinnedTools()
    @Published private(set) var tools: [ToolKind] = []
    private let key = "pinnedTools"
    init() { tools = (UserDefaults.standard.stringArray(forKey: key) ?? []).compactMap(ToolKind.init(rawValue:)) }
    func toggle(_ k: ToolKind) {
        if let i = tools.firstIndex(of: k) { tools.remove(at: i) } else { tools.append(k) }
        UserDefaults.standard.set(tools.map(\.rawValue), forKey: key)
    }
}

struct ToolsPage: View {
    @ObservedObject var panel: PanelState
    @ObservedObject private var awake = KeepAwake.shared
    @ObservedObject private var timer = QuickTimer.shared
    @ObservedObject private var ai = AIUsageModel.shared
    @ObservedObject private var pinned = PinnedTools.shared

    var body: some View {
        if let p = panel.toolPage {
            VStack(alignment: .leading, spacing: 10) {
                // Opened from the Tools grid: a way back. Opened from the top bar: the tab is the way back.
                if !pinned.tools.contains(where: { $0.page == p }) {
                    Button { panel.toolPage = nil } label: { Label("Tools", systemImage: "chevron.left") }.buttonStyle(.borderless)
                }
                switch p {
                case .activity: ProcessMonitorView().frame(height: 420)
                case .ai: AIUsageView().frame(height: 520)
                case .cleaning: CleaningPage()
                case .timer: TimerPage()
                case .downloads: DownloadsView().frame(height: 460)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                ToolGrid(panel: panel, columns: 5, size: 56)
                Text("Drag tools to rearrange them. Right-click one to put it in the top bar.").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
            .onAppear { AIUsageModel.shared.startWatching() }
        }
    }

}

/// The tools in your order, minus those pinned to the top bar. Drag one onto another to rearrange.
/// Used in the Tools page and in the pop-up that opens when you hover over the Tools tab.
struct ToolGrid: View {
    @ObservedObject var panel: PanelState
    var columns = 5
    var size: CGFloat = 56
    var picked: () -> Void = {}
    @ObservedObject private var awake = KeepAwake.shared
    @ObservedObject private var timer = QuickTimer.shared
    @ObservedObject private var ai = AIUsageModel.shared
    @ObservedObject private var pinned = PinnedTools.shared
    @ObservedObject private var order = ToolOrder.shared

    var body: some View {
        let shown = order.ordered.filter { !pinned.tools.contains($0) }
        VStack(alignment: .leading) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns), spacing: 14) {
                ForEach(shown) { k in
                    round(k)
                        .opacity(order.dragging == k ? 0.35 : 1)
                        .onDrag { order.dragging = k; return NSItemProvider(object: k.rawValue as NSString) }
                        .onDrop(of: [.text], delegate: ToolDrop(target: k, order: order))
                }
            }
            if shown.isEmpty { Text("Every tool is in the top bar.").foregroundStyle(.secondary) }
        }
    }

    func round(_ k: ToolKind) -> some View {
        let on = (k == .keepAwake && awake.on) || (k == .timer && timer.end != nil) || (k == .ai && !ai.working.isEmpty)
        let title = k == .timer && timer.end != nil ? timer.remainingText : (k == .ai && !ai.working.isEmpty ? "AI working" : k.title)
        return Button {
            if let p = k.page { AppModel.shared.companion.tab = .tools; panel.toolPage = p } else { k.run() }
            picked()
        } label: {
            VStack(spacing: 7) {
                Image(systemName: k.icon).font(.system(size: size * 0.4))
                    .frame(width: size, height: size)
                    .background(on ? Theme.accent.opacity(0.85) : Color.secondary.opacity(0.15), in: Circle())
                    .foregroundStyle(on ? Color.black : Color.primary)
                Text(title).font(.caption.weight(.medium)).multilineTextAlignment(.center).lineLimit(2).frame(height: 30, alignment: .top)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { Button("Add to Top Bar") { pinned.toggle(k) } }
        .accessibilityLabel(title.replacingOccurrences(of: "\n", with: " "))
        .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
    }
}

/// Your arrangement of the Tools grid, saved between launches. New tools join at the end.
@MainActor
final class ToolOrder: ObservableObject {
    static let shared = ToolOrder()
    @Published private(set) var saved: [String] = UserDefaults.standard.stringArray(forKey: "toolOrder") ?? []
    @Published var dragging: ToolKind?
    var ordered: [ToolKind] {
        let known = saved.compactMap(ToolKind.init(rawValue:))
        return known + ToolKind.allCases.filter { !known.contains($0) }
    }
    func move(_ k: ToolKind, before target: ToolKind) {
        var list = ordered
        guard k != target, let from = list.firstIndex(of: k), let to = list.firstIndex(of: target) else { return }
        list.remove(at: from); list.insert(k, at: to)
        saved = list.map(\.rawValue)
        UserDefaults.standard.set(saved, forKey: "toolOrder")
    }
}

struct ToolDrop: DropDelegate {
    let target: ToolKind
    let order: ToolOrder
    func dropEntered(info: DropInfo) {
        guard let d = order.dragging, d != target else { return }
        withAnimation(.easeOut(duration: 0.15)) { order.move(d, before: target) }
    }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool { order.dragging = nil; return true }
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
