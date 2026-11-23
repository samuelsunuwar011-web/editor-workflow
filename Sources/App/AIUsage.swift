import SwiftUI
import AppKit
import SQLite3

/// AI Usage: what Claude Code and OpenCode did, read from their own local logs only (nothing is sent anywhere).
/// - Claude Code: ~/.claude/projects/*/*.jsonl, one line per reply with message.usage, model, cwd, timestamp.
/// - OpenCode: ~/.local/share/opencode/opencode.db, table `message` (JSON with tokens, modelID, path.cwd).
/// Shows tokens, not money: prices and plan limits are not in these logs, so they are not guessed.
/// "Working now" watches the logs being written; when one goes quiet for a minute, it says the run finished.

struct UsageDay: Hashable { let y: Int, m: Int, d: Int }

struct UsageSummary {
    var todayTokens: Int64 = 0
    var todayCached: Int64 = 0
    var hours = [Int64](repeating: 0, count: 24)
    var models: [(String, Int64)] = []
    var projects: [(String, Int64)] = []
    var days: [UsageDay: Int64] = [:]           // last 13 weeks
    var tools: [(String, Int64)] = []           // "Claude", "OpenCode" today
}

struct WorkingRun: Identifiable, Equatable {
    let id: String              // log path or OpenCode session
    let tool: String
    let project: String
    var started: Date
    var lastWrite: Date
}

@MainActor
final class AIUsageModel: ObservableObject {
    static let shared = AIUsageModel()
    @Published private(set) var summary = UsageSummary()
    @Published private(set) var working: [WorkingRun] = []
    /// The run that just ended, for the green "Finished in …" moment at the notch.
    @Published private(set) var finished: (tool: String, duration: TimeInterval, at: Date)?
    @Published private(set) var loading = false
    private var pollTimer: Timer?
    private var scanTimer: Timer?
    /// Activity per log: when it started being written and when it was last written.
    private var runs: [String: WorkingRun] = [:]

