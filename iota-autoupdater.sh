#!/bin/bash
# ============================================================================
#  IOTA Train at Home — Auto-Updater v2.0 for macOS
#  Checks MULTIPLE sources in parallel for new versions:
#    1. GitHub API  (api.github.com — fast but rate-limited 60/hr)
#    2. GitHub HTML (github.com releases page — no rate limit)
#    3. IOTA website (iota.macrocosmos.ai — no rate limit)
#  Whichever finds a new version first → stop, download, update, restart.
# ============================================================================
#
#  USAGE:
#    chmod +x iota-autoupdater.sh
#    ./iota-autoupdater.sh
#
#  CONFIG (edit below or set as environment variables):

# --- Configuration -----------------------------------------------------------

# GitHub repo to watch for releases
GITHUB_REPO="${IOTA_GITHUB_REPO:-macrocosm-os/iota-cli}"

# How often to check for updates (in seconds). Default: every 10 minutes.
CHECK_INTERVAL="${IOTA_CHECK_INTERVAL:-1}"

# Where the IOTA / Train at Home app lives on your Mac.
IOTA_APP_DIR="${IOTA_APP_DIR:-$HOME/Applications}"
IOTA_APP_NAME="${IOTA_APP_NAME:-IOTA Train at Home.app}"
IOTA_APP_PATH="${IOTA_APP_DIR}/${IOTA_APP_NAME}"

# If IOTA is a plain binary (not a .app bundle), set this instead:
IOTA_BINARY="${IOTA_BINARY:-}"

# Process name to look for when stopping IOTA (used with pkill / pgrep)
IOTA_PROCESS_NAME="${IOTA_PROCESS_NAME:-IOTA Train at Home}"

# IOTA website URLs to check
IOTA_WEBSITE="${IOTA_WEBSITE:-https://iota.macrocosmos.ai}"
IOTA_TAH_PAGE="${IOTA_TAH_PAGE:-https://iota.macrocosmos.ai/train-at-home}"

# Temp directory for downloads
TEMP_DIR="${IOTA_TEMP_DIR:-/tmp/iota-update}"

# Log file
LOG_FILE="${IOTA_LOG_FILE:-$HOME/.iota-autoupdater.log}"

# File to persist the currently installed version tag
VERSION_FILE="${IOTA_VERSION_FILE:-$HOME/.iota-current-version}"

# macOS architecture: auto-detect arm64 (Apple Silicon) vs x86_64 (Intel)
ARCH="$(uname -m)"

# --- End Configuration -------------------------------------------------------

set -euo pipefail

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
    local msg="$*"
    local ts
    ts="$(date '+%Y-%m-%d %H:%M:%S')"
    echo -e "${ts} [${level}] ${msg}" | tee -a "$LOG_FILE"
}

info()  { log "${GREEN}INFO${NC} " "$@"; }
warn()  { log "${YELLOW}WARN${NC} " "$@"; }
error() { log "${RED}ERROR${NC}" "$@"; }

banner() {
    echo -e "${CYAN}${BOLD}"
    echo "╔══════════════════════════════════════════════════════╗"
    echo "║    ⚛️  IOTA Train at Home — Auto-Updater v2.0       ║"
    echo "║    Bittensor Subnet 9 · Multi-Source Checker        ║"
    echo "╚══════════════════════════════════════════════════════╝"
    echo -e "${NC}"
    echo ""
    echo "  Sources:"
    echo "    1. GitHub API:  api.github.com/repos/${GITHUB_REPO}"
    echo "    2. GitHub HTML: github.com/${GITHUB_REPO}/releases"
    echo "    3. IOTA Site:   ${IOTA_WEBSITE}"
    echo ""
    echo "  Interval:  every ${CHECK_INTERVAL}s"
    echo "  Arch:      ${ARCH}"
    echo "  Log:       ${LOG_FILE}"
    echo ""
}

# --- Helpers -----------------------------------------------------------------

