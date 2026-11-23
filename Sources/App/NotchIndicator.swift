import SwiftUI
import AppKit
import Combine

/// While Claude or another AI is working: a black pill around the notch with its mark on the left and a running
/// timer on the right (orange). When it finishes it turns green, "Finished in 12m", for a few seconds, then hides.
/// Screens without a notch get the same pill centred under the menu bar. It never takes clicks.
@MainActor
final class NotchIndicator {
    static let shared = NotchIndicator()
    private var window: NSPanel?
    private var bag: Set<AnyCancellable> = []
    private let state = NotchState()

    func start() {
        let ai = AIUsageModel.shared
        ai.$working.combineLatest(ai.$finished.map { $0?.at })
            .receive(on: RunLoop.main)
            .sink { [weak self] working, finishedAt in self?.update(working: working, finishedAt: finishedAt) }
            .store(in: &bag)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.place() }
            .store(in: &bag)
    }

    private func update(working: [WorkingRun], finishedAt: Date?) {
        if let run = working.min(by: { $0.started < $1.started }) {
            state.mode = .working(tool: run.tool, since: run.started)
            show()
        } else if let f = AIUsageModel.shared.finished, let at = finishedAt, Date().timeIntervalSince(at) < 2 {
            state.mode = .finished(tool: f.tool, duration: f.duration)
            show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                guard let self, case .finished = self.state.mode, AIUsageModel.shared.working.isEmpty else { return }
                self.hide()
            }
        } else if case .working = state.mode {
            hide()
        }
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
            p.contentView = NSHostingView(rootView: NotchPill(state: state))
            window = p
        }
        place()
        window?.orderFrontRegardless()
    }

    private func hide() { state.mode = .idle; window?.orderOut(nil) }

    /// Around the notch: the notch's width plus room for the mark on its left and the time on its right.
    private func place() {
        guard let w = window, let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        let side: CGFloat = 78
        let f = screen.frame
        if screen.safeAreaInsets.top > 0, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            let notchMinX = f.minX + l.width, notchWidth = f.width - l.width - r.width
            let h = screen.safeAreaInsets.top
            state.notchWidth = notchWidth
            w.setFrame(NSRect(x: notchMinX - side, y: f.maxY - h, width: notchWidth + side * 2, height: h), display: true)
        } else {
            state.notchWidth = 0
            let h: CGFloat = 30
            w.setFrame(NSRect(x: f.midX - 90, y: f.maxY - (NSStatusBar.system.thickness) - h - 4, width: 180, height: h), display: true)
        }
    }
}

@MainActor
final class NotchState: ObservableObject {
    enum Mode: Equatable { case idle, working(tool: String, since: Date), finished(tool: String, duration: TimeInterval) }
    @Published var mode: Mode = .idle
    @Published var notchWidth: CGFloat = 0
}

struct NotchPill: View {
    @ObservedObject var state: NotchState
    static let claude = Color(red: 0.85, green: 0.47, blue: 0.34)

    var body: some View {
        HStack(spacing: 0) {
            mark.frame(width: 70)
            Spacer(minLength: state.notchWidth)
            TimelineView(.periodic(from: .now, by: 1)) { ctx in label(ctx.date) }
                .frame(minWidth: 70, alignment: .center)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black, in: UnevenRoundedRectangle(bottomLeadingRadius: 14, bottomTrailingRadius: 14))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder var mark: some View {
        switch state.mode {
        case .working(let tool, _): toolMark(tool)
        case .finished: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.verified).font(.system(size: 15, weight: .semibold))
        case .idle: EmptyView()
        }
    }

    @ViewBuilder func toolMark(_ tool: String) -> some View {
        if tool == "Claude" { Image(systemName: "asterisk").font(.system(size: 15, weight: .bold)).foregroundStyle(Self.claude) }
        else { Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: 13, weight: .bold)).foregroundStyle(Self.claude) }
    }

    @ViewBuilder func label(_ now: Date) -> some View {
        switch state.mode {
        case .working(_, let since):
            Text(Self.clock(now.timeIntervalSince(since))).font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(Self.claude)
        case .finished(_, let d):
            Text("Finished in \(Self.short(d))").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.verified).lineLimit(1).fixedSize()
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
