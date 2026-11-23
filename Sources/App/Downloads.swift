import SwiftUI
import AppKit
import UniformTypeIdentifiers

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
    private var source: DispatchSourceFileSystemObject?
    private var fd: Int32 = -1
    private var icons: [String: NSImage] = [:]

    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")

    var shown: [DownloadItem] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    /// Watches the folder itself: a new or finished download changes it, and the list reloads right away.
    func start() {
        reload()
        guard source == nil else { return }
        fd = open(Self.folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        s.setEventHandler { [weak self] in Task { @MainActor in self?.reload() } }
        s.setCancelHandler { [fd] in close(fd) }
        s.resume()
        source = s
    }

    func reload() {
        Task.detached(priority: .utility) {
            let keys: [URLResourceKey] = [.addedToDirectoryDateKey, .creationDateKey, .fileSizeKey, .isDirectoryKey, .isPackageKey]
            let urls = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
            let list = urls.compactMap { u -> DownloadItem? in
                guard let v = try? u.resourceValues(forKeys: Set(keys)) else { return nil }
                return DownloadItem(url: u, added: v.addedToDirectoryDate ?? v.creationDate ?? .distantPast, bytes: Int64(v.fileSize ?? 0),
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
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                Button { NSWorkspace.shared.open(DownloadsModel.folder) } label: { Label("Open Folder", systemImage: "folder") }
            }
            Text("Drag a file out to put it anywhere: Resolve, a folder, an email.").font(.caption).foregroundStyle(.secondary)
            List(m.shown) { item in
                HStack(spacing: 10) {
                    Image(nsImage: m.icon(item.url)).resizable().frame(width: 28, height: 28).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.name).lineLimit(1)
                        Text(item.partial ? "Downloading…" : "\(item.added.formatted(.relative(presentation: .named)))\(item.isFolder ? "" : ", \(item.bytes.bytesText)")")
                            .font(.caption).foregroundStyle(item.partial ? Theme.attention : .secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
                // The file itself is dragged, so whatever you drop it on gets the real file.
                .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
                .onTapGesture(count: 2) { NSWorkspace.shared.open(item.url) }
                .contextMenu {
                    Button("Open") { NSWorkspace.shared.open(item.url) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                    Button("Add to Shelf") { ScratchpadStore.shared.addShelf(urls: [item.url]) }
                    if item.url.pathExtension.lowercased() == "drp" || item.isFolder || MediaCategory.of(item.url) == .video {
                        Button("Use in Editor Workflow") { AppModel.shared.handleDropped([item.url]) }
                    }
                    Divider()
                    Button("Move to Trash…", role: .destructive) { m.trash(item) }
                }
                .help("Drag it anywhere. Double-click to open.")
                .accessibilityElement(children: .combine)
                .accessibilityLabel(item.name)
            }
            .listStyle(.plain)
            .overlay { if m.shown.isEmpty { Text(m.search.isEmpty ? "No downloads" : "Nothing matches").foregroundStyle(.secondary) } }
        }
        .frame(minHeight: 360)
        .onAppear { m.start() }
    }
}
