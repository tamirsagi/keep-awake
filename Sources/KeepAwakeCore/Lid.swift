import Foundation

/// Pure parts of the "keep awake with lid closed" option (macOS: pmset disablesleep via a sudoers rule).
public enum DisableFailure: Equatable { case retry, fallBackToOff }
public enum LidAction: Equatable { case none, disable, restore, clearFlag }

public enum Lid {
    public static let sudoersPath = "/etc/sudoers.d/keep-awake"
    public static let hintOff = "Lid closed: stays awake only on power with an external display"
    public static let hintNeedsAdmin = "Lid closed: needs an admin account"
    public static let hintRestoreFailed = "Lid closed: couldn't restore sleep"
    public static let hintRetrying = "Lid closed: couldn't apply, retrying"
    public static let hintRuleRemains = "Lid closed: admin rule still installed"

    /// Only plain account names are allowed into the sudoers file.
    public static func isValidUser(_ u: String) -> Bool {
        !u.isEmpty && u.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil
    }

    /// The single sudoers line, or nil when the user name is not safe.
    public static func sudoersLine(user: String) -> String? {
        guard isValidUser(user) else { return nil }
        return "\(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0"
    }

    /// Escapes text for an AppleScript double-quoted string.
    public static func appleScriptEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// One privileged shell script: write a temp file, check it with visudo, install root:wheel 0440. Aborts if visudo fails.
    public static func installScript(user: String) -> String? {
        guard let line = sudoersLine(user: user) else { return nil }
        return "/bin/mkdir -p /etc/sudoers.d && T=$(/usr/bin/mktemp /tmp/keepawake-sudoers.XXXXXX) && /usr/bin/printf '%s\\n' '\(line)' > \"$T\" "
            + "&& /usr/sbin/visudo -cf \"$T\" && /usr/sbin/chown root:wheel \"$T\" && /bin/chmod 0440 \"$T\" "
            + "&& /bin/mv \"$T\" \(sudoersPath) || { /bin/rm -f \"$T\"; exit 1; }"
    }

    public static let removeScript = "/bin/rm -f \(sudoersPath)"

    /// The osascript argument that runs `script` with an admin prompt.
    public static func appleScript(running script: String) -> String {
        "do shell script \"\(appleScriptEscape(script))\" with administrator privileges"
    }

    /// A failed `disablesleep 1` with the rule file present is transient (sudo -n never prompts): keep the mode and retry.
    /// Without the rule file nothing can work: fall back to Off.
    public static func disableFailure(ruleExists: Bool) -> DisableFailure { ruleExists ? .retry : .fallBackToOff }

    /// Whether the lid mode applies now (disablesleep is global, so the app follows the power source).
    public static func modeApplies(_ mode: LidMode, onAC: Bool) -> Bool {
        switch mode {
        case .off: return false
        case .ac: return onAC
        case .dc: return !onAC
        case .both: return true
        }
    }

    /// Hint shown when the chosen mode does not match the current power source.
    public static func hintNotApplied(_ mode: LidMode, onAC: Bool) -> String? {
        switch (mode, onAC) {
        case (.ac, false): return "Lid closed: not applied on battery"
        case (.dc, true): return "Lid closed: not applied on power"
        default: return nil
        }
    }

    /// Reads `SleepDisabled` from `pmset -g` output. The line is absent when sleep is not disabled.
    public static func parseSleepDisabled(_ output: String) -> Bool {
        for raw in output.split(whereSeparator: \.isNewline) {
            let parts = raw.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count >= 2, parts[0] == "SleepDisabled" { return parts[1] == "1" }
        }
        return false
    }

    /// What to do with `pmset disablesleep` now. `flag` is the persisted lidSleepDisabled, `realDisabled` the value read
    /// from `pmset -g` (nil = unknown), `ruleExists` whether the sudoers file is present (without it sudo -n only fails).
    public static func action(optionOn: Bool, holding: Bool, flag: Bool,
                              realDisabled: Bool? = nil, ruleExists: Bool = true) -> LidAction {
        if optionOn && holding {
            if !flag || realDisabled == false { return .disable }
            return .none
        }
        if flag && realDisabled == false { return .clearFlag }
        if (flag || realDisabled == true) && ruleExists { return .restore }
        return .none
    }
}
