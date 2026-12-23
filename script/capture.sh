#!/bin/bash
# NAS Guy — capture a screenshot of the Debug build running fixture data.
#
#   ./script/capture.sh <out.png> [launch arguments…]
#
# Launches a separate fixture instance in the background (it never takes keyboard
# focus), waits, captures only that instance's window with `screencapture -l`, and
# quits it. No UI scripting, so no Accessibility or automation permission is needed.
#
# Environment:
#   MODE=<fixture>   standard (default) | offline | warnings | transfers | limitedPermissions
#   WAIT=<seconds>   time to settle before capturing (default 4)
#   TITLE=<text>     capture the window whose title contains <text> (default: the largest)
#   KEEP=1           leave the instance running afterwards
#
# Size the window with -NASGuyWindowSize WxH; open states with -NASGuySection,
# -NASGuyPath, -NASGuySelect, -NASGuyShowSheet, -NASGuySettingsTab,
# -NASGuySettingsSearch, -NASGuySettingsOpen, -NASGuyTorrent, -NASGuyTorrentTab, -NASGuyTabs,
# -NASGuyAppearance.
# Build the Debug app first (it lives in build/DerivedData.noindex).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:?usage: capture.sh <out.png> [launch arguments…]}"; shift
APP="$ROOT/build/DerivedData.noindex/Build/Products/Debug/NAS Guy.app"
[[ -d "$APP" ]] || { echo "Build the Debug app first: $APP is missing" >&2; exit 1; }

quit_previews() {
  for pid in $(pgrep -f "DerivedData.noindex/Build/Products/Debug/NAS Guy.app/Contents/MacOS/NASGuy" || true); do
    kill "$pid" 2>/dev/null || true
  done
}

quit_previews
sleep 0.5
open -g -n "$APP" --args -ApplePersistenceIgnoreState YES -NASGuyFixtureMode "${MODE:-standard}" "$@"
sleep 1
PID=$(pgrep -nf "DerivedData.noindex/Build/Products/Debug/NAS Guy.app/Contents/MacOS/NASGuy" || true)
[[ -n "$PID" ]] || { echo "The preview didn't start" >&2; exit 1; }
sleep "${WAIT:-4}"

WINDOW=$(PID="$PID" TITLE="${TITLE:-}" swift -e '
import CoreGraphics
import Foundation
let env = ProcessInfo.processInfo.environment
let pid = Int(env["PID"] ?? "") ?? -1
let title = env["TITLE"] ?? ""
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
let mine = list.filter { ($0["kCGWindowOwnerPID"] as? Int) == pid && ($0["kCGWindowLayer"] as? Int) == 0 }
func area(_ w: [String: Any]) -> Double {
    let b = w["kCGWindowBounds"] as? [String: Any] ?? [:]
    return (b["Width"] as? Double ?? 0) * (b["Height"] as? Double ?? 0)
}
let pick = title.isEmpty ? mine.max { area($0) < area($1) }
                         : mine.first { ($0["kCGWindowName"] as? String ?? "").contains(title) }
if let pick, let number = pick["kCGWindowNumber"] as? Int { print(number) }
' 2>/dev/null || true)

if [[ -z "$WINDOW" ]]; then
  echo "No matching window${TITLE:+ titled \"$TITLE\"}" >&2
  [[ -n "${KEEP:-}" ]] || kill "$PID" 2>/dev/null || true
  exit 1
fi
screencapture -x -o -l "$WINDOW" "$OUT"
echo "captured $OUT"
[[ -n "${KEEP:-}" ]] || kill "$PID" 2>/dev/null || true
