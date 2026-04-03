#!/bin/bash
# ============================================================================
#  IOTA Train at Home — Training Crash Watchdog
#  Separate from the auto-updater. Monitors the IOTA app UI for training
#  crash/error messages and auto-clicks Recover/Restart/Resume buttons.
#
#  The app stays open and processes keep running — only the training crashes
#  and shows a message on screen. This script catches that and recovers.
# ============================================================================
#
#  USAGE:
#    chmod +x iota-watchdog.sh
#    ./iota-watchdog.sh                # run in foreground
#    ./iota-watchdog.sh install        # auto-start on login
#    ./iota-watchdog.sh uninstall      # remove auto-start
#    ./iota-watchdog.sh status         # show status
#
#  IMPORTANT: This script needs Accessibility permissions!
#    System Settings → Privacy & Security → Accessibility
#    Add Terminal.app (or iTerm, etc) to the list.

# --- Configuration -----------------------------------------------------------

# How often to check the IOTA window (in seconds)
CHECK_INTERVAL="${IOTA_WATCHDOG_INTERVAL:-2}"

# App name (as shown in the menu bar / window title)
IOTA_APP_NAME="${IOTA_APP_NAME:-IOTA Train at Home}"

# Cooldown: don't click recover again within this window (seconds)
COOLDOWN="${IOTA_WATCHDOG_COOLDOWN:-15}"

# Max consecutive recoveries before alerting you (0 = unlimited)
MAX_RECOVERIES="${IOTA_WATCHDOG_MAX_RECOVERIES:-20}"

# Log file
LOG_FILE="${IOTA_WATCHDOG_LOG:-$HOME/.iota-watchdog.log}"

# Button/text keywords to look for (case insensitive matching)
# Add more words if you see different text on the crash screen
RECOVER_KEYWORDS="Recover Restart Resume Retry Reconnect Reopen Continue"

# Error/crash keywords to detect in the window (for logging)
CRASH_KEYWORDS="crash error failed stopped disconnected lost"

# --- End Configuration -------------------------------------------------------

# State
LAST_RECOVERY=0
CONSECUTIVE_RECOVERIES=0

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# --- Logging -----------------------------------------------------------------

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
    echo "║    🐕 IOTA Training Crash Watchdog v1.0             ║"
    echo "║    Auto-recovers when training crashes on screen    ║"
    echo "╚══════════════════════════════════════════════════════╝"
    echo -e "${NC}"
    echo ""
    echo "  App:       ${IOTA_APP_NAME}"
    echo "  Interval:  every ${CHECK_INTERVAL}s"
    echo "  Cooldown:  ${COOLDOWN}s between recoveries"
    echo "  Max:       ${MAX_RECOVERIES} consecutive (0=unlimited)"
    echo "  Log:       ${LOG_FILE}"
    echo ""
}

# --- macOS notification ------------------------------------------------------

notify() {
    osascript -e "display notification \"$2\" with title \"$1\"" 2>/dev/null || true
}

# --- Check accessibility permissions ----------------------------------------

check_accessibility() {
    # Try a simple AppleScript that requires accessibility
    local result
    result="$(osascript -e '
    tell application "System Events"
        return (exists process 1)
    end tell
    ' 2>&1)"

    if [[ "$result" == *"not allowed"* || "$result" == *"assistive"* || "$result" == *"1728"* ]]; then
        echo ""
        error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        error "  Accessibility permission required!"
        error ""
        error "  Go to: System Settings → Privacy & Security"
        error "         → Accessibility"
        error "  Add your terminal app (Terminal.app / iTerm / etc)"
        error "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
        echo ""
        return 1
    fi
    return 0
}

# =============================================================================
#  CORE: Scan IOTA window and click recover buttons
# =============================================================================

