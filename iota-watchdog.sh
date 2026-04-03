#!/bin/bash
# ============================================================================
#  IOTA Train at Home — Training Crash Watchdog v2.0
#
#  Monitors for the "Something went wrong" crash screen and auto-clicks
#  the "Recover" button. Since IOTA is an Electron app, the buttons are
#  HTML inside a web view — not native macOS buttons. So we use multiple
#  strategies to detect and click:
#
#    1. Accessibility tree scan (AXWebArea elements)
#    2. Mouse click at calculated position (Quartz/CoreGraphics)
#    3. Keyboard fallback (Tab + Enter)
#
#  Checks every 1 second by default.
# ============================================================================
#
#  USAGE:
#    chmod +x iota-watchdog.sh
#    ./iota-watchdog.sh                # run watchdog
#    ./iota-watchdog.sh install        # auto-start on login
#    ./iota-watchdog.sh uninstall      # remove auto-start
#    ./iota-watchdog.sh test           # scan once and show result
#    ./iota-watchdog.sh status         # show status
#
#  REQUIRES:
#    System Settings → Privacy & Security → Accessibility → add Terminal.app

# --- Configuration -----------------------------------------------------------

# How often to check (seconds)
CHECK_INTERVAL="${IOTA_WATCHDOG_INTERVAL:-1}"

# App name
IOTA_APP_NAME="${IOTA_APP_NAME:-IOTA Train at Home}"

# Cooldown between recovery attempts (seconds)
COOLDOWN="${IOTA_WATCHDOG_COOLDOWN:-10}"

# Max consecutive recoveries before alerting (0 = unlimited)
MAX_RECOVERIES="${IOTA_WATCHDOG_MAX_RECOVERIES:-50}"

# Log file
LOG_FILE="${IOTA_WATCHDOG_LOG:-$HOME/.iota-watchdog.log}"

# Which button to prefer clicking: "Recover" or "Reload"
PREFER_BUTTON="${IOTA_WATCHDOG_BUTTON:-Recover}"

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
    local ts
    ts="$(date '+%Y-%m-%d %H:%M:%S')"
    echo -e "${ts} [${level}] $*" | tee -a "$LOG_FILE"
}
info()  { log "${GREEN}INFO${NC} " "$@"; }
warn()  { log "${YELLOW}WARN${NC} " "$@"; }
error() { log "${RED}ERROR${NC}" "$@"; }

banner() {
    echo -e "${CYAN}${BOLD}"
    echo "╔══════════════════════════════════════════════════════╗"
    echo "║    🐕 IOTA Training Crash Watchdog v2.0             ║"
    echo "║    Electron-aware · Clicks Recover automatically    ║"
    echo "╚══════════════════════════════════════════════════════╝"
    echo -e "${NC}"
    echo ""
    echo "  App:       ${IOTA_APP_NAME}"
    echo "  Interval:  every ${CHECK_INTERVAL}s"
    echo "  Cooldown:  ${COOLDOWN}s"
    echo "  Button:    ${PREFER_BUTTON}"
    echo "  Log:       ${LOG_FILE}"
    echo ""
}

notify() {
    osascript -e "display notification \"$2\" with title \"$1\"" 2>/dev/null || true
}

# =============================================================================
#  DETECT: Check if crash screen is showing
# =============================================================================

