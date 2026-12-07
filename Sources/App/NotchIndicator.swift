import SwiftUI
import AppKit
import Combine

/// A black panel that hangs from the notch, in the shape of the notch itself.
/// It opens when a drive is plugged in (its name and free space), while an AI is working (a running
/// timer) and for a few seconds after one finishes. Screens without a notch get the same panel under
/// the menu bar. It never takes clicks: the menu bar panel is where things are done.
@MainActor
final class NotchIndicator {
    static let shared = NotchIndicator()
    private var window: NSPanel?
    private var bag: Set<AnyCancellable> = []
    private let state = NotchState()
    private var hideWork: DispatchWorkItem?

    func start() {
        let ai = AIUsageModel.shared
        ai.$working.combineLatest(ai.$finished.map { $0?.at })
            .receive(on: RunLoop.main)
            .sink { [weak self] working, finishedAt in self?.update(working: working, finishedAt: finishedAt) }
            .store(in: &bag)
        // A drive going in is the app's whole reason to exist: say so where the eye already is.
        AppModel.shared.$lastMountedVolume
            .compactMap { $0 }
            .receive(on: RunLoop.main)
            .sink { [weak self] v in self?.driveArrived(v) }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.place() }
            .store(in: &bag)
    }

    private func driveArrived(_ v: VolumeIdentity) {
        state.mode = .drive(name: v.name, free: v.available, card: AppModel.shared.cardBrands[v.mountPath])
        show()
        hide(after: 8)
    }

    private func update(working: [WorkingRun], finishedAt: Date?) {
        if let run = working.min(by: { $0.started < $1.started }) {
            hideWork?.cancel()
            state.mode = .working(tool: run.tool, since: run.started)
            show()
        } else if let f = AIUsageModel.shared.finished, let at = finishedAt, Date().timeIntervalSince(at) < 2 {
            state.mode = .finished(tool: f.tool, duration: f.duration)
            show()
            hide(after: 6)
        } else if case .working = state.mode {
            close()
        }
    }

    private func hide(after seconds: Double) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, AIUsageModel.shared.working.isEmpty else { return }
            self.close()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func show() {
        if window == nil {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .statusBar + 1
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            p.contentView = NSHostingView(rootView: NotchPanel(state: state))
            window = p
        }
        place()
        window?.orderFrontRegardless()
    }

    private func close() { state.mode = .idle; window?.orderOut(nil) }

    /// As wide as the notch plus a shoulder each side, and deep enough to hang below the menu bar.
    private func place() {
        guard let w = window, let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        let shoulder: CGFloat = 150, drop: CGFloat = 58
        let f = screen.frame
        if screen.safeAreaInsets.top > 0, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            let notchMinX = f.minX + l.width, notchWidth = f.width - l.width - r.width
            let top = screen.safeAreaInsets.top
            state.notchWidth = notchWidth
            state.topRow = top
            w.setFrame(NSRect(x: notchMinX - shoulder, y: f.maxY - top - drop,
                              width: notchWidth + shoulder * 2, height: top + drop), display: true)
        } else {
            state.notchWidth = 0
            state.topRow = 0
            let width: CGFloat = 420
            w.setFrame(NSRect(x: f.midX - width / 2, y: f.maxY - NSStatusBar.system.thickness - drop - 6,
                              width: width, height: drop), display: true)
        }
    }
}

@MainActor
final class NotchState: ObservableObject {
    enum Mode: Equatable {
        case idle
        case working(tool: String, since: Date)
        case finished(tool: String, duration: TimeInterval)
        case drive(name: String, free: Int64, card: String?)
    }
    @Published var mode: Mode = .idle
    /// Width of the screen's notch, so the top row can part around it.
    @Published var notchWidth: CGFloat = 0
    /// Height of the menu bar row; 0 on a screen with no notch.
    @Published var topRow: CGFloat = 0
}

struct NotchPanel: View {
    @ObservedObject var state: NotchState
    static let claude = Color(red: 0.85, green: 0.47, blue: 0.34)

    var body: some View {
        VStack(spacing: 0) {
            if state.topRow > 0 {
                // Beside the notch: the mark on the left, the running figure on the right.
                HStack(spacing: 0) {
                    icon.frame(maxWidth: .infinity)
                    Spacer(minLength: state.notchWidth)
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in trailing(ctx.date) }
                        .frame(maxWidth: .infinity)
                }
                .frame(height: state.topRow)
            }
            HStack(spacing: 10) {
                if state.topRow == 0 { icon }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                    if let sub = subtitle {
                        Text(sub).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if state.topRow == 0 {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in trailing(ctx.date) }
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .background(Color.black, in: UnevenRoundedRectangle(bottomLeadingRadius: 20, bottomTrailingRadius: 20))
        .accessibilityElement(children: .combine)
        .accessibilityLabel([title, subtitle].compactMap { $0 }.joined(separator: ", "))
    }

    @ViewBuilder var icon: some View {
        switch state.mode {
        case .working(let tool, _):
            Image(systemName: tool == "Claude" ? "asterisk" : "chevron.left.forwardslash.chevron.right")
                .font(.system(size: 15, weight: .bold)).foregroundStyle(Self.claude)
        case .finished:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.verified)
        case .drive(_, _, let card):
            Image(systemName: card != nil ? "sdcard.fill" : "externaldrive.fill")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
        case .idle: EmptyView()
        }
    }

    var title: String {
        switch state.mode {
        case .working(let tool, _): return "\(tool) is working"
        case .finished(let tool, _): return "\(tool) finished"
        case .drive(let name, _, _): return name
        case .idle: return ""
        }
    }

    var subtitle: String? {
        switch state.mode {
        case .working: return nil
        case .finished(_, let d): return "Took \(Self.short(d))"
        case .drive(_, let free, let card):
            let space = free > 0 ? "\(free.bytesText) free" : "connected"
            return card.map { "\($0) card, \(space)" } ?? space
        case .idle: return nil
        }
    }

    @ViewBuilder func trailing(_ now: Date) -> some View {
        switch state.mode {
        case .working(_, let since):
            Text(Self.clock(now.timeIntervalSince(since)))
                .font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(Self.claude)
        case .finished(_, let d):
            Text(Self.short(d)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.verified).fixedSize()
        case .drive:
            Image(systemName: "arrow.down.circle.fill").font(.system(size: 15)).foregroundStyle(.white.opacity(0.8))
        case .idle: EmptyView()
        }
    }

    static func clock(_ t: TimeInterval) -> String {
        let s = Int(t)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
    static func short(_ t: TimeInterval) -> String {
        let s = Int(t)
        return s >= 3600 ? "\(s / 3600)h \((s % 3600) / 60)m" : (s >= 60 ? "\(s / 60)m" : "\(s)s")
    }
}