scan_and_recover() {
    # This AppleScript does the heavy lifting:
    #   1. Finds all windows of the IOTA app
    #   2. Scans ALL UI elements (buttons, static text, links, groups)
    #   3. Looks for crash/error text
    #   4. Looks for recover-type buttons and clicks them
    #   5. Returns what it found and what it clicked

    local result
    result="$(osascript << 'APPLESCRIPT'
    use framework "Foundation"
    use scripting additions

    set appName to do shell script "echo $IOTA_APP_NAME"
    if appName is "" then set appName to "IOTA Train at Home"

    set recoverWords to {"recover", "restart", "resume", "retry", "reconnect", "reopen", "continue", "start training", "start again", "try again", "ok"}
    set crashWords to {"crash", "error", "failed", "stopped", "disconnected", "lost", "problem", "unexpected", "terminated", "not responding"}

    set foundCrash to false
    set clickedButton to ""
    set crashText to ""

    tell application "System Events"
        -- Check if the app is running
        if not (exists process appName) then
            return "APP_NOT_RUNNING"
        end if

        tell process appName
            set frontmost to true
            delay 0.3

            set allWindows to every window
            if (count of allWindows) is 0 then
                return "NO_WINDOWS"
            end if

            repeat with w in allWindows
                -- Get all UI elements recursively (up to 4 levels deep)
                set allElements to {}

                try
                    set allElements to allElements & (every UI element of w)
                end try
                try
                    repeat with el in (every group of w)
                        set allElements to allElements & {el}
                        try
                            set allElements to allElements & (every UI element of el)
                        end try
                        try
                            repeat with el2 in (every group of el)
                                set allElements to allElements & {el2}
                                try
                                    set allElements to allElements & (every UI element of el2)
                                end try
                                try
                                    repeat with el3 in (every group of el2)
                                        set allElements to allElements & {el3}
                                        try
                                            set allElements to allElements & (every UI element of el3)
                                        end try
                                    end repeat
                                end try
                            end repeat
                        end try
                    end repeat
                end try

                -- Also check scroll areas and web areas (Electron apps)
                try
                    repeat with sa in (every scroll area of w)
                        set allElements to allElements & {sa}
                        try
                            set allElements to allElements & (every UI element of sa)
                        end try
                        try
                            repeat with wa in (every group of sa)
                                set allElements to allElements & {wa}
                                try
                                    set allElements to allElements & (every UI element of wa)
                                end try
                            end repeat
                        end try
                    end repeat
                end try

                -- Scan all elements
                repeat with elem in allElements
                    try
                        set elemName to ""
                        try
                            set elemName to name of elem
                        end try
                        set elemValue to ""
                        try
                            set elemValue to value of elem
                        end try
                        set elemDesc to ""
                        try
                            set elemDesc to description of elem
                        end try
                        set elemRole to ""
                        try
                            set elemRole to role of elem
                        end try
                        set elemTitle to ""
                        try
                            set elemTitle to title of elem
                        end try

                        -- Combine all text from this element
                        set allText to (elemName & " " & elemValue & " " & elemDesc & " " & elemTitle)

                        -- Check for crash/error text
                        repeat with cw in crashWords
                            if allText contains (cw as text) then
                                set foundCrash to true
                                if crashText is "" then
                                    set crashText to allText
                                end if
                            end if
                        end repeat

                        -- Check for recover buttons and click them
                        if clickedButton is "" then
                            if elemRole contains "Button" or elemRole contains "AXButton" or elemRole contains "AXLink" then
                                repeat with rw in recoverWords
                                    if allText contains (rw as text) then
                                        try
                                            click elem
                                            set clickedButton to elemName
                                        end try
                                        exit repeat
                                    end if
                                end repeat
                            end if

                            -- Also try clicking static text / links that look like buttons
                            if clickedButton is "" and (elemRole contains "Link" or elemRole contains "AXLink") then
                                repeat with rw in recoverWords
                                    if allText contains (rw as text) then
                                        try
                                            click elem
                                            set clickedButton to elemName
                                        end try
                                        exit repeat
                                    end if
                                end repeat
                            end if
                        end if

                    end try
                end repeat
            end repeat
        end tell
    end tell

    if clickedButton is not "" then
        return "CLICKED:" & clickedButton
    else if foundCrash then
        return "CRASH_DETECTED:" & (text 1 thru (min of {200, length of crashText}) of crashText)
    else
        return "OK"
    end if

APPLESCRIPT
    2>&1)" || true

    echo "$result"
}

