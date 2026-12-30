#!/bin/bash
# tvOS (Apple TV) build script for Pylux. Modelled on ios/build.sh; read this header first.
#
# ============================ HOW TO BUILD / RUN / READ LOGS ============================
#   ./build.sh doctor     Check prerequisites (Xcode, tvOS SDK, brew tools, submodules). Builds nothing.
#   ./build.sh lib        Build libchiaki + deps for Apple TV device AND simulator (CMake, ~5-10 min first time)
#   ./build.sh gen        Generate PyluxTV.xcodeproj from project.yml (XcodeGen)
#   ./build.sh sim        lib (if missing) + gen + build for the tvOS Simulator, install, launch, start logs
#   ./build.sh device     lib (if missing) + gen + build for a paired Apple TV, install, launch, start logs
#   ./build.sh logs       One-shot tail -n 200 of logs/pyluxtv.log (never streams, never hangs)
#   ./build.sh stop-logs  Stop the background log capture
#   ./build.sh clean      Remove CMake build trees, DerivedData and the generated project
#
# Env knobs:
#   PYLUX_FULL_BUILD=1          Rebuild the C library first (needed whenever lib/ changed)
#   PYLUX_TV_TEAM_ID=XXXXXXXXXX Apple Developer Team ID for device builds (a free "Personal Team" works;
#                               find it in Xcode > Settings > Accounts, or leave unset and pick the team
#                               once in Xcode > PyluxTV target > Signing & Capabilities)
#   PYLUX_TV_BUNDLE_ID=...      Bundle identifier (default local.pylux.tv). Free provisioning needs an ID
#                               that no other team has claimed, so change it if signing complains.
#   PYLUX_TV_DEVICE_ID=...      xcodebuild destination id of the Apple TV (default: first paired Apple TV)
#   PYLUX_TV_SIM_NAME=...       Simulator device name (default: first available "Apple TV" simulator)
#   PYLUX_XCODE_CONFIGURATION=Release   Default Debug
#   PYLUX_XCODE_QUIET=1         Pass -quiet to xcodebuild
#   PYLUX_LOG_MINUTES=N         Background log capture auto-stops after N minutes (default 20)
#
# Logs: every launch starts a BACKGROUND capture into ONE fixed file (logs/pyluxtv.log) and returns.
#   Simulator: `simctl spawn booted log stream` filtered to the app's os_log subsystem.
#   Device:    the app is launched with `devicectl ... --console`, which streams os_log over the same
#              CoreDevice channel installs use (network pairing is enough; Apple TV has no USB anyway).
#              Logs therefore flow from APP LAUNCH; relaunch to re-capture. Never TERM the capture pid
#              (devicectl forwards signals to the app) -- use `./build.sh stop-logs`.
#
# Prerequisites: Xcode with the tvOS platform installed, Homebrew (cmake ninja protobuf python xcodegen).
# =========================================================================================

set -e

MODE="${1:-sim}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
IOS_DIR="$REPO_ROOT/ios"
TOOLCHAIN_URL="https://raw.githubusercontent.com/leetal/ios-cmake/master/ios.toolchain.cmake"
TOOLCHAIN_FILE="$SCRIPT_DIR/ios.toolchain.cmake"
PROJECT="$SCRIPT_DIR/PyluxTV.xcodeproj"
SCHEME="PyluxTV"
BUNDLE_ID="${PYLUX_TV_BUNDLE_ID:-local.pylux.tv}"
CONFIGURATION="${PYLUX_XCODE_CONFIGURATION:-Debug}"
DERIVED="$SCRIPT_DIR/build-derived"
BUILD_DEVICE="$SCRIPT_DIR/build-appletvos"
BUILD_SIM="$SCRIPT_DIR/build-appletvsimulator"
LOG_DIR="$SCRIPT_DIR/logs"
LOG_FILE="$LOG_DIR/pyluxtv.log"
LOG_PID_FILE="$LOG_DIR/pyluxtv-capture.pid"
LOG_MINUTES="${PYLUX_LOG_MINUTES:-20}"
# Minimum tvOS the C library is compiled for. The root CMakeLists.txt force-sets
# CMAKE_OSX_DEPLOYMENT_TARGET to 13.0 on every Apple platform; give the toolchain the SAME value so the
# two version-min flags agree (a mismatch makes clang emit "overriding option" driver warnings, which
# mbedTLS's -Werror could turn fatal). 13.0 is below the app's 17.0 target, which is all that matters.
TVOS_LIB_DEPLOYMENT_TARGET="13.0"

