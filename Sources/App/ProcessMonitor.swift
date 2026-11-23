import SwiftUI
import AppKit
import Darwin

/// Activity: the apps you have open, heaviest first, each with one Quit button.
/// Shown as the panel's Activity tab and as its own window (`ProcessMonitorController.shared.open()`).
/// Kept deliberately small: only regular apps (no system daemons), measured off the main thread,
/// and the list is republished only when something actually changed, so scrolling never stutters.

struct ActivityApp: Identifiable, Equatable {
    let id: pid_t
    let name: String
    /// Resident memory of the app and all its helper processes, in kilobytes.
    let memKB: Int64
    /// CPU percent of the app and its helpers, as ps reports it (multi-core apps can exceed 100).
    let cpu: Double

    static func == (a: ActivityApp, b: ActivityApp) -> Bool {
        // Ignore noise below 10 MB / 1 % so the list doesn't redraw every tick for nothing.
        a.id == b.id && a.name == b.name && a.memKB / 10_240 == b.memKB / 10_240 && Int(a.cpu) == Int(b.cpu)
    }

    var memText: String {
        let mb = Double(memKB) / 1024
        return mb >= 1024 ? String(format: "%.1f GB", mb / 1024) : "\(Int(mb.rounded())) MB"
    }
}

@MainActor
final class ProcessMonitorModel: ObservableObject {
    @Published private(set) var apps: [ActivityApp] = []
    @Published var search = ""
    @Published private(set) var error: String?
    private var timer: Timer?
    private var busy = false
    /// Icons are looked up once per running app.
    private var icons: [pid_t: NSImage] = [:]

    var shown: [ActivityApp] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? apps : apps.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }
    var totalKB: Int64 { apps.reduce(0) { $0 + $1.memKB } }

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in Task { @MainActor in self?.refresh() } }
    }
    func stop() { timer?.invalidate(); timer = nil }

    func icon(_ pid: pid_t) -> NSImage {
        if let i = icons[pid] { return i }
        let i = NSRunningApplication(processIdentifier: pid)?.icon ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
        icons[pid] = i
        return i
    }

    func refresh() {
        guard !busy else { return }
        busy = true
        let own = getpid()
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != own }
            .map { ($0.processIdentifier, $0.localizedName ?? "App") }
        Task.detached(priority: .utility) {
            let stats = Self.processStats()
            let list = running.map { pid, name -> ActivityApp in
                let (mem, cpu) = stats.map { Self.subtree(pid, $0) } ?? (0, 0)
                return ActivityApp(id: pid, name: name, memKB: mem, cpu: cpu)
            }.sorted { $0.memKB > $1.memKB }
            await MainActor.run {
                self.busy = false
                self.error = stats == nil ? "Could not read memory use (ps did not run)." : nil
                if list != self.apps { self.apps = list }
                let alive = Set(list.map(\.id))
                self.icons = self.icons.filter { alive.contains($0.key) }
            }
        }
    }

    struct Stat { var ppid: pid_t; var cpu: Double; var rss: Int64 }

    /// `ps -axo pid=,ppid=,pcpu=,rss=` for every process. Pipe read before wait: the output can fill the pipe buffer.
    nonisolated static func processStats() -> [pid_t: Stat]? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid=,ppid=,pcpu=,rss="]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return parse(String(decoding: data, as: UTF8.self))
    }

    nonisolated static func parse(_ text: String) -> [pid_t: Stat] {
        var out: [pid_t: Stat] = [:]
        for line in text.split(separator: "\n") {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count >= 4, let pid = pid_t(f[0]), let ppid = pid_t(f[1]), let cpu = Double(f[2]), let rss = Int64(f[3]) else { continue }
            out[pid] = Stat(ppid: ppid, cpu: cpu, rss: rss)
        }
        return out
    }

    /// The app plus every process it started (browser tabs, render helpers): what the app really costs.
    nonisolated static func subtree(_ root: pid_t, _ stats: [pid_t: Stat]) -> (Int64, Double) {
        var children: [pid_t: [pid_t]] = [:]
        for (pid, s) in stats { children[s.ppid, default: []].append(pid) }
        var mem: Int64 = 0, cpu = 0.0, stack = [root], seen = Set<pid_t>()
        while let p = stack.popLast(), seen.insert(p).inserted {
            if let s = stats[p] { mem += s.rss; cpu += s.cpu }
            stack += children[p] ?? []
        }
        return (mem, cpu)
    }

    /// Asks the app to quit normally (it can still ask to save). Force Quit only if the user asks for it.
    func quit(_ app: ActivityApp, force: Bool) {
        guard let r = NSRunningApplication(processIdentifier: app.id) else { return }
        if force {
            let a = NSAlert()
            a.messageText = "Force quit \(app.name)?"
            a.informativeText = "Anything not saved in \(app.name) will be lost."
            a.addButton(withTitle: "Force Quit"); a.addButton(withTitle: "Cancel")
            AppModel.shared.keepPanelOpen = true
            defer { AppModel.shared.keepPanelOpen = false }
            guard a.runModal() == .alertFirstButtonReturn else { return }
            r.forceTerminate()
        } else {
            r.terminate()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refresh() }
    }
}

