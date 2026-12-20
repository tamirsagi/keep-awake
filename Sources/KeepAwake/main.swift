import AppKit
import ServiceManagement
import KeepAwakeCore

final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let assertion = SleepAssertion()
    private let folder = SessionScanner.defaultFolder()
    private var watcher: FolderWatcher?
    private let power = PowerSourceWatcher()
    private var state = StateCodec.load()
    private var scan = SessionScan(folderFound: false, sessions: [])
    private var loggedSkips = Set<String>()
    private var lockObservers: [NSObjectProtocol] = []
    private var lidDirty = false         // a lid evaluation was requested while busy; run it when the step ends
    private var lidRetrying = false      // disablesleep 1 failed but the rule exists: the poll retries
    private var lidBusy = false          // a lid command or admin prompt is running
    private let lidQueue = DispatchQueue(label: "keepawake.lid")   // serial: all pmset changes
    private var lidRestoreFailed = false // sleep may still be disabled and could not be restored
    private var lidRuleRemains = false   // option turned off but the sudoers rule was not removed
    private var lidNeedsAdmin = false    // last attempt to turn the option on failed or was cancelled

    func applicationDidFinishLaunching(_ n: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        state = state.resolved(now: Date())
        saveState()

        let dc = DistributedNotificationCenter.default()
        lockObservers.append(dc.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            self?.state.lastLockedAt = Date(); self?.saveState(); self?.refresh()
        })
        lockObservers.append(dc.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            self?.state.lastUnlockedAt = Date(); self?.saveState(); self?.refresh()
        })

        watcher = FolderWatcher(folder: folder) { [weak self] in self?.refresh() }
        watcher?.start()
        power.start { [weak self] in self?.refresh() }
        refresh()
        enableLaunchAtLoginOnce()
    }

    func applicationWillTerminate(_ n: Notification) {
        watcher?.stop()
        power.stop()
        lockObservers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        assertion.release()
        // The serial queue makes this wait for an in-flight disable, then restore.
        lidQueue.sync {
            if state.lidSleepDisabled || LidControl.sleepDisabled() == true {
                if LidControl.setDisableSleep(false) { state.lidSleepDisabled = false; saveState() }
            }
        }
    }

    @discardableResult
    private func saveState() -> Bool {
        do { try StateCodec.save(state); return true } catch { NSLog("KeepAwake: cannot save state: \(error)"); return false }
    }

    /// Rescan, apply expiry, take/release the hold only when the decision changes, update the icon.
    private func refresh() {
        let now = Date()
        let resolved = state.resolved(now: now)
        if resolved != state { state = resolved; saveState() }
        scan = SessionScanner.scan(folder: folder, isAlive: pidIsAlive) { [weak self] name in
            guard let self, self.loggedSkips.insert(name).inserted else { return }
            NSLog("KeepAwake: skipping unreadable session file \(name)")
        }
        let d = shouldHold(mode: state.mode, timedUntil: state.timedUntil, now: now, activeSessions: scan.active.count)
        if d.hold != assertion.holding {
            d.hold ? assertion.hold(reason: d.reason) : assertion.release()
        }
        applyLid()
        let status = Text.statusLine(mode: state.mode, timedUntil: state.timedUntil, now: now, scan: scan)
        let name = assertion.holding ? "cup.and.saucer.fill" : "cup.and.saucer"
        if let b = item.button {
            let img = NSImage(systemSymbolName: name, accessibilityDescription: "Keep Awake")
            img?.isTemplate = true
            b.image = img
            b.toolTip = status
        }
    }

    /// Decides from the REAL state (`pmset -g`) and runs `disablesleep 1|0`. The flag is saved BEFORE setting 1, so a crash is
    /// repaired at next start. All commands run on one serial queue; lidBusy stays set until the whole step is done.
    private func applyLid() {
        guard !lidBusy else { lidDirty = true; return }
        lidBusy = true
        lidQueue.async { [weak self] in
            let real = LidControl.sleepDisabled(), rule = LidControl.ruleExists()
            DispatchQueue.main.async { self?.decideLid(real: real, rule: rule) }
        }
    }

    /// Ends a lid step; a request that arrived meanwhile (e.g. unplug then quick replug) is evaluated now.
    private func finishLid() {
        lidBusy = false
        if lidDirty { lidDirty = false; applyLid() }
    }

    private func decideLid(real: Bool?, rule: Bool) {
        let applies = Lid.modeApplies(state.lidMode, onAC: PowerSourceWatcher.onAC())
        let want = applies && assertion.holding
        let action = Lid.action(optionOn: applies, holding: assertion.holding, flag: state.lidSleepDisabled,
                                realDisabled: real, ruleExists: rule)
        if real == false { lidRestoreFailed = false }
        if !want && real == true && !rule { lidRestoreFailed = true }   // stuck on, and nothing can restore it
        switch action {
        case .none: finishLid()
        case .clearFlag:
            state.lidSleepDisabled = false; saveState()
            finishLid()
        case .disable:
            state.lidSleepDisabled = true
            guard saveState() else {   // never change the system when the recovery flag could not be saved
                state.lidSleepDisabled = false; finishLid(); return
            }
            lidQueue.async { [weak self] in
                let ok = LidControl.setDisableSleep(true)
                let after = LidControl.sleepDisabled()
                DispatchQueue.main.async {
                    guard let self else { return }
                    if ok && after == true {
                        self.lidRetrying = false
                    } else {
                        NSLog("KeepAwake: disablesleep 1 failed")
                        self.state.lidSleepDisabled = after == true
                        if Lid.disableFailure(ruleExists: LidControl.ruleExists()) == .retry {
                            self.lidRetrying = true   // transient: keep the mode, the 5 s poll tries again
                        } else {
                            self.lidRetrying = false
                            self.state.lidMode = .off
                            self.lidNeedsAdmin = true
                        }
                        self.saveState()
                    }
                    self.finishLid()
                }
            }
        case .restore:
            lidQueue.async { [weak self] in
                let ok = LidControl.setDisableSleep(false)
                let after = LidControl.sleepDisabled()
                DispatchQueue.main.async {
                    guard let self else { return }
                    if ok && after != true {
                        self.lidRestoreFailed = false
                        self.state.lidSleepDisabled = false; self.saveState()
                    } else {
                        self.lidRestoreFailed = true
                        NSLog("KeepAwake: disablesleep 0 failed; run: sudo pmset -a disablesleep 0")
                    }
                    self.finishLid()
                }
            }
        }
    }

    @objc private func pickLid(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let new = LidMode(rawValue: raw),
              new != state.lidMode, !lidBusy else { return }
        let old = state.lidMode
        if old != .off && new != .off {   // the admin rule is already in place: just switch
            state.lidMode = new; saveState(); refresh(); return
        }
        lidBusy = true
        let turningOn = old == .off
        let user = NSUserName()
        DispatchQueue.global().async { [weak self] in
            var ok = true, restored = true, ruleRemoved = true
            if turningOn {
                // first use: install the rule, unless it is already there
                if !LidControl.ruleExists() {
                    if let script = Lid.installScript(user: user) { ok = LidControl.runAsAdmin(script) }
                    else { NSLog("KeepAwake: user name not allowed in sudoers: \(user)"); ok = false }
                }
            } else {
                restored = self?.lidQueue.sync { LidControl.setDisableSleep(false) && LidControl.sleepDisabled() != true } ?? false
                // keep the rule when the restore failed, so the app can retry it later
                if restored {
                    ruleRemoved = LidControl.runAsAdmin(Lid.removeScript)
                    if !ruleRemoved { NSLog("KeepAwake: sudoers rule not removed") }
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.lidBusy = false
                self.lidRetrying = false
                if turningOn {
                    self.lidNeedsAdmin = !ok
                    self.lidRuleRemains = false
                    if ok { self.state.lidMode = new }
                } else {
                    self.lidNeedsAdmin = false
                    self.state.lidMode = .off
                    if restored { self.state.lidSleepDisabled = false; self.lidRestoreFailed = false }
                    else { self.lidRestoreFailed = true }   // flag kept: applyLid retries the restore
                    self.lidRuleRemains = restored && !ruleRemoved
                }
                self.saveState()
                self.finishLid()
                self.refresh()
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refresh()
        let now = Date()
        menu.removeAllItems()
        func add(_ title: String, enabled: Bool = false, action: Selector? = nil, key: Mode? = nil,
                 minutes: Int = 0, checked: Bool = false, to m: NSMenu = menu) {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.isEnabled = enabled || action != nil
            i.state = checked ? .on : .off
            i.representedObject = key.map { ["mode": $0.rawValue, "minutes": minutes] as [String: Any] }
            m.addItem(i)
        }
        add(Text.statusLine(mode: state.mode, timedUntil: state.timedUntil, now: now, scan: scan))
        add(Text.lastLock(lockedAt: state.lastLockedAt, unlockedAt: state.lastUnlockedAt, now: now))
        if lidNeedsAdmin { add(Lid.hintNeedsAdmin) }
        else if lidRestoreFailed { add(Lid.hintRestoreFailed) }
        else if lidRuleRemains { add(Lid.hintRuleRemains) }
        else if lidRetrying && state.lidMode != .off { add(Lid.hintRetrying) }
        else if let h = Lid.hintNotApplied(state.lidMode, onAC: PowerSourceWatcher.onAC()) { add(h) }
        else if state.lidMode == .off { add(Lid.hintOff) }
        let lidMenu = NSMenu()
        for (title, m) in [("Off", LidMode.off), ("On power only", .ac), ("On battery only", .dc), ("On power and battery", .both)] {
            let i = NSMenuItem(title: title, action: #selector(pickLid(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = m.rawValue
            i.state = state.lidMode == m ? .on : .off
            lidMenu.addItem(i)
        }
        let lidParent = NSMenuItem(title: "Keep awake with lid closed", action: nil, keyEquivalent: "")
        lidParent.submenu = lidMenu
        menu.addItem(lidParent)
        menu.addItem(.separator())
        let sel = #selector(pick(_:))
        add("Auto (while Claude sessions are busy)", action: sel, key: .auto, checked: state.mode == .auto)
        add("On until turned off", action: sel, key: .on, checked: state.mode == .on)
        for (title, mins) in [("On for 15 minutes", 15), ("On for 1 hour", 60), ("On for 2 hours", 120)] {
            add(title, action: sel, key: .timed, minutes: mins, checked: state.mode == .timed && state.timedMinutes == mins)
        }
        add("Off", action: sel, key: .off, checked: state.mode == .off)
        menu.addItem(.separator())

        let sub = NSMenu()
        if scan.sessions.isEmpty {
            add(scan.folderFound ? "No live sessions" : "No Claude sessions found", to: sub)
        } else {
            for s in scan.sessions { add(Text.sessionTitle(s), to: sub) }
        }
        let parent = NSMenuItem(title: "Claude sessions (\(scan.sessions.count))", action: nil, keyEquivalent: "")
        parent.submenu = sub
        menu.addItem(parent)
        menu.addItem(.separator())
        let login = NSMenuItem(title: "Launch at login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.target = self
        switch SMAppService.mainApp.status {
        case .enabled: login.state = .on
        case .requiresApproval: login.state = .mixed; login.title = "Launch at login (approve in System Settings)"
        default: login.state = .off
        }
        menu.addItem(login)
        add("About Keep Awake", action: #selector(showAbout))
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit Keep Awake", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    /// Launch at login is on by default: on the first launch from /Applications or ~/Applications the app registers itself once.
    /// The flag is kept in state.json, so unticking the menu item is never undone. A copy run from elsewhere (build/, swift run)
    /// is not registered, so a login item never points at a bundle that build-app.sh deletes.
    private func enableLaunchAtLoginOnce() {
        guard state.launchAtLoginDefaultApplied != true else { return }
        let path = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let installed = ["/Applications/", NSHomeDirectory() + "/Applications/"].contains { path.hasPrefix($0) } && path.hasSuffix(".app")
        guard installed else { return }
        let s = SMAppService.mainApp
        do {
            if s.status != .enabled { try s.register() }
            NSLog("KeepAwake: launch at login on (default), status \(s.status.rawValue)")
            state.launchAtLoginDefaultApplied = true   // only after success, so a failure is retried next launch
            saveState()
        } catch { NSLog("KeepAwake: launch at login failed: \(error.localizedDescription)") }
    }

    /// Registers / unregisters this app bundle as a login item (macOS 13+ SMAppService).
    @objc private func toggleLaunchAtLogin() {
        let s = SMAppService.mainApp
        do {
            switch s.status {
            case .enabled: try s.unregister()
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default:
                try s.register()
                if s.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch {
            NSLog("KeepAwake: launch at login failed: \(error.localizedDescription)")
        }
    }

    @objc private func showAbout() {
        let center = NSMutableParagraphStyle(); center.alignment = .center
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: center]
        let credits = NSMutableAttributedString()
        let mark = NSTextAttachment(); mark.image = claudeMark(size: 14)
        mark.bounds = NSRect(x: 0, y: (font.capHeight - 14) / 2, width: 14, height: 14)   // centred on the text line
        credits.append(NSAttributedString(string: "Created by Claude ", attributes: attrs))
        credits.append(NSAttributedString(attachment: mark))
        credits.append(NSAttributedString(string: "\nTamir Sagi\n© 2026", attributes: attrs))
        credits.addAttribute(.paragraphStyle, value: center, range: NSRange(location: 0, length: credits.length))
        NSApp.activate(ignoringOtherApps: true)   // a menu bar (LSUIElement) app must come forward, or the panel opens behind other windows
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    /// A Claude-style spark drawn in code (rounded rays in Claude's terracotta); no logo file ships with the app.
    private func claudeMark(size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            let c = NSPoint(x: r.midX, y: r.midY), rays = 12
            NSColor(srgbRed: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255, alpha: 1).setStroke()
            for k in 0..<rays {
                let a = CGFloat(k) * 2 * .pi / CGFloat(rays)
                let len = r.width / 2 * (k % 2 == 0 ? 0.92 : 0.7)   // alternate long and short rays
                let p = NSBezierPath(); p.lineWidth = r.width * 0.11; p.lineCapStyle = .round
                p.move(to: NSPoint(x: c.x + cos(a) * r.width * 0.08, y: c.y + sin(a) * r.width * 0.08))
                p.line(to: NSPoint(x: c.x + cos(a) * len, y: c.y + sin(a) * len))
                p.stroke()
            }
            return true
        }
    }

    @objc private func pick(_ sender: NSMenuItem) {
        guard let info = sender.representedObject as? [String: Any],
              let raw = info["mode"] as? String, let mode = Mode(rawValue: raw) else { return }
        state = state.selecting(mode, minutes: info["minutes"] as? Int, now: Date())
        saveState()
        refresh()
    }
}

let app = NSApplication.shared
let controller = AppController()
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