get_current_version() {
    if [[ -f "$VERSION_FILE" ]]; then
        cat "$VERSION_FILE"
    else
        echo "unknown"
    fi
}

save_current_version() {
    echo "$1" > "$VERSION_FILE"
}

json_get() {
    local json="$1"
    local key="$2"
    echo "$json" | python3 -c "
import sys, json
try:
    data = json.load(sys.stdin)
    if isinstance(data, list):
        data = data[0] if data else {}
    print(data.get('$key', ''))
except:
    print('')
" 2>/dev/null
}

get_asset_urls() {
    local json="$1"
    echo "$json" | python3 -c "
import sys, json
try:
    data = json.load(sys.stdin)
    assets = data.get('assets', [])
    for a in assets:
        print(a.get('browser_download_url', ''))
except:
    pass
" 2>/dev/null
}

# =============================================================================
#  SOURCE 1: GitHub API (rate-limited 60/hr unauthenticated)
# =============================================================================

check_github_api() {
    local api_url="https://api.github.com/repos/${GITHUB_REPO}/releases/latest"
    local json
    json="$(curl -sf --max-time 15 "$api_url" 2>/dev/null || echo "")"

    if [[ -z "$json" || "$json" == *'"message"'* ]]; then
        local tags_url="https://api.github.com/repos/${GITHUB_REPO}/tags?per_page=1"
        json="$(curl -sf --max-time 15 "$tags_url" 2>/dev/null || echo "")"
        if [[ -n "$json" && "$json" != "[]" ]]; then
            local tag
            tag="$(json_get "$json" "name")"
            if [[ -n "$tag" ]]; then
                echo "API|${tag}|"
                return 0
            fi
        fi
        return 1
    fi

    local tag_name
    tag_name="$(json_get "$json" "tag_name")"
    local asset_urls
    asset_urls="$(get_asset_urls "$json")"

    if [[ -n "$tag_name" ]]; then
        echo "API|${tag_name}|${asset_urls}"
        return 0
    fi
    return 1
}

# =============================================================================
#  SOURCE 2: GitHub HTML releases page (NO rate limit)
# =============================================================================

check_github_html() {
    local url="https://github.com/${GITHUB_REPO}/releases"
    local html
    html="$(curl -sf --max-time 15 -L "$url" 2>/dev/null || echo "")"

    if [[ -z "$html" ]]; then
        return 1
    fi

    local tag
    tag="$(echo "$html" | python3 -c "
import sys, re
html = sys.stdin.read()
matches = re.findall(r'/releases/tag/([^\"'\''&<> ]+)', html)
if matches:
    print(matches[0])
else:
    titles = re.findall(r'<h2[^>]*>.*?([vV]?\d+\.\d+[^<]*)', html, re.DOTALL)
    if titles:
        print(titles[0].strip())
" 2>/dev/null)"

    local download_urls
    download_urls="$(echo "$html" | python3 -c "
import sys, re
html = sys.stdin.read()
urls = re.findall(r'href=\"(https://github.com/[^\"]+/releases/download/[^\"]+)\"', html)
for u in urls:
    print(u)
urls2 = re.findall(r'href=\"(https://[^\"]+\.(?:dmg|zip|tar\.gz|tgz))\"', html)
for u in urls2:
    print(u)
" 2>/dev/null)"

    if [[ -n "$tag" ]]; then
        echo "HTML|${tag}|${download_urls}"
        return 0
    fi
    return 1
}

# =============================================================================
#  SOURCE 3: IOTA Website (NO rate limit)
# =============================================================================

