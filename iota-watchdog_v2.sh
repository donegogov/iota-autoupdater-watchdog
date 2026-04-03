#!/bin/bash
# ============================================================================
#  IOTA Train at Home — Training Crash Watchdog v3.0
#
#  Uses SCREENSHOT + OCR to detect the crash screen.
#  The old approach (Accessibility tree scan) doesn't work because IOTA
#  is an Electron app and macOS can't see inside the web view.
#
#  How it works:
#    1. Takes a screenshot of the IOTA window every second
#    2. Runs macOS built-in Vision OCR on the screenshot
#    3. If "Something went wrong" is detected → clicks Recover
#    4. After Recover → clicks Start Training if needed
#
#  REQUIRES macOS 12 (Monterey) or later for Vision OCR.
#  REQUIRES Accessibility permission for Terminal.app
# ============================================================================
#
#  USAGE:
#    chmod +x iota-watchdog.sh
#    ./iota-watchdog.sh                # run watchdog
#    ./iota-watchdog.sh install        # auto-start on login
#    ./iota-watchdog.sh uninstall      # remove auto-start
#    ./iota-watchdog.sh test           # scan once
#    ./iota-watchdog.sh status         # show status

# --- Configuration -----------------------------------------------------------

CHECK_INTERVAL="${IOTA_WATCHDOG_INTERVAL:-1}"
IOTA_APP_NAME="${IOTA_APP_NAME:-IOTA Train at Home}"
COOLDOWN="${IOTA_WATCHDOG_COOLDOWN:-10}"
MAX_RECOVERIES="${IOTA_WATCHDOG_MAX_RECOVERIES:-50}"
LOG_FILE="${IOTA_WATCHDOG_LOG:-$HOME/.iota-watchdog.log}"

# Temp files
SCREENSHOT="/tmp/iota-watchdog-screen.png"
OCR_HELPER="/tmp/iota-ocr-helper"
OCR_SWIFT="/tmp/iota-ocr-helper.swift"

# --- End Configuration -------------------------------------------------------

LAST_RECOVERY=0
CONSECUTIVE_RECOVERIES=0

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

log() {
    local level="$1"; shift
    local ts; ts="$(date '+%Y-%m-%d %H:%M:%S')"
    echo -e "${ts} [${level}] $*" | tee -a "$LOG_FILE"
}
info()  { log "${GREEN}INFO${NC} " "$@"; }
warn()  { log "${YELLOW}WARN${NC} " "$@"; }
error() { log "${RED}ERROR${NC}" "$@"; }

banner() {
    echo -e "${CYAN}${BOLD}"
    echo "╔══════════════════════════════════════════════════════╗"
    echo "║    🐕 IOTA Training Crash Watchdog v3.0             ║"
    echo "║    Screenshot + OCR · Works with Electron apps      ║"
    echo "╚══════════════════════════════════════════════════════╝"
    echo -e "${NC}"
    echo ""
    echo "  App:       ${IOTA_APP_NAME}"
    echo "  Interval:  every ${CHECK_INTERVAL}s"
    echo "  Cooldown:  ${COOLDOWN}s"
    echo "  Log:       ${LOG_FILE}"
    echo ""
}

notify() {
    osascript -e "display notification \"$2\" with title \"$1\"" 2>/dev/null || true
}

# =============================================================================
#  BUILD OCR HELPER: Compile a small Swift binary (once) that uses Vision OCR
# =============================================================================

build_ocr_helper() {
    # Only build if not already compiled
    if [[ -x "$OCR_HELPER" ]]; then
        return 0
    fi

    info "Building OCR helper (one-time)..."

    cat > "$OCR_SWIFT" << 'SWIFT'
import Foundation
import Vision
import AppKit

// Read image from command line argument
let args = CommandLine.arguments
guard args.count > 1 else {
    print("Usage: iota-ocr-helper <image-path>")
    exit(1)
}

let imagePath = args[1]
guard let image = NSImage(contentsOfFile: imagePath),
      let tiffData = image.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: tiffData),
      let cgImage = bitmap.cgImage else {
    print("ERROR:CANNOT_READ_IMAGE")
    exit(0)
}

let request = VNRecognizeTextRequest()
request.recognitionLevel = .fast
request.usesLanguageCorrection = false

let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])

do {
    try handler.perform([request])
} catch {
    print("ERROR:OCR_FAILED")
    exit(0)
}

guard let results = request.results else {
    print("NO_TEXT")
    exit(0)
}

