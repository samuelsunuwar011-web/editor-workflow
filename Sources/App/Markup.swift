import SwiftUI
import AppKit

/// Mark up a shelf picture: draw, highlight and type on it. Saving writes a new "(marked)" PNG next to the original
/// and puts it on the shelf; the original file is never changed.

struct MarkStroke: Identifiable {
    let id = UUID()
    var points: [CGPoint]          // 0...1 of the picture, so it scales with the window
    var color: Color
    var width: CGFloat             // fraction of the picture's width
    var highlighter: Bool
    var kind: MarkTool = .pen

    /// Polylines to draw, in 0...1 picture space: a free stroke as drawn, a rectangle or an arrow from first to last point.
    var lines: [[CGPoint]] {
        guard let a = points.first, let b = points.last else { return [] }
        switch kind {
        case .rect:
            return [[a, CGPoint(x: b.x, y: a.y), b, CGPoint(x: a.x, y: b.y), a]]
        case .arrow:
            let dx = b.x - a.x, dy = b.y - a.y, len = max(hypot(dx, dy), 0.0001)
            let head = min(0.04, len * 0.35), ux = dx / len, uy = dy / len
            let l = CGPoint(x: b.x - head * (ux * 0.87 - uy * 0.5), y: b.y - head * (uy * 0.87 + ux * 0.5))
            let r = CGPoint(x: b.x - head * (ux * 0.87 + uy * 0.5), y: b.y - head * (uy * 0.87 - ux * 0.5))
            return [[a, b], [l, b, r]]
        default:
            return [points]
        }
    }
}

struct MarkText: Identifiable {
    let id = UUID()
    var at: CGPoint                // 0...1 of the picture
    var text: String
    var color: Color
    var size: CGFloat              // fraction of the picture's width
}

enum MarkTool { case pen, highlighter, rect, arrow, text }

@MainActor
final class MarkupController {
    static let shared = MarkupController()
    private var window: NSWindow?

    func edit(_ url: URL) {
        guard let image = NSImage(contentsOf: url) else { AppModel.shared.errorMessage = "That picture could not be opened."; return }
        window?.close()
        let host = NSHostingController(rootView: MarkupView(url: url, image: image) { [weak self] in self?.window?.close() })
        host.sizingOptions = []
        let w = NSWindow(contentViewController: host)
        w.title = "Mark Up: \(url.lastPathComponent)"
        w.styleMask = [.titled, .closable, .resizable, .miniaturizable]
        w.setContentSize(NSSize(width: 860, height: 640))
        w.minSize = NSSize(width: 560, height: 420)
        w.isReleasedWhenClosed = false
        w.level = .floating
        w.center()
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}

struct MarkupView: View {
    let url: URL
    let image: NSImage
    let close: () -> Void
    @Local private var strokes: [MarkStroke] = []
    @Local private var texts: [MarkText] = []
    @Local private var current: MarkStroke?
    @Local private var tool: MarkTool = .pen
    @Local private var color: Color = .red
    @Local private var thickness: CGFloat = 0.006
    @Local private var typing: CGPoint?
    @Local private var typed = ""
    /// Undo order across strokes and texts.
    @Local private var history: [UUID] = []

    static let colors: [Color] = [.red, .yellow, .green, .blue, .white, .black]

    var body: some View {
        VStack(spacing: 0) {
            toolbar.padding(10)
            Divider()
            GeometryReader { geo in
                let box = fit(image.size, in: geo.size)
                ZStack(alignment: .topLeading) {
                    Image(nsImage: image).resizable().frame(width: box.width, height: box.height)
                    Canvas { ctx, size in draw(into: &ctx, size: size) }
                        .frame(width: box.width, height: box.height)
                        .contentShape(Rectangle())
                        .gesture(drawGesture(box))
                        .onTapGesture { p in if tool == .text { typing = CGPoint(x: p.x / box.width, y: p.y / box.height); typed = "" } }
                    if let t = typing {
                        TextField("Type, then press Return", text: Binding(get: { typed }, set: { typed = $0 }))
                            .textFieldStyle(.roundedBorder).frame(width: 220)
                            .offset(x: t.x * box.width, y: t.y * box.height - 12)
                            .onSubmit(commitText)
                            .onExitCommand { typing = nil }
                    }
                }
                .frame(width: box.width, height: box.height)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
            .background(Color.black.opacity(0.85))
        }
    }

    var toolbar: some View {
        HStack(spacing: 12) {
            Picker("Tool", selection: Binding(get: { tool }, set: { tool = $0; typing = nil })) {
                Label("Pen", systemImage: "pencil.tip").tag(MarkTool.pen)
                Label("Highlight", systemImage: "highlighter").tag(MarkTool.highlighter)
                Label("Box", systemImage: "rectangle").tag(MarkTool.rect)
                Label("Arrow", systemImage: "arrow.up.right").tag(MarkTool.arrow)
                Label("Text", systemImage: "textformat").tag(MarkTool.text)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 380)
            HStack(spacing: 6) {
                ForEach(Array(Self.colors.enumerated()), id: \.offset) { _, c in
                    Button { color = c } label: {
                        Circle().fill(c).frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(Color.primary.opacity(color == c ? 0.9 : 0.25), lineWidth: color == c ? 2 : 1))
                    }.buttonStyle(.plain).accessibilityLabel("Color")
                }
            }
            Slider(value: $thickness, in: 0.002...0.02).frame(width: 90).help("Thickness")
            Spacer()
            Button { undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }.disabled(history.isEmpty).keyboardShortcut("z")
            Button("Clear") { strokes = []; texts = []; history = [] }.disabled(history.isEmpty)
            Button("Cancel", action: close).keyboardShortcut(.cancelAction)
            Button("Save Copy") { save() }.buttonStyle(.borderedProminent).tint(Theme.accent).disabled(history.isEmpty)
                .help("Saves a new picture next to the original and adds it to the Shelf")
        }
    }

