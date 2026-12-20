# Keep Awake (macOS)

Menu-bar app that stops idle **system** sleep (display may still sleep, screen may still lock) while
Claude Code sessions are busy. Behaviour is defined in `../SPEC.md`.

Modes: Auto (default), On until turned off, On for 15 min / 1 h / 2 h (then back to the previous mode), Off.
The menu shows the status, the last screen lock/unlock, and the live Claude sessions.

## Build, run, test

```sh
./build-app.sh              # swift build -c release + build/Keep Awake.app (ad-hoc signed)
open "build/Keep Awake.app" # or run build/Keep\ Awake.app/Contents/MacOS/KeepAwake
./make-dmg.sh               # builds the installer dist/Keep-Awake.dmg (app, Applications link, "Read me first.txt")
./run-tests.sh              # swift test (adds Swift Testing flags when only Command Line Tools are installed)
```

Check the hold: `pmset -g assertions | grep -i "Keep Awake"`. Quit from the menu; the hold is released on quit.
State is stored in `~/Library/Application Support/KeepAwake/state.json`.

**About Keep Awake** (menu item, above Quit) opens the standard About panel: icon, name, version (from `Info.plist`) and credits ("Created by Claude" followed by a Claude spark, then Tamir Sagi and © 2026).

**Launch at login** (menu item, above About) is on by default: the first launch from `/Applications` or `~/Applications` registers the app as a login item (`SMAppService`, macOS 13+) once; this is remembered as `launchAtLoginDefaultApplied` in `state.json`, so turning it off sticks. Copies run from `build/` are never registered. If macOS needs approval the item shows "(approve in System Settings)" (System Settings > General > Login Items).

Layout: `Sources/KeepAwakeCore` (pure logic, tested), `Sources/KeepAwake` (AppKit, IOKit, folder watcher).

## Icon

`Resources/AppIcon.icns` is drawn by `scripts/make-icon.swift` (a white cup and saucer on an amber/brown tile); `build-app.sh` copies it into the app and sets `CFBundleIconFile`. To redraw it:

```sh
swiftc scripts/make-icon.swift -o /tmp/make-icon && /tmp/make-icon /tmp/icon.png
mkdir -p /tmp/AppIcon.iconset && for s in 16 32 128 256 512; do
  sips -z $s $s /tmp/icon.png --out /tmp/AppIcon.iconset/icon_${s}x${s}.png
  sips -z $((s*2)) $((s*2)) /tmp/icon.png --out /tmp/AppIcon.iconset/icon_${s}x${s}@2x.png
done
iconutil -c icns /tmp/AppIcon.iconset -o Resources/AppIcon.icns
```

## DMG

`./make-dmg.sh` runs `build-app.sh`, then packs `Keep Awake.app`, an Applications link and `Read me first.txt` (install steps incl. the `xattr` quarantine command, menu, needs, limits) into `dist/Keep-Awake.dmg` (UDZO) and runs `hdiutil verify`. `dist/` is git-ignored.

## Lid closed

Submenu **Keep awake with lid closed** with four radio items: **Off** (default), **On power only**, **On battery only**, **On power and battery**; saved as `lidMode` (`off|ac|dc|both`) in `state.json` (an old `lidClosedAware` true/false is read as `both`/`off`). `disablesleep` is global, so the app watches the power source (IOKit notification plus the 5 s poll) and the mode applies now when it is `both`, or `ac` on power, or `dc` on battery; when the power source changes so the mode stops applying, it runs `disablesleep 0` at once. When the mode does not match the current source the menu shows `Lid closed: not applied on battery|power`. Changing lid-close sleep needs root (`pmset -a disablesleep 1|0`), so picking the first mode other than Off asks **once** for an admin password (`osascript ... with administrator privileges`) and installs `/etc/sudoers.d/keep-awake` (checked with `visudo -cf`, root:wheel 0440), which lets only your user run exactly `pmset -a disablesleep 1` and `... 0` without a password. After that the app runs `sudo -n /usr/bin/pmset -a disablesleep 1|0` silently: 1 while the hold is taken and the mode applies, 0 when either stops, or the app quits. Picking Off sets 0 and asks once to remove the rule. Cancelling the prompt or not being an admin leaves the mode off and the menu shows `Lid closed: needs an admin account`. With Off the menu shows the clamshell hint (power + external display).

Risks: a Mac in a bag stays awake (and warm) while the hold is on. `lidSleepDisabled` is saved in `state.json` before disabling sleep, so a crash is repaired at the next app start; by hand: `sudo pmset -a disablesleep 0`.

## Limits

- Reads `~/.claude/sessions/*.json` (or `$CLAUDE_CONFIG_DIR/sessions`): undocumented Claude Code internals that may change in any release.
- The folder watcher fires on directory entry changes only; in-place edits of a session file are picked up by the 5 s poll.
- Lid closed: see below. With the option off, the Mac stays awake with the lid closed only in clamshell mode (on power with an external display).
- Lock/unlock times are recorded only while the app runs.
- Unsigned (ad-hoc signature only), no notarization.