check_iota_website() {
    local html
    html="$(curl -sf --max-time 15 -L "$IOTA_WEBSITE" 2>/dev/null || echo "")"

    local tah_html
    tah_html="$(curl -sf --max-time 15 -L "$IOTA_TAH_PAGE" 2>/dev/null || echo "")"

    local combined="${html}${tah_html}"

    if [[ -z "$combined" ]]; then
        return 1
    fi

    local version_and_url
    version_and_url="$(echo "$combined" | python3 -c "
import sys, re

html = sys.stdin.read()

version = ''
download_url = ''

ver_matches = re.findall(r'[vV]?(\d+\.\d+\.\d+(?:[.-]\w+)*)', html)

url_matches = re.findall(r'href=[\"'\''](https?://[^\"'\'']+\.(?:dmg|zip|tar\.gz|tgz|pkg))[\"'\'']', html, re.IGNORECASE)
gh_urls = re.findall(r'href=[\"'\''](https?://github\.com/[^\"'\'']+/releases/download/[^\"'\'']+)[\"'\'']', html)
app_urls = re.findall(r'href=[\"'\''](https?://[^\"'\'']*(?:download|release|dist)[^\"'\'']*)[\"'\'']', html, re.IGNORECASE)

all_urls = url_matches + gh_urls + app_urls

for u in all_urls:
    vm = re.search(r'[vV]?(\d+\.\d+\.\d+(?:[.-]\w+)*)', u)
    if vm:
        version = vm.group(0)
        download_url = u
        break

if not version and ver_matches:
    version = ver_matches[0]

if not download_url and all_urls:
    download_url = all_urls[0]

if version or download_url:
    print(f'{version}|{download_url}')
" 2>/dev/null)"

    if [[ -n "$version_and_url" ]]; then
        local ver="${version_and_url%%|*}"
        local url="${version_and_url#*|}"
        if [[ -n "$ver" || -n "$url" ]]; then
            echo "WEB|${ver}|${url}"
            return 0
        fi
    fi
    return 1
}

# =============================================================================
#  MULTI-SOURCE CHECK: Run all 3 in parallel, first new version wins
# =============================================================================

check_all_sources() {
    local current_version
    current_version="$(get_current_version)"

    info "Checking 3 sources in parallel... (current: ${current_version})"

    local tmpdir
    tmpdir="$(mktemp -d /tmp/iota-check.XXXXXX)"

    # Launch all 3 checks in background
    (check_github_api  > "${tmpdir}/api.txt"  2>/dev/null; echo $? > "${tmpdir}/api.rc")  &
    local pid_api=$!
    (check_github_html > "${tmpdir}/html.txt" 2>/dev/null; echo $? > "${tmpdir}/html.rc") &
    local pid_html=$!
    (check_iota_website > "${tmpdir}/web.txt" 2>/dev/null; echo $? > "${tmpdir}/web.rc")  &
    local pid_web=$!

    # Poll results — first one with a NEW version wins
    local waited=0
    while [[ $waited -lt 20 ]]; do
        for src in api html web; do
            if [[ -f "${tmpdir}/${src}.rc" && -s "${tmpdir}/${src}.txt" ]]; then
                local rc
                rc="$(cat "${tmpdir}/${src}.rc")"
                if [[ "$rc" == "0" ]]; then
                    local result
                    result="$(cat "${tmpdir}/${src}.txt")"
                    local source="${result%%|*}"
                    local rest="${result#*|}"
                    local tag="${rest%%|*}"
                    local urls="${rest#*|}"

                    if [[ -n "$tag" && "$tag" != "$current_version" ]]; then
                        info "  ✓ ${source}: version ${tag} — NEW! (first responder wins)"

                        kill $pid_api $pid_html $pid_web 2>/dev/null || true
                        wait $pid_api $pid_html $pid_web 2>/dev/null || true
                        rm -rf "$tmpdir"

                        echo "${tag}|${urls}"
                        return 0
                    elif [[ -n "$tag" ]]; then
                        info "  ✓ ${source}: version ${tag} (same as current)"
                    fi
                fi
            fi
        done

        local done_count=0
        for src in api html web; do
            [[ -f "${tmpdir}/${src}.rc" ]] && ((done_count++)) || true
        done
        [[ $done_count -ge 3 ]] && break

        sleep 1
        ((waited++))
    done

    wait $pid_api $pid_html $pid_web 2>/dev/null || true

    # Log what each source found
    for src in api html web; do
        if [[ -s "${tmpdir}/${src}.txt" ]]; then
            local result
            result="$(cat "${tmpdir}/${src}.txt")"
            local source="${result%%|*}"
            local rest="${result#*|}"
            local tag="${rest%%|*}"
            [[ -n "$tag" ]] && info "  ✓ ${source}: version ${tag}"
        else
            local label="?"
            case "$src" in
                api)  label="GitHub API" ;;
                html) label="GitHub HTML" ;;
                web)  label="IOTA Website" ;;
            esac
            warn "  ✗ ${label}: no response or error"
        fi
    done

    rm -rf "$tmpdir"
    info "Already up to date! ✓"
    return 1
}