for observation in results {
    if let candidate = observation.topCandidates(1).first {
        print(candidate.string)
    }
}
SWIFT

    # Compile
    if swiftc -O -o "$OCR_HELPER" "$OCR_SWIFT" 2>/dev/null; then
        info "OCR helper compiled successfully."
        rm -f "$OCR_SWIFT"
        return 0
    else
        error "Failed to compile OCR helper. Is Xcode CLI tools installed?"
        error "Run: xcode-select --install"
        return 1
    fi
}

# =============================================================================
#  GET IOTA WINDOW ID (for targeted screenshot)
# =============================================================================

get_window_id() {
    osascript << 'EOF' 2>/dev/null
tell application "System Events"
    if not (exists process "IOTA Train at Home") then
        return "NO_APP"
    end if
    tell process "IOTA Train at Home"
        if (count of windows) is 0 then
            return "NO_WINDOW"
        end if
    end tell
end tell

-- Use CGWindowListCopyWindowInfo to get the actual window ID
-- AppleScript can't directly get it, so we use a workaround
tell application "IOTA Train at Home"
    try
        set wid to id of window 1
        return wid as text
    end try
end tell

return "UNKNOWN"
EOF
}

# Backup method: use Python to find window ID
get_window_id_python() {
    python3 << 'PYEOF' 2>/dev/null
try:
    import Quartz
    window_list = Quartz.CGWindowListCopyWindowInfo(
        Quartz.kCGWindowListOptionOnScreenOnly | Quartz.kCGWindowListExcludeDesktopElements,
        Quartz.kCGNullWindowID
    )
    for window in window_list:
        name = window.get('kCGWindowOwnerName', '')
        if 'IOTA' in name or 'Train at Home' in name:
            wid = window.get('kCGWindowNumber', 0)
            if wid:
                print(wid)
                break
except:
    pass
PYEOF
}

# =============================================================================
#  CAPTURE & OCR: Screenshot the IOTA window and read text
# =============================================================================

capture_and_ocr() {
    # Method 1: Try to capture specific window by ID
    local wid
    wid="$(get_window_id_python)"

    if [[ -n "$wid" && "$wid" != "0" ]]; then
        screencapture -l "$wid" -x -o "$SCREENSHOT" 2>/dev/null
    else
        # Method 2: Bring to front and capture the frontmost window
        osascript -e 'tell application "IOTA Train at Home" to activate' 2>/dev/null || true
        sleep 0.3
        screencapture -w -x -o "$SCREENSHOT" 2>/dev/null || \
        screencapture -x -o "$SCREENSHOT" 2>/dev/null
    fi

    if [[ ! -f "$SCREENSHOT" ]]; then
        echo "ERROR:NO_SCREENSHOT"
        return 1
    fi

    # Run OCR
    local ocr_text
    ocr_text="$("$OCR_HELPER" "$SCREENSHOT" 2>/dev/null)"

    # Clean up screenshot
    rm -f "$SCREENSHOT" 2>/dev/null

    echo "$ocr_text"
}

# =============================================================================
#  DETECT: Analyze OCR text for crash / idle states
# =============================================================================

detect_state() {
    local ocr_text
    ocr_text="$(capture_and_ocr)"

    if [[ -z "$ocr_text" ]]; then
        echo "NO_TEXT"
        return 0
    fi

    # Convert to lowercase for matching
    local lower
    lower="$(echo "$ocr_text" | tr '[:upper:]' '[:lower:]')"

    # Check for crash screen
    if echo "$lower" | grep -q "something went wrong"; then
        echo "CRASH"
        return 0
    fi
    if echo "$lower" | grep -q "went wrong"; then
        echo "CRASH"
        return 0
    fi
    if echo "$lower" | grep -qi "recover" && echo "$lower" | grep -qi "reload"; then
        echo "CRASH"
        return 0
    fi

    # Check for "Start Training" idle screen
    if echo "$lower" | grep -q "start training"; then
        # Make sure training isn't already running
        if ! echo "$lower" | grep -q "training in progress\|steps completed\|contribution\|training\.\.\."; then
            echo "NEEDS_START"
            return 0
        fi
    fi

    echo "OK"
    return 0
}

# =============================================================================
#  CLICK: Use mouse position to click buttons (Electron-proof)
# =============================================================================

get_window_bounds() {
    # Returns: x,y,width,height of IOTA window
    osascript << 'EOF' 2>/dev/null
tell application "System Events"
    tell process "IOTA Train at Home"
        set winPos to position of window 1
        set winSize to size of window 1
        return (item 1 of winPos as text) & "," & (item 2 of winPos as text) & "," & (item 1 of winSize as text) & "," & (item 2 of winSize as text)
    end tell
end tell
EOF
}