# =============================================================================
#  Fallback: keyboard-based recovery
# =============================================================================

try_keyboard_recovery() {
    # If we detected a crash but couldn't find a button, try:
    #   1. Press Enter (might hit a default "Recover" button)
    #   2. Press Tab + Enter (might focus and hit the button)
    #   3. Press Escape first to close any overlay, then Enter

    osascript << 'APPLESCRIPT'
    tell application "System Events"
        try
            set appName to do shell script "echo $IOTA_APP_NAME"
            if appName is "" then set appName to "IOTA Train at Home"
            tell process appName
                set frontmost to true
                delay 0.5
                -- Try Enter key (hits default button)
                key code 36
                delay 1
                -- Try Tab then Enter (focus next button, then press)
                key code 48
                delay 0.3
                key code 36
            end tell
        end try
    end tell
APPLESCRIPT
    2>/dev/null || true
}

# =============================================================================
#  Main watchdog loop
# =============================================================================

watchdog_loop() {
    info "🐕 Watchdog active — monitoring IOTA window..."

    while true; do
        sleep "$CHECK_INTERVAL"

        local now
        now="$(date +%s)"

        # Cooldown check
        local elapsed=$((now - LAST_RECOVERY))
        if [[ $elapsed -lt $COOLDOWN ]]; then
            continue
        fi

        # Max recoveries check
        if [[ $MAX_RECOVERIES -gt 0 && $CONSECUTIVE_RECOVERIES -ge $MAX_RECOVERIES ]]; then
            if [[ $CONSECUTIVE_RECOVERIES -eq $MAX_RECOVERIES ]]; then
                error "🐕 Hit max recoveries (${MAX_RECOVERIES}). Giving up."
                error "   Something is seriously wrong. Check the app."
                notify "IOTA Watchdog" "Training crashed ${MAX_RECOVERIES} times. Check manually!"
                ((CONSECUTIVE_RECOVERIES++))
            fi
            # Keep checking but less frequently
            sleep 60
            # Check if training recovered on its own
            local check
            check="$(scan_and_recover 2>/dev/null)"
            if [[ "$check" == "OK" ]]; then
                info "🐕 Training recovered on its own! Resetting counter."
                CONSECUTIVE_RECOVERIES=0
            fi
            continue
        fi

        # Scan the window
        local result
        result="$(scan_and_recover 2>/dev/null)"

        case "$result" in
            "APP_NOT_RUNNING")
                # App not running at all — not our job (auto-updater handles this)
                ;;

            "NO_WINDOWS")
                # App running but no windows — might be minimized, skip
                ;;

            "OK")
                # Everything fine
                if [[ $CONSECUTIVE_RECOVERIES -gt 0 ]]; then
                    info "🐕 Training stable. Resetting counter (was: ${CONSECUTIVE_RECOVERIES} recoveries)."
                    CONSECUTIVE_RECOVERIES=0
                fi
                ;;

            CLICKED:*)
                local button="${result#CLICKED:}"
                ((CONSECUTIVE_RECOVERIES++))
                LAST_RECOVERY="$now"
                warn "🐕 CLICKED \"${button}\" — recovery #${CONSECUTIVE_RECOVERIES}"
                notify "IOTA Watchdog" "Training crashed. Clicked \"${button}\" (#${CONSECUTIVE_RECOVERIES})"
                ;;

            CRASH_DETECTED:*)
                local text="${result#CRASH_DETECTED:}"
                warn "🐕 Crash detected but no button found: ${text}"
                info "🐕 Trying keyboard recovery (Enter key)..."

                try_keyboard_recovery
                ((CONSECUTIVE_RECOVERIES++))
                LAST_RECOVERY="$now"
                notify "IOTA Watchdog" "Training crashed. Tried keyboard recovery (#${CONSECUTIVE_RECOVERIES})"
                ;;

            *"not allowed"*|*"assistive"*|*"1728"*)
                error "🐕 Accessibility permission denied! Cannot monitor window."
                error "   System Settings → Privacy & Security → Accessibility"
                notify "IOTA Watchdog" "Needs Accessibility permission!"
                sleep 60
                ;;

            *)
                # Unknown response — log it
                if [[ -n "$result" && "$result" != *"execution error"* ]]; then
                    warn "🐕 Unexpected: ${result}"
                fi
                ;;
        esac
    done
}

