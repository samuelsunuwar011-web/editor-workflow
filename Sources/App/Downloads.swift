import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Quartz

/// Downloads tool: the newest files in ~/Downloads, updated as they arrive. Drag one straight into Resolve, Finder
/// or any app; no Finder window needed. A file still downloading (.crdownload, .download, .part) shows as such.

struct DownloadItem: Identifiable, Equatable {
    var id: String { url.path }
    let url: URL
    let added: Date
    let bytes: Int64
    let isFolder: Bool
    var partial: Bool { ["crdownload", "download", "part", "partial"].contains(url.pathExtension.lowercased()) }
    var name: String { partial ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent }
}

@MainActor
final class DownloadsModel: ObservableObject {
    static let shared = DownloadsModel()
    @Published private(set) var items: [DownloadItem] = []
    @Published var search = ""
    private var sources: [DispatchSourceFileSystemObject] = []
    private var icons: [String: NSImage] = [:]
    /// Spotlight: every downloaded file carries "where from" metadata, wherever the browser saved it.
    private var query: NSMetadataQuery?
    private var started = false
    private var spotlight: [URL] = []

    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")

    /// ~/Downloads plus the folders Chrome-family browsers and Safari are set to save into.
    nonisolated static var folders: [URL] {
        var out = [folder]
        let home = FileManager.default.homeDirectoryForCurrentUser
        for p in ["Library/Application Support/Google/Chrome/Default/Preferences", "Library/Application Support/BraveSoftware/Brave-Browser/Default/Preferences",
                  "Library/Application Support/Microsoft Edge/Default/Preferences", "Library/Application Support/Arc/User Data/Default/Preferences"] {
            if let d = try? Data(contentsOf: home.appendingPathComponent(p)),
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let dir = (o["download"] as? [String: Any])?["default_directory"] as? String { out.append(URL(fileURLWithPath: dir)) }
        }
        if let s = UserDefaults(suiteName: "com.apple.Safari")?.string(forKey: "DownloadsPath") {
            out.append(URL(fileURLWithPath: (s as NSString).expandingTildeInPath))
        }
        var seen = Set<String>()
        return out.filter { FileManager.default.fileExists(atPath: $0.path) && seen.insert($0.standardizedFileURL.path).inserted }
    }

    var shown: [DownloadItem] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    /// Watches the folder itself: a new or finished download changes it, and the list reloads right away.
    func start() {
        reload()
        // Guarding on `sources` alone let a Mac with no watchable folder add a second Spotlight query
        // and another set of observers on every visit to the page.
        guard !started else { return }
        started = true
        for dir in Self.folders {
            let fd = open(dir.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
            s.setEventHandler { [weak self] in Task { @MainActor in self?.reload() } }
            s.setCancelHandler { close(fd) }
            s.resume()
            sources.append(s)
        }
        let q = NSMetadataQuery()
        q.predicate = NSPredicate(format: "kMDItemWhereFroms LIKE '*' AND kMDItemDateAdded >= %@", Date().addingTimeInterval(-30 * 86_400) as NSDate)
        q.searchScopes = [NSMetadataQueryUserHomeScope]
        for n in [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate] {
            NotificationCenter.default.addObserver(forName: n, object: q, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let q = self.query else { return }
                    q.disableUpdates()
                    self.spotlight = (0..<q.resultCount).compactMap { (q.result(at: $0) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String }
                        .map { URL(fileURLWithPath: $0) }
                    q.enableUpdates()
                    self.reload()
                }
            }
        }
        q.start()
        query = q
    }

    func reload() {
        let found = spotlight
        Task.detached(priority: .utility) {
            let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .creationDateKey, .fileSizeKey, .isDirectoryKey, .isPackageKey]
            var seen = Set<String>()
            let urls = (Self.folders.flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? [] } + found)
                .filter { FileManager.default.fileExists(atPath: $0.path) && seen.insert($0.standardizedFileURL.path).inserted }
            let list = urls.compactMap { u -> DownloadItem? in
                guard let v = try? u.resourceValues(forKeys: Set(keys)) else { return nil }
                // The later of "added to folder" and "created": a browser's rename at the end can keep an older date.
                return DownloadItem(url: u, added: max(v.addedToDirectoryDate ?? .distantPast, v.creationDate ?? .distantPast), bytes: Int64(v.fileSize ?? 0),
                                    isFolder: v.isDirectory == true && v.isPackage != true)
            }
            .sorted { $0.added > $1.added }
            .prefix(100)
            await MainActor.run { if Array(list) != self.items { self.items = Array(list) } }
        }
    }

    func icon(_ u: URL) -> NSImage {
        if let i = icons[u.path] { return i }
        let i = NSWorkspace.shared.icon(forFile: u.path)
        icons[u.path] = i
        return i
    }

    func trash(_ item: DownloadItem) {
        let a = NSAlert()
        a.messageText = "Move “\(item.name)” to the Trash?"
        a.informativeText = "You can put it back from the Trash."
        a.addButton(withTitle: "Move to Trash"); a.addButton(withTitle: "Cancel")
        AppModel.shared.keepPanelOpen = true
        defer { AppModel.shared.keepPanelOpen = false }
        guard a.runModal() == .alertFirstButtonReturn else { return }
        do { try FileManager.default.trashItem(at: item.url, resultingItemURL: nil) }
        catch { AppModel.shared.errorMessage = "Could not move it to the Trash: \(error.localizedDescription)" }
        reload()
    }
}