mouse_click() {
    local x="$1"
    local y="$2"

    python3 << PYEOF 2>/dev/null
try:
    from Quartz.CoreGraphics import (
        CGEventCreateMouseEvent,
        CGEventPost,
        kCGEventLeftMouseDown,
        kCGEventLeftMouseUp,
        kCGHIDEventTap,
        kCGMouseButtonLeft
    )
    import time

    x, y = float(${x}), float(${y})

    event = CGEventCreateMouseEvent(None, kCGEventLeftMouseDown, (x, y), kCGMouseButtonLeft)
    CGEventPost(kCGHIDEventTap, event)
    time.sleep(0.1)
    event = CGEventCreateMouseEvent(None, kCGEventLeftMouseUp, (x, y), kCGMouseButtonLeft)
    CGEventPost(kCGHIDEventTap, event)
    print("OK")
except Exception as e:
    print(f"ERR:{e}")
PYEOF
}

click_recover_button() {
    info "🐕 Clicking Recover button..."

    osascript -e 'tell application "IOTA Train at Home" to activate' 2>/dev/null || true
    sleep 0.5

    local bounds
    bounds="$(get_window_bounds)"

    if [[ -z "$bounds" || "$bounds" != *","* ]]; then
        warn "🐕 Can't get window bounds, trying keyboard..."
        click_via_keyboard
        return
    fi

    local winX winY winW winH
    IFS=',' read -r winX winY winW winH <<< "$bounds"

    # From the screenshot: "Recover" is left-center button
    # Roughly at: center_x - 65, center_y + 45 (relative to window content)
    # Account for title bar (~28px on macOS)
    local btnX btnY
    btnX=$(python3 -c "print(int(${winX} + ${winW}/2 - 65))")
    btnY=$(python3 -c "print(int(${winY} + ${winH}/2 + 45))")

    info "🐕 Window: ${winX},${winY} ${winW}x${winH} → clicking at ${btnX},${btnY}"

    local result
    result="$(mouse_click "$btnX" "$btnY")"

    if [[ "$result" == "OK" ]]; then
        info "🐕 ✓ Mouse click sent to Recover button!"
    else
        warn "🐕 Mouse click issue: ${result}, trying keyboard..."
        click_via_keyboard
    fi
}

click_start_training_button() {
    info "🐕 Clicking Start Training button..."

    osascript -e 'tell application "IOTA Train at Home" to activate' 2>/dev/null || true
    sleep 0.5

    local bounds
    bounds="$(get_window_bounds)"

    if [[ -z "$bounds" || "$bounds" != *","* ]]; then
        warn "🐕 Can't get window bounds, trying keyboard..."
        click_via_keyboard
        return
    fi

    local winX winY winW winH
    IFS=',' read -r winX winY winW winH <<< "$bounds"

    # "Start Training" is typically a big centered button
    local btnX btnY
    btnX=$(python3 -c "print(int(${winX} + ${winW}/2))")
    btnY=$(python3 -c "print(int(${winY} + ${winH}/2))")

    info "🐕 Window: ${winX},${winY} ${winW}x${winH} → clicking at ${btnX},${btnY}"

    local result
    result="$(mouse_click "$btnX" "$btnY")"

    if [[ "$result" == "OK" ]]; then
        info "🐕 ✓ Mouse click sent to Start Training!"
    else
        warn "🐕 Mouse click issue: ${result}, trying keyboard..."
        click_via_keyboard
    fi
}

click_via_keyboard() {
    osascript << 'EOF' 2>/dev/null
tell application "System Events"
    tell process "IOTA Train at Home"
        set frontmost to true
        delay 0.5
        key code 48 -- Tab
        delay 0.2
        key code 36 -- Enter
        delay 0.5
        key code 48 -- Tab
        delay 0.2
        key code 36 -- Enter
    end tell
end tell
EOF
}

# =============================================================================
#  RECOVER: Full flow
# =============================================================================

