import Foundation

public struct Decision: Equatable {
    public var hold: Bool
    public var reason: String
}

public func shouldHold(mode: Mode, timedUntil: Date?, now: Date, activeSessions: Int) -> Decision {
    switch mode {
    case .off: return Decision(hold: false, reason: "mode Off")
    case .on: return Decision(hold: true, reason: "on until turned off")
    case .timed:
        if let end = timedUntil, end > now { return Decision(hold: true, reason: "timer") }
        return Decision(hold: false, reason: "timer ended")
    case .auto:
        return activeSessions > 0
            ? Decision(hold: true, reason: "\(activeSessions) busy Claude session\(activeSessions == 1 ? "" : "s")")
            : Decision(hold: false, reason: "no busy sessions")
    }
}

public enum Text {
    private static func formatter(_ pattern: String, _ tz: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = pattern
        return f
    }

    public static func statusLine(mode: Mode, timedUntil: Date?, now: Date, scan: SessionScan) -> String {
        let d = shouldHold(mode: mode, timedUntil: timedUntil, now: now, activeSessions: scan.active.count)
        if d.hold {
            switch mode {
            case .timed:
                let mins = max(1, Int(((timedUntil ?? now).timeIntervalSince(now) / 60).rounded(.up)))
                return "● Keeping awake — \(mins) min left"
            case .on: return "● Keeping awake — on until turned off"
            default:
                let n = scan.active.count
                return "● Keeping awake — \(n) Claude session\(n == 1 ? "" : "s") busy"
            }
        }
        if mode == .off { return "○ Not keeping awake — mode Off" }
        return !scan.folderFound ? "○ Not keeping awake — no Claude sessions found"
                                 : "○ Not keeping awake — no busy sessions"
    }

    public static func ago(_ date: Date, now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86400 { return "\(s / 3600) h ago" }
        return "\(s / 86400) d ago"
    }

    public static func lastLock(lockedAt: Date?, unlockedAt: Date?, now: Date,
                                timeZone: TimeZone = .current) -> String {
        guard let locked = lockedAt else { return "Last locked: not seen yet" }
        let time = formatter("HH:mm", timeZone)
        if unlockedAt == nil || unlockedAt! < locked {
            return "Last locked: \(time.string(from: locked)) (locked now)"
        }
        let full = formatter("d MMM HH:mm", timeZone)
        return "Last locked: \(full.string(from: locked)) (\(ago(locked, now: now))) · unlocked \(time.string(from: unlockedAt!))"
    }

    public static func sessionTitle(_ s: Session, home: String = NSHomeDirectory()) -> String {
        var cwd = s.cwd ?? "?"
        if cwd == home { cwd = "~" } else if cwd.hasPrefix(home + "/") { cwd = "~" + cwd.dropFirst(home.count) }
        let name = (s.name?.isEmpty == false ? s.name : nil)
            ?? (s.cwd.map { ($0 as NSString).lastPathComponent }) ?? "pid \(s.pid)"
        let status = s.kind == "bg" ? "background" : (s.status ?? "unknown")
        return "\(name) — \(status) — \(cwd)"
    }
}