detect_crash() {
    # Returns 0 if crash screen detected, 1 if OK
    # Uses multiple detection methods

    local result
    result="$(osascript << 'EOF' 2>/dev/null
tell application "System Events"
    if not (exists process "IOTA Train at Home") then
        return "APP_NOT_RUNNING"
    end if

    tell process "IOTA Train at Home"
        if (count of windows) is 0 then
            return "NO_WINDOWS"
        end if

        -- Strategy 1: Check window title or static text elements
        -- Electron exposes web content through accessibility
        set crashFound to false

        try
            -- Deep scan: get entire AX tree as text
            set allDesc to ""

            tell window 1
                -- Check all UI elements at various depths
                set elems to every UI element
                repeat with e in elems
                    try
                        set eName to name of e as text
                        set allDesc to allDesc & " " & eName
                    end try
                    try
                        set eVal to value of e as text
                        set allDesc to allDesc & " " & eVal
                    end try
                    try
                        set eDesc to description of e as text
                        set allDesc to allDesc & " " & eDesc
                    end try
                    try
                        set eTitle to title of e as text
                        set allDesc to allDesc & " " & eTitle
                    end try
                    try
                        set eHelp to help of e as text
                        set allDesc to allDesc & " " & eHelp
                    end try

                    -- Go one level deeper
                    try
                        set subElems to every UI element of e
                        repeat with se in subElems
                            try
                                set seName to name of se as text
                                set allDesc to allDesc & " " & seName
                            end try
                            try
                                set seVal to value of se as text
                                set allDesc to allDesc & " " & seVal
                            end try
                            try
                                set seDesc to description of se as text
                                set allDesc to allDesc & " " & seDesc
                            end try

                            -- Go two levels deeper
                            try
                                set subSubElems to every UI element of se
                                repeat with sse in subSubElems
                                    try
                                        set sseName to name of sse as text
                                        set allDesc to allDesc & " " & sseName
                                    end try
                                    try
                                        set sseVal to value of sse as text
                                        set allDesc to allDesc & " " & sseVal
                                    end try
                                    try
                                        set sseDesc to description of sse as text
                                        set allDesc to allDesc & " " & sseDesc
                                    end try

                                    -- One more level
                                    try
                                        set deepElems to every UI element of sse
                                        repeat with de in deepElems
                                            try
                                                set deName to name of de as text
                                                set allDesc to allDesc & " " & deName
                                            end try
                                            try
                                                set deVal to value of de as text
                                                set allDesc to allDesc & " " & deVal
                                            end try
                                        end repeat
                                    end try
                                end repeat
                            end try
                        end repeat
                    end try
                end repeat
            end tell
        end try

        -- Check for crash indicators
        if allDesc contains "Something went wrong" then
            return "CRASH:" & allDesc
        end if
        if allDesc contains "Recover" and allDesc contains "Reload" then
            return "CRASH:" & allDesc
        end if
        if allDesc contains "went wrong" then
            return "CRASH:" & allDesc
        end if
        if allDesc contains "error details" then
            return "CRASH:" & allDesc
        end if

        -- Check for "Start Training" / idle screen (after recovery or fresh start)
        if allDesc contains "Start Training" or allDesc contains "Start training" or allDesc contains "start training" then
            -- Only flag if training is NOT already running
            if allDesc does not contain "Training in progress" and allDesc does not contain "training..." and allDesc does not contain "Contribution" and allDesc does not contain "steps" then
                return "NEEDS_START:" & allDesc
            end if
        end if

        return "OK"
    end tell
end tell
EOF
    )"

    echo "$result"
    if [[ "$result" == CRASH:* ]]; then
        return 0
    fi
    return 1
}

# =============================================================================
#  CLICK STRATEGIES: Multiple ways to click "Recover"
# =============================================================================

# Strategy 1: Try clicking via Accessibility tree (might work for some Electron versions)
click_via_accessibility() {
    osascript << 'EOF' 2>/dev/null
tell application "System Events"
    tell process "IOTA Train at Home"
        set frontmost to true
        delay 0.3

        tell window 1
            -- Try to find and click Recover button at all depths
            set clicked to false

            -- Depth 1
            repeat with e in (every UI element)
                if not clicked then
                    try
                        if (name of e as text) contains "Recover" then
                            click e
                            set clicked to true
                        end if
                    end try
                end if

                -- Depth 2
                if not clicked then
                    try
                        repeat with se in (every UI element of e)
                            if not clicked then
                                try
                                    if (name of se as text) contains "Recover" then
                                        click se
                                        set clicked to true
                                    end if
                                end try
                            end if

                            -- Depth 3
                            if not clicked then
                                try
                                    repeat with sse in (every UI element of se)
                                        if not clicked then
                                            try
                                                if (name of sse as text) contains "Recover" then
                                                    click sse
                                                    set clicked to true
                                                end if
                                            end try
                                        end if

                                        -- Depth 4
                                        if not clicked then
                                            try
                                                repeat with de in (every UI element of sse)
                                                    if not clicked then
                                                        try
                                                            if (name of de as text) contains "Recover" then
                                                                click de
                                                                set clicked to true
                                                            end if
                                                        end try
                                                    end if
                                                end repeat
                                            end try
                                        end if
                                    end repeat
                                end try
                            end if
                        end repeat
                    end try
                end if
            end repeat

            return clicked
        end tell
    end tell
end tell
EOF
    local rc=$?
    return $rc
}

