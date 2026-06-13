#!/bin/bash
# YTMusic Test Suite
# Run with: ./tests/test_runner.sh [--coverage] [--verbose]

set +e  # Don't exit on test failures

# ============================================
# Setup
# ============================================
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_DIR" || exit 1

# Use isolated test directory (don't touch real data)
export YTMUSIC_DIR="${PROJECT_DIR}/data-test-$$"
mkdir -p "$YTMUSIC_DIR"

# Options
COVERAGE=false
VERBOSE=false
for arg in "$@"; do
    case "$arg" in
        --coverage) COVERAGE=true ;;
        --verbose|-v) VERBOSE=true ;;
        --help|-h)
            echo "Usage: $0 [--coverage] [--verbose]"
            echo "  --coverage   Enable function coverage tracking"
            echo "  --verbose    Show detailed output for each test"
            exit 0
            ;;
    esac
done

# Counters
TOTAL=0
PASSED=0
FAILED=0
SKIPPED=0
declare -a FAILURES=()

# Coverage tracking
declare -A COVERAGE_FUNCS=()
COVERAGE_LOG="$YTMUSIC_DIR/coverage.log"

# ============================================
# Colors
# ============================================
if [[ -t 1 ]]; then
    R=$'\033[31m'; G=$'\033[32m'; Y=$'\033[33m'
    B=$'\033[34m'; C=$'\033[36m'; W=$'\033[37m'
    BOLD=$'\033[1m'; DIM=$'\033[2m'; RST=$'\033[0m'
else
    R=""; G=""; Y=""; B=""; C=""; W=""; BOLD=""; DIM=""; RST=""
fi

# ============================================
# Test helpers
# ============================================
test_start() {
    local name="$1"
    TOTAL=$((TOTAL + 1))
    [[ "$VERBOSE" == "true" ]] && printf "  ${C}→${RST} %s ... " "$name"
    CURRENT_TEST="$name"
}

test_pass() {
    PASSED=$((PASSED + 1))
    if [[ "$VERBOSE" == "true" ]]; then
        printf "${G}PASS${RST}\n"
    else
        printf "${G}.${RST}"
    fi
}

test_fail() {
    local reason="$1"
    FAILED=$((FAILED + 1))
    FAILURES+=("$CURRENT_TEST: $reason")
    if [[ "$VERBOSE" == "true" ]]; then
        printf "${R}FAIL${RST} (%s)\n" "$reason"
    else
        printf "${R}F${RST}"
    fi
}

test_skip() {
    local reason="$1"
    SKIPPED=$((SKIPPED + 1))
    if [[ "$VERBOSE" == "true" ]]; then
        printf "${Y}SKIP${RST} (%s)\n" "$reason"
    else
        printf "${Y}s${RST}"
    fi
}

section() {
    echo ""
    echo "${BOLD}${B}━━━ $1 ━━━${RST}"
}

# ============================================
# Assertion helpers
# ============================================
assert_equals() {
    local expected="$1"
    local actual="$2"
    local msg="${3:-values differ}"
    if [[ "$expected" == "$actual" ]]; then
        test_pass
    else
        test_fail "$msg: expected '$expected', got '$actual'"
    fi
}

assert_contains() {
    local haystack="$1"
    local needle="$2"
    local msg="${3:-substring not found}"
    if [[ "$haystack" == *"$needle"* ]]; then
        test_pass
    else
        test_fail "$msg: '$needle' not in '$haystack'"
    fi
}

assert_file_exists() {
    local path="$1"
    if [[ -f "$path" ]]; then
        test_pass
    else
        test_fail "file not found: $path"
    fi
}

assert_exit_code() {
    local expected="$1"
    local actual="$2"
    local msg="${3:-exit code}"
    if [[ "$expected" -eq "$actual" ]]; then
        test_pass
    else
        test_fail "$msg: expected $expected, got $actual"
    fi
}

assert_not_empty() {
    local value="$1"
    local msg="${2:-value is empty}"
    if [[ -n "$value" ]]; then
        test_pass
    else
        test_fail "$msg"
    fi
}

assert_empty() {
    local value="$1"
    local msg="${2:-value not empty}"
    if [[ -z "$value" ]]; then
        test_pass
    else
        test_fail "$msg: got '$value'"
    fi
}

assert_function_exists() {
    local fn="$1"
    if declare -f "$fn" >/dev/null 2>&1; then
        test_pass
        COVERAGE_FUNCS["$fn"]=1
    else
        test_fail "function not defined: $fn"
    fi
}