    func fit(_ s: NSSize, in box: CGSize) -> CGSize {
        guard s.width > 0, s.height > 0 else { return box }
        let k = min(box.width / s.width, box.height / s.height)
        return CGSize(width: s.width * k, height: s.height * k)
    }

    func drawGesture(_ box: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0).onChanged { g in
            guard tool != .text else { return }
            let p = CGPoint(x: g.location.x / box.width, y: g.location.y / box.height)
            if current == nil { current = MarkStroke(points: [p], color: color, width: tool == .highlighter ? thickness * 3 : thickness, highlighter: tool == .highlighter, kind: tool) }
            else if tool == .rect || tool == .arrow { current?.points = [current!.points[0], p] }    // shapes: start and end only
            else { current?.points.append(p) }
        }.onEnded { _ in
            if let c = current { strokes.append(c); history.append(c.id) }
            current = nil
        }
    }

    func draw(into ctx: inout GraphicsContext, size: CGSize) {
        for s in strokes + (current.map { [$0] } ?? []) {
            var path = Path()
            for line in s.lines { path.addLines(line.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }) }
            ctx.stroke(path, with: .color(s.color.opacity(s.highlighter ? 0.4 : 1)),
                       style: StrokeStyle(lineWidth: s.width * size.width, lineCap: .round, lineJoin: .round))
        }
        for t in texts {
            ctx.draw(Text(t.text).font(.system(size: t.size * size.width, weight: .semibold)).foregroundColor(t.color),
                     at: CGPoint(x: t.at.x * size.width, y: t.at.y * size.height), anchor: .leading)
        }
    }

    func commitText() {
        if let at = typing, !typed.trimmingCharacters(in: .whitespaces).isEmpty {
            let t = MarkText(at: at, text: typed, color: color, size: max(0.02, thickness * 5))
            texts.append(t); history.append(t.id)
        }
        typing = nil; typed = ""
    }

    func undo() {
        guard let last = history.popLast() else { return }
        strokes.removeAll { $0.id == last }; texts.removeAll { $0.id == last }
    }

    /// Draws everything at the picture's full pixel size and writes "<name> (marked).png" beside the original.
    func save() {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: cg.width, pixelsHigh: cg.height, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let g = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = g
        let c = g.cgContext
        c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        c.translateBy(x: 0, y: h); c.scaleBy(x: 1, y: -1)        // drawing coordinates: top-left origin, like the canvas
        for s in strokes where s.points.count > 0 {
            c.setStrokeColor(NSColor(s.color).withAlphaComponent(s.highlighter ? 0.4 : 1).cgColor)
            c.setLineWidth(s.width * w); c.setLineCap(.round); c.setLineJoin(.round)
            for line in s.lines { c.addLines(between: line.map { CGPoint(x: $0.x * w, y: $0.y * h) }) }
            if s.points.count == 1 { c.move(to: CGPoint(x: s.points[0].x * w, y: s.points[0].y * h)); c.addLine(to: CGPoint(x: s.points[0].x * w + 0.1, y: s.points[0].y * h)) }
            c.strokePath()
        }
        for t in texts {
            let font = NSFont.systemFont(ofSize: t.size * w, weight: .semibold)
            let str = NSAttributedString(string: t.text, attributes: [.font: font, .foregroundColor: NSColor(t.color)])
            c.saveGState()
            c.translateBy(x: t.at.x * w, y: t.at.y * h + font.capHeight / 2); c.scaleBy(x: 1, y: -1)
            str.draw(at: .zero)
            c.restoreGState()
        }
        NSGraphicsContext.restoreGraphicsState()
        let base = url.deletingPathExtension().lastPathComponent + " (marked)"
        var out = url.deletingLastPathComponent().appendingPathComponent(base + ".png")
        var n = 2
        while FileManager.default.fileExists(atPath: out.path) { out = url.deletingLastPathComponent().appendingPathComponent("\(base) \(n).png"); n += 1 }
        do {
            guard let png = rep.representation(using: .png, properties: [:]) else { return }
            try png.write(to: out)
            ScratchpadStore.shared.addShelf(urls: [out])
            close()
        } catch {
            AppModel.shared.errorMessage = "Could not save the marked picture: \(error.localizedDescription)"
        }
    }
}
