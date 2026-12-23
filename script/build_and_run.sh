#!/bin/bash
# NAS Guy — the single project-local entry point for stopping, building,
# staging, launching, and verifying the app.
#
#   ./script/build_and_run.sh              Stop NASGuy, build (Release, Apple silicon), stage
#                                          dist/NAS Guy.app, install it to /Applications,
#                                          and launch the installed copy with `open -n`.
#   ./script/build_and_run.sh --verify     Same, then confirm the NASGuy process stays alive
#                                          as a regular foreground app with a window.
#   ./script/build_and_run.sh --logs       Same, then stream NAS Guy's unified log output.
#   ./script/build_and_run.sh --telemetry  Same, then stream NAS Guy's own subsystem at debug
#                                          level. Local only — nothing is uploaded anywhere.
#   ./script/build_and_run.sh --debug      Build the Debug configuration, launch it, and attach LLDB.
#
# Extra options:
#   --configuration Debug|Release   Override the build configuration.
#   --fixture <mode>                Launch with deterministic fixture data (Debug builds only):
#                                   standard | offline | warnings | transfers | limitedPermissions
#   --onboarding                    With --fixture: start at first-run onboarding.
#   --no-install                    Launch from dist/ without installing to /Applications.
#   --test                          Run the unit tests instead of launching.
#   --ui-test                       Run the UI tests instead of launching.
#
# Build products live in ./build/DerivedData.noindex; the staged app is ./dist/NAS Guy.app
# (dist is a link into build/dist.noindex). Folders ending in .noindex are skipped by
# Spotlight, so only the installed copy shows up in search and Launchpad.
# Release builds are installed to /Applications/NAS Guy.app (replacing the previous
# copy); Debug and fixture builds always run from dist/ and never touch /Applications.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

APP_NAME="NAS Guy"
PROCESS="NASGuy"
BUNDLE_ID="com.macloving.nasguy"
PROJECT="NASGuy.xcodeproj"
SCHEME="NASGuy"
DERIVED="${NASGUY_DERIVED_DATA:-$ROOT/build/DerivedData.noindex}"
DIST="$ROOT/dist"
DIST_STORE="$ROOT/build/dist.noindex"
STAGED="$DIST/$APP_NAME.app"
INSTALLED="/Applications/$APP_NAME.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
LOG_DIR="$ROOT/build"
mkdir -p "$LOG_DIR" "$DIST_STORE"
# dist/ points into the unindexed store; replace an older real dist/ folder once.
if [[ -d "$DIST" && ! -L "$DIST" ]]; then
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$DIST/$APP_NAME.app" >/dev/null 2>&1 || true
  rm -rf "$DIST"
fi
[[ -L "$DIST" ]] || ln -s "build/dist.noindex" "$DIST"

# Automatic signing: let xcodebuild create or refresh signing
# assets, authenticating with the App Store Connect API key when it's installed.
# -scmProvider xcode: fetch Swift packages with Xcode's git and saved accounts
# (MaclovingKit is a private repo the command-line git login can't see).
XCODE_SIGNING=(-allowProvisioningUpdates -scmProvider xcode)

CONFIGURATION="Release"
MODE="run"
FIXTURE=""
ONBOARDING=0
INSTALL=1
while [[ $# -gt 0 ]]; do
  case "$1" in
    --verify) MODE="verify" ;;
    --logs) MODE="logs" ;;
    --telemetry) MODE="telemetry" ;;
    --debug) MODE="debug"; CONFIGURATION="Debug" ;;
    --test) MODE="test" ;;
    --ui-test) MODE="ui-test" ;;
    --configuration) shift; CONFIGURATION="${1:?--configuration needs a value}" ;;
    --fixture) shift; FIXTURE="${1:?--fixture needs a mode}" ;;
    --onboarding) ONBOARDING=1 ;;
    --no-install) INSTALL=0 ;;
    -h|--help) awk 'NR > 1 && /^#/ { print; next } NR > 1 { exit }' "$0"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

if [[ -n "$FIXTURE" && "$CONFIGURATION" != "Debug" ]]; then
  echo "▸ Fixture mode exists only in Debug builds; switching to the Debug configuration"
  CONFIGURATION="Debug"
fi