struct ProcessMonitorView: View {
    @StateObject private var model = ProcessMonitorModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Search apps", text: $model.search).textFieldStyle(.plain)
                }
                .padding(.horizontal, 8).frame(height: 28)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                Spacer()
                Text("\(model.apps.count) apps, \(ActivityApp(id: 0, name: "", memKB: model.totalKB, cpu: 0).memText) in use")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
            }
            if let e = model.error { Label(e, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.attention) }
            List(model.shown) { app in
                HStack(spacing: 10) {
                    Image(nsImage: model.icon(app.id)).resizable().frame(width: 22, height: 22).accessibilityHidden(true)
                    Text(app.name).lineLimit(1)
                    Spacer()
                    Text(app.memText).monospacedDigit().foregroundStyle(.secondary).frame(width: 70, alignment: .trailing)
                    Text("\(Int(app.cpu))%").monospacedDigit().foregroundStyle(app.cpu >= 50 ? Theme.attention : .secondary)
                        .frame(width: 44, alignment: .trailing).help("CPU")
                    Button("Quit") { model.quit(app, force: false) }.controlSize(.small)
                }
                .padding(.vertical, 2)
                .contextMenu {
                    Button("Quit \(app.name)") { model.quit(app, force: false) }
                    Button("Force Quit \(app.name)…", role: .destructive) { model.quit(app, force: true) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(app.name), \(app.memText), \(Int(app.cpu)) percent CPU")
            }
            .listStyle(.plain)
            .overlay { if model.shown.isEmpty { Text(model.search.isEmpty ? "Loading…" : "No app matches").foregroundStyle(.secondary) } }
        }
        .frame(minWidth: 420, minHeight: 360)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }
}

/// Owns the one Activity window. The host app calls `ProcessMonitorController.shared.open()`.
final class ProcessMonitorController: NSObject {
    static let shared = ProcessMonitorController()
    private var window: NSWindow?

    /// Opens (or re-focuses) the window. Call on the main thread.
    func open() {
        if window == nil {
            let host = NSHostingController(rootView: ProcessMonitorView())
            // A window must not size itself from its content: that fed a layout loop elsewhere in this app.
            host.sizingOptions = []
            let w = NSWindow(contentViewController: host)
            w.setContentSize(NSSize(width: 560, height: 520))
            w.minSize = NSSize(width: 440, height: 380)
            w.title = "Activity"
            w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
            w.isReleasedWhenClosed = false
            let restored = w.setFrameAutosaveName("ProcessMonitorWindow")
            if !restored { w.center() }
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
