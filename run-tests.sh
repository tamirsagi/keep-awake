#!/bin/bash
# Runs `swift test`. Under Command Line Tools only (no Xcode) the Swift Testing framework
# is not on SwiftPM's default search path, so add it explicitly. Harmless with full Xcode.
set -euo pipefail
cd "$(dirname "$0")"
D=/Library/Developer/CommandLineTools/Library/Developer
if [ -d "$D/Frameworks/Testing.framework" ] && ! xcode-select -p | grep -q Xcode.app; then
  exec swift test -Xswiftc -F -Xswiftc "$D/Frameworks" -Xlinker -F -Xlinker "$D/Frameworks" \
    -Xlinker -rpath -Xlinker "$D/Frameworks" -Xlinker -rpath -Xlinker "$D/usr/lib" "$@"
fi
exec swift test "$@"