    /// Runs all the time (cheap: file dates only every 5 s), so "finished" can be announced even with the panel closed.
    func startWatching() {
        guard pollTimer == nil else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in Task { @MainActor in self?.poll() } }
        poll()
    }

    /// Token totals: on demand and every minute while the page is open.
    func startScanning() { scan(); scanTimer?.invalidate(); scanTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in Task { @MainActor in self?.scan() } } }
    func stopScanning() { scanTimer?.invalidate(); scanTimer = nil }

    nonisolated static let claudeDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
    nonisolated static let openCodeDB = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/opencode/opencode.db")

    // MARK: Working now

    private func poll() {
        let now = Date()
        var writes: [(id: String, tool: String, project: String, date: Date)] = []
        let fm = FileManager.default
        for dir in (try? fm.contentsOfDirectory(at: Self.claudeDir, includingPropertiesForKeys: nil)) ?? [] {
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where f.pathExtension == "jsonl" {
                if let d = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, now.timeIntervalSince(d) < 600 {
                    writes.append((f.path, "Claude", Self.projectName(fromClaudeDir: dir.lastPathComponent), d))
                }
            }
        }
        for s in Self.openCodeRecent(since: now.addingTimeInterval(-600)) { writes.append((s.id, "OpenCode", s.project, s.updated)) }

        for w in writes {
            if var r = runs[w.id] {
                // Quiet for 2+ minutes, then writing again: a new run.
                if w.date.timeIntervalSince(r.lastWrite) > 120 { r.started = w.date }
                r.lastWrite = max(r.lastWrite, w.date)
                runs[w.id] = r
            } else if now.timeIntervalSince(w.date) < 30 {
                runs[w.id] = WorkingRun(id: w.id, tool: w.tool, project: w.project, started: w.date, lastWrite: w.date)
            }
        }
        // Silent for a minute: finished. Announce runs longer than a minute (short replies would be noise).
        for (id, r) in runs where now.timeIntervalSince(r.lastWrite) > 60 {
            runs.removeValue(forKey: id)
            let minutes = Int(r.lastWrite.timeIntervalSince(r.started) / 60)
            finished = (r.tool, r.lastWrite.timeIntervalSince(r.started), now)
            if minutes >= 1 {
                AppModel.shared.postNotification(id: "ai-\(id)-\(Int(r.lastWrite.timeIntervalSince1970))", title: "\(r.tool) finished",
                                                 body: "\(r.project): worked for \(minutes) min.", category: nil)
            }
        }
        let list = runs.values.sorted { $0.started < $1.started }
        if list != working { working = list }
    }

    /// "-Users-me-Desktop-my-app" → "my-app" (Claude Code names project folders after the path).
    nonisolated static func projectName(fromClaudeDir name: String) -> String {
        let home = "-" + NSHomeDirectory().dropFirst().replacingOccurrences(of: "/", with: "-")
        let rest = name.hasPrefix(home) ? String(name.dropFirst(home.count)) : name
        return rest.split(separator: "-").last.map(String.init) ?? name
    }

    // MARK: Totals

    private func scan() {
        guard !loading else { return }
        loading = true
        Task.detached(priority: .utility) {
            let s = Self.summarize()
            await MainActor.run { self.summary = s; self.loading = false }
        }
    }

    nonisolated static func summarize() -> UsageSummary {
        let cal = Calendar.current
        let now = Date()
        let today = cal.startOfDay(for: now)
        let since = cal.date(byAdding: .day, value: -91, to: today)!
        var s = UsageSummary()
        var models: [String: Int64] = [:], projects: [String: Int64] = [:], tools: [String: Int64] = [:]
        func add(_ tool: String, _ date: Date, _ total: Int64, _ cached: Int64, _ model: String, _ project: String) {
            guard date >= since else { return }
            let c = cal.dateComponents([.year, .month, .day, .hour], from: date)
            s.days[UsageDay(y: c.year!, m: c.month!, d: c.day!), default: 0] += total
            guard date >= today else { return }
            s.todayTokens += total; s.todayCached += cached
            s.hours[c.hour!] += total
            models[model, default: 0] += total
            projects[project, default: 0] += total
            tools[tool, default: 0] += total
        }

        // Claude Code: one reply can appear on several lines while streaming; count each message id once.
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fm = FileManager.default
        for dir in (try? fm.contentsOfDirectory(at: claudeDir, includingPropertiesForKeys: nil)) ?? [] {
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] where f.pathExtension == "jsonl" {
                guard let mod = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, mod >= since,
                      let data = try? Data(contentsOf: f, options: .mappedIfSafe) else { continue }
                var seen = Set<String>()
                for line in data.split(separator: UInt8(ascii: "\n")) where line.count > 40 {
                    guard line.range(of: Data("\"usage\"".utf8)) != nil,
                          let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                          let msg = o["message"] as? [String: Any], let u = msg["usage"] as? [String: Any],
                          let ts = o["timestamp"] as? String, let date = iso.date(from: ts) else { continue }
                    let key = (msg["id"] as? String ?? "") + (o["requestId"] as? String ?? "")
                    guard seen.insert(key).inserted else { continue }
                    func n(_ k: String) -> Int64 { (u[k] as? NSNumber)?.int64Value ?? 0 }
                    let cached = n("cache_read_input_tokens")
                    let total = n("input_tokens") + n("output_tokens") + n("cache_creation_input_tokens") + cached
                    let project = (o["cwd"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? projectName(fromClaudeDir: dir.lastPathComponent)
                    add("Claude", date, total, cached, msg["model"] as? String ?? "unknown", project)
                }
            }
        }

        // OpenCode: its own SQLite database, opened read-only.
        for row in openCodeMessages(since: since) {
            add("OpenCode", row.date, row.total, row.cached, row.model, row.project)
        }

        s.models = models.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
        s.projects = projects.sorted { $0.value > $1.value }.prefix(6).map { ($0.key, $0.value) }
        s.tools = tools.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
        return s
    }

    struct OCRow { let date: Date; let total: Int64; let cached: Int64; let model: String; let project: String }

    nonisolated static func openCodeMessages(since: Date) -> [OCRow] {
        var out: [OCRow] = []
        query("SELECT time_created, data FROM message WHERE time_created >= ?", Int64(since.timeIntervalSince1970 * 1000)) { stmt in
            guard let c = sqlite3_column_text(stmt, 1),
                  let o = try? JSONSerialization.jsonObject(with: Data(String(cString: c).utf8)) as? [String: Any],
                  let t = o["tokens"] as? [String: Any] else { return }
            func n(_ v: Any?) -> Int64 { (v as? NSNumber)?.int64Value ?? 0 }
            let cache = t["cache"] as? [String: Any] ?? [:]
            let cached = n(cache["read"])
            let total = n(t["input"]) + n(t["output"]) + n(t["reasoning"]) + n(cache["write"]) + cached
            guard total > 0 else { return }
            let date = Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 0)) / 1000)
            let cwd = (o["path"] as? [String: Any])?["cwd"] as? String
            out.append(OCRow(date: date, total: total, cached: cached, model: o["modelID"] as? String ?? "unknown",
                             project: cwd.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "OpenCode"))
        }
        return out
    }

    nonisolated static func openCodeRecent(since: Date) -> [(id: String, project: String, updated: Date)] {
        var out: [(String, String, Date)] = []
        query("SELECT session_id, MAX(time_updated), data FROM message WHERE time_updated >= ? GROUP BY session_id", Int64(since.timeIntervalSince1970 * 1000)) { stmt in
            guard let sid = sqlite3_column_text(stmt, 0) else { return }
            var project = "OpenCode"
            if let c = sqlite3_column_text(stmt, 2),
               let o = try? JSONSerialization.jsonObject(with: Data(String(cString: c).utf8)) as? [String: Any],
               let cwd = (o["path"] as? [String: Any])?["cwd"] as? String { project = URL(fileURLWithPath: cwd).lastPathComponent }
            out.append(("opencode-" + String(cString: sid), project, Date(timeIntervalSince1970: Double(sqlite3_column_int64(stmt, 1)) / 1000)))
        }
        return out.map { (id: $0.0, project: $0.1, updated: $0.2) }
    }

    /// Read-only, never locks out OpenCode (it keeps writing while we read).
    nonisolated private static func query(_ sql: String, _ arg: Int64, row: (OpaquePointer) -> Void) {
        guard FileManager.default.fileExists(atPath: openCodeDB.path) else { return }
        var db: OpaquePointer?
        guard sqlite3_open_v2(openCodeDB.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(db); return }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 500)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let st = stmt else { return }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_int64(st, 1, arg)
        while sqlite3_step(st) == SQLITE_ROW { row(st) }
    }
}