# --- Pick the best download asset for macOS ----------------------------------

pick_asset_url() {
    local urls="$1"
    local best=""

    local arch_patterns=()
    if [[ "$ARCH" == "arm64" ]]; then
        arch_patterns=("arm64" "aarch64" "apple-silicon" "universal")
    else
        arch_patterns=("x86_64" "amd64" "intel" "universal")
    fi

    # Try DMG first (best for macOS .app)
    for pattern in "${arch_patterns[@]}"; do
        best=$(echo "$urls" | grep -i "\.dmg" | grep -i "$pattern" | head -1)
        [[ -n "$best" ]] && echo "$best" && return
    done
    best=$(echo "$urls" | grep -i "\.dmg" | grep -i "mac\|darwin\|osx\|macos" | head -1)
    [[ -n "$best" ]] && echo "$best" && return
    best=$(echo "$urls" | grep -i "\.dmg" | head -1)
    [[ -n "$best" ]] && echo "$best" && return

    # Try ZIP
    for pattern in "${arch_patterns[@]}"; do
        best=$(echo "$urls" | grep -i "\.zip" | grep -i "$pattern" | grep -i "mac\|darwin\|osx\|macos" | head -1)
        [[ -n "$best" ]] && echo "$best" && return
    done
    best=$(echo "$urls" | grep -i "\.zip" | grep -i "mac\|darwin\|osx\|macos" | head -1)
    [[ -n "$best" ]] && echo "$best" && return

    # Try tar.gz
    for pattern in "${arch_patterns[@]}"; do
        best=$(echo "$urls" | grep -i "\.tar\.gz\|\.tgz" | grep -i "$pattern" | grep -i "mac\|darwin\|osx\|macos" | head -1)
        [[ -n "$best" ]] && echo "$best" && return
    done
    best=$(echo "$urls" | grep -i "\.tar\.gz\|\.tgz" | grep -i "mac\|darwin\|osx\|macos" | head -1)
    [[ -n "$best" ]] && echo "$best" && return

    # Fallback
    best=$(echo "$urls" | grep -i "mac\|darwin\|osx\|macos" | head -1)
    [[ -n "$best" ]] && echo "$best" && return

    best=$(echo "$urls" | grep -iv "linux\|windows\|win64\|win32\|\.deb\|\.rpm\|\.exe\|\.msi" | head -1)
    echo "$best"
}

# --- Stop IOTA ---------------------------------------------------------------

stop_iota() {
    info "Stopping IOTA processes..."

    if [[ -n "$IOTA_APP_NAME" ]]; then
        osascript -e "tell application \"${IOTA_APP_NAME%.app}\" to quit" 2>/dev/null || true
        sleep 3
    fi

    if pgrep -f "$IOTA_PROCESS_NAME" >/dev/null 2>&1; then
        pkill -f "$IOTA_PROCESS_NAME" 2>/dev/null || true
        sleep 3
    fi

    if pgrep -f "$IOTA_PROCESS_NAME" >/dev/null 2>&1; then
        warn "Force killing..."
        pkill -9 -f "$IOTA_PROCESS_NAME" 2>/dev/null || true
        sleep 2
    fi

    if pgrep -f "$IOTA_PROCESS_NAME" >/dev/null 2>&1; then
        error "Failed to stop all IOTA processes"
        return 1
    fi

    info "IOTA stopped."
}