if [ "${PYLUX_XCODE_QUIET:-0}" = "1" ]; then
    XCODE_EXTRA=(-quiet)
else
    XCODE_EXTRA=()
fi

if [ "$(uname -m)" = "arm64" ]; then
    SIMULATOR_PLATFORM="SIMULATORARM64_TVOS"
    SIM_ARCH="arm64"
else
    SIMULATOR_PLATFORM="SIMULATOR_TVOS"
    SIM_ARCH="x86_64"
fi

# ---- Guard: forbid struct-offset-dependent chiaki inline setters in app code ----
# Same rule as ios/build.sh (read the comment there): Xcode compiles ObjC/Swift without the
# C library's CMake config, so the `static inline` session setters write to the wrong offset.
# The tvOS app compiles the iOS bridge sources too, so check both trees.
check_forbidden_inline_setters() {
    local forbidden="chiaki_session_set_event_cb|chiaki_session_set_video_sample_cb|chiaki_session_set_audio_sink|chiaki_session_set_haptics_sink|chiaki_session_ctrl_set_display_sink"
    local hits
    hits=$(grep -rnE "($forbidden)\(" "$IOS_DIR/Pylux" "$SCRIPT_DIR/PyluxTV" --include="*.m" --include="*.mm" --include="*.swift" 2>/dev/null | grep -v "_ex(" || true)
    if [ -n "$hits" ]; then
        echo "" >&2
        echo "BUILD BLOCKED: struct-offset-dependent chiaki inline setter called from app code:" >&2
        echo "$hits" >&2
        echo "Use the _ex wrapper from lib/src/ios_bridge_helpers.c instead (see ios/build.sh)." >&2
        exit 1
    fi
}

setup_path() {
    if ! command -v brew &>/dev/null; then
        echo "Homebrew not found. Install from https://brew.sh" >&2
        exit 1
    fi
    export PATH="$(brew --prefix)/bin:$(brew --prefix)/opt/protobuf@29/bin:$(brew --prefix)/opt/protobuf/bin:$(brew --prefix)/opt/python@3.12/bin:$(brew --prefix)/opt/python@3.11/bin:$(brew --prefix)/opt/python@3.10/bin:$PATH"
}