do_recover() {
    info "🐕 === CRASH RECOVERY STARTING ==="

    # Step 1: Click Recover
    click_recover_button

    # Step 2: Wait for app to reload
    info "🐕 Waiting for app to reload..."
    sleep 8

    # Step 3: Check if Start Training is needed
    local post_state
    post_state="$(detect_state)"
    info "🐕 Post-recovery state: ${post_state}"

    if [[ "$post_state" == "NEEDS_START" ]]; then
        info "🐕 Start Training screen detected!"
        click_start_training_button
        sleep 3
        info "🐕 === RECOVERY COMPLETE: Recover → Start Training ==="
    elif [[ "$post_state" == "CRASH" ]]; then
        warn "🐕 Still showing crash screen. Will retry next cycle."
    elif [[ "$post_state" == "OK" ]]; then
        info "🐕 === RECOVERY COMPLETE: Training resumed! ==="
    else
        info "🐕 === RECOVERY ATTEMPTED ==="
    fi
}

do_start_training() {
    info "🐕 === STARTING TRAINING ==="
    click_start_training_button
    sleep 3
    info "🐕 === START TRAINING CLICKED ==="
}

# =============================================================================
#  MAIN WATCHDOG LOOP
# =============================================================================

watchdog_loop() {
    info "🐕 Watchdog active — scanning every ${CHECK_INTERVAL}s..."

    while true; do
        sleep "$CHECK_INTERVAL"

        local now
        now="$(date +%s)"

        # Cooldown
        local elapsed=$((now - LAST_RECOVERY))
        if [[ $elapsed -lt $COOLDOWN ]]; then
            continue
        fi

        # Max recoveries
        if [[ $MAX_RECOVERIES -gt 0 && $CONSECUTIVE_RECOVERIES -ge $MAX_RECOVERIES ]]; then
            if [[ $CONSECUTIVE_RECOVERIES -eq $MAX_RECOVERIES ]]; then
                error "🐕 ${MAX_RECOVERIES} crashes! Check the app manually."
                notify "IOTA Watchdog" "Too many crashes. Pausing."
                ((CONSECUTIVE_RECOVERIES++))
            fi
            sleep 60
            CONSECUTIVE_RECOVERIES=0
            continue
        fi

        # Check if app is running
        if ! pgrep -f "$IOTA_APP_NAME" >/dev/null 2>&1; then
            continue
        fi

        # Detect state via screenshot + OCR
        local state
        state="$(detect_state)"

        case "$state" in
            "OK"|"NO_TEXT"|"ERROR:"*)
                if [[ $CONSECUTIVE_RECOVERIES -gt 0 ]]; then
                    info "🐕 Training stable. Reset counter (was ${CONSECUTIVE_RECOVERIES})."
                    CONSECUTIVE_RECOVERIES=0
                fi
                ;;
            "NEEDS_START")
                warn "🐕 Start Training button visible — training idle!"
                LAST_RECOVERY="$now"
                notify "IOTA Watchdog" "Clicking Start Training..."
                do_start_training
                ;;
            "CRASH")
                ((CONSECUTIVE_RECOVERIES++))
                LAST_RECOVERY="$now"
                warn "🐕 CRASH DETECTED! (#${CONSECUTIVE_RECOVERIES})"
                notify "IOTA Watchdog" "Crash! Recovering... (#${CONSECUTIVE_RECOVERIES})"
                do_recover
                ;;
        esac
    done
}

# =============================================================================
#  ACCESSIBILITY CHECK
# =============================================================================

check_accessibility() {
    local result
    result="$(osascript -e 'tell application "System Events" to return exists process 1' 2>&1)"
    if [[ "$result" == *"not allowed"* || "$result" == *"assistive"* || "$result" == *"1728"* ]]; then
        echo ""
        error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        error "  Accessibility permission required!"
        error ""
        error "  System Settings → Privacy & Security → Accessibility"
        error "  Add: /Applications/Utilities/Terminal.app"
        error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo ""
        return 1
    fi
    return 0
}

# =============================================================================
#  LAUNCHAGENT
# =============================================================================

install_launchagent() {
    local plist_path="$HOME/Library/LaunchAgents/ai.macrocosmos.iota-watchdog.plist"
    local script_path
    script_path="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"

    mkdir -p "$HOME/Library/LaunchAgents"

    cat > "$plist_path" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>ai.macrocosmos.iota-watchdog</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>${script_path}</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>StandardOutPath</key>
    <string>${LOG_FILE}</string>
    <key>StandardErrorPath</key>
    <string>${LOG_FILE}</string>
    <key>EnvironmentVariables</key>
    <dict>
        <key>IOTA_APP_NAME</key>
        <string>${IOTA_APP_NAME}</string>
    </dict>
</dict>
</plist>
PLIST

    launchctl load "$plist_path" 2>/dev/null || true
    info "Watchdog LaunchAgent installed!"
    info "Plist: ${plist_path}"
    info "To remove: ./iota-watchdog.sh uninstall"
}

