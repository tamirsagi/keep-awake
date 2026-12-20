import Foundation
import KeepAwakeCore
import IOKit.ps
import IOKit.pwr_mgt

/// Holds / releases the idle-system-sleep assertion. Never uses caffeinate.
final class SleepAssertion {
    private var id: IOPMAssertionID = 0
    private(set) var holding = false

    func hold(reason: String) {
        guard !holding else { return }
        let r = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                            IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                            "Keep Awake: \(reason)" as CFString, &id)
        holding = (r == kIOReturnSuccess)
    }

    func release() {
        guard holding else { return }
        IOPMAssertionRelease(id)
        holding = false
    }
}

/// kill(pid, 0): success or EPERM means the process exists.
func pidIsAlive(_ pid: Int32) -> Bool {
    if kill(pid, 0) == 0 { return true }
    return errno == EPERM
}

/// Watches a folder with a DispatchSource (1 s debounce) plus a 5 s fallback timer.
final class FolderWatcher {
    private let folder: URL
    private let onChange: () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private var debounce: DispatchWorkItem?

    init(folder: URL, onChange: @escaping () -> Void) {
        self.folder = folder
        self.onChange = onChange
    }

    func start() {
        attach()
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            if self?.source == nil { self?.attach() }  // folder may appear later
            self?.onChange()
        }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        debounce?.cancel()
        source?.cancel(); source = nil
    }

    private func attach() {
        let fd = open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename, .extend], queue: .main)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            self.debounce?.cancel()
            let w = DispatchWorkItem { [weak self] in self?.onChange() }
            self.debounce = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
            if src.data.contains(.delete) || src.data.contains(.rename) {
                src.cancel(); self.source = nil
            }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }
}

/// Runs the lid-sleep commands. No shell is used; every call has a timeout.
enum LidControl {
    /// Runs an executable, waits up to `timeout` seconds, returns true on exit status 0.
    static func run(_ path: String, _ args: [String], timeout: TimeInterval = 5) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { NSLog("KeepAwake: cannot run \(path): \(error)"); return false }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            NSLog("KeepAwake: \(path) timed out")
            return false
        }
        return p.terminationStatus == 0
    }

    /// Runs an executable and returns its stdout, or nil on failure or timeout.
    static func output(_ path: String, _ args: [String], timeout: TimeInterval = 5) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do { try p.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        if done.wait(timeout: .now() + timeout) == .timedOut { p.terminate(); return nil }
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    /// The real `SleepDisabled` value from `pmset -g` (read-only, no root); nil when it cannot be read.
    static func sleepDisabled() -> Bool? {
        output("/usr/bin/pmset", ["-g"]).map(Lid.parseSleepDisabled)
    }

    static func ruleExists() -> Bool { FileManager.default.fileExists(atPath: Lid.sudoersPath) }

    /// `sudo -n pmset -a disablesleep 1|0` (needs the sudoers rule; never prompts).
    static func setDisableSleep(_ on: Bool) -> Bool {
        run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0"])
    }

    /// One admin password prompt (osascript). Blocks until the user answers: call off the main thread.
    static func runAsAdmin(_ script: String) -> Bool {
        run("/usr/bin/osascript", ["-e", Lid.appleScript(running: script)], timeout: 120)
    }
}

/// AC vs battery, read from IOKit; changes are reported through a run-loop source.
final class PowerSourceWatcher {
    private var source: CFRunLoopSource?
    private var onChange: (() -> Void)?
    private var lastOnAC: Bool?   // callbacks also fire on battery-percentage changes: report only real source changes

    static func onAC() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return true }
        guard let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return true }
        return type != kIOPSBatteryPowerValue   // AC, or UPS: not on battery
    }

    func start(_ onChange: @escaping () -> Void) {
        self.onChange = onChange
        lastOnAC = Self.onAC()
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        guard let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let w = Unmanaged<PowerSourceWatcher>.fromOpaque(ctx).takeUnretainedValue()
            let now = PowerSourceWatcher.onAC()
            guard now != w.lastOnAC else { return }
            w.lastOnAC = now
            w.onChange?()
        }, ctx)?.takeRetainedValue() else { return }
        source = src
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
    }

    func stop() {
        if let src = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .defaultMode) }
        source = nil; onChange = nil
    }
}
