import Testing
import Foundation
@testable import KeepAwakeCore

private func data(_ s: String) -> Data { Data(s.utf8) }
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let utc = TimeZone(identifier: "UTC")!

@Suite struct ParsingTests {
    @Test func valid() {
        let s = SessionParser.parse(data(#"{"pid":27904,"sessionId":"x","cwd":"/Users/x/m","kind":"interactive","status":"idle","name":"m-92","updatedAt":1795959051677}"#))
        #expect(s == Session(pid: 27904, name: "m-92", cwd: "/Users/x/m", kind: "interactive", status: "idle", updatedAt: 1795959051677))
    }
    @Test func badPidRejected() {
        for j in [#"{"pid":true}"#, #"{"pid":12.7}"#, #"{"pid":0}"#, #"{"pid":-4}"#, #"{"pid":"7"}"#] {
            #expect(SessionParser.parse(data(j)) == nil, "\(j)")
        }
    }
    @Test func brokenJSON() { #expect(SessionParser.parse(data("{not json")) == nil) }
    @Test func missingPid() { #expect(SessionParser.parse(data(#"{"status":"busy"}"#)) == nil) }
    @Test func extraFieldsIgnored() {
        let s = SessionParser.parse(data(#"{"pid":5,"future":{"a":[1,2]},"status":"busy"}"#))
        #expect(s?.pid == 5 && s?.status == "busy")
    }
    @Test func keyFilesIgnoredAndDeadPidsDropped() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ka-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try data(#"{"pid":1,"status":"busy"}"#).write(to: dir.appendingPathComponent("1.json"))
        try data(#"{"pid":2,"status":"busy"}"#).write(to: dir.appendingPathComponent("2.json"))
        try data(#"{"pid":3,"status":"busy"}"#).write(to: dir.appendingPathComponent("3.abc.key"))
        try data("garbage").write(to: dir.appendingPathComponent("4.json"))
        var skipped: [String] = []
        let scan = SessionScanner.scan(folder: dir, isAlive: { $0 == 1 }, onSkip: { skipped.append($0) })
        #expect(scan.folderFound)
        #expect(scan.sessions.map(\.pid) == [1])
        #expect(skipped == ["4.json"])
    }
    @Test func missingFolder() {
        let scan = SessionScanner.scan(folder: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"), isAlive: { _ in true })
        #expect(!scan.folderFound && scan.sessions.isEmpty)
    }
    @Test func configDirHonoured() {
        #expect(SessionScanner.defaultFolder(env: ["CLAUDE_CONFIG_DIR": "/c"], home: "/h").path == "/c/sessions")
        #expect(SessionScanner.defaultFolder(env: [:], home: "/h").path == "/h/.claude/sessions")
    }
}

@Suite struct ActiveTests {
    @Test func rules() {
        #expect(Session(pid: 1, status: "busy").isActive)
        #expect(!Session(pid: 1, kind: "interactive", status: "idle").isActive)
        #expect(Session(pid: 1, kind: "bg", status: "idle").isActive)
        #expect(!Session(pid: 1, status: "weird").isActive)
    }
    @Test func deadPidNotCounted() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ka-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try data(#"{"pid":9,"status":"busy"}"#).write(to: dir.appendingPathComponent("9.json"))
        #expect(SessionScanner.scan(folder: dir, isAlive: { _ in false }).active.isEmpty)
        #expect(SessionScanner.scan(folder: dir, isAlive: { _ in true }).active.count == 1)
    }
}

@Suite struct DecisionTests {
    @Test func off() { #expect(!shouldHold(mode: .off, timedUntil: nil, now: t0, activeSessions: 3).hold) }
    @Test func on() { #expect(shouldHold(mode: .on, timedUntil: nil, now: t0, activeSessions: 0).hold) }
    @Test func auto() {
        #expect(shouldHold(mode: .auto, timedUntil: nil, now: t0, activeSessions: 2).hold)
        #expect(!shouldHold(mode: .auto, timedUntil: nil, now: t0, activeSessions: 0).hold)
    }
    @Test func timed() {
        #expect(shouldHold(mode: .timed, timedUntil: t0 + 60, now: t0, activeSessions: 0).hold)
        #expect(!shouldHold(mode: .timed, timedUntil: t0 - 1, now: t0, activeSessions: 5).hold)
    }
}

@Suite struct StateTests {
    @Test func expiryReturnsToPreviousMode() {
        var s = AppState(); s.mode = .timed; s.timedUntil = t0 - 1; s.previousMode = .off
        #expect(s.resolved(now: t0).mode == .off)
        s.previousMode = .auto
        let r = s.resolved(now: t0)
        #expect(r.mode == .auto && r.timedUntil == nil)
    }
    @Test func runningTimerKept() {
        var s = AppState(); s.mode = .timed; s.timedUntil = t0 + 100
        #expect(s.resolved(now: t0) == s)
    }
    @Test func selectingTimedRemembersPrevious() {
        var s = AppState(); s.mode = .off
        let t = s.selecting(.timed, minutes: 60, now: t0)
        #expect(t.mode == .timed && t.previousMode == .off && t.timedUntil == t0 + 3600)
        // re-selecting while timed keeps the original previous mode
        #expect(t.selecting(.timed, minutes: 15, now: t0).previousMode == .off)
    }
    @Test func previousModeFollowsAutoAndOff() {
        var s = AppState(); s.mode = .off; s.previousMode = .off
        s = s.selecting(.timed, minutes: 15, now: t0)
        s = s.selecting(.auto, now: t0)
        s = s.selecting(.on, now: t0)
        s = s.selecting(.timed, minutes: 15, now: t0)
        #expect(s.previousMode == .auto)
        #expect(s.resolved(now: t0 + 901).mode == .auto)
    }
    @Test func timedMinutesPersisted() {
        let s = AppState().selecting(.timed, minutes: 120, now: t0)
        #expect(s.timedMinutes == 120)
        #expect(StateCodec.decode(StateCodec.encode(s)).timedMinutes == 120)
        #expect(s.selecting(.auto, now: t0).timedMinutes == nil)
        #expect(s.resolved(now: t0 + 7201).timedMinutes == nil)
        #expect(StateCodec.decode(data(#"{"mode":"on"}"#)).timedMinutes == nil)
    }
    @Test func restoreExpiredTimedOnStart() {
        var s = AppState(); s.mode = .timed; s.timedUntil = t0 - 10; s.previousMode = .auto
        let restored = StateCodec.decode(StateCodec.encode(s)).resolved(now: t0)
        #expect(restored.mode == .auto)
    }
    @Test func roundTrip() {
        var s = AppState(); s.mode = .timed; s.timedUntil = Date(timeIntervalSince1970: 1_800_000_100)
        s.previousMode = .off; s.lastLockedAt = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(StateCodec.decode(StateCodec.encode(s)) == s)
    }
    @Test func launchAtLoginFlagRoundTripAndBackwardCompat() {
        var s = AppState(); s.launchAtLoginDefaultApplied = true
        #expect(StateCodec.decode(StateCodec.encode(s)).launchAtLoginDefaultApplied == true)
        #expect(StateCodec.decode(StateCodec.encode(AppState())).launchAtLoginDefaultApplied == nil)
        #expect(StateCodec.decode(data(#"{"mode":"on"}"#)).launchAtLoginDefaultApplied == nil)
    }
    @Test func brokenOrMissingGivesDefaults() {
        #expect(StateCodec.decode(nil) == AppState())
        #expect(StateCodec.decode(data("{{{")) == AppState())
        #expect(StateCodec.decode(data(#"{"mode":"bogus"}"#)).mode == .auto)
    }
    @Test func atomicSave() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ka-\(UUID().uuidString)/state.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var s = AppState(); s.mode = .on
        try StateCodec.save(s, to: url)
        #expect(StateCodec.load(from: url).mode == .on)
    }
}

@Suite struct TextTests {
    private func scan(busy: Int, found: Bool = true) -> SessionScan {
        SessionScan(folderFound: found, sessions: (0..<busy).map { Session(pid: Int32($0 + 1), status: "busy") })
    }
    @Test func status() {
        #expect(Text.statusLine(mode: .auto, timedUntil: nil, now: t0, scan: scan(busy: 2)) == "● Keeping awake — 2 Claude sessions busy")
        #expect(Text.statusLine(mode: .auto, timedUntil: nil, now: t0, scan: scan(busy: 1)) == "● Keeping awake — 1 Claude session busy")
        #expect(Text.statusLine(mode: .auto, timedUntil: nil, now: t0, scan: scan(busy: 0)) == "○ Not keeping awake — no busy sessions")
        #expect(Text.statusLine(mode: .off, timedUntil: nil, now: t0, scan: scan(busy: 2)) == "○ Not keeping awake — mode Off")
        #expect(Text.statusLine(mode: .auto, timedUntil: nil, now: t0, scan: scan(busy: 0, found: false)) == "○ Not keeping awake — no Claude sessions found")
        #expect(Text.statusLine(mode: .timed, timedUntil: t0 + 42 * 60, now: t0, scan: scan(busy: 0)) == "● Keeping awake — 42 min left")
    }
    @Test func lastLock() {
        let locked = Date(timeIntervalSince1970: 1_800_000_000)  // 2027-01-15 08:00 UTC
        let unlocked = locked + 14 * 60
        #expect(Text.lastLock(lockedAt: nil, unlockedAt: nil, now: t0, timeZone: utc) == "Last locked: not seen yet")
        #expect(Text.lastLock(lockedAt: locked, unlockedAt: nil, now: locked + 5, timeZone: utc) == "Last locked: 08:00 (locked now)")
        #expect(Text.lastLock(lockedAt: locked, unlockedAt: unlocked, now: locked + 7200, timeZone: utc)
                == "Last locked: 15 Jan 08:00 (2 h ago) · unlocked 08:14")
    }
    @Test func sessionTitle() {
        let s = Session(pid: 1, name: "mig", cwd: "/Users/x/proj", kind: "interactive", status: "idle")
        #expect(Text.sessionTitle(s, home: "/Users/x") == "mig — idle — ~/proj")
    }
}

@Suite struct LidTests {
    @Test func sudoersLineForValidUser() {
        #expect(Lid.sudoersLine(user: "tamir.sagi") == "tamir.sagi ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0")
    }
    @Test func invalidUsersRejected() {
        for u in ["", "a b", "a;b", "a\nb", "a'b", "a\"b", "$(id)", "a/b", "ü", "a,b", "a\\b"] {
            #expect(Lid.sudoersLine(user: u) == nil, "\(u)")
            #expect(Lid.installScript(user: u) == nil, "\(u)")
        }
    }
    @Test func installScriptChecksWithVisudoBeforeInstall() {
        let s = Lid.installScript(user: "tamir")!
        let v = s.range(of: "visudo -cf")!.lowerBound, m = s.range(of: "/bin/mv")!.lowerBound
        #expect(v < m)
        #expect(s.contains("chmod 0440") && s.contains("chown root:wheel") && s.contains("exit 1"))
    }
    @Test func appleScriptEscapesQuotes() {
        #expect(Lid.appleScript(running: #"a "b" \c"#) == #"do shell script "a \"b\" \\c" with administrator privileges"#)
    }
    @Test func actionDecision() {
        #expect(Lid.action(optionOn: true, holding: true, flag: false) == .disable)
        #expect(Lid.action(optionOn: true, holding: true, flag: true) == .none)
        #expect(Lid.action(optionOn: true, holding: false, flag: true) == .restore)
        #expect(Lid.action(optionOn: false, holding: true, flag: true) == .restore)
        #expect(Lid.action(optionOn: false, holding: true, flag: false) == .none)
        #expect(Lid.action(optionOn: true, holding: false, flag: false) == .none)
        // a leftover flag at start (not holding yet) is restored
        #expect(Lid.action(optionOn: false, holding: false, flag: true) == .restore)
    }
    @Test func parseSleepDisabled() {
        #expect(Lid.parseSleepDisabled("System-wide power settings:\n SleepDisabled        1\n sleep 1\n") == true)
        #expect(Lid.parseSleepDisabled(" SleepDisabled\t0\n") == false)
        #expect(Lid.parseSleepDisabled("Currently in use:\n standby 1\n") == false)
        #expect(Lid.parseSleepDisabled("") == false)
        #expect(Lid.parseSleepDisabled(" NotSleepDisabled 1") == false)
    }
    @Test func actionWithRealState() {
        // the real state is the truth: stuck at 1 with the flag lost is restored when the rule exists
        #expect(Lid.action(optionOn: false, holding: false, flag: false, realDisabled: true, ruleExists: true) == .restore)
        #expect(Lid.action(optionOn: true, holding: false, flag: false, realDisabled: true, ruleExists: true) == .restore)
        // without the rule sudo -n would only fail
        #expect(Lid.action(optionOn: false, holding: false, flag: true, realDisabled: true, ruleExists: false) == .none)
        // stale flag, real is 0
        #expect(Lid.action(optionOn: false, holding: false, flag: true, realDisabled: false) == .clearFlag)
        // flag set but real is 0 while wanted: apply again
        #expect(Lid.action(optionOn: true, holding: true, flag: true, realDisabled: false) == .disable)
        #expect(Lid.action(optionOn: true, holding: true, flag: true, realDisabled: true) == .none)
        #expect(Lid.action(optionOn: false, holding: false, flag: false, realDisabled: false) == .none)
    }
    @Test func installScriptCreatesDirectory() {
        let s = Lid.installScript(user: "tamir")!
        #expect(s.hasPrefix("/bin/mkdir -p /etc/sudoers.d"))
        #expect(s.range(of: "mkdir -p")!.lowerBound < s.range(of: "/bin/mv")!.lowerBound)
    }
    @Test func lidModeMigrationAndRoundTrip() {
        #expect(StateCodec.decode(data(#"{"lidClosedAware":true}"#)).lidMode == .both)
        #expect(StateCodec.decode(data(#"{"lidClosedAware":false}"#)).lidMode == .off)
        #expect(StateCodec.decode(data(#"{"mode":"on"}"#)).lidMode == .off)
        // lidMode wins over the old key
        #expect(StateCodec.decode(data(#"{"lidClosedAware":true,"lidMode":"ac"}"#)).lidMode == .ac)
        #expect(StateCodec.decode(data(#"{"lidMode":"bogus"}"#)).lidMode == .off)
        for m in [LidMode.off, .ac, .dc, .both] {
            var s = AppState(); s.lidMode = m
            #expect(StateCodec.decode(StateCodec.encode(s)).lidMode == m)
        }
    }
    @Test func modeAppliesTruthTable() {
        #expect(Lid.modeApplies(.off, onAC: true) == false)
        #expect(Lid.modeApplies(.off, onAC: false) == false)
        #expect(Lid.modeApplies(.ac, onAC: true) == true)
        #expect(Lid.modeApplies(.ac, onAC: false) == false)
        #expect(Lid.modeApplies(.dc, onAC: true) == false)
        #expect(Lid.modeApplies(.dc, onAC: false) == true)
        #expect(Lid.modeApplies(.both, onAC: true) == true)
        #expect(Lid.modeApplies(.both, onAC: false) == true)
    }
    @Test func decisionFollowsPowerSource() {
        func act(_ m: LidMode, ac: Bool, flag: Bool, real: Bool?) -> LidAction {
            Lid.action(optionOn: Lid.modeApplies(m, onAC: ac), holding: true, flag: flag, realDisabled: real)
        }
        #expect(act(.ac, ac: true, flag: false, real: false) == .disable)
        // unplugged: the mode stops applying, restore at once
        #expect(act(.ac, ac: false, flag: true, real: true) == .restore)
        // plugged in again: disable again
        #expect(act(.ac, ac: true, flag: false, real: false) == .disable)
        #expect(act(.dc, ac: true, flag: true, real: true) == .restore)
        #expect(act(.dc, ac: false, flag: false, real: false) == .disable)
        #expect(act(.both, ac: false, flag: true, real: true) == .none)
        #expect(act(.off, ac: true, flag: false, real: false) == .none)
    }
    @Test func disableFailureOutcome() {
        #expect(Lid.disableFailure(ruleExists: true) == .retry)
        #expect(Lid.disableFailure(ruleExists: false) == .fallBackToOff)
        #expect(Lid.hintRetrying == "Lid closed: couldn't apply, retrying")
    }
    @Test func quickUnplugReplugEndsInRightState() {
        // restore finished (flag cleared, real 0) while on AC again: the re-evaluation disables again
        let a = Lid.action(optionOn: Lid.modeApplies(.ac, onAC: true), holding: true, flag: false, realDisabled: false)
        #expect(a == .disable)
        // replug then unplug quickly while disabled: restore
        let b = Lid.action(optionOn: Lid.modeApplies(.ac, onAC: false), holding: true, flag: true, realDisabled: true)
        #expect(b == .restore)
    }
    @Test func notAppliedHint() {
        #expect(Lid.hintNotApplied(.ac, onAC: false) == "Lid closed: not applied on battery")
        #expect(Lid.hintNotApplied(.dc, onAC: true) == "Lid closed: not applied on power")
        #expect(Lid.hintNotApplied(.ac, onAC: true) == nil)
        #expect(Lid.hintNotApplied(.dc, onAC: false) == nil)
        #expect(Lid.hintNotApplied(.both, onAC: false) == nil)
        #expect(Lid.hintNotApplied(.off, onAC: true) == nil)
    }
    @Test func stateRoundTripAndOldFiles() {
        var s = AppState(); s.lidMode = .dc; s.lidSleepDisabled = true
        #expect(StateCodec.decode(StateCodec.encode(s)) == s)
        let old = StateCodec.decode(data(#"{"mode":"on"}"#))
        #expect(old.lidMode == .off && old.lidSleepDisabled == false)
        #expect(AppState().lidMode == .off)
    }
}