struct DownloadsView: View {
    @ObservedObject private var m = DownloadsModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Search downloads", text: $m.search).textFieldStyle(.plain)
                }
                .padding(.horizontal, 8).frame(height: 28)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                Button { NSWorkspace.shared.open(DownloadsModel.folder) } label: { Label("Open Folder", systemImage: "folder") }
            }
            Text("Drag a file out to put it anywhere: Resolve, a folder, an email.").font(.caption).foregroundStyle(.secondary)
            List(m.shown) { item in row(item) }
            .listStyle(.plain)
            .overlay { if m.shown.isEmpty { Text(m.search.isEmpty ? "No downloads" : "Nothing matches").foregroundStyle(.secondary) } }
        }
        .frame(minHeight: 360)
        .onAppear { m.start() }
    }

    func subtitle(_ item: DownloadItem) -> String {
        if item.partial { return "Downloading…" }
        let when = item.added.formatted(.relative(presentation: .named))
        return item.isFolder ? when : "\(when), \(item.bytes.bytesText)"
    }

    func row(_ item: DownloadItem) -> some View {
            HStack(spacing: 10) {
                Image(nsImage: m.icon(item.url)).resizable().frame(width: 28, height: 28).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).lineLimit(1)
                    Text(subtitle(item))
                        .font(.caption).foregroundStyle(item.partial ? Theme.attention : .secondary)
                }
                Spacer()
                if !item.isFolder && !item.partial {
                    previewButton(item)
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
            // The file itself is dragged, so whatever you drop it on gets the real file.
            .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
            .onTapGesture(count: 2) { if item.isFolder { NSWorkspace.shared.open(item.url) } else { PreviewController.shared.show(item.url) } }
            .contextMenu {
                Button("Preview") { PreviewController.shared.show(item.url) }.disabled(item.isFolder)
                Button("Open") { NSWorkspace.shared.open(item.url) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                Button("Add to Shelf") { ScratchpadStore.shared.addShelf(urls: [item.url]) }
                if item.url.pathExtension.lowercased() == "drp" || item.isFolder || MediaCategory.of(item.url) == .video {
                    Button("Use in Editor Workflow") { AppModel.shared.handleDropped([item.url]) }
                }
                Divider()
                Button("Move to Trash…", role: .destructive) { m.trash(item) }
            }
            .help("Drag it anywhere. Double-click to preview or play.")
            .accessibilityElement(children: .combine)
            .accessibilityLabel(item.name)
    }

    func previewButton(_ item: DownloadItem) -> some View {
        let kind = MediaCategory.of(item.url)
        let playable = kind == .video || kind == .audio
        return Button { PreviewController.shared.show(item.url) } label: {
            Image(systemName: playable ? "play.circle.fill" : "eye").font(.title3)
        }
        .buttonStyle(.plain).foregroundStyle(Theme.accent)
        .help(playable ? "Play" : "Preview").accessibilityLabel("Preview \(item.name)")
    }
}


/// Preview and play right here: Quick Look shows pictures, PDFs and documents, and plays video and audio.
@MainActor
final class PreviewController {
    static let shared = PreviewController()
    private var window: NSWindow?
    private var view: QLPreviewView?

    func show(_ url: URL) {
        if window == nil {
            let v = QLPreviewView(frame: NSRect(x: 0, y: 0, width: 760, height: 520), style: .normal)!
            v.autostarts = true          // videos start playing as soon as they open
            v.shouldCloseWithWindow = false
            let w = NSWindow(contentRect: v.frame, styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.contentView = v
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.setFrameAutosaveName("EWPreviewWindow")
            w.center()
            window = w; view = v
        }
        view?.previewItem = url as NSURL
        window?.title = url.lastPathComponent
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