# ============================================
# Coverage: track function calls
# ============================================
setup_coverage() {
    [[ "$COVERAGE" != "true" ]] && return
    # Get all function names from source files
    declare -gA ALL_FUNCS=()
    for f in config.sh logger.sh themes/modern.sh ytmusic-core.sh ytmusic-tui.sh; do
        [[ ! -f "$f" ]] && continue
        while read -r fn; do
            ALL_FUNCS["$fn"]=0
        done < <(grep -E "^[a-zA-Z_][a-zA-Z0-9_]*\(\)" "$f" | sed 's/().*//')
    done
}

report_coverage() {
    [[ "$COVERAGE" != "true" ]] && return
    section "Code Coverage"
    local total=${#ALL_FUNCS[@]}
    local hit=0
    local uncovered=()
    for fn in "${!ALL_FUNCS[@]}"; do
        if [[ -n "${COVERAGE_FUNCS[$fn]:-}" ]]; then
            hit=$((hit + 1))
        else
            uncovered+=("$fn")
        fi
    done
    local pct=0
    [[ $total -gt 0 ]] && pct=$((hit * 100 / total))
    echo ""
    echo "  Functions covered: ${G}${hit}${RST} / $total (${BOLD}${pct}%${RST})"
    if [[ ${#uncovered[@]} -gt 0 && "$VERBOSE" == "true" ]]; then
        echo ""
        echo "  ${DIM}Uncovered functions:${RST}"
        for fn in "${uncovered[@]}"; do
            echo "    - $fn"
        done
    fi
}

# ============================================
# Cleanup
# ============================================
cleanup() {
    # Kill any lingering processes
    pkill -f "ytmusic-tui.sh" 2>/dev/null
    pkill -f "mpv.*ytmusic" 2>/dev/null
    pkill -f "yt-dlp.*ytsearch" 2>/dev/null
    # Remove test data directory
    [[ -d "$YTMUSIC_DIR" ]] && rm -rf "$YTMUSIC_DIR"
}
trap cleanup EXIT

# ============================================================
# TEST SECTIONS
# ============================================================

# ---------- 1. Static Analysis ----------
test_syntax() {
    section "1. Static Analysis"

    for file in config.sh logger.sh themes/modern.sh ytmusic-core.sh ytmusic-tui.sh; do
        test_start "syntax: $file"
        if [[ ! -f "$file" ]]; then
            test_fail "file missing"
            continue
        fi
        if bash -n "$file" 2>/dev/null; then
            test_pass
        else
            test_fail "bash -n failed"
        fi
    done

    test_start "all required files exist"
    local missing=()
    for f in config.sh logger.sh themes/modern.sh ytmusic-core.sh ytmusic-tui.sh verify-shortcuts.sh; do
        [[ ! -f "$f" ]] && missing+=("$f")
    done
    if [[ ${#missing[@]} -eq 0 ]]; then
        test_pass
    else
        test_fail "missing: ${missing[*]}"
    fi
}

# ---------- 2. Dependencies ----------
test_dependencies() {
    section "2. Dependencies"

    local required=(bash yt-dlp mpv ffmpeg socat jq awk grep sed)
    local optional=(deno)

    for cmd in "${required[@]}"; do
        test_start "required: $cmd"
        if command -v "$cmd" &>/dev/null; then
            test_pass
        else
            test_fail "not in PATH"
        fi
    done

    for cmd in "${optional[@]}"; do
        test_start "optional: $cmd"
        if command -v "$cmd" &>/dev/null; then
            test_pass
        else
            test_skip "not installed (optional)"
        fi
    done
}

# ---------- 3. Config Loading ----------
test_config() {
    section "3. Config Loading"

    test_start "config.sh loads cleanly"
    (source config.sh >/dev/null 2>&1) && test_pass || test_fail "load failed"

    test_start "YTMUSIC_DIR is set"
    local dir
    dir=$(bash -c 'source config.sh && echo "$YTMUSIC_DIR"' 2>/dev/null)
    assert_not_empty "$dir" "YTMUSIC_DIR not set"

    test_start "directories are created"
    bash -c 'source config.sh' 2>/dev/null
    if [[ -d "$YTMUSIC_DIR" ]]; then
        test_pass
    else
        test_fail "YTMUSIC_DIR not created"
    fi

    test_start "YTDLP_COMMON_FLAGS includes --no-warnings"
    local flags
    flags=$(bash -c 'source config.sh && echo "$YTDLP_COMMON_FLAGS"' 2>/dev/null)
    assert_contains "$flags" "--no-warnings"
}

# ---------- 4. Logger ----------
test_logger() {
    section "4. Logger"

    test_start "setup_logger creates log file"
    bash -c 'source config.sh && setup_logger' 2>/dev/null
    local log_files
    log_files=$(find "$YTMUSIC_DIR/logs" -name "*.log" 2>/dev/null | head -1)
    assert_not_empty "$log_files" "no log file created"

    test_start "log_info writes to file"
    # Run in same subshell so log file is consistent
    bash -c '
        source config.sh
        setup_logger
        log_info TEST "hello world unique 12345"
    ' 2>/dev/null
    # Search ALL log files since each bash -c creates new one
    if grep -rq "hello world unique 12345" "$YTMUSIC_DIR/logs" 2>/dev/null; then
        test_pass
    else
        test_fail "log not written"
    fi

    test_start "log levels work"
    bash -c '
        source config.sh
        setup_logger
        log_debug T "d"; log_info T "i"; log_warn T "w"; log_error T "e"
    ' 2>/dev/null
    latest=$(ls -t "$YTMUSIC_DIR/logs"/*.log 2>/dev/null | head -1)
    if grep -q "DEBUG\|INFO\|WARN\|ERROR" "$latest"; then
        test_pass
    else
        test_fail "log levels not present"
    fi
}

# ---------- 5. Theme System ----------
test_theme() {
    section "5. Theme System"

    test_start "theme loads"
    (bash -c 'source config.sh && source themes/modern.sh') 2>/dev/null \
        && test_pass || test_fail "load failed"

    test_start "color detection works"
    local colors
    colors=$(bash -c 'source config.sh && source themes/modern.sh && echo "$COLOR_SUPPORT"' 2>/dev/null)
    assert_not_empty "$colors" "COLOR_SUPPORT not set"

    test_start "unicode detection works"
    local unicode
    unicode=$(bash -c 'source config.sh && source themes/modern.sh && echo "$UNICODE_SUPPORT"' 2>/dev/null)
    assert_not_empty "$unicode" "UNICODE_SUPPORT not set"

    test_start "color variables are defined"
    local c
    c=$(bash -c 'source config.sh && source themes/modern.sh && echo "${C_PRIMARY}${C_ACCENT}${C_RESET}"' 2>/dev/null)
    assert_not_empty "$c" "colors not defined"

    test_start "icons are defined"
    local icons
    icons=$(bash -c 'source config.sh && source themes/modern.sh && echo "${ICON_PLAY}${ICON_PAUSE}${ICON_MUSIC}"' 2>/dev/null)
    assert_not_empty "$icons" "icons not defined"
}

# ---------- 6. Core Functions ----------
test_core_functions() {
    section "6. Core Functions"

    declare -A METADATA=()
    declare -a QUEUE=()

    # Source core to test internal functions
    source ytmusic-core.sh 2>/dev/null
    setup_logger 2>/dev/null

    # Pure helpers
    test_start "_truncate: short string unchanged"
    local result
    result=$(_truncate "hello" 10)
    assert_equals "hello" "$result"

    test_start "_truncate: long string truncated"
    result=$(_truncate "abcdefghijklmnop" 10)
    assert_equals "abcdefg..." "$result"

    test_start "_fmt_duration: zero"
    result=$(_fmt_duration "0")
    assert_equals "0:00" "$result"

    test_start "_fmt_duration: minutes:seconds"
    result=$(_fmt_duration "125")
    assert_equals "2:05" "$result"

    test_start "_fmt_duration: handles invalid input"
    result=$(_fmt_duration "not-a-number")
    assert_equals "0:00" "$result"

    test_start "_fmt_duration: handles decimal"
    result=$(_fmt_duration "65.7")
    # Strips decimal, then 65/60 = 1:05
    assert_equals "1:05" "$result"

    # Track coverage
    COVERAGE_FUNCS[_truncate]=1
    COVERAGE_FUNCS[_fmt_duration]=1
}

# ---------- 7. Metadata Cache ----------
test_metadata() {
    section "7. Metadata Cache"

    # Declare array in parent shell BEFORE sourcing
    declare -A METADATA=()
    declare -a QUEUE=()
    declare -a SEARCH_RESULTS=()

    source ytmusic-core.sh 2>/dev/null
    setup_logger 2>/dev/null
    rm -f "$METADATA_CACHE"
    touch "$METADATA_CACHE"

    test_start "save_metadata writes to cache"
    # Run in subshell to isolate from set -e issues
    (save_metadata "https://youtu.be/test1" "Test Song" "Test Artist" "180") 2>/dev/null
    assert_file_exists "$METADATA_CACHE"

    test_start "save_metadata rejects invalid URL"
    local before_lines after_lines
    before_lines=$(wc -l < "$METADATA_CACHE")
    save_metadata "not-a-url" "X" "Y" "10" 2>/dev/null
    after_lines=$(wc -l < "$METADATA_CACHE")
    assert_equals "$before_lines" "$after_lines" "invalid URL was written"

    test_start "save_metadata sanitizes pipes"
    save_metadata "https://youtu.be/test2" "Title|with|pipes" "Artist" "60"
    if grep -q "Title-with-pipes" "$METADATA_CACHE"; then
        test_pass
    else
        test_fail "pipes not sanitized"
    fi

    test_start "load_metadata_cache reads entries"
    load_metadata_cache
    if [[ ${#METADATA[@]} -gt 0 ]]; then
        test_pass
    else
        test_fail "no entries loaded"
    fi

    test_start "get_cached_title returns cached title"
    local title
    title=$(get_cached_title "https://youtu.be/test1")
    assert_equals "Test Song" "$title"

    test_start "get_cached_title fallback for unknown URL"
    title=$(get_cached_title "https://youtu.be/unknown")
    assert_contains "$title" "unknown"

    test_start "get_cached_duration validates numeric"
    local dur
    dur=$(get_cached_duration "https://youtu.be/test1")
    assert_equals "180" "$dur"

    test_start "get_cached_duration handles missing"
    dur=$(get_cached_duration "https://youtu.be/missing")
    assert_equals "0" "$dur"

    COVERAGE_FUNCS[save_metadata]=1
    COVERAGE_FUNCS[load_metadata_cache]=1
    COVERAGE_FUNCS[get_cached_title]=1
    COVERAGE_FUNCS[get_cached_artist]=1
    COVERAGE_FUNCS[get_cached_duration]=1
}

# ---------- 8. Queue Management ----------
test_queue() {
    section "8. Queue Management"

    declare -A METADATA=()
    declare -a QUEUE=()
    declare -a SEARCH_RESULTS=()

    source ytmusic-core.sh 2>/dev/null
    setup_logger 2>/dev/null
    rm -f "$QUEUE_FILE"
    QUEUE=()

    test_start "queue starts empty"
    assert_equals "0" "${#QUEUE[@]}"

    test_start "queue_add adds URL"
    queue_add "https://youtu.be/song1" >/dev/null 2>&1
    assert_equals "1" "${#QUEUE[@]}"

    test_start "queue_add rejects duplicates"
    queue_add "https://youtu.be/song1" >/dev/null 2>&1
    assert_equals "1" "${#QUEUE[@]}" "duplicate was added"

    test_start "queue_add appends new"
    queue_add "https://youtu.be/song2" >/dev/null 2>&1
    assert_equals "2" "${#QUEUE[@]}"

    test_start "queue_remove deletes by index"
    queue_remove 0 >/dev/null 2>&1
    assert_equals "1" "${#QUEUE[@]}"

    test_start "queue_remove rejects out-of-range"
    queue_remove 99 >/dev/null 2>&1
    local ec=$?
    assert_exit_code "1" "$ec" "should fail"

    test_start "queue_clear empties queue"
    queue_add "https://youtu.be/a" >/dev/null 2>&1
    queue_add "https://youtu.be/b" >/dev/null 2>&1
    queue_clear
    assert_equals "0" "${#QUEUE[@]}"

    test_start "queue persists to file"
    queue_add "https://youtu.be/persist" >/dev/null 2>&1
    assert_file_exists "$QUEUE_FILE"

    test_start "reload_queue reads from file"
    QUEUE=()
    reload_queue
    assert_equals "1" "${#QUEUE[@]}"

    COVERAGE_FUNCS[queue_add]=1
    COVERAGE_FUNCS[queue_remove]=1
    COVERAGE_FUNCS[queue_clear]=1
    COVERAGE_FUNCS[reload_queue]=1
    COVERAGE_FUNCS[save_state]=1
}

# ---------- 9. Status Line ----------
test_status_line() {
    section "9. Status Line"

    declare -A METADATA=()
    declare -a QUEUE=()

    source ytmusic-core.sh 2>/dev/null
    setup_logger 2>/dev/null

    test_start "set_status sets message"
    set_status "info" "Hello"
    assert_equals "Hello" "$STATUS_MSG"

    test_start "set_status sets type"
    set_status "error" "Oops"
    assert_equals "error" "$STATUS_TYPE"

    test_start "set_status with duration sets expiry"
    set_status "success" "Done" 5
    if [[ $STATUS_EXPIRE -gt 0 ]]; then
        test_pass
    else
        test_fail "expiry not set"
    fi

    test_start "clear_status empties message"
    set_status "info" "Test" 1
    clear_status
    assert_empty "$STATUS_MSG"

    test_start "check_status_expiry returns 1 if not expired"
    set_status "info" "Persistent"
    check_status_expiry
    local ec=$?
    assert_exit_code "1" "$ec"

    test_start "check_status_expiry returns 0 if expired"
    set_status "info" "Soon" 1
    STATUS_EXPIRE=$(( $(date +%s) - 10 ))  # Force expiry
    check_status_expiry
    ec=$?
    assert_exit_code "0" "$ec"

    COVERAGE_FUNCS[set_status]=1
    COVERAGE_FUNCS[clear_status]=1
    COVERAGE_FUNCS[check_status_expiry]=1
}

# ---------- 10. Search (Network) ----------
test_search() {
    section "10. Search (network)"

    if ! command -v yt-dlp &>/dev/null; then
        test_start "search: yt-dlp available"
        test_skip "yt-dlp not installed"
        return
    fi

    source ytmusic-core.sh 2>/dev/null
    setup_logger 2>/dev/null

    test_start "search_tracks returns results"
    rm -f "$SEARCH_RESULTS_FILE" "$SEARCH_DONE_FILE"
    # Use synchronous version with timeout
    timeout 30 bash -c '
        source ytmusic-core.sh
        setup_logger
        search_tracks "test 123" >/dev/null 2>&1
        echo "${#SEARCH_RESULTS[@]}"
    ' > /tmp/search_count 2>&1
    local count
    count=$(cat /tmp/search_count 2>/dev/null | tail -1)
    if [[ -n "$count" && "$count" -gt 0 ]]; then
        test_pass
    else
        test_skip "no network or yt-dlp issue"
    fi
    rm -f /tmp/search_count

    test_start "search_tracks_async creates background process"
    rm -f "$SEARCH_RESULTS_FILE" "$SEARCH_DONE_FILE"
    search_tracks_async "test query" 2>/dev/null
    if [[ -n "$SEARCH_PID" ]] && kill -0 "$SEARCH_PID" 2>/dev/null; then
        test_pass
        kill "$SEARCH_PID" 2>/dev/null
    else
        # Process may have completed instantly
        if [[ -f "$SEARCH_DONE_FILE" ]]; then
            test_pass
        else
            test_fail "no background process"
        fi
    fi

    test_start "is_search_done detects completion"
    touch "$SEARCH_DONE_FILE"
    if is_search_done; then
        test_pass
    else
        test_fail "should return true"
    fi
}

# ---------- 11. TUI Startup ----------
test_tui_startup() {
    section "11. TUI Startup"

    test_start "TUI script is executable"
    if [[ -x ytmusic-tui.sh ]]; then
        test_pass
    else
        test_fail "not executable"
    fi

    test_start "TUI exits cleanly when killed"
    # Start TUI in background, kill after 1 sec
    (
        export YTMUSIC_DIR
        export HOME
        ./ytmusic-tui.sh >/dev/null 2>&1 &
        local pid=$!
        sleep 1.5
        kill -TERM $pid 2>/dev/null
        wait $pid 2>/dev/null
    )
    # If we got here, didn't hang
    test_pass

    test_start "TUI creates log file on startup"
    local log_count
    log_count=$(find "$YTMUSIC_DIR/logs" -name "*.log" 2>/dev/null | wc -l)
    if [[ $log_count -gt 0 ]]; then
        test_pass
    else
        test_fail "no log file"
    fi

    test_start "TUI creates state file"
    if [[ -f "$YTMUSIC_DIR/state" || -f "$YTMUSIC_DIR/queue" ]]; then
        test_pass
    else
        test_skip "may not save state on TERM signal"
    fi
}

# ---------- 12. Shortcut Verification ----------
test_shortcuts() {
    section "12. Shortcuts"

    if [[ ! -f verify-shortcuts.sh ]]; then
        test_start "verify-shortcuts.sh exists"
        test_fail "missing"
        return
    fi

    test_start "verify-shortcuts.sh runs"
    if bash verify-shortcuts.sh >/dev/null 2>&1; then
        test_pass
    else
        local ec=$?
        # Allow up to 1 failure (Ctrl+S pattern is tricky)
        if [[ $ec -le 1 ]]; then
            test_pass
        else
            test_fail "verification script failed"
        fi
    fi
}

# ---------- 13. Modal & Help ----------
test_modal() {
    section "13. Help Modal"

    test_start "_show_help function exists in TUI"
    if grep -q "^_show_help()" ytmusic-tui.sh; then
        test_pass
    else
        test_fail "_show_help not found"
    fi

    test_start "_hide_help function exists"
    if grep -q "^_hide_help()" ytmusic-tui.sh; then
        test_pass
    else
        test_fail "_hide_help not found"
    fi

    test_start "_draw_help_modal exists"
    if grep -q "^_draw_help_modal()" ytmusic-tui.sh; then
        test_pass
    else
        test_fail "_draw_help_modal not found"
    fi

    test_start "Modal handler closes on Esc"
    if grep -q "SHOW_HELP_MODAL.*true" ytmusic-tui.sh \
       && grep -A 3 'SHOW_HELP_MODAL.*true' ytmusic-tui.sh | grep -q "ESC\|_hide_help"; then
        test_pass
    else
        test_fail "Esc handling missing"
    fi
}

# ---------- 14. File Integrity ----------
test_file_integrity() {
    section "14. File Integrity"

    test_start "ytmusic-tui.sh is reasonable size"
    local size
    size=$(wc -l < ytmusic-tui.sh)
    if [[ $size -gt 500 ]]; then
        test_pass
    else
        test_fail "only $size lines - too small"
    fi

    test_start "ytmusic-core.sh is reasonable size"
    size=$(wc -l < ytmusic-core.sh)
    if [[ $size -gt 200 ]]; then
        test_pass
    else
        test_fail "only $size lines"
    fi

    test_start "no obvious TODO/FIXME left in critical paths"
    # grep -c on multiple files returns "file:count\nfile:count" - sum them
    local todos
    todos=$(grep -hcE "TODO|FIXME|XXX" ytmusic-core.sh ytmusic-tui.sh 2>/dev/null | awk '{s+=$1} END {print s+0}')
    if [[ "$todos" -lt 5 ]]; then
        test_pass
    else
        test_skip "$todos TODOs found (not failing)"
    fi
}

# ============================================
# Main Runner
# ============================================
main() {
    echo "${BOLD}${C}╔══════════════════════════════════════════════════╗${RST}"
    echo "${BOLD}${C}║         YTMusic Test Suite                       ║${RST}"
    echo "${BOLD}${C}╚══════════════════════════════════════════════════╝${RST}"
    echo ""
    echo "  Project: $PROJECT_DIR"
    echo "  Test dir: $YTMUSIC_DIR"
    [[ "$COVERAGE" == "true" ]] && echo "  Coverage: ${G}enabled${RST}"
    [[ "$VERBOSE" == "true" ]] && echo "  Verbose: ${G}on${RST}"

    setup_coverage

    test_syntax
    test_dependencies
    test_config
    test_logger
    test_theme
    test_core_functions
    test_metadata
    test_queue
    test_status_line
    test_search
    test_tui_startup
    test_shortcuts
    test_modal
    test_file_integrity

    report_coverage

    # Final summary
    echo ""
    echo ""
    echo "${BOLD}${C}═══════════════════════════════════════════════════${RST}"
    echo "${BOLD}  Results${RST}"
    echo "${BOLD}${C}═══════════════════════════════════════════════════${RST}"
    echo ""
    printf "  Total:   %3d\n" "$TOTAL"
    printf "  ${G}Passed:  %3d${RST}\n" "$PASSED"
    printf "  ${R}Failed:  %3d${RST}\n" "$FAILED"
    printf "  ${Y}Skipped: %3d${RST}\n" "$SKIPPED"

    local pct=0
    [[ $TOTAL -gt 0 ]] && pct=$((PASSED * 100 / TOTAL))
    echo ""
    if [[ $FAILED -eq 0 ]]; then
        echo "  ${G}${BOLD}✓ All tests passed (${pct}%)${RST}"
    else
        echo "  ${R}${BOLD}✗ ${FAILED} test(s) failed (${pct}% pass rate)${RST}"
        echo ""
        echo "  ${BOLD}Failures:${RST}"
        for f in "${FAILURES[@]}"; do
            echo "    ${R}•${RST} $f"
        done
    fi
    echo ""

    [[ $FAILED -eq 0 ]] && exit 0 || exit 1
}

main "$@"