run_tests() {
  local only="$1" logfile="$2"
  echo "▸ Running $only"
  set +e
  xcodebuild test -project "$PROJECT" -scheme "$SCHEME" -configuration Debug -derivedDataPath "$DERIVED" "${XCODE_SIGNING[@]}" \
    -destination 'platform=macOS' -only-testing:"$only" > "$logfile" 2>&1
  local status=$?
  set -e
  grep -E "Executed [0-9]+ tests|Test Suite 'All tests'|error:|failed \(" "$logfile" | tail -40 || true
  if [[ $status -eq 0 ]]; then echo "✓ $only passed"; else echo "✗ $only failed — full log: ${logfile#$ROOT/}" >&2; fi
  return $status
}

if [[ "$MODE" == "test" ]]; then run_tests NASGuyTests "$LOG_DIR/last-test.log"; exit $?; fi
if [[ "$MODE" == "ui-test" ]]; then run_tests NASGuyUITests "$LOG_DIR/last-ui-test.log"; exit $?; fi

# 1. Stop any running copy: SIGTERM, then SIGKILL if it lingers. No Apple Events,
#    so this never raises a macOS automation or Accessibility prompt.
echo "▸ Stopping any running $PROCESS"
if pgrep -x "$PROCESS" >/dev/null 2>&1; then
  pkill -TERM -x "$PROCESS" >/dev/null 2>&1 || true
  for _ in $(seq 1 50); do pgrep -x "$PROCESS" >/dev/null 2>&1 || break; sleep 0.1; done
  pkill -KILL -x "$PROCESS" >/dev/null 2>&1 || true
  for _ in $(seq 1 30); do pgrep -x "$PROCESS" >/dev/null 2>&1 || break; sleep 0.1; done
fi

# 2. Build current source.
echo "▸ Building $APP_NAME ($CONFIGURATION)"
BUILD_LOG="$LOG_DIR/last-build.log"
set +e
xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration "$CONFIGURATION" \
  -derivedDataPath "$DERIVED" -destination 'generic/platform=macOS' "${XCODE_SIGNING[@]}" build > "$BUILD_LOG" 2>&1
STATUS=$?
set -e
if [[ $STATUS -ne 0 ]]; then
  grep -E "error:" "$BUILD_LOG" | sort -u | head -40 >&2 || true
  echo "✗ Build failed. Full log: ${BUILD_LOG#$ROOT/}" >&2
  exit $STATUS
fi
BUILT="$DERIVED/Build/Products/$CONFIGURATION/$APP_NAME.app"
if [[ ! -d "$BUILT" ]]; then
  echo "✗ Build reported success but $BUILT is missing" >&2
  exit 1
fi
WARNINGS=$( { grep -E "warning:" "$BUILD_LOG" || true; } | { grep -v appintentsmetadataprocessor || true; } | sort -u | wc -l | tr -d ' ')
echo "✓ Build succeeded ($WARNINGS warnings)"

# 3–4. Stage a real bundle, preserving resources, icon, Info.plist, entitlements, and signature.
echo "▸ Staging ${STAGED#$ROOT/}"
rm -rf "$STAGED"
ditto "$BUILT" "$STAGED"
EXECUTABLE=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$STAGED/Contents/Info.plist")
if [[ "$EXECUTABLE" != "$PROCESS" ]]; then
  echo "✗ Unexpected executable name: $EXECUTABLE" >&2
  exit 1
fi
codesign --verify --strict "$STAGED" 2>/dev/null && echo "  ✓ Signature valid ($(codesign -dvv "$STAGED" 2>&1 | sed -n 's/^Authority=//p' | head -1))" || echo "  ! Signature check failed" >&2
if codesign -d --entitlements - "$STAGED" 2>/dev/null | grep -q "com.apple.security.app-sandbox"; then echo "  ✓ App Sandbox entitlement present"; fi
if [[ -f "$STAGED/Contents/Resources/AppIcon.icns" || -f "$STAGED/Contents/Resources/Assets.car" ]]; then echo "  ✓ Icon resources present"; fi
echo "  Architectures: $(lipo -archs "$STAGED/Contents/MacOS/$PROCESS" 2>/dev/null || echo unknown)"