ensure_lib_tools() {
    setup_path
    local missing=()
    command -v cmake &>/dev/null || missing+=(cmake)
    command -v ninja &>/dev/null || missing+=(ninja)
    command -v protoc &>/dev/null || missing+=(protobuf@29)
    command -v python3 &>/dev/null || missing+=(python3)
    if [ ${#missing[@]} -gt 0 ]; then
        echo "Installing build dependencies via Homebrew: ${missing[*]}"
        brew install "${missing[@]}"
        setup_path
    fi
    if ! python3 -c "import google.protobuf" 2>/dev/null; then
        echo "Installing Python protobuf for the nanopb generator..."
        pip3 install --user --break-system-packages protobuf 2>/dev/null || pip3 install protobuf
    fi
    if [ ! -f "$TOOLCHAIN_FILE" ]; then
        # Reuse the copy ios/build.sh downloaded, if any, so both platforms use the same toolchain file.
        if [ -f "$IOS_DIR/ios.toolchain.cmake" ]; then
            cp "$IOS_DIR/ios.toolchain.cmake" "$TOOLCHAIN_FILE"
        else
            echo "Downloading ios.toolchain.cmake (leetal/ios-cmake)..."
            curl -fsSL -o "$TOOLCHAIN_FILE" "$TOOLCHAIN_URL"
        fi
    fi
}

ensure_xcodegen() {
    setup_path
    if ! command -v xcodegen &>/dev/null; then
        echo "Installing XcodeGen via Homebrew..."
        brew install xcodegen
    fi
}

check_submodules() {
    local ok=1
    for sm in third-party/nanopb third-party/jerasure third-party/gf-complete third-party/curl; do
        if [ -z "$(ls -A "$REPO_ROOT/$sm" 2>/dev/null)" ]; then
            echo "Missing submodule: $sm" >&2
            ok=0
        fi
    done
    if [ "$ok" = "0" ]; then
        echo "Run:  git -C \"$REPO_ROOT\" submodule update --init third-party/nanopb third-party/jerasure third-party/gf-complete third-party/curl" >&2
        return 1
    fi
}

# CMakeCache can pin an SDK path that an Xcode upgrade removed (same problem ios/build.sh handles).
drop_stale_cmake_build() {
    local dir="$1" cache="$1/CMakeCache.txt" line sysroot
    [ -f "$cache" ] || return 0
    line=$(grep '^CMAKE_OSX_SYSROOT:INTERNAL=' "$cache" 2>/dev/null | head -1) || return 0
    sysroot="${line#CMAKE_OSX_SYSROOT:INTERNAL=}"
    [ -n "$sysroot" ] || return 0
    if [ ! -d "$sysroot" ]; then
        echo "=== Removing stale $dir (cached SDK missing: $sysroot) ==="
        rm -rf "$dir"
    fi
}

create_combined_lib() {
    local build_dir="$1" output_path="$2"
    rm -f "$output_path"
    if ! find "$build_dir" -name "*.a" ! -name "libchiaki_complete.a" -print0 2>/dev/null | xargs -0 libtool -static -o "$output_path" 2>/dev/null; then
        echo "ERROR: libtool failed to create $output_path. Check that the CMake build completed." >&2
        exit 1
    fi
}

# The lib is configured from ios/CMakeLists.txt (CHIAKI_ENABLE_IOS=ON: lib only, mbedTLS, RUDP, FetchContent
# deps). Nothing in that configuration is iPhone-specific; only the toolchain PLATFORM differs for tvOS.
build_lib_one() {
    local platform="$1" build_dir="$2"
    drop_stale_cmake_build "$build_dir"
    echo "=== Building chiaki-lib for tvOS ($platform) ==="
    cmake -S "$IOS_DIR" -B "$build_dir" -G Ninja \
        -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN_FILE" \
        -DPLATFORM="$platform" \
        -DDEPLOYMENT_TARGET="$TVOS_LIB_DEPLOYMENT_TARGET" \
        -DCMAKE_BUILD_TYPE=Release \
        -DUSE_LIBIDN2=OFF \
        -DCURL_USE_LIBPSL=OFF \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5
    cmake --build "$build_dir" --config Release --target chiaki-lib
    create_combined_lib "$build_dir" "$build_dir/libchiaki_complete.a"
}

build_lib() {
    ensure_lib_tools
    check_submodules
    local which="${1:-all}"
    if [ "$which" = "all" ] || [ "$which" = "sim" ]; then
        build_lib_one "$SIMULATOR_PLATFORM" "$BUILD_SIM"
    fi
    if [ "$which" = "all" ] || [ "$which" = "device" ]; then
        build_lib_one "TVOS" "$BUILD_DEVICE"
    fi
}

ensure_lib() {
    local which="$1" dir
    if [ "$which" = "sim" ]; then dir="$BUILD_SIM"; else dir="$BUILD_DEVICE"; fi
    if [ "${PYLUX_FULL_BUILD:-0}" = "1" ] || [ ! -f "$dir/libchiaki_complete.a" ]; then
        build_lib "$which"
    else
        echo "=== Reusing $dir/libchiaki_complete.a (PYLUX_FULL_BUILD=1 to rebuild) ==="
    fi
}

generate_project() {
    ensure_xcodegen
    echo "=== Generating PyluxTV.xcodeproj (XcodeGen) ==="
    (cd "$SCRIPT_DIR" && xcodegen generate --spec project.yml --project .)
}

signing_args() {
    SIGN_ARGS=("PRODUCT_BUNDLE_IDENTIFIER=$BUNDLE_ID")
    if [ -n "${PYLUX_TV_TEAM_ID:-}" ]; then
        SIGN_ARGS+=("DEVELOPMENT_TEAM=$PYLUX_TV_TEAM_ID")
    fi
}

# ---- log capture ----------------------------------------------------------------------
stop_logs() {
    local killed=0
    if [ -f "$LOG_PID_FILE" ]; then
        local pid
        pid=$(cat "$LOG_PID_FILE" 2>/dev/null || true)
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            # SIGKILL, not TERM: a devicectl --console capture forwards catchable signals to the app.
            kill -9 "$pid" 2>/dev/null && killed=1
        fi
        rm -f "$LOG_PID_FILE"
    fi
    pkill -9 -f "devicectl device process launch.*--console.*$BUNDLE_ID" 2>/dev/null && killed=1 || true
    pkill -9 -f "simctl spawn .* log stream.*com.pylux.stream" 2>/dev/null && killed=1 || true
    [ "$killed" = "1" ] && echo "Stopped log capture" || true
}

arm_log_watchdog() {
    local pid="$1"
    disown "$pid" 2>/dev/null || true
    # Detached from the terminal's stdio (as in ios/build.sh) so `./build.sh sim | tail` doesn't block
    # for the whole auto-stop window.
    ( sleep $((LOG_MINUTES * 60)); kill -9 "$pid" 2>/dev/null || true; rm -f "$LOG_PID_FILE";
      printf '\n########## SESSION END (auto %s min) %s ##########\n' "$LOG_MINUTES" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$LOG_FILE" ) >/dev/null 2>&1 </dev/null &
    disown 2>/dev/null || true
}

start_sim_logs() {
    local udid="$1"
    mkdir -p "$LOG_DIR"
    stop_logs
    printf '\n########## SIMULATOR SESSION %s ##########\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$LOG_FILE"
    nohup xcrun simctl spawn "$udid" log stream --level debug --style compact \
        --predicate 'subsystem == "com.pylux.stream"' >> "$LOG_FILE" 2>&1 &
    local pid=$!
    echo "$pid" > "$LOG_PID_FILE"
    arm_log_watchdog "$pid"
    echo "Logs: $LOG_FILE   (./build.sh logs | tail -f $LOG_FILE)"
}

launch_device_with_logs() {
    local devicectl_id="$1"
    mkdir -p "$LOG_DIR"
    stop_logs
    printf '\n########## DEVICE SESSION %s (devicectl console) ##########\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$LOG_FILE"
    nohup xcrun devicectl device process launch --terminate-existing --console \
        -e '{"OS_ACTIVITY_DT_MODE":"YES"}' \
        --device "$devicectl_id" "$BUNDLE_ID" >> "$LOG_FILE" 2>&1 &
    local pid=$!
    echo "$pid" > "$LOG_PID_FILE"
    arm_log_watchdog "$pid"
    echo "Launched on device. Logs: $LOG_FILE   (./build.sh logs | tail -f $LOG_FILE)"
}

# ---- simulator ------------------------------------------------------------------------
resolve_simulator() {
    local line
    # Prefer an already-booted Apple TV simulator, else the named/first available one.
    line=$(xcrun simctl list devices available | grep "Apple TV" | grep "(Booted)" | head -1 || true)
    if [ -z "$line" ]; then
        if [ -n "${PYLUX_TV_SIM_NAME:-}" ]; then
            line=$(xcrun simctl list devices available | grep -F "$PYLUX_TV_SIM_NAME (" | head -1 || true)
        else
            line=$(xcrun simctl list devices available | grep "Apple TV" | head -1 || true)
        fi
    fi
    SIM_UDID=$(echo "$line" | grep -oE '[0-9A-F]{8}-([0-9A-F]{4}-){3}[0-9A-F]{12}' | head -1)
    if [ -z "$SIM_UDID" ]; then
        echo "ERROR: no Apple TV simulator found. Install the tvOS platform: Xcode > Settings > Components," >&2
        echo "       or run: xcodebuild -downloadPlatform tvOS" >&2
        exit 1
    fi
    if ! echo "$line" | grep -q "(Booted)"; then
        echo "=== Booting simulator $SIM_UDID ==="
        xcrun simctl boot "$SIM_UDID" || true
        open -a Simulator || true
    fi
}

run_sim() {
    check_forbidden_inline_setters
    ensure_lib sim
    generate_project
    resolve_simulator
    signing_args
    echo "=== Building PyluxTV for the tvOS Simulator ($CONFIGURATION) ==="
    xcodebuild -project "$PROJECT" -scheme "$SCHEME" -sdk appletvsimulator -configuration "$CONFIGURATION" build \
        -destination "platform=tvOS Simulator,id=$SIM_UDID" \
        -derivedDataPath "$DERIVED" \
        ARCHS="$SIM_ARCH" ONLY_ACTIVE_ARCH=YES \
        CODE_SIGNING_ALLOWED=NO \
        "${SIGN_ARGS[@]}" "${XCODE_EXTRA[@]}"
    local app="$DERIVED/Build/Products/$CONFIGURATION-appletvsimulator/PyluxTV.app"
    [ -d "$app" ] || { echo "ERROR: build product not found at $app" >&2; exit 1; }
    xcrun simctl install "$SIM_UDID" "$app"
    start_sim_logs "$SIM_UDID"
    xcrun simctl launch "$SIM_UDID" "$BUNDLE_ID"
    echo "Launched in simulator $SIM_UDID."
}

# ---- device ---------------------------------------------------------------------------
resolve_device() {
    if [ -n "${PYLUX_TV_DEVICE_ID:-}" ]; then
        DEVICE_UDID="$PYLUX_TV_DEVICE_ID"
    else
        # xcodebuild's own view of destinations (needs the generated project).
        local dest
        # "Any tvOS Device" (id dvtdevice-DVTAppleTVPlaceholder-...) is a placeholder, not a real box.
        dest=$(xcodebuild -project "$PROJECT" -scheme "$SCHEME" -showdestinations 2>/dev/null \
            | grep "platform:tvOS," | grep -v "Simulator" | grep "name:" | grep -vE 'Placeholder|Any tvOS Device' | head -1 || true)
        DEVICE_UDID=$(echo "$dest" | grep -oE 'id:[^,}]+' | head -1 | cut -d: -f2 | tr -d ' ')
    fi
    if [ -z "$DEVICE_UDID" ]; then
        echo "ERROR: no paired Apple TV found for xcodebuild." >&2
        echo "  1. Apple TV: Settings > Remotes and Devices > Remote App and Devices (leave this screen open)" >&2
        echo "  2. Mac (same network): Xcode > Window > Devices and Simulators > pair the Apple TV, enter the code" >&2
        echo "  3. Apple TV: Settings > Privacy & Security > Developer Mode > On (appears after pairing), then restart" >&2
        echo "  Then re-run, or set PYLUX_TV_DEVICE_ID. See what Xcode sees with:" >&2
        echo "     xcodebuild -project \"$PROJECT\" -scheme $SCHEME -showdestinations" >&2
        echo "     xcrun devicectl list devices" >&2
        exit 1
    fi
    # xcodebuild wants the hardware UDID; devicectl install/launch wants the CoreDevice identifier
    # (same split as ios/build.sh). Fall back to the UDID, which newer devicectl versions also accept.
    if [ -n "${PYLUX_TV_DEVICECTL_ID:-}" ]; then
        DEVICECTL_ID="$PYLUX_TV_DEVICECTL_ID"
    else
        DEVICECTL_ID=$(xcrun devicectl list devices 2>/dev/null | grep -iE "apple ?tv" | grep -v "unavailable" | grep -v "disconnected" \
            | grep -oE '[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}' | head -1 || true)
        [ -n "$DEVICECTL_ID" ] || DEVICECTL_ID="$DEVICE_UDID"
    fi
}

run_device() {
    check_forbidden_inline_setters
    ensure_lib device
    generate_project
    resolve_device
    signing_args
    echo "=== Building PyluxTV for Apple TV $DEVICE_UDID ($CONFIGURATION) ==="
    xcodebuild -project "$PROJECT" -scheme "$SCHEME" -sdk appletvos -configuration "$CONFIGURATION" build \
        -destination "platform=tvOS,id=$DEVICE_UDID" \
        -derivedDataPath "$DERIVED" \
        -allowProvisioningUpdates \
        "${SIGN_ARGS[@]}" "${XCODE_EXTRA[@]}"
    local app="$DERIVED/Build/Products/$CONFIGURATION-appletvos/PyluxTV.app"
    [ -d "$app" ] || { echo "ERROR: build product not found at $app" >&2; exit 1; }
    echo "=== Installing on Apple TV ==="
    xcrun devicectl device install app --device "$DEVICECTL_ID" "$app"
    launch_device_with_logs "$DEVICECTL_ID"
}

doctor() {
    local ok=1
    echo "Xcode:        $(xcodebuild -version 2>/dev/null | tr '\n' ' ' || echo MISSING)"
    if xcodebuild -showsdks 2>/dev/null | grep -q appletvos; then
        echo "tvOS SDK:     $(xcodebuild -showsdks 2>/dev/null | grep -o 'appletvos[0-9.]*' | head -1)"
    else
        echo "tvOS SDK:     MISSING  (Xcode > Settings > Components, or: xcodebuild -downloadPlatform tvOS)"; ok=0
    fi
    if command -v brew &>/dev/null; then
        setup_path
        for t in cmake ninja protoc python3 xcodegen; do
            if command -v "$t" &>/dev/null; then echo "$(printf '%-13s' "$t:") $(command -v "$t")"; else echo "$(printf '%-13s' "$t:") missing (build.sh installs it via brew)"; fi
        done
    else
        echo "Homebrew:     MISSING (https://brew.sh)"; ok=0
    fi
    check_submodules && echo "Submodules:   ok" || ok=0
    echo "Simulators:   $(xcrun simctl list devices available 2>/dev/null | grep -c 'Apple TV' || true) Apple TV simulator(s)"
    echo "Devices:"
    xcrun devicectl list devices 2>/dev/null | grep -iE "apple ?tv|Name" || echo "  (none listed by devicectl)"
    [ "$ok" = "1" ] && echo "doctor: OK" || { echo "doctor: problems found (see above)"; exit 1; }
}

case "$MODE" in
    doctor)    doctor ;;
    lib)       build_lib "${2:-all}" ;;
    gen)       generate_project ;;
    sim)       run_sim ;;
    device)    run_device ;;
    logs)
        if [ -f "$LOG_FILE" ]; then tail -n 200 "$LOG_FILE"; else echo "No log file yet ($LOG_FILE)"; fi ;;
    stop-logs) stop_logs ;;
    clean)
        stop_logs
        rm -rf "$BUILD_DEVICE" "$BUILD_SIM" "$DERIVED" "$PROJECT"
        echo "Cleaned." ;;
    *)
        echo "Usage: $0 {doctor|lib [sim|device]|gen|sim|device|logs|stop-logs|clean}" >&2
        exit 1 ;;
esac