# --- Install update ----------------------------------------------------------

install_update() {
    local download_url="$1"
    local filename
    filename="$(basename "$download_url" | cut -d'?' -f1)"

    info "Downloading: ${download_url}"
    mkdir -p "$TEMP_DIR"
    curl -L --progress-bar --max-time 600 -o "${TEMP_DIR}/${filename}" "$download_url"

    if [[ ! -f "${TEMP_DIR}/${filename}" ]]; then
        error "Download failed!"
        return 1
    fi

    info "Download complete: ${filename}"

    case "$filename" in
        *.dmg)            install_from_dmg "${TEMP_DIR}/${filename}" ;;
        *.zip)            install_from_zip "${TEMP_DIR}/${filename}" ;;
        *.tar.gz|*.tgz)   install_from_tarball "${TEMP_DIR}/${filename}" ;;
        *.pkg)            install_from_pkg "${TEMP_DIR}/${filename}" ;;
        *)                install_raw_binary "${TEMP_DIR}/${filename}" ;;
    esac
}

install_from_dmg() {
    local dmg_path="$1"
    local mount_point="/Volumes/IOTA_Update_$$"

    info "Mounting DMG..."
    hdiutil attach "$dmg_path" -mountpoint "$mount_point" -nobrowse -quiet 2>/dev/null

    local app_found=""
    for app in "$mount_point"/*.app; do
        [[ -d "$app" ]] && app_found="$app" && break
    done

    if [[ -n "$app_found" ]]; then
        local app_basename
        app_basename="$(basename "$app_found")"
        info "Found: ${app_basename}"
        [[ -d "${IOTA_APP_DIR}/${app_basename}" ]] && rm -rf "${IOTA_APP_DIR}/${app_basename}"
        cp -R "$app_found" "${IOTA_APP_DIR}/"
        xattr -rd com.apple.quarantine "${IOTA_APP_DIR}/${app_basename}" 2>/dev/null || true
        IOTA_APP_NAME="$app_basename"
        IOTA_APP_PATH="${IOTA_APP_DIR}/${IOTA_APP_NAME}"
    else
        warn "No .app in DMG; copying files..."
        mkdir -p "${IOTA_APP_DIR}/iota-bin"
        cp -R "$mount_point"/* "${IOTA_APP_DIR}/iota-bin/" 2>/dev/null || true
        xattr -rd com.apple.quarantine "${IOTA_APP_DIR}/iota-bin" 2>/dev/null || true
    fi

    hdiutil detach "$mount_point" -quiet 2>/dev/null || true
    info "DMG install done."
}

install_from_zip() {
    local zip_path="$1"
    local extract_dir="${TEMP_DIR}/extracted"
    mkdir -p "$extract_dir"
    unzip -o "$zip_path" -d "$extract_dir" >/dev/null

    local app_found=""
    app_found="$(find "$extract_dir" -maxdepth 2 -name "*.app" -type d | head -1)"

    if [[ -n "$app_found" ]]; then
        local app_basename
        app_basename="$(basename "$app_found")"
        [[ -d "${IOTA_APP_DIR}/${app_basename}" ]] && rm -rf "${IOTA_APP_DIR}/${app_basename}"
        cp -R "$app_found" "${IOTA_APP_DIR}/"
        xattr -rd com.apple.quarantine "${IOTA_APP_DIR}/${app_basename}" 2>/dev/null || true
        IOTA_APP_NAME="$app_basename"
        IOTA_APP_PATH="${IOTA_APP_DIR}/${IOTA_APP_NAME}"
    else
        mkdir -p "${IOTA_APP_DIR}/iota-bin"
        cp -R "$extract_dir"/* "${IOTA_APP_DIR}/iota-bin/"
        xattr -rd com.apple.quarantine "${IOTA_APP_DIR}/iota-bin" 2>/dev/null || true
    fi
}

install_from_tarball() {
    local tar_path="$1"
    local extract_dir="${TEMP_DIR}/extracted"
    mkdir -p "$extract_dir"
    tar -xzf "$tar_path" -C "$extract_dir"
    mkdir -p "${IOTA_APP_DIR}/iota-bin"
    cp -R "$extract_dir"/* "${IOTA_APP_DIR}/iota-bin/"
    xattr -rd com.apple.quarantine "${IOTA_APP_DIR}/iota-bin" 2>/dev/null || true
}

install_from_pkg() {
    local pkg_path="$1"
    info "Installing PKG..."
    sudo installer -pkg "$pkg_path" -target / 2>/dev/null || \
        installer -pkg "$pkg_path" -target CurrentUserHomeDirectory 2>/dev/null || {
            error "PKG install failed"; return 1
        }
}

install_raw_binary() {
    local bin_path="$1"
    mkdir -p "${IOTA_APP_DIR}/iota-bin"
    cp "$bin_path" "${IOTA_APP_DIR}/iota-bin/"
    chmod +x "${IOTA_APP_DIR}/iota-bin/$(basename "$bin_path")"
    xattr -rd com.apple.quarantine "${IOTA_APP_DIR}/iota-bin/$(basename "$bin_path")" 2>/dev/null || true
}

# --- Start IOTA --------------------------------------------------------------

start_iota() {
    info "Starting IOTA..."

    if [[ -d "$IOTA_APP_PATH" ]]; then
        open "$IOTA_APP_PATH"
    elif [[ -n "$IOTA_BINARY" && -x "$IOTA_BINARY" ]]; then
        nohup "$IOTA_BINARY" >> "$LOG_FILE" 2>&1 &
    elif [[ -d "${IOTA_APP_DIR}/iota-bin" ]]; then
        local bin
        bin="$(find "${IOTA_APP_DIR}/iota-bin" -maxdepth 2 -type f -perm +111 | head -1)"
        if [[ -n "$bin" ]]; then
            nohup "$bin" >> "$LOG_FILE" 2>&1 &
        else
            error "No executable found"; return 1
        fi
    else
        error "Cannot find IOTA app at: ${IOTA_APP_PATH}"; return 1
    fi

    sleep 5

    if pgrep -f "$IOTA_PROCESS_NAME" >/dev/null 2>&1; then
        info "IOTA started! Training should begin shortly."
    else
        warn "IOTA process not detected yet — may take a moment."
    fi
}

# --- Notification ------------------------------------------------------------

notify() {
    osascript -e "display notification \"$2\" with title \"$1\"" 2>/dev/null || true
}

# --- Cleanup -----------------------------------------------------------------

cleanup() {
    rm -rf "$TEMP_DIR" 2>/dev/null || true
}

# --- Main update check -------------------------------------------------------

check_and_update() {
    local result
    result="$(check_all_sources)" || return 0

    local new_tag="${result%%|*}"
    local urls="${result#*|}"
    local current_version
    current_version="$(get_current_version)"

    echo ""
    info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    info "🚀 NEW VERSION: ${new_tag} (was: ${current_version})"
    info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""

    notify "IOTA Updater" "New version ${new_tag} found! Updating..."

    local download_url=""
    if [[ -n "$urls" ]]; then
        download_url="$(pick_asset_url "$urls")"
    fi

    if [[ -z "$download_url" ]]; then
        download_url="https://github.com/${GITHUB_REPO}/archive/refs/tags/${new_tag}.tar.gz"
        warn "No binary asset found — using source tarball."
    fi

    info "Download: ${download_url}"

    stop_iota || { error "Could not stop IOTA"; notify "IOTA Updater" "Update failed"; return 1; }

    install_update "$download_url" || {
        error "Install failed!"
        notify "IOTA Updater" "Update failed"
        start_iota || true
        return 1
    }

    save_current_version "$new_tag"
    cleanup
    start_iota || { error "Failed to restart"; notify "IOTA Updater" "Installed but won't start"; return 1; }

    echo ""
    info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    info "✅ UPDATED: ${current_version} → ${new_tag}"
    info "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""

    notify "IOTA Updater" "Updated to ${new_tag}! Training resumed."
}

# --- LaunchAgent -------------------------------------------------------------

install_launchagent() {
    local plist_path="$HOME/Library/LaunchAgents/ai.macrocosmos.iota-autoupdater.plist"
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
    <string>ai.macrocosmos.iota-autoupdater</string>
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
</dict>
</plist>
PLIST

    launchctl load "$plist_path" 2>/dev/null || true
    info "LaunchAgent installed! Runs on login + stays alive."
    info "Plist: ${plist_path}"
    info ""
    info "To remove: ./iota-autoupdater.sh uninstall"
}

uninstall_launchagent() {
    local plist_path="$HOME/Library/LaunchAgents/ai.macrocosmos.iota-autoupdater.plist"
    if [[ -f "$plist_path" ]]; then
        launchctl unload "$plist_path" 2>/dev/null || true
        rm -f "$plist_path"
        info "LaunchAgent removed."
    else
        warn "No LaunchAgent found."
    fi
}

# --- CLI ---------------------------------------------------------------------

usage() {
    echo "Usage: $0 [command]"
    echo ""
    echo "Commands:"
    echo "  (none)     Run auto-updater loop (default)"
    echo "  check      Check all 3 sources once and exit"
    echo "  install    Install as macOS LaunchAgent"
    echo "  uninstall  Remove the LaunchAgent"
    echo "  start      Start IOTA"
    echo "  stop       Stop IOTA"
    echo "  status     Show current status"
    echo "  version    Show versions from all sources"
    echo "  help       Show this help"
}

show_status() {
    banner
    echo "  Installed version: $(get_current_version)"

    if pgrep -f "$IOTA_PROCESS_NAME" >/dev/null 2>&1; then
        echo -e "  IOTA status:       ${GREEN}RUNNING${NC}"
    else
        echo -e "  IOTA status:       ${RED}STOPPED${NC}"
    fi

    local plist_path="$HOME/Library/LaunchAgents/ai.macrocosmos.iota-autoupdater.plist"
    if [[ -f "$plist_path" ]]; then
        echo -e "  Auto-updater:      ${GREEN}INSTALLED${NC}"
    else
        echo -e "  Auto-updater:      ${YELLOW}NOT INSTALLED${NC}"
    fi
    echo ""
}

# --- Entrypoint --------------------------------------------------------------

main() {
    local cmd="${1:-run}"

    case "$cmd" in
        check)     banner; check_and_update ;;
        install)   banner; install_launchagent ;;
        uninstall) uninstall_launchagent ;;
        start)     start_iota ;;
        stop)      stop_iota ;;
        status)    show_status ;;
        version)
            echo "Installed: $(get_current_version)"
            echo "Checking sources..."
            check_github_api 2>/dev/null | head -1 || echo "  GitHub API: unavailable"
            check_github_html 2>/dev/null | head -1 || echo "  GitHub HTML: unavailable"
            check_iota_website 2>/dev/null | head -1 || echo "  IOTA Website: unavailable"
            ;;
        help|--help|-h) usage ;;
        run|"")
            banner
            info "Multi-source auto-updater running (Ctrl+C to stop)..."
            echo ""
            trap 'info "Shutting down."; exit 0' INT TERM
            while true; do
                check_and_update || true
                info "Next check in ${CHECK_INTERVAL}s..."
                sleep "$CHECK_INTERVAL"
            done
            ;;
        *) error "Unknown: $cmd"; usage; exit 1 ;;
    esac
}

main "$@"
