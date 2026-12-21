#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
name="Chaotic Fingers"
app="$PWD/build/dd/Build/Products/Debug/$name.app"
pkill -x "$name" || true
xcodebuild -quiet -project ChaoticFingers.xcodeproj -scheme ChaoticFingers \
    -configuration Debug -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath build/dd build
case "${1:-run}" in
    run) open -n "$app" ;;
    --debug) lldb -- "$app/Contents/MacOS/$name" ;;
    --logs) open -n "$app"; /usr/bin/log stream --info --style compact --predicate "process == \"$name\"" ;;
    --telemetry) open -n "$app"; /usr/bin/log stream --info --style compact --predicate 'subsystem == "com.rajeevranjan.ChaoticFingers"' ;;
    --verify) open -n "$app"; sleep 1; pgrep -x "$name" ;;
    *) echo "usage: $0 [run|--debug|--logs|--telemetry|--verify]" >&2; exit 2 ;;
esac