# Strategy 2: Click by mouse position using Python + Quartz (CoreGraphics)
# The "Recover" button is at center-left of the window
click_via_mouse() {
    osascript << 'EOF' 2>/dev/null
tell application "System Events"
    tell process "IOTA Train at Home"
        set frontmost to true
        delay 0.3
        set winPos to position of window 1
        set winSize to size of window 1
        set winX to item 1 of winPos
        set winY to item 2 of winPos
        set winW to item 1 of winSize
        set winH to item 2 of winSize

        -- Recover button is at roughly center of window, slightly left
        -- From the screenshot: buttons are vertically centered + ~50px down
        -- Recover is left button, Reload is right button
        set recoverX to winX + (winW / 2) - 65
        set recoverY to winY + (winH / 2) + 45

        return (recoverX as text) & "," & (recoverY as text)
    end tell
end tell
EOF
}

do_mouse_click() {
    local coords="$1"
    if [[ -z "$coords" ]]; then
        return 1
    fi

    local x="${coords%%,*}"
    local y="${coords##*,}"

    # Use Python + Quartz to perform a real mouse click
    python3 << PYEOF 2>/dev/null
import time
try:
    from Quartz.CoreGraphics import (
        CGEventCreateMouseEvent,
        CGEventPost,
        kCGEventLeftMouseDown,
        kCGEventLeftMouseUp,
        kCGHIDEventTap,
        kCGMouseButtonLeft
    )

    x = float(${x})
    y = float(${y})

    # Move + click down
    event = CGEventCreateMouseEvent(None, kCGEventLeftMouseDown, (x, y), kCGMouseButtonLeft)
    CGEventPost(kCGHIDEventTap, event)
    time.sleep(0.1)

    # Click up
    event = CGEventCreateMouseEvent(None, kCGEventLeftMouseUp, (x, y), kCGMouseButtonLeft)
    CGEventPost(kCGHIDEventTap, event)

    print("CLICKED")
except Exception as e:
    print(f"ERROR:{e}")
PYEOF
}

# Strategy 3: Keyboard — Tab to focus Recover button, then Enter
click_via_keyboard() {
    osascript << 'EOF' 2>/dev/null
tell application "System Events"
    tell process "IOTA Train at Home"
        set frontmost to true
        delay 0.5

        -- Press Tab a few times to focus the Recover button, then Enter
        key code 48 -- Tab
        delay 0.2
        key code 36 -- Enter/Return
        delay 0.5

        -- If that didn't work, try again
        key code 48 -- Tab
        delay 0.2
        key code 36 -- Enter/Return
    end tell
end tell
EOF
}

# Strategy 4: Use JavaScript via Electron's dev tools (if accessible)
click_via_js() {
    osascript << 'EOF' 2>/dev/null
tell application "IOTA Train at Home"
    activate
end tell

delay 0.5

-- Try to execute JS via the menu: View > Developer Tools
-- Then inject a click
tell application "System Events"
    tell process "IOTA Train at Home"
        -- Try clicking all buttons with text matching Recover
        try
            set allBtns to every button of window 1
            repeat with b in allBtns
                try
                    if (name of b as text) contains "Recover" or (title of b as text) contains "Recover" then
                        click b
                        return true
                    end if
                end try
            end repeat
        end try

        -- Try via menu
        try
            click menu item "Reload" of menu "View" of menu bar 1
            return true
        end try
    end tell
end tell

return false
EOF
}

# =============================================================================
#  CLICK START TRAINING: Same multi-strategy approach
# =============================================================================