extension Int64 {
    /// 2.2B, 14M, 499K.
    var tokensText: String {
        let d = Double(self)
        switch d {
        case 1_000_000_000...: return String(format: "%.1fB", d / 1_000_000_000)
        case 1_000_000...: return String(format: "%.0fM", d / 1_000_000)
        case 1_000...: return String(format: "%.0fK", d / 1_000)
        default: return "\(self)"
        }
    }
}

// MARK: - Page

struct AIUsageView: View {
    @ObservedObject private var m = AIUsageModel.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                card("Working now", "waveform.path.ecg") {
                    if m.working.isEmpty { Text("No AI is working right now").foregroundStyle(.secondary) }
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(m.working) { r in
                                HStack {
                                    Circle().fill(Theme.verified).frame(width: 8, height: 8)
                                    Text(r.tool).font(.headline)
                                    Text(r.project).foregroundStyle(.secondary).lineLimit(1)
                                    Spacer()
                                    Text(duration(ctx.date.timeIntervalSince(r.started))).monospacedDigit().font(.headline)
                                }
                            }
                        }
                    }
                }
                HStack(alignment: .top, spacing: 12) {
                    card("Today", "sun.max") {
                        Text(m.summary.todayTokens.tokensText).font(Theme.number(30))
                        Text("tokens\(m.summary.todayTokens > 0 ? ", \(Int(Double(m.summary.todayCached) / Double(m.summary.todayTokens) * 100))% from cache" : "")")
                            .foregroundStyle(.secondary)
                        ForEach(m.summary.tools, id: \.0) { t in row(t.0, t.1, of: m.summary.todayTokens) }
                    }
                    card("Trend today", "chart.bar") { hoursChart }
                }
                HStack(alignment: .top, spacing: 12) {
                    card("Models", "cpu") {
                        if m.summary.models.isEmpty { Text("Nothing today").foregroundStyle(.secondary) }
                        ForEach(m.summary.models, id: \.0) { row($0.0, $0.1, of: m.summary.todayTokens) }
                    }
                    card("Projects", "folder") {
                        if m.summary.projects.isEmpty { Text("Nothing today").foregroundStyle(.secondary) }
                        ForEach(m.summary.projects, id: \.0) { row($0.0, $0.1, of: m.summary.todayTokens) }
                    }
                }
                card("Last 13 weeks", "square.grid.3x3") { heatmap }
                Text("Read from Claude Code and OpenCode logs on this Mac. Prices and plan limits are not in those logs, so they are not shown.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 420)
        .overlay(alignment: .topTrailing) { if m.loading { ProgressView().controlSize(.small).padding(6) } }
        .onAppear { m.startWatching(); m.startScanning() }
        .onDisappear { m.stopScanning() }
    }

    func card<C: View>(_ title: String, _ icon: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.headline)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    func row(_ name: String, _ value: Int64, of total: Int64) -> some View {
        HStack(spacing: 8) {
            Text(name).lineLimit(1)
            Spacer()
            Capsule().fill(Theme.accent.opacity(0.8))
                .frame(width: max(4, 80 * CGFloat(total > 0 ? Double(value) / Double(total) : 0)), height: 5)
            Text(value.tokensText).monospacedDigit().foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
        }
        .font(.callout)
    }

    var hoursChart: some View {
        let top = max(m.summary.hours.max() ?? 1, 1)
        return VStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<24, id: \.self) { h in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(m.summary.hours[h] > 0 ? Theme.accent : Color.secondary.opacity(0.2))
                        .frame(height: max(3, 70 * CGFloat(Double(m.summary.hours[h]) / Double(top))))
                        .help("\(h):00, \(m.summary.hours[h].tokensText) tokens")
                }
            }
            .frame(height: 70, alignment: .bottom)
            HStack { Text("12 AM"); Spacer(); Text("12 PM"); Spacer(); Text("11 PM") }.font(.caption2).foregroundStyle(.secondary)
        }
    }

    /// 13 columns (weeks) × 7 rows (days), oldest first; darker = more tokens.
    var heatmap: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let start = cal.date(byAdding: .day, value: -(12 * 7 + cal.component(.weekday, from: today) - 1), to: today)!
        let top = max(m.summary.days.values.max() ?? 1, 1)
        let active = m.summary.days.values.filter { $0 > 0 }.count
        let busiest = m.summary.days.max { $0.value < $1.value }
        return HStack(alignment: .top, spacing: 16) {
            HStack(spacing: 3) {
                ForEach(0..<13, id: \.self) { w in
                    VStack(spacing: 3) {
                        ForEach(0..<7, id: \.self) { d in
                            let day = cal.date(byAdding: .day, value: w * 7 + d, to: start)!
                            let c = cal.dateComponents([.year, .month, .day], from: day)
                            let v = m.summary.days[UsageDay(y: c.year!, m: c.month!, d: c.day!)] ?? 0
                            RoundedRectangle(cornerRadius: 2)
                                .fill(day > today ? Color.clear : (v == 0 ? Color.secondary.opacity(0.15) : Theme.accent.opacity(0.25 + 0.75 * Double(v) / Double(top))))
                                .frame(width: 12, height: 12)
                                .help("\(day.formatted(date: .abbreviated, time: .omitted)): \(v.tokensText)")
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(m.summary.days.values.reduce(0, +).tokensText).font(Theme.number(24))
                Text("tokens in 13 weeks").foregroundStyle(.secondary)
                Text("Active days: \(active)").font(.callout)
                if let b = busiest, b.value > 0 { Text("Busiest: \(b.key.d)/\(b.key.m), \(b.value.tokensText)").font(.callout) }
            }
        }
    }

    func duration(_ t: TimeInterval) -> String {
        let s = Int(t)
        return s >= 3600 ? String(format: "%dh %02dm", s / 3600, (s % 3600) / 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
