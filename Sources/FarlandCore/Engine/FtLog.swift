// Session log of the app (remaster engine AND the original-game native player).
//
// * One file per game start: `<yyyyMMdd-HHmmss>_<name>.log` in the directory given to `configure(directory:)`
//   (the app uses Documents/logs, see GameHost.logsDirectory).
// * Line format `[ seconds][L][tag] message` — the same as the native player's ft_log.cpp, which appends to this very file
//   (OrigRunner passes `currentURL.path` to ft_orig_log_set_path). Every line is ONE write() on an O_APPEND descriptor, so
//   lines of the two writers never interleave inside a line.
// * Without an active session every call is a cheap no-op (never crashes).
// * Watchdog: the engine calls `heartbeat()` once per frame. `startWatching` polls it on a background timer and writes a
//   warning plus `snapshot()` when the main loop stops for a few seconds (frozen UI / endless loop), so a freeze can be
//   diagnosed from the log afterwards.

import Foundation

public final class FtLog {
    public static let shared = FtLog()

    public enum Level: Int {
        case debug = 0, info = 1, warn = 2, error = 3
        var letter: String {
            switch self {
            case .debug: return "D"
            case .info: return "I"
            case .warn: return "W"
            case .error: return "E"
            }
        }
    }

    public struct LogFile: Identifiable {
        public let url: URL
        public let name: String
        public let modified: Date
        public let size: Int
        public var id: String { url.path }
    }

    /// Called by the watchdog (on its own thread) to describe what the engine was doing when the main loop stopped.
    public var snapshot: (() -> String)?

    private let lock = NSLock()
    private var directory: URL?
    private var fd: Int32 = -1
    private var active = false
    private var lastURL: URL?
    private var t0 = ProcessInfo.processInfo.systemUptime
    private var counts: [String: Int] = [:]
    private var lastBeat: TimeInterval = 0
    private var stalled = false
    private var timer: DispatchSourceTimer?
    private static let maxFiles = 30
    private static let maxLine = 3000
    private static let stallSeconds: TimeInterval = 4

    public init() {}

    public var isActive: Bool {
        lock.lock(); defer { lock.unlock() }
        return active
    }

    /// File of the running session, or of the last one after `endSession` (the failure screen still wants to share it).
    public var currentURL: URL? {
        lock.lock(); defer { lock.unlock() }
        return lastURL
    }

