#!/bin/bash
# Builds the installer: dist/Keep-Awake.dmg (compressed, read-only) holding "Keep Awake.app",
# an Applications link to drag onto, and "Read me first.txt". Runs build-app.sh first.
set -euo pipefail
cd "$(dirname "$0")"
./build-app.sh
APP="build/Keep Awake.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Keep Awake.app"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/Read me first.txt" <<EOF
Keep Awake $VERSION — menu bar app that keeps your Mac from sleeping while Claude Code works

INSTALL
1. Drag "Keep Awake" onto the Applications folder in this window.
2. The app is not signed by Apple, so the first launch is blocked. Open Terminal and run:
       xattr -dr com.apple.quarantine "/Applications/Keep Awake.app"
   then open the app from Applications (or right-click it > Open > Open).
3. A cup appears in the menu bar. There is no Dock icon.
4. It starts at login by default (menu > Launch at login). If macOS asks, approve it in
   System Settings > General > Login Items.

MENU
- Status line: whether the Mac is being kept awake, and why.
- Last locked: when the screen was last locked / unlocked (recorded only while the app runs).
- Modes: Auto (hold while Claude sessions are busy, the default), On until turned off,
  On for 15 minutes / 1 hour / 2 hours (then back to the previous mode), Off.
- Claude sessions: the live Claude Code sessions and their state.
- Keep awake with lid closed: a submenu, Off by default; choices: On power only, On battery only, On power
  and battery. The first choice other than Off asks once for an admin password to allow
  "pmset -a disablesleep" without a password; the Mac then stays awake with the lid closed while the hold is on
  and the choice matches the power source (AC or battery).
  Turning it off asks once more to remove that rule. Needs an admin account.
- Launch at login: tick to start with your Mac (on by default once installed in Applications).
- About Keep Awake, Quit Keep Awake (releases the hold).

NEEDS
- macOS 13 or newer.

WHAT IT CHANGES
- A power assertion (stops idle system sleep; the display may still sleep and the screen may still lock).
- Its state file: ~/Library/Application Support/KeepAwake/state.json
- With lid-closed on: /etc/sudoers.d/keep-awake (one rule, only for pmset disablesleep 1/0) and the system "disablesleep" setting while the hold is on.
- A login item for the app (menu > Launch at login to turn it off).

LIMITS
- With "Keep awake with lid closed" off, closing the lid sleeps the Mac unless it is on power with an external
  display (clamshell mode). With it on, a Mac in a bag stays awake (and warm) while the hold is on.
- If the app crashes while the hold is on, sleep stays disabled until the app starts again; to fix it by hand:
  sudo pmset -a disablesleep 0
- It relies on the undocumented ~/.claude/sessions files, which may change in any Claude Code release.
- Not notarized.
EOF
mkdir -p dist
rm -f dist/Keep-Awake.dmg
hdiutil create -volname "Keep Awake" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov dist/Keep-Awake.dmg >/dev/null
hdiutil verify dist/Keep-Awake.dmg >/dev/null
echo "Built dist/Keep-Awake.dmg ($VERSION)"
