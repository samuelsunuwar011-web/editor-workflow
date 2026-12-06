import Foundation

/// Reads Claude Code transcripts (.jsonl, one reply per line) and adds up their token use.
/// Transcripts run to hundreds of megabytes, so each file is parsed once and then only its new tail:
/// the logs are append-only. A reply that streams across two reads is counted once, by message id.
enum UsageLog {
    struct Row { let date: Date; let total: Int64; let cached: Int64; let model: String; let project: String }
    private struct LogCache { var size: Int64; var modified: Date; var parsed: Int64; var rows: [Row]; var keys: Set<String> }
    /// Parsed transcripts, keyed by path. Guarded by its own lock: the scan runs off the main thread.
    nonisolated(unsafe) private static var logCache: [String: LogCache] = [:]
    private static let cacheLock = NSLock()

    /// Rows for one transcript. Unchanged file: the cache. Grown file: only the bytes added since last time.
    static func rows(of f: URL, size: Int64, modified: Date, fallbackProject: String) -> [Row] {
        cacheLock.lock()
        let hit = logCache[f.path]
        cacheLock.unlock()
        if let hit, hit.size == size, hit.modified == modified { return hit.rows }

        var rows: [Row] = [], keys = Set<String>()
        var from: Int64 = 0
        // Only a file that grew can be continued; a smaller one was replaced, so read it again from the start.
        if let hit, size >= hit.size { from = hit.parsed; rows = hit.rows; keys = hit.keys }
        guard let h = try? FileHandle(forReadingFrom: f) else { return rows }
        defer { try? h.close() }
        if from > 0 { try? h.seek(toOffset: UInt64(from)) }
        guard let data = try? h.readToEnd() else { return rows }
        // Parse whole lines only. A line still being written is left for the next read, and `parsed`
        // always stops on a line boundary, so no reply is split across two reads or counted twice.
        guard let lastNL = data.lastIndex(of: UInt8(ascii: "\n")) else { return rows }
        let body = data[..<data.index(after: lastNL)]
        rows += parseRows(Data(body), fallbackProject: fallbackProject, seen: &keys)

        cacheLock.lock()
        logCache[f.path] = LogCache(size: size, modified: modified, parsed: from + Int64(body.count), rows: rows, keys: keys)
        cacheLock.unlock()
        return rows
    }

    static func parseRows(_ data: Data, fallbackProject: String, seen: inout Set<String>) -> [Row] {
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var out: [Row] = []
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
            let project = (o["cwd"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? fallbackProject
            out.append(Row(date: date, total: total, cached: cached, model: msg["model"] as? String ?? "unknown", project: project))
        }
        return out
    }
}