    public func configure(directory: URL) {
        lock.lock(); defer { lock.unlock() }
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    // MARK: - session

    /// Starts a new session file (ending a running one first) and writes `header` as the first lines.
    @discardableResult
    public func beginSession(name: String, header: [String]) -> URL? {
        if isActive { endSession("새 세션 시작") }
        lock.lock(); defer { lock.unlock() }
        guard let dir = directory else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        FtLog.prune(dir, keep: FtLog.maxFiles - 1)

        let stamp = FtLog.stampFormatter.string(from: Date())
        let safeName = name.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? String($0) : "-" }.joined()
        var url = dir.appendingPathComponent("\(stamp)_\(safeName).log")
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(stamp)_\(safeName)-\(n).log")
            n += 1
        }
        let handle = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard handle >= 0 else { return nil }
        fd = handle
        active = true
        lastURL = url
        t0 = ProcessInfo.processInfo.systemUptime
        counts.removeAll()
        lastBeat = 0
        stalled = false
        for line in header { writeRaw(line) }
        writeLocked(.info, "log", "로그 시작: \(name)")
        return url
    }

    public func endSession(_ text: String) {
        stopWatching()
        lock.lock(); defer { lock.unlock() }
        guard active else { return }
        writeLocked(.info, "log", "로그 종료: \(text)")
        if fd >= 0 { close(fd) }
        fd = -1
        active = false
    }

    // MARK: - writing

    public func log(_ level: Level, _ tag: String, _ message: String) {
        lock.lock(); defer { lock.unlock() }
        writeLocked(level, tag, message)
    }

    public func d(_ tag: String, _ message: String) { log(.debug, tag, message) }
    public func i(_ tag: String, _ message: String) { log(.info, tag, message) }
    public func w(_ tag: String, _ message: String) { log(.warn, tag, message) }
    public func e(_ tag: String, _ message: String) { log(.error, tag, message) }

    /// Writes the same (tag, key) at most `max` times; the last allowed time is followed by one "no more" note.
    public func limited(_ level: Level, _ tag: String, key: String, max: Int, _ message: String) {
        lock.lock(); defer { lock.unlock() }
        guard active else { return }
        let id = tag + "|" + key
        let c = (counts[id] ?? 0) + 1
        counts[id] = c
        if c <= max {
            writeLocked(level, tag, message)
            if c == max { writeLocked(level, tag, "(같은 종류 로그는 더 이상 쓰지 않아요: \(key))") }
        }
    }

    private func writeLocked(_ level: Level, _ tag: String, _ message: String) {
        guard active, fd >= 0 else { return }
        let t = ProcessInfo.processInfo.systemUptime - t0
        writeRaw(String(format: "[%9.3f][%@][%@] ", t, level.letter, tag) + message)
    }

    /// One line, one write(). Newlines inside a message become a visible "\n"; very long lines are cut.
    private func writeRaw(_ text: String) {
        guard fd >= 0 else { return }
        var s = text.replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "\\n")
        if s.utf8.count > FtLog.maxLine {
            var cut = s.startIndex
            var bytes = 0
            for idx in s.indices {
                bytes += s[idx].utf8.count
                if bytes > FtLog.maxLine { break }
                cut = s.index(after: idx)
            }
            s = String(s[s.startIndex..<cut]) + "…"
        }
        let data = Array((s + "\n").utf8)
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    // MARK: - watchdog

    /// Call once per frame from the main loop (cheap).
    public func heartbeat() {
        lock.lock()
        lastBeat = ProcessInfo.processInfo.systemUptime
        let wasStalled = stalled
        stalled = false
        if wasStalled { writeLocked(.warn, "watchdog", "메인 루프 재개") }
        lock.unlock()
    }

    /// Polls the heartbeat once a second. After the first heartbeat of a session, a gap of a few seconds is reported once per stall.
    public func startWatching(label: String) {
        stopWatching()
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "ft.log.watchdog", qos: .utility))
        t.schedule(deadline: .now() + 1, repeating: 1)
        t.setEventHandler { [weak self] in self?.checkStall(label) }
        lock.lock()
        timer = t
        lock.unlock()
        t.resume()
    }

    public func stopWatching() {
        lock.lock()
        let t = timer
        timer = nil
        lock.unlock()
        t?.cancel()
    }

    private func checkStall(_ label: String) {
        lock.lock()
        let beat = lastBeat
        let already = stalled
        let on = active
        lock.unlock()
        guard on, beat > 0, !already else { return }
        let gap = ProcessInfo.processInfo.systemUptime - beat
        guard gap >= FtLog.stallSeconds else { return }
        let snap = snapshot?() ?? "(스냅샷 없음)"        // runs on the watchdog thread: a diagnostic read, not synchronized
        lock.lock()
        if !stalled {
            stalled = true
            writeLocked(.warn, "watchdog", "\(label): 메인 루프가 \(String(format: "%.1f", gap))초 동안 멈춤 (앱이 백그라운드에 있었다면 정상일 수 있음) — \(snap)")
        }
        lock.unlock()
    }

    // MARK: - files

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    /// Last `maxBytes` of a log file as text (invalid UTF-8 is replaced); a cut start is announced.
    public static func tail(_ url: URL, maxBytes: Int = 400_000) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let size = Int((try? handle.seekToEnd()) ?? 0)
        let start = max(0, size - maxBytes)
        try? handle.seek(toOffset: UInt64(start))
        let data = (try? handle.readToEnd()) ?? Data()
        let text = String(decoding: data, as: UTF8.self)
        return start > 0 ? "…(앞부분 생략)\n" + text : text
    }

    /// `*.log` files of `dir`, newest first.
    public static func list(in dir: URL) -> [LogFile] {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) else { return [] }
        return urls.filter { $0.pathExtension == "log" }.map { u -> LogFile in
            let v = try? u.resourceValues(forKeys: Set(keys))
            return LogFile(url: u, name: u.lastPathComponent, modified: v?.contentModificationDate ?? .distantPast, size: v?.fileSize ?? 0)
        }.sorted { $0.modified > $1.modified }
    }

    public static func deleteAll(in dir: URL, except keep: URL?) {
        for f in list(in: dir) where f.url.path != keep?.path { try? FileManager.default.removeItem(at: f.url) }
    }

    private static func prune(_ dir: URL, keep: Int) {
        let all = list(in: dir)
        if all.count > keep { for f in all.dropFirst(keep) { try? FileManager.default.removeItem(at: f.url) } }
    }

    /// First lines of every session: app version, device, OS, memory, time.
    public static func deviceHeader(appVersion: String) -> [String] {
        var sys = utsname()
        uname(&sys)
        let machine = withUnsafePointer(to: &sys.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(_SYS_NAMELEN)) { String(cString: $0) }
        }
        let pi = ProcessInfo.processInfo
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        return [
            "앱 버전: \(appVersion)",
            "기기: \(machine) · \(pi.operatingSystemVersionString) · 메모리 \(pi.physicalMemory / 1_048_576)MB",
            "시작 시각: \(df.string(from: Date()))",
        ]
    }
}