uninstall_launchagent() {
    local plist_path="$HOME/Library/LaunchAgents/ai.macrocosmos.iota-watchdog.plist"
    if [[ -f "$plist_path" ]]; then
        launchctl unload "$plist_path" 2>/dev/null || true
        rm -f "$plist_path"
        info "Watchdog LaunchAgent removed."
    else
        warn "No watchdog LaunchAgent found."
    fi
}

# =============================================================================
#  CLI
# =============================================================================

usage() {
    echo "Usage: $0 [command]"
    echo ""
    echo "Commands:"
    echo "  (none)     Run watchdog (default)"
    echo "  install    Install as LaunchAgent"
    echo "  uninstall  Remove LaunchAgent"
    echo "  test       Scan window once, show what OCR sees, try recovery"
    echo "  ocr        Just show OCR text from IOTA window (debug)"
    echo "  click      Force click Recover now"
    echo "  start      Force click Start Training now"
    echo "  status     Show status"
    echo "  help       Show this help"
}

show_status() {
    banner
    if pgrep -f "$IOTA_APP_NAME" >/dev/null 2>&1; then
        echo -e "  IOTA app:       ${GREEN}RUNNING${NC}"
    else
        echo -e "  IOTA app:       ${RED}NOT RUNNING${NC}"
    fi
    local plist_path="$HOME/Library/LaunchAgents/ai.macrocosmos.iota-watchdog.plist"
    if [[ -f "$plist_path" ]]; then
        echo -e "  Watchdog:       ${GREEN}INSTALLED${NC}"
    else
        echo -e "  Watchdog:       ${YELLOW}NOT INSTALLED${NC}"
    fi
    if check_accessibility 2>/dev/null; then
        echo -e "  Accessibility:  ${GREEN}OK${NC}"
    else
        echo -e "  Accessibility:  ${RED}DENIED${NC}"
    fi
    if [[ -x "$OCR_HELPER" ]]; then
        echo -e "  OCR helper:     ${GREEN}COMPILED${NC}"
    else
        echo -e "  OCR helper:     ${YELLOW}NOT BUILT (will build on first run)${NC}"
    fi
    echo ""
}

test_scan() {
    banner
    if ! check_accessibility; then return 1; fi
    if ! build_ocr_helper; then return 1; fi

    info "Taking screenshot of IOTA window..."
    local ocr_text
    ocr_text="$(capture_and_ocr)"

    echo ""
    info "=== OCR TEXT FROM IOTA WINDOW ==="
    echo "$ocr_text"
    info "=== END OCR TEXT ==="
    echo ""

    local state
    state="$(detect_state)"

    case "$state" in
        "OK")
            info "State: OK — training appears to be running. ✓"
            ;;
        "CRASH")
            warn "State: CRASH — 'Something went wrong' detected!"
            echo ""
            info "Attempting recovery..."
            do_recover
            ;;
        "NEEDS_START")
            warn "State: NEEDS_START — Start Training button detected!"
            echo ""
            info "Clicking Start Training..."
            do_start_training
            ;;
        *)
            warn "State: ${state}"
            ;;
    esac
    echo ""
}

debug_ocr() {
    if ! build_ocr_helper; then return 1; fi
    info "OCR text from IOTA window:"
    echo "---"
    capture_and_ocr
    echo "---"
}

main() {
    local cmd="${1:-run}"
    export IOTA_APP_NAME

    case "$cmd" in
        install)    banner; build_ocr_helper; install_launchagent ;;
        uninstall)  uninstall_launchagent ;;
        test)       test_scan ;;
        ocr)        debug_ocr ;;
        click)      build_ocr_helper; click_recover_button ;;
        start)      build_ocr_helper; click_start_training_button ;;
        status)     show_status ;;
        help|--help|-h) usage ;;
        run|"")
            banner
            if ! check_accessibility; then exit 1; fi
            if ! build_ocr_helper; then
                error "Cannot run without OCR helper."
                error "Make sure Xcode Command Line Tools are installed:"
                error "  xcode-select --install"
                exit 1
            fi
            info "Starting watchdog (Ctrl+C to stop)..."
            echo ""
            trap 'info "Watchdog stopped."; exit 0' INT TERM
            watchdog_loop
            ;;
        *) error "Unknown: $cmd"; usage; exit 1 ;;
    esac
}

main "$@"
