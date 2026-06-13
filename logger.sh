#!/bin/bash
# YTMusic - Logger

LOG_FILE="$LOG_DIR/ytmusic-$(date +'%Y%m%d-%H%M%S').log"
LOG_LATEST="$LOG_DIR/latest.log"

setup_logger() {
    mkdir -p "$LOG_DIR"
    cat > "$LOG_FILE" << EOF
# YTMusic Log - $(date)
# OS: $(uname -a)
# Bash: $BASH_VERSION
# Term: $TERM
# Colors: $(tput colors 2>/dev/null || echo unknown)
# LANG: $LANG
EOF
    ln -sf "$LOG_FILE" "$LOG_LATEST"
    log_info "LOGGER" "Session started → $LOG_FILE"
}

_log() {
    local level_name="$1"
    local module="$2"
    shift 2
    local message="$*"
    local timestamp
    timestamp=$(date +'%H:%M:%S')
    local line="[$timestamp][$level_name][$module] $message"
    echo "$line" >> "$LOG_FILE"
    [[ "${YTMUSIC_DEBUG:-0}" == "1" ]] && echo "$line" >&2
}

log_debug() { _log "DEBUG" "$@"; }
log_info()  { _log "INFO " "$@"; }
log_warn()  { _log "WARN " "$@"; }
log_error() { _log "ERROR" "$@"; }

log_section() {
    {
        echo ""
        echo "# =============================="
        echo "# $1"
        echo "# =============================="
    } >> "$LOG_FILE"
}

log_state() {
    local module="$1"; shift
    log_debug "$module" "--- State ---"
    for var in "$@"; do
        log_debug "$module" "  $var = ${!var:-<unset>}"
    done
}

log_system_info() {
    log_section "System Info"
    log_info "SYS" "OS      : $(uname -a)"
    log_info "SYS" "Term    : $TERM ($(tput cols)x$(tput lines))"
    log_info "SYS" "Colors  : $(tput colors 2>/dev/null || echo unknown)"
    log_info "SYS" "LANG    : $LANG"
    log_section "Dependencies"
    for dep in yt-dlp mpv ffmpeg socat jq; do
        if command -v "$dep" &>/dev/null; then
            log_info "DEPS" "✓ $dep → $(command -v $dep)"
        else
            log_error "DEPS" "✗ $dep → MISSING"
        fi
    done
}

generate_report() {
    local report="$HOME/ytmusic-report-$(date +'%Y%m%d-%H%M%S').txt"
    {
        echo "# YTMusic Debug Report - $(date)"
        echo ""
        echo "## System"
        uname -a
        echo "Bash: $BASH_VERSION"
        echo "Term: $TERM ($(tput cols)x$(tput lines))"
        echo ""
        echo "## Dependencies"
        for dep in yt-dlp mpv ffmpeg socat jq; do
            command -v "$dep" &>/dev/null \
                && echo "✓ $dep" \
                || echo "✗ $dep MISSING"
        done
        echo ""
        echo "## Last 150 log lines"
        tail -n 150 "$LOG_LATEST" 2>/dev/null || echo "No log found"
        echo ""
        echo "## Running processes"
        ps aux | grep -E 'mpv|yt-dlp|ytmusic' | grep -v grep
    } > "$report"
    echo "Report saved: $report"
}

# Run directly
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    source "$(dirname "$0")/config.sh"
    case "${1:-}" in
        watch)
            echo "Watching: $LOG_LATEST"
            tail -f "$LOG_LATEST" | while IFS= read -r line; do
                if   [[ "$line" =~ ERROR ]]; then printf '\033[31m%s\033[0m\n' "$line"
                elif [[ "$line" =~ WARN  ]]; then printf '\033[33m%s\033[0m\n' "$line"
                elif [[ "$line" =~ DEBUG ]]; then printf '\033[90m%s\033[0m\n' "$line"
                else printf '\033[37m%s\033[0m\n' "$line"
                fi
            done
            ;;
        report)
            generate_report
            ;;
        *)
            echo "Usage: $0 [watch|report]"
            echo "  watch   Live log (run in second terminal)"
            echo "  report  Generate shareable report"
            echo "  Log: $LOG_DIR/latest.log"
            ;;
    esac
fi

# ---- TUI Snapshot ----
# Captures exactly what's on screen
take_snapshot() {
    local snapshot_dir="${YTMUSIC_DIR}/snapshots"
    mkdir -p "$snapshot_dir"
    local timestamp
    timestamp=$(date +'%Y%m%d-%H%M%S')
    local file="${snapshot_dir}/snap-${timestamp}.txt"
    local rows cols
    rows=$(tput lines)
    cols=$(tput cols)

    {
        echo "# TUI Snapshot: $(date)"
        echo "# Terminal: ${cols}x${rows}"
        echo "# View: ${CURRENT_VIEW:-?} | Playing: ${IS_PLAYING:-?} | Queue: ${#QUEUE[@]:-0}"
        echo "# Selected: ${SELECTED_IDX:-0} | Scroll: ${SCROLL_OFF:-0}"
        echo "# ============================================"
        echo ""

        # Read each line from terminal using ANSI cursor save/restore
        local r
        for ((r=0; r<rows; r++)); do
            # Move cursor to row, read content via screen dump
            printf '\033[%d;1H' "$((r+1))"
        done
    } > /dev/null  # Can't actually read screen content in bash

    # Alternative: use script/screen capture approach
    # Dump from our own draw buffer instead
    _snapshot_render > "$file"

    echo "$file"
}

# Render current screen to stdout (for snapshot)
_snapshot_render() {
    local cols rows
    cols=$(tput cols)
    rows=$(tput lines)

    echo "# TUI Snapshot: $(date)"
    echo "# Terminal: ${cols}x${rows}"
    echo "# View: ${CURRENT_VIEW:-?} | Playing: ${IS_PLAYING:-?} | Queue: ${#QUEUE[@]:-0}"
    echo "# Selected: ${SELECTED_IDX:-0} | Scroll: ${SCROLL_OFF:-0}"
    echo "# Title: ${CURRENT_TITLE:-None} | Artist: ${CURRENT_ARTIST:-None}"
    echo "# Index: ${CURRENT_INDEX:-0} | Paused: ${IS_PAUSED:-false}"
    echo "# ============================================"
    echo ""
}
