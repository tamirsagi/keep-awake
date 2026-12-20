import Foundation

public enum LidMode: String, Codable, Equatable { case off, ac, dc, both }
public enum Mode: String, Codable, Equatable { case off, auto, on, timed }
public enum BaseMode: String, Codable, Equatable { case off, auto }

public struct AppState: Equatable {
    public var mode: Mode = .auto
    public var timedUntil: Date? = nil
    public var timedMinutes: Int? = nil   // preset chosen for the running timer
    public var previousMode: BaseMode = .auto
    public var lastLockedAt: Date? = nil
    public var lastUnlockedAt: Date? = nil
    public var launchAtLoginDefaultApplied: Bool? = nil   // optional: older state files lack it
    public var lidMode: LidMode = .off            // "Keep awake with lid closed"; default off on macOS
    public var lidSleepDisabled: Bool = false     // true while we have run `pmset disablesleep 1`
    public init() {}

    /// Timed mode whose end has passed (or is missing) falls back to the previous mode.
    public func resolved(now: Date) -> AppState {
        guard mode == .timed else { return self }
        if let end = timedUntil, end > now { return self }
        var s = self
        s.mode = previousMode == .off ? .off : .auto
        s.timedUntil = nil
        s.timedMinutes = nil
        return s
    }

    /// Select a mode. Timed remembers the Auto/Off mode to return to.
    public func selecting(_ m: Mode, minutes: Int? = nil, now: Date) -> AppState {
        var s = self.resolved(now: now)
        switch m {
        case .timed:
            if s.mode == .auto { s.previousMode = .auto } else if s.mode == .off { s.previousMode = .off }
            s.mode = .timed
            s.timedMinutes = minutes ?? 15
            s.timedUntil = now.addingTimeInterval(Double(s.timedMinutes!) * 60)
        default:
            s.mode = m
            s.timedUntil = nil
            s.timedMinutes = nil
            if m == .auto { s.previousMode = .auto } else if m == .off { s.previousMode = .off }
        }
        return s
    }
}

public enum StateCodec {
    private static func fmt() -> ISO8601DateFormatter { ISO8601DateFormatter() }

    public static func encode(_ s: AppState) -> Data {
        let f = fmt()
        let obj: [String: Any] = [
            "mode": s.mode.rawValue,
            "timedUntil": s.timedUntil.map { f.string(from: $0) } as Any? ?? NSNull(),
            "timedMinutes": s.timedMinutes as Any? ?? NSNull(),
            "previousMode": s.previousMode.rawValue,
            "lastLockedAt": s.lastLockedAt.map { f.string(from: $0) } as Any? ?? NSNull(),
            "lastUnlockedAt": s.lastUnlockedAt.map { f.string(from: $0) } as Any? ?? NSNull(),
            "lidMode": s.lidMode.rawValue,
            "lidSleepDisabled": s.lidSleepDisabled,
            "launchAtLoginDefaultApplied": s.launchAtLoginDefaultApplied as Any? ?? NSNull(),
        ]
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }

    /// Missing or broken data gives the defaults (Auto, no lock times).
    public static func decode(_ data: Data?) -> AppState {
        var s = AppState()
        guard let data, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return s }
        let f = fmt()
        func date(_ k: String) -> Date? { (obj[k] as? String).flatMap { f.date(from: $0) } }
        if let m = (obj["mode"] as? String).flatMap(Mode.init(rawValue:)) { s.mode = m }
        if let p = (obj["previousMode"] as? String).flatMap(BaseMode.init(rawValue:)) { s.previousMode = p }
        s.timedUntil = date("timedUntil")
        s.timedMinutes = (obj["timedMinutes"] as? NSNumber)?.intValue
        s.lastLockedAt = date("lastLockedAt")
        s.lastUnlockedAt = date("lastUnlockedAt")
        s.launchAtLoginDefaultApplied = (obj["launchAtLoginDefaultApplied"] as? NSNumber)?.boolValue
        // migration: the old lidClosedAware true/false means both/off; lidMode wins when present
        if let old = (obj["lidClosedAware"] as? NSNumber)?.boolValue { s.lidMode = old ? .both : .off }
        if let m = (obj["lidMode"] as? String).flatMap(LidMode.init(rawValue:)) { s.lidMode = m }
        s.lidSleepDisabled = (obj["lidSleepDisabled"] as? NSNumber)?.boolValue ?? false
        return s
    }

    public static func defaultURL() -> URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/KeepAwake/state.json")
    }

    public static func load(from url: URL = defaultURL()) -> AppState {
        decode(FileManager.default.contents(atPath: url.path))
    }

    /// Atomic write: temp file + rename.
    public static func save(_ s: AppState, to url: URL = defaultURL()) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encode(s).write(to: url, options: .atomic)
    }
}