# --- LaunchAgent (separate from auto-updater) --------------------------------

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
    echo ""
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

# --- CLI ---------------------------------------------------------------------

usage() {
    echo "Usage: $0 [command]"
    echo ""
    echo "Commands:"
    echo "  (none)     Run watchdog (default)"
    echo "  install    Install as LaunchAgent (auto-start on login)"
    echo "  uninstall  Remove the LaunchAgent"
    echo "  test       Scan the IOTA window once and show what's found"
    echo "  status     Show watchdog status"
    echo "  help       Show this help"
}

show_status() {
    banner

    # Check if IOTA app is running
    if osascript -e "tell application \"System Events\" to return exists process \"${IOTA_APP_NAME}\"" 2>/dev/null | grep -q "true"; then
        echo -e "  IOTA app:        ${GREEN}RUNNING${NC}"
    else
        echo -e "  IOTA app:        ${RED}NOT RUNNING${NC}"
    fi

    # Check LaunchAgent
    local plist_path="$HOME/Library/LaunchAgents/ai.macrocosmos.iota-watchdog.plist"
    if [[ -f "$plist_path" ]]; then
        echo -e "  Watchdog:        ${GREEN}INSTALLED (LaunchAgent)${NC}"
    else
        echo -e "  Watchdog:        ${YELLOW}NOT INSTALLED${NC}"
    fi

    # Check accessibility
    if check_accessibility 2>/dev/null; then
        echo -e "  Accessibility:   ${GREEN}GRANTED${NC}"
    else
        echo -e "  Accessibility:   ${RED}NOT GRANTED${NC}"
    fi

    echo ""
}

test_scan() {
    banner
    info "Running single scan of IOTA window..."
    echo ""

    if ! check_accessibility; then
        return 1
    fi

    local result
    result="$(scan_and_recover)"

    echo ""
    case "$result" in
        "APP_NOT_RUNNING")
            warn "IOTA app is not running."
            ;;
        "NO_WINDOWS")
            warn "IOTA is running but no windows found (minimized?)."
            ;;
        "OK")
            info "Window looks normal — no crash detected. ✓"
            ;;
        CLICKED:*)
            info "Found and clicked: ${result#CLICKED:}"
            ;;
        CRASH_DETECTED:*)
            warn "Crash detected: ${result#CRASH_DETECTED:}"
            warn "But no clickable recover button was found."
            ;;
        *)
            warn "Result: ${result}"
            ;;
    esac
    echo ""
}

# --- Entrypoint --------------------------------------------------------------

main() {
    local cmd="${1:-run}"

    # Export for AppleScript subshells
    export IOTA_APP_NAME

    case "$cmd" in
        install)   banner; install_launchagent ;;
        uninstall) uninstall_launchagent ;;
        test)      test_scan ;;
        status)    show_status ;;
        help|--help|-h) usage ;;
        run|"")
            banner

            if ! check_accessibility; then
                error "Cannot run without Accessibility permissions."
                exit 1
            fi

            info "Starting crash watchdog (Ctrl+C to stop)..."
            echo ""
            trap 'info "Watchdog shutting down."; exit 0' INT TERM
            watchdog_loop
            ;;
        *) error "Unknown: $cmd"; usage; exit 1 ;;
    esac
}

main "$@"