click_start_training_ax() {
    osascript << 'EOF' 2>/dev/null
tell application "System Events"
    tell process "IOTA Train at Home"
        set frontmost to true
        delay 0.3

        tell window 1
            set clicked to false

            -- Search all depths for "Start Training" / "Start" button
            repeat with e in (every UI element)
                if not clicked then
                    try
                        set eName to name of e as text
                        if eName contains "Start Training" or eName contains "Start training" or eName = "Start" then
                            click e
                            set clicked to true
                        end if
                    end try
                end if
                if not clicked then
                    try
                        repeat with se in (every UI element of e)
                            if not clicked then
                                try
                                    set seName to name of se as text
                                    if seName contains "Start Training" or seName contains "Start training" or seName = "Start" then
                                        click se
                                        set clicked to true
                                    end if
                                end try
                            end if
                            if not clicked then
                                try
                                    repeat with sse in (every UI element of se)
                                        if not clicked then
                                            try
                                                set sseName to name of sse as text
                                                if sseName contains "Start Training" or sseName contains "Start training" or sseName = "Start" then
                                                    click sse
                                                    set clicked to true
                                                end if
                                            end try
                                        end if
                                        if not clicked then
                                            try
                                                repeat with de in (every UI element of sse)
                                                    if not clicked then
                                                        try
                                                            set deName to name of de as text
                                                            if deName contains "Start Training" or deName contains "Start training" or deName = "Start" then
                                                                click de
                                                                set clicked to true
                                                            end if
                                                        end try
                                                    end if
                                                end repeat
                                            end try
                                        end if
                                    end repeat
                                end try
                            end if
                        end repeat
                    end try
                end if
            end repeat
            return clicked
        end tell
    end tell
end tell
EOF
}

click_start_training_mouse() {
    # "Start Training" button is typically a big centered button
    osascript << 'EOF' 2>/dev/null
tell application "System Events"
    tell process "IOTA Train at Home"
        set frontmost to true
        delay 0.3
        set winPos to position of window 1
        set winSize to size of window 1
        set winX to item 1 of winPos
        set winY to item 2 of winPos
        set winW to item 1 of winSize
        set winH to item 2 of winSize

        -- Start Training is usually a big centered button
        set btnX to winX + (winW / 2)
        set btnY to winY + (winH / 2)

        return (btnX as text) & "," & (btnY as text)
    end tell
end tell
EOF
}

do_start_training() {
    info "🐕 Clicking Start Training..."

    osascript -e 'tell application "IOTA Train at Home" to activate' 2>/dev/null || true
    sleep 0.5

    # Strategy 1: AX click
    local ax_result
    ax_result="$(click_start_training_ax 2>&1)"
    if [[ "$ax_result" == "true" ]]; then
        info "🐕 ✓ Clicked Start Training via accessibility!"
        return 0
    fi

    # Strategy 2: Mouse click at center
    local coords
    coords="$(click_start_training_mouse 2>&1)"
    if [[ -n "$coords" && "$coords" == *","* ]]; then
        local click_result
        click_result="$(do_mouse_click "$coords" 2>&1)"
        if [[ "$click_result" == "CLICKED" ]]; then
            info "🐕 ✓ Clicked Start Training via mouse at ${coords}!"
            return 0
        fi
    fi

    # Strategy 3: Keyboard
    info "🐕 Trying keyboard for Start Training..."
    click_via_keyboard
    return 0
}

# =============================================================================
#  RECOVER: Full flow — Recover → wait → Start Training
# =============================================================================

do_recover() {
    info "🐕 Attempting recovery..."

    # Bring app to front
    osascript -e 'tell application "IOTA Train at Home" to activate' 2>/dev/null || true
    sleep 0.5

    # Strategy 1: Accessibility click
    info "🐕 Strategy 1: Accessibility tree click..."
    local ax_result
    ax_result="$(click_via_accessibility 2>&1)"
    if [[ "$ax_result" == "true" ]]; then
        info "🐕 ✓ Clicked Recover via accessibility!"
    else
        # Strategy 2: Mouse position click
        info "🐕 Strategy 2: Mouse click at button position..."
        local coords
        coords="$(click_via_mouse 2>&1)"
        if [[ -n "$coords" && "$coords" == *","* ]]; then
            local click_result
            click_result="$(do_mouse_click "$coords" 2>&1)"
            if [[ "$click_result" == "CLICKED" ]]; then
                info "🐕 ✓ Clicked Recover via mouse at ${coords}!"
            else
                warn "🐕 Mouse click result: ${click_result}"
            fi
        fi

        # Strategy 3: Keyboard Tab + Enter
        info "🐕 Strategy 3: Keyboard Tab + Enter..."
        click_via_keyboard
        info "🐕 ✓ Sent keyboard events"

        # Strategy 4: JS / Menu fallback
        info "🐕 Strategy 4: JS/Menu fallback..."
        click_via_js 2>/dev/null || true
    fi

    # Wait for app to reload after Recover
    info "🐕 Waiting for app to reload..."
    sleep 5

    # Now check if we need to click Start Training
    local post_check
    post_check="$(detect_crash 2>/dev/null)"

    if [[ "$post_check" == NEEDS_START:* ]]; then
        info "🐕 Start Training screen detected after recovery."
        do_start_training
        sleep 3
    elif [[ "$post_check" == CRASH:* ]]; then
        warn "🐕 Crash screen still showing. Will retry next cycle."
        return 1
    else
        info "🐕 ✓ App looks good after recovery!"
    fi

    return 0
}