# 5. Install Release builds to /Applications: copy beside the old bundle, then swap,
#    so a failed copy never leaves Applications without a working app.
LAUNCH_TARGET="$STAGED"
if [[ $INSTALL -eq 1 && "$CONFIGURATION" == "Release" && -z "$FIXTURE" ]]; then
  echo "▸ Installing to $INSTALLED"
  TEMP_INSTALL="/Applications/.$APP_NAME.installing.app"
  rm -rf "$TEMP_INSTALL"
  if ditto "$STAGED" "$TEMP_INSTALL" && codesign --verify --strict "$TEMP_INSTALL" 2>/dev/null; then
    rm -rf "$INSTALLED"
    mv "$TEMP_INSTALL" "$INSTALLED"
    # A fresh modification date makes Finder and the Dock reload the icon.
    touch "$INSTALLED"
    "$LSREGISTER" -f "$INSTALLED" >/dev/null 2>&1 || true
    # Keep Spotlight/Launchpad/Open With pointing at the installed copy only.
    "$LSREGISTER" -u "$STAGED" >/dev/null 2>&1 || true
    LAUNCH_TARGET="$INSTALLED"
    echo "  ✓ Installed (version $(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$INSTALLED/Contents/Info.plist"))"
  else
    rm -rf "$TEMP_INSTALL"
    echo "  ! Couldn't install to /Applications (is the folder writable?); launching from dist/ instead" >&2
  fi
fi

# 6. Launch as a normal app.
LAUNCH_ARGS=()
if [[ -n "$FIXTURE" ]]; then
  LAUNCH_ARGS+=(--args -NASGuyFixtureMode "$FIXTURE")
  if [[ $ONBOARDING -eq 1 ]]; then LAUNCH_ARGS+=(-NASGuyFixtureOnboarding YES); fi
  if [[ -n "${NASGUY_EXTRA_ARGS:-}" ]]; then
    # shellcheck disable=SC2206
    EXTRA=($NASGUY_EXTRA_ARGS)
    LAUNCH_ARGS+=("${EXTRA[@]}")
  fi
fi
echo "▸ Launching $APP_NAME${FIXTURE:+ (fixture: $FIXTURE)}"
/usr/bin/open -n "$LAUNCH_TARGET" ${LAUNCH_ARGS[@]+"${LAUNCH_ARGS[@]}"}

PID=""
for _ in $(seq 1 100); do
  PID=$(pgrep -nx "$PROCESS" || true)
  [[ -n "$PID" ]] && break
  sleep 0.1
done
if [[ -z "$PID" ]]; then
  echo "✗ $PROCESS did not start" >&2
  exit 1
fi
echo "✓ $PROCESS is running (pid $PID)"

case "$MODE" in
  verify)
    echo "▸ Verifying"
    FAIL=0
    check() { if eval "$2"; then echo "  ✓ $1"; else echo "  ✗ $1"; FAIL=1; fi; }
    sleep 3
    check "Process is still alive after launch" "kill -0 $PID 2>/dev/null"
    TYPE=""
    for _ in $(seq 1 30); do
      TYPE=$(lsappinfo info -only ApplicationType -app "$BUNDLE_ID" 2>/dev/null || true)
      [[ "$TYPE" == *Foreground* ]] && break
      sleep 0.2
    done
    check "Runs as a regular foreground (Dock) app" "[[ \"\$TYPE\" == *Foreground* ]]"
    WINDOWS=0
    for _ in $(seq 1 20); do
      WINDOWS=$(swift -e 'import CoreGraphics; let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []; print(list.filter { ($0["kCGWindowOwnerName"] as? String) == "NAS Guy" && ($0["kCGWindowLayer"] as? Int) == 0 }.count)' 2>/dev/null || echo 0)
      [[ "$WINDOWS" -gt 0 ]] && break
      sleep 0.5
    done
    check "Has a visible main window ($WINDOWS)" "[[ \"\$WINDOWS\" -gt 0 ]]"
    sleep 2
    check "Process still alive after settling" "kill -0 $PID 2>/dev/null"
    if [[ $FAIL -eq 0 ]]; then
      RUNNING_PATH=$(ps -o comm= -p "$PID" 2>/dev/null | sed 's|/Contents/MacOS/.*||')
      echo "✓ Verification passed: ${RUNNING_PATH:-$LAUNCH_TARGET} is running."
    else
      echo "✗ Verification failed" >&2
      exit 1
    fi
    ;;
  logs)
    echo "▸ Streaming logs (Ctrl-C to stop)"
    exec log stream --style compact --process "$PROCESS"
    ;;
  telemetry)
    echo "▸ Streaming NAS Guy subsystem logs at debug level (local only; Ctrl-C to stop)"
    exec log stream --style compact --level debug --predicate "subsystem == \"$BUNDLE_ID\""
    ;;
  debug)
    echo "▸ Attaching LLDB to pid $PID"
    exec lldb -p "$PID"
    ;;
esac
