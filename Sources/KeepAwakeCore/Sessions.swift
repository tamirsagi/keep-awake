import Foundation

/// One Claude Code session file (`<pid>.json`). Undocumented internals; unknown fields are ignored.
public struct Session: Equatable {
    public var pid: Int32
    public var name: String?
    public var cwd: String?
    public var kind: String?
    public var status: String?
    public var updatedAt: Int64?

    public init(pid: Int32, name: String? = nil, cwd: String? = nil, kind: String? = nil,
                status: String? = nil, updatedAt: Int64? = nil) {
        self.pid = pid; self.name = name; self.cwd = cwd
        self.kind = kind; self.status = status; self.updatedAt = updatedAt
    }

    /// Active = busy, or a background session.
    public var isActive: Bool { status == "busy" || kind == "bg" }
}

public enum SessionParser {
    /// Returns nil when the data is not a JSON object or lacks a usable `pid`.
    public static func parse(_ data: Data) -> Session? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let pidNum = obj["pid"] as? NSNumber,
              CFGetTypeID(pidNum) != CFBooleanGetTypeID(),
              pidNum.doubleValue == Double(pidNum.int64Value), pidNum.int64Value > 0,
              pidNum.int64Value <= Int64(Int32.max) else { return nil }
        return Session(pid: Int32(pidNum.int64Value),
                       name: obj["name"] as? String,
                       cwd: obj["cwd"] as? String,
                       kind: obj["kind"] as? String,
                       status: obj["status"] as? String,
                       updatedAt: (obj["updatedAt"] as? NSNumber)?.int64Value)
    }
}

public struct SessionScan: Equatable {
    public var folderFound: Bool
    public var sessions: [Session]   // live sessions only
    public var active: [Session] { sessions.filter { $0.isActive } }
    public init(folderFound: Bool, sessions: [Session]) {
        self.folderFound = folderFound; self.sessions = sessions
    }
}

public enum SessionScanner {
    /// Folder: `<CLAUDE_CONFIG_DIR or ~/.claude>/sessions`.
    public static func defaultFolder(env: [String: String] = ProcessInfo.processInfo.environment,
                                     home: String = NSHomeDirectory()) -> URL {
        let base = env["CLAUDE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.claude"
        return URL(fileURLWithPath: base).appendingPathComponent("sessions")
    }

    /// Reads only `*.json` files; never deletes anything. Dead pids are dropped.
    public static func scan(folder: URL, isAlive: (Int32) -> Bool,
                            onSkip: (String) -> Void = { _ in }) -> SessionScan {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue,
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            return SessionScan(folderFound: false, sessions: [])
        }
        var out: [Session] = []
        for name in names.sorted() where name.hasSuffix(".json") {
            guard let data = FileManager.default.contents(atPath: folder.appendingPathComponent(name).path),
                  let s = SessionParser.parse(data) else { onSkip(name); continue }
            if isAlive(s.pid) { out.append(s) }
        }
        return SessionScan(folderFound: true, sessions: out)
    }
}