# =============================================================================
#  MAIN WATCHDOG LOOP
# =============================================================================

watchdog_loop() {
    info "🐕 Watchdog active — checking every ${CHECK_INTERVAL}s..."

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
                error "🐕 ${MAX_RECOVERIES} consecutive crashes! Check the app manually."
                notify "IOTA Watchdog" "Too many crashes (${MAX_RECOVERIES}). Pausing."
                ((CONSECUTIVE_RECOVERIES++))
            fi
            sleep 60
            # Check if it recovered
            if ! detect_crash >/dev/null 2>&1; then
                info "🐕 App recovered on its own! Resetting."
                CONSECUTIVE_RECOVERIES=0
            fi
            continue
        fi

        # Detect crash or idle state
        local detect_result
        detect_result="$(detect_crash 2>/dev/null)"

        case "$detect_result" in
            "APP_NOT_RUNNING"|"NO_WINDOWS")
                # Not our job
                ;;
            "OK")
                if [[ $CONSECUTIVE_RECOVERIES -gt 0 ]]; then
                    info "🐕 Training stable. Reset counter (was ${CONSECUTIVE_RECOVERIES})."
                    CONSECUTIVE_RECOVERIES=0
                fi
                ;;
            NEEDS_START:*)
                warn "🐕 Start Training button detected — training is idle!"
                notify "IOTA Watchdog" "Clicking Start Training..."
                LAST_RECOVERY="$now"
                do_start_training
                ;;
            CRASH:*)
                ((CONSECUTIVE_RECOVERIES++))
                LAST_RECOVERY="$now"
                warn "🐕 CRASH DETECTED! Recovery attempt #${CONSECUTIVE_RECOVERIES}"
                notify "IOTA Watchdog" "Training crashed! Recovering... (#${CONSECUTIVE_RECOVERIES})"

                do_recover
                ;;
        esac
    done
}

# =============================================================================
#  CHECK ACCESSIBILITY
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
#  LaunchAgent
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
    echo "  test       Scan window once and try recovery if crash found"
    echo "  detect     Just check if crash screen is showing (no click)"
    echo "  click      Force click Recover now (even if no crash detected)"
    echo "  status     Show status"
    echo "  help       Show this help"
}

show_status() {
    banner
    if osascript -e "tell application \"System Events\" to return exists process \"${IOTA_APP_NAME}\"" 2>/dev/null | grep -q "true"; then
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
    echo ""
}

test_scan() {
    banner
    info "Scanning IOTA window..."
    echo ""

    if ! check_accessibility; then return 1; fi

    local result
    result="$(detect_crash 2>/dev/null)"

    case "$result" in
        "APP_NOT_RUNNING")
            warn "IOTA app is not running."
            ;;
        "NO_WINDOWS")
            warn "IOTA running but no windows visible."
            ;;
        "OK")
            info "Window looks normal — training running. ✓"
            ;;
        NEEDS_START:*)
            warn "Start Training button detected — training is idle!"
            echo ""
            info "Clicking Start Training..."
            do_start_training
            ;;
        CRASH:*)
            warn "CRASH SCREEN DETECTED!"
            warn "Text found: ${result#CRASH:}"
            echo ""
            info "Attempting full recovery (Recover → Start Training)..."
            do_recover
            ;;
    esac
    echo ""
}

force_click() {
    banner
    info "Force clicking Recover..."
    do_recover
}

main() {
    local cmd="${1:-run}"
    export IOTA_APP_NAME

    case "$cmd" in
        install)    banner; install_launchagent ;;
        uninstall)  uninstall_launchagent ;;
        test)       test_scan ;;
        detect)
            local r; r="$(detect_crash 2>/dev/null)"
            echo "$r"
            ;;
        click)      force_click ;;
        status)     show_status ;;
        help|--help|-h) usage ;;
        run|"")
            banner
            if ! check_accessibility; then
                error "Cannot run without Accessibility permissions."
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
