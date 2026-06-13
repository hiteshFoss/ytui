#!/bin/bash
# YTMusic - TUI (buffered render + snapshot + smooth scroll)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/ytmusic-core.sh"

# ---- Layout ----
_recalc() {
    TERM_W=$(tput cols)
    TERM_H=$(tput lines)
    CONTENT_Y=3
    CONTENT_H=$((TERM_H - 8))    # Reduced by 1 for status line
    STATUS_Y=$((TERM_H - 4))     # NEW: status line
    PLAYER_Y=$((TERM_H - 3))
    NAV_Y=$((TERM_H - 1))
    # Initialize screen buffer
    SCREEN_BUF=()
    local i
    for ((i=0; i<TERM_H; i++)); do
        SCREEN_BUF[$i]=""
    done
}

VIEW_SEARCH=0
VIEW_PLAYING=1
VIEW_QUEUE=2

CURRENT_VIEW=$VIEW_SEARCH
SELECTED_IDX=0
SCROLL_OFF=0
SEARCH_QUERY=""
SEARCH_FOCUSED=true
SEARCH_DONE=false
SEARCH_LOADING=false
SPINNER_FRAME=0

NEEDS_FULL_REDRAW=true
NEEDS_SEARCHBAR_REDRAW=false
NEEDS_RESULTS_REDRAW=false
TICK=0
IS_DRAWING=false
LAST_SCROLL_TIME=0
METADATA_LOADED=false
LAST_CLICK_TIME=0
LAST_CLICK_ROW=-1
SEARCH_LAST_COUNT=0

# Help modal state
SHOW_HELP_MODAL=false
HELP_SAVED_LINES=()

# Screen buffer
declare -a SCREEN_BUF=()
# SNAPSHOT_DIR is now defined in config.sh
mkdir -p "$SNAPSHOT_DIR"

# ---- Terminal ----
_setup_term() {
    tput smcup
    tput civis
    stty -echo -icanon min 0 time 0
    printf '\033[?7l'
    printf '\033[2J'
    printf '\033[1;%dr' "$TERM_H"
    printf '\033[?1000h'
    printf '\033[?1002h'
    printf '\033[?1006h'
    trap _teardown EXIT
    trap 'exit 0' INT TERM HUP
    trap '_recalc; NEEDS_FULL_REDRAW=true' WINCH
    _recalc
}

_teardown() {
    printf '\033[?1006l'
    printf '\033[?1002l'
    printf '\033[?1000l'
    printf '\033[?7h'
    printf '\033[r'
    tput rmcup
    tput cnorm
    stty echo icanon
    is_mpv_alive && { kill "$MPV_PID" 2>/dev/null; wait "$MPV_PID" 2>/dev/null; }
    [[ -n "${RECS_PID:-}" ]] && kill "$RECS_PID" 2>/dev/null
    [[ -n "${SEARCH_PID:-}" ]] && kill "$SEARCH_PID" 2>/dev/null
    rm -f "$SOCKET_FILE" "$SEARCH_DONE_FILE" "$SEARCH_RESULTS_FILE"
    save_state
    log_info "TUI" "Teardown"
}

_at()  { printf '\033[%d;%dH' "$(($1 + 1))" "$(($2 + 1))"; }
_clr() { printf '\033[K'; }

_hline() {
    local w="${1:-$TERM_W}" i s=""
    for ((i=0; i<w; i++)); do s+="$BOX_H"; done
    echo -n "$s"
}

_clear_content() {
    local r
    for ((r=CONTENT_Y; r<PLAYER_Y; r++)); do
        _at "$r" 0; _clr
    done
}

_drain_input() {
    local byte
    while IFS= read -r -s -N1 -t 0.01 byte 2>/dev/null; do true; done
}

# ---- Buffer: write a line to buffer AND screen ----
_buf_line() {
    local row="$1"
    shift
    local content="$*"
    SCREEN_BUF[$row]="$content"
    _at "$row" 0; _clr
    printf '%b' "$content"
}

# Strip ANSI codes for snapshot
_strip_ansi() {
    sed 's/\x1b\[[0-9;]*[a-zA-Z]//g; s/\x1b\[?[0-9;]*[a-zA-Z]//g'
}

# ---- Snapshot ----
_take_snapshot() {
    local timestamp
    timestamp=$(date +'%Y%m%d-%H%M%S')
    local file="${SNAPSHOT_DIR}/snap-${timestamp}.txt"

    {
        echo "# TUI Snapshot: $(date)"
        echo "# Terminal: ${TERM_W}x${TERM_H}"
        echo "# View: ${CURRENT_VIEW} (0=Search 1=Playing 2=Queue)"
        echo "# Playing: ${IS_PLAYING} | Paused: ${IS_PAUSED}"
        echo "# Title: ${CURRENT_TITLE} | Artist: ${CURRENT_ARTIST}"
        echo "# Queue: ${#QUEUE[@]} tracks | Index: ${CURRENT_INDEX}"
        echo "# Selected: ${SELECTED_IDX} | Scroll: ${SCROLL_OFF}"
        echo "# ============================================"

        local r
        for ((r=0; r<TERM_H; r++)); do
            if [[ -n "${SCREEN_BUF[$r]:-}" ]]; then
                echo "${SCREEN_BUF[$r]}" | _strip_ansi
            else
                echo ""
            fi
        done
    } > "$file"

    log_info "SNAP" "Saved: $file"
    return 0
}

# ---- Draw: Header ----
_draw_header() {
    local left=" ${ICON_MUSIC} YTMusic"
    local right=" TAB:switch  ?:help  q:quit "
    local gap=$(( TERM_W - ${#left} - ${#right} ))
    [[ $gap -lt 0 ]] && gap=0
    local line="${C_PRIMARY}${C_BOLD}${left}${C_RESET}"
    line+="$(printf '%*s' "$gap" '')"
    line+="${C_MUTED}${right}${C_RESET}"
    _buf_line 0 "$line"

    local hline="${C_BORDER}$(_hline "$TERM_W")${C_RESET}"
    _buf_line 1 "$hline"
}

# ---- Draw: Status line ----
SPINNER=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')

_draw_status_line() {
    _at "$STATUS_Y" 0; _clr

    # Check for expiry
    check_status_expiry

    if [[ -z "$STATUS_MSG" ]]; then
        # Show subtle hint when no status
        local hint=""
        if [[ "$IS_PLAYING" == "true" ]]; then
            hint=""  # Nothing — player bar shows info
        fi
        printf "%b%s%b" "${C_MUTED}" "$hint" "${C_RESET}"
        return
    fi

    local prefix="" color=""
    case "$STATUS_TYPE" in
        loading)
            prefix="${SPINNER[$STATUS_SPINNER_FRAME]}"
            color="${C_WARNING}"
            STATUS_SPINNER_FRAME=$(( (STATUS_SPINNER_FRAME + 1) % ${#SPINNER[@]} ))
            ;;
        success)
            prefix="${ICON_CHECK:-✓}"
            color="${C_SUCCESS}"
            ;;
        error)
            prefix="${ICON_CROSS:-✗}"
            color="${C_ERROR}"
            ;;
        *)
            prefix="${ICON_DOT}"
            color="${C_PRIMARY}"
            ;;
    esac

    # Truncate message to fit terminal width
    local max_len=$((TERM_W - 6))
    local msg="$STATUS_MSG"
    if [[ ${#msg} -gt $max_len ]]; then
        msg="${msg:0:$((max_len-3))}..."
    fi

    printf "  %b%s %s%b" "$color" "$prefix" "$msg" "${C_RESET}"
}

# ---- Draw: Player bar ----
_draw_player_bar() {
    local line=""
    if [[ "$IS_PLAYING" != "true" ]]; then
        line="${C_MUTED}  ${ICON_MUSIC} Nothing playing${C_RESET}"
    else
        local icon="$ICON_PLAY"
        [[ "$IS_PAUSED" == "true" ]] && icon="$ICON_PAUSE"
        local title; title=$(_truncate "$CURRENT_TITLE" 30)
        local artist; artist=$(_truncate "$CURRENT_ARTIST" 15)
        CURRENT_POSITION=$(get_position 2>/dev/null || echo 0)
        local pos_s; pos_s=$(_fmt_duration "$CURRENT_POSITION")
        local dur_s; dur_s=$(_fmt_duration "$CURRENT_DURATION")
        local bar_w=20 filled=0 bar="" i
        [[ "$CURRENT_DURATION" -gt 0 ]] && filled=$(( CURRENT_POSITION * bar_w / CURRENT_DURATION ))
        [[ $filled -gt $bar_w ]] && filled=$bar_w
        for ((i=0; i<bar_w; i++)); do
            [[ $i -lt $filled ]] && bar+="${ICON_BAR_FULL}" || bar+="${ICON_BAR_EMPTY}"
        done
        line="${C_ACCENT}  ${icon} ${C_RESET}"
        line+="${C_BOLD}${title}${C_RESET}"
        line+="${C_MUTED} - ${artist}  ${C_RESET}"
        line+="${C_PRIMARY}${bar}${C_RESET}"
        line+="${C_MUTED} ${pos_s}/${dur_s}${C_RESET}"
    fi
    _buf_line "$PLAYER_Y" "$line"
}

# ---- Draw: Nav bar ----
_draw_nav() {
    local third=$(( TERM_W / 3 ))

    # Search tab shows count if searching
    local search_label="${ICON_SEARCH} Search"
    if [[ "$SEARCH_LOADING" == "true" ]]; then
        search_label="${ICON_SEARCH} Search (${#SEARCH_RESULTS[@]}/${SEARCH_RESULTS_COUNT}...)"
    elif [[ ${#SEARCH_RESULTS[@]} -gt 0 ]]; then
        search_label="${ICON_SEARCH} Search (${#SEARCH_RESULTS[@]})"
    fi

    local tabs=(
        "$search_label"
        "${ICON_PLAY} Playing"
        "${ICON_QUEUE} Queue(${#QUEUE[@]})"
    )
    local line="" t
    for t in 0 1 2; do
        local label="${tabs[$t]}"
        local pad=$(( (third - ${#label}) / 2 ))
        [[ $pad -lt 0 ]] && pad=0
        if [[ $CURRENT_VIEW -eq $t ]]; then
            line+="${C_PRIMARY}${C_BOLD}"
        else
            line+="${C_MUTED}"
        fi
        line+="$(printf '%*s' "$pad" '')${label}$(printf '%*s' "$((third - pad - ${#label}))" '')"
        line+="${C_RESET}"
    done
    _buf_line "$NAV_Y" "$line"
}

# ---- Draw: Search ----
_draw_search_bar() {
    local sline=""
    if [[ "$SEARCH_FOCUSED" == "true" ]]; then
        sline+="${C_PRIMARY}${ICON_SEARCH} ${C_RESET}"
    else
        sline+="${C_MUTED}${ICON_SEARCH} ${C_RESET}"
    fi
    if [[ -z "$SEARCH_QUERY" && "$SEARCH_FOCUSED" == "true" ]]; then
        sline+="${C_MUTED}Type to search or paste URL...${C_RESET}"
    else
        sline+="$SEARCH_QUERY"
    fi
    [[ "$SEARCH_FOCUSED" == "true" ]] && sline+="${C_PRIMARY}|${C_RESET}"
    _buf_line "$CONTENT_Y" "$sline"
    _buf_line $((CONTENT_Y+1)) "${C_BORDER}$(_hline "$TERM_W")${C_RESET}"
}

_draw_search_results() {
    if [[ "$SEARCH_LOADING" == "true" && ${#SEARCH_RESULTS[@]} -eq 0 ]]; then
        _buf_line $((CONTENT_Y+3)) "  ${C_WARNING}${SPINNER_CHARS[$SPINNER_FRAME]} Searching...${C_RESET}"
        SPINNER_FRAME=$(( (SPINNER_FRAME+1) % ${#SPINNER_CHARS[@]} ))
        return
    fi

    if [[ ${#SEARCH_RESULTS[@]} -eq 0 ]]; then
        if [[ "$SEARCH_DONE" == "true" ]]; then
            _buf_line $((CONTENT_Y+3)) "  ${C_ERROR}No results found.${C_RESET}"
        else
            _buf_line $((CONTENT_Y+3)) "  ${C_MUTED}Results will appear here.${C_RESET}"
        fi
        return
    fi

    _buf_line $((CONTENT_Y+2)) "  ${C_MUTED}${C_UNDERLINE}$(printf '%-3s  %-35s  %-20s  %s' '#' 'Title' 'Channel' 'Dur')${C_RESET}"

    local idx=0 result row url title channel dur
    for result in "${SEARCH_RESULTS[@]}"; do
        row=$(( CONTENT_Y+3+idx ))
        [[ $row -ge $((STATUS_Y-1)) ]] && break
        IFS='|' read -r url title channel dur <<< "$result"
        title=$(_truncate "$title" 35)
        channel=$(_truncate "$channel" 20)
        if [[ $idx -eq $SELECTED_IDX ]]; then
            _buf_line "$row" "${C_SEL_BG}${C_PRIMARY}${C_BOLD} ${ICON_ARROW} $(printf '%-3s  %-35s  %-20s  %s' "$((idx+1))" "$title" "$channel" "$dur")${C_RESET}"
        else
            _buf_line "$row" "   $(printf '%-3s  %-35s  %-20s  %s' "$((idx+1))" "$title" "$channel" "$dur")"
        fi
        ((idx++))
    done
}

_draw_search() {
    _draw_search_bar
    _draw_search_results
    if [[ ${#SEARCH_RESULTS[@]} -eq 0 ]]; then
        _buf_line $((STATUS_Y-1)) "  ${C_MUTED}Type and press Enter to search${C_RESET}"
    else
        _buf_line $((STATUS_Y-1)) "  ${C_MUTED}up/down/scroll:navigate  Enter/click:play  /:search  Tab:switch${C_RESET}"
    fi
}

# ---- Draw: Now Playing ----
_draw_playing() {
    local mid_y=$(( CONTENT_Y + CONTENT_H/2 - 3 ))
    local mid_x=$(( TERM_W / 2 ))

    if [[ "$IS_PLAYING" != "true" ]]; then
        _at "$mid_y" $((mid_x-8))
        printf '%bNothing playing.%b' "${C_MUTED}" "${C_RESET}"
        SCREEN_BUF[$mid_y]="Nothing playing."
        _at $((mid_y+2)) $((mid_x-15))
        printf '%bGo to Search (1) and pick a track.%b' "${C_MUTED}" "${C_RESET}"
        SCREEN_BUF[$((mid_y+2))]="Go to Search (1) and pick a track."
        return
    fi

    local art_x=$((mid_x-12))

    # These are position-specific, draw directly
    _at "$mid_y"     "$art_x"; printf '%b+------------------------+%b' "${C_BORDER}" "${C_RESET}"
    _at $((mid_y+1)) "$art_x"; printf '%b|%b   %b%s %s %s%b       %b|%b' \
        "${C_BORDER}" "${C_RESET}" "${C_PRIMARY}" "$ICON_NOTE" "$ICON_MUSIC" "$ICON_NOTE" "${C_RESET}" "${C_BORDER}" "${C_RESET}"
    _at $((mid_y+2)) "$art_x"; printf '%b|%b     %b%bNow Playing%b      %b|%b' \
        "${C_BORDER}" "${C_RESET}" "${C_ACCENT}" "${C_BOLD}" "${C_RESET}" "${C_BORDER}" "${C_RESET}"
    _at $((mid_y+3)) "$art_x"; printf '%b+------------------------+%b' "${C_BORDER}" "${C_RESET}"

    SCREEN_BUF[$mid_y]="+------------------------+"
    SCREEN_BUF[$((mid_y+1))]="|   ${ICON_NOTE} ${ICON_MUSIC} ${ICON_NOTE}       |"
    SCREEN_BUF[$((mid_y+2))]="|     Now Playing      |"
    SCREEN_BUF[$((mid_y+3))]="+------------------------+"

    local info_y=$((mid_y+5))
    local title_d; title_d=$(_truncate "$CURRENT_TITLE" 50)
    local artist_d; artist_d=$(_truncate "$CURRENT_ARTIST" 30)

    _at "$info_y" $((mid_x - ${#title_d}/2))
    printf '%b%b%s%b' "${C_BOLD}" "${C_PRIMARY}" "$title_d" "${C_RESET}"
    SCREEN_BUF[$info_y]="$title_d"

    _at $((info_y+1)) $((mid_x - ${#artist_d}/2))
    printf '%b%s%b' "${C_MUTED}" "$artist_d" "${C_RESET}"
    SCREEN_BUF[$((info_y+1))]="$artist_d"

    _draw_progress_inline "$info_y" "$mid_x"

    local status_y=$((info_y+5))
    local st="$ICON_PLAY Playing"
    [[ "$IS_PAUSED" == "true" ]] && st="$ICON_PAUSE Paused"
    _at "$status_y" $((mid_x-5)); _clr
    printf '%b%s%b' "${C_ACCENT}" "$st" "${C_RESET}"
    SCREEN_BUF[$status_y]="$st"

    _at $((status_y+2)) $((mid_x-10)); _clr
    local tinfo="Track $((CURRENT_INDEX+1)) of ${#QUEUE[@]}"
    printf '%b%s%b' "${C_MUTED}" "$tinfo" "${C_RESET}"
    SCREEN_BUF[$((status_y+2))]="$tinfo"

    _buf_line $((STATUS_Y-1)) "  ${C_MUTED}Space:pause  left/right:seek  N:next  P:prev${C_RESET}"
}

_draw_progress_inline() {
    local info_y="$1" mid_x="$2"
    CURRENT_POSITION=$(get_position 2>/dev/null || echo 0)
    local bar_w=40 filled=0 bar="" i
    [[ "$CURRENT_DURATION" -gt 0 ]] && filled=$((CURRENT_POSITION * bar_w / CURRENT_DURATION))
    [[ $filled -gt $bar_w ]] && filled=$bar_w
    for ((i=0; i<bar_w; i++)); do
        if   [[ $i -lt $filled ]]; then bar+="${ICON_BAR_FULL}"
        elif [[ $i -eq $filled ]]; then bar+="${ICON_DOT}"
        else bar+="${ICON_BAR_EMPTY}"
        fi
    done
    local pos_s; pos_s=$(_fmt_duration "$CURRENT_POSITION")
    local dur_s; dur_s=$(_fmt_duration "$CURRENT_DURATION")
    _at $((info_y+3)) $((mid_x - bar_w/2 - 4)); _clr
    printf '%b%s %b%s%b %s%b' "${C_MUTED}" "$pos_s" "${C_PRIMARY}" "$bar" "${C_MUTED}" "$dur_s" "${C_RESET}"
    SCREEN_BUF[$((info_y+3))]="$pos_s $bar $dur_s"
}

# ---- Draw: Single queue row ----
_render_queue_row() {
    # Redirect stderr to log file to prevent terminal corruption
    exec 3>&2 2>>"${LOG_FILE:-/dev/null}"
    _render_queue_row_impl "$@"
    exec 2>&3 3>&-
}

_render_queue_row_impl() {
    local i="$1"
    local vis_pos=$((i - SCROLL_OFF))
    local row=$((CONTENT_Y + 3 + vis_pos))

    local url="${QUEUE[$i]}"
    local title artist duration dur_fmt
    title=$(get_cached_title "$url")
    artist=$(get_cached_artist "$url")
    duration=$(get_cached_duration "$url")
    title=$(_truncate "$title" 40)
    artist=$(_truncate "${artist:-Unknown}" 15)
    dur_fmt=$(_fmt_duration "${duration:-0}")

    local line
    if [[ $i -eq $CURRENT_INDEX ]]; then
        line="${C_PLAY_BG}${C_BOLD} ${ICON_PLAY} $(printf '%-3s  %-40s  %-15s  %s' "$((i+1))" "$title" "$artist" "$dur_fmt") ${C_RESET}"
    elif [[ $i -eq $SELECTED_IDX ]]; then
        line="${C_SEL_BG}${C_PRIMARY} ${ICON_ARROW} $(printf '%-3s  %-40s  %-15s  %s' "$((i+1))" "$title" "$artist" "$dur_fmt") ${C_RESET}"
    else
        line="   $(printf '%-3s  %-40s  %-15s  %s' "$((i+1))" "$title" "$artist" "$dur_fmt")"
    fi

    _buf_line "$row" "$line"
}

# ---- Draw: Queue (full) ----
_draw_queue_full() {
    reload_queue

    _buf_line "$CONTENT_Y" "  ${C_BOLD}${C_PRIMARY}Queue -- ${#QUEUE[@]} tracks${C_RESET}"
    _buf_line $((CONTENT_Y+1)) "${C_BORDER}$(_hline "$TERM_W")${C_RESET}"

    if [[ ${#QUEUE[@]} -eq 0 ]]; then
        _buf_line $((CONTENT_Y+3)) "  ${C_MUTED}Queue is empty. Search for music!${C_RESET}"
        return
    fi

    _buf_line $((CONTENT_Y+2)) "  ${C_MUTED}${C_UNDERLINE}$(printf '%-3s  %-40s  %-15s  %s' '#' 'Title' 'Artist' 'Dur')${C_RESET}"

    local vis=$(_get_visible_count)
    local idx=0
    for ((i=SCROLL_OFF; i<${#QUEUE[@]} && idx<vis; i++)); do
        _render_queue_row "$i"
        ((idx++))
    done

    _buf_line $((STATUS_Y-1)) "  ${C_MUTED}up/down/scroll:navigate  Enter/click:play  D:delete  C:clear${C_RESET}"
}

# ---- Partial queue redraw (just 2 rows) ----
_redraw_queue_pair() {
    local old_idx="$1"
    local new_idx="$2"
    local vis=$(_get_visible_count)

    # Only redraw if in visible range
    if [[ $old_idx -ge $SCROLL_OFF && $old_idx -lt $((SCROLL_OFF + vis)) ]]; then
        _render_queue_row "$old_idx"
    fi
    if [[ $new_idx -ge $SCROLL_OFF && $new_idx -lt $((SCROLL_OFF + vis)) ]]; then
        _render_queue_row "$new_idx"
    fi
}

_redraw_search_pair() {
    local old_idx="$1"
    local new_idx="$2"

    local idx row
    for idx in "$old_idx" "$new_idx"; do
        [[ $idx -lt 0 || $idx -ge ${#SEARCH_RESULTS[@]} ]] && continue
        row=$((CONTENT_Y + 3 + idx))
        IFS='|' read -r url title channel dur <<< "${SEARCH_RESULTS[$idx]}"
        title=$(_truncate "$title" 35)
        channel=$(_truncate "$channel" 20)
        if [[ $idx -eq $SELECTED_IDX ]]; then
            _buf_line "$row" "${C_SEL_BG}${C_PRIMARY}${C_BOLD} ${ICON_ARROW} $(printf '%-3s  %-35s  %-20s  %s' "$((idx+1))" "$title" "$channel" "$dur")${C_RESET}"
        else
            _buf_line "$row" "   $(printf '%-3s  %-35s  %-20s  %s' "$((idx+1))" "$title" "$channel" "$dur")"
        fi
    done
}

# ---- Full draw ----
_draw() {
    [[ "$IS_DRAWING" == "true" ]] && return
    IS_DRAWING=true
    _clear_content
    _draw_header
    case $CURRENT_VIEW in
        $VIEW_SEARCH)  _draw_search ;;
        $VIEW_PLAYING) _draw_playing ;;
        $VIEW_QUEUE)   _draw_queue_full ;;
    esac
    _draw_status_line
    _draw_player_bar
    _draw_nav

    # Draw modal LAST so it appears on top
    if [[ "$SHOW_HELP_MODAL" == "true" ]]; then
        _draw_help_modal
    fi

    NEEDS_FULL_REDRAW=false
    IS_DRAWING=false
}

_update_player_only() {
    [[ "$IS_DRAWING" == "true" ]] && return
    IS_DRAWING=true
    _draw_status_line
    _draw_player_bar
    if [[ $CURRENT_VIEW -eq $VIEW_PLAYING && "$IS_PLAYING" == "true" ]]; then
        local mid_y=$((CONTENT_Y + CONTENT_H/2 - 3))
        local info_y=$((mid_y + 5))
        local mid_x=$((TERM_W / 2))
        _draw_progress_inline "$info_y" "$mid_x"
    fi
    IS_DRAWING=false
}

# ---- View switching ----
_switch_view() {
    CURRENT_VIEW="$1"
    SELECTED_IDX=0
    SCROLL_OFF=0
    [[ $CURRENT_VIEW -eq $VIEW_SEARCH ]] && SEARCH_FOCUSED=true || SEARCH_FOCUSED=false
    [[ $CURRENT_VIEW -eq $VIEW_QUEUE ]] && { reload_queue; load_metadata_cache; }
    NEEDS_FULL_REDRAW=true
}

_get_visible_count() {
    echo $((STATUS_Y - CONTENT_Y - 5))
}

# ---- Smooth scroll: shift viewport by redrawing only needed rows ----
_scroll_viewport_down() {
    # Viewport shifts down: need to redraw ALL visible rows
    # But do it without clearing content area first (no flash)
    local vis=$(_get_visible_count)
    local idx=0
    for ((i=SCROLL_OFF; i<${#QUEUE[@]} && idx<vis; i++)); do
        _render_queue_row "$i"
        ((idx++))
    done
    # Clear any leftover rows
    for ((; idx<vis; idx++)); do
        local row=$((CONTENT_Y + 3 + idx))
        _at "$row" 0; _clr
        SCREEN_BUF[$row]=""
    done
}

_scroll_viewport_up() {
    _scroll_viewport_down  # Same logic, just different SCROLL_OFF
}

# ---- Scroll handlers ----
_do_scroll_up() {
    local now
    now=$(date +%s%3N 2>/dev/null || date +%s)
    (( now - LAST_SCROLL_TIME < SCROLL_COOLDOWN_MS )) && return
    LAST_SCROLL_TIME=$now

    local old_idx=$SELECTED_IDX

    case $CURRENT_VIEW in
        $VIEW_SEARCH)
            if [[ "$SEARCH_FOCUSED" != "true" && ${#SEARCH_RESULTS[@]} -gt 0 && $SELECTED_IDX -gt 0 ]]; then
                (( SELECTED_IDX-- ))
                _redraw_search_pair "$old_idx" "$SELECTED_IDX"
            fi
            ;;
        $VIEW_QUEUE)
            if [[ ${#QUEUE[@]} -gt 0 && $SELECTED_IDX -gt 0 ]]; then
                (( SELECTED_IDX-- ))
                if (( SELECTED_IDX < SCROLL_OFF )); then
                    (( SCROLL_OFF-- ))
                    _scroll_viewport_up
                else
                    _redraw_queue_pair "$old_idx" "$SELECTED_IDX"
                fi
            fi
            ;;
    esac
}

_do_scroll_down() {
    local now
    now=$(date +%s%3N 2>/dev/null || date +%s)
    (( now - LAST_SCROLL_TIME < SCROLL_COOLDOWN_MS )) && return
    LAST_SCROLL_TIME=$now

    local old_idx=$SELECTED_IDX
    local vis=$(_get_visible_count)

    case $CURRENT_VIEW in
        $VIEW_SEARCH)
            if [[ "$SEARCH_FOCUSED" != "true" && ${#SEARCH_RESULTS[@]} -gt 0 && $SELECTED_IDX -lt $((${#SEARCH_RESULTS[@]} - 1)) ]]; then
                (( SELECTED_IDX++ ))
                _redraw_search_pair "$old_idx" "$SELECTED_IDX"
            fi
            ;;
        $VIEW_QUEUE)
            if [[ ${#QUEUE[@]} -gt 0 && $SELECTED_IDX -lt $((${#QUEUE[@]} - 1)) ]]; then
                (( SELECTED_IDX++ ))
                if (( SELECTED_IDX >= SCROLL_OFF + vis )); then
                    (( SCROLL_OFF++ ))
                    _scroll_viewport_down
                else
                    _redraw_queue_pair "$old_idx" "$SELECTED_IDX"
                fi
            fi
            ;;
    esac
}

# ---- Mouse click ----
_handle_click() {
    local click_row="$1" click_col="$2"

    # Nav bar click
    if [[ $click_row -eq $NAV_Y ]]; then
        local third=$((TERM_W / 3))
        if [[ $click_col -lt $third ]]; then
            _switch_view $VIEW_SEARCH
        elif [[ $click_col -lt $((third * 2)) ]]; then
            _switch_view $VIEW_PLAYING
        else
            _switch_view $VIEW_QUEUE
        fi
        return
    fi

    case $CURRENT_VIEW in
        $VIEW_SEARCH)
            if [[ $click_row -le $((CONTENT_Y + 1)) ]]; then
                SEARCH_FOCUSED=true; NEEDS_FULL_REDRAW=true
                return
            fi
            if [[ "$SEARCH_FOCUSED" != "true" && ${#SEARCH_RESULTS[@]} -gt 0 ]]; then
                local item=$((click_row - CONTENT_Y - 3))
                if [[ $item -ge 0 && $item -lt ${#SEARCH_RESULTS[@]} ]]; then
                    local old=$SELECTED_IDX
                    SELECTED_IDX=$item
                    _redraw_search_pair "$old" "$SELECTED_IDX"
                fi
            fi
            ;;
        $VIEW_QUEUE)
            if [[ ${#QUEUE[@]} -gt 0 ]]; then
                local item=$((click_row - CONTENT_Y - 3 + SCROLL_OFF))
                if [[ $item -ge 0 && $item -lt ${#QUEUE[@]} ]]; then
                    local old=$SELECTED_IDX
                    SELECTED_IDX=$item
                    _redraw_queue_pair "$old" "$SELECTED_IDX"
                fi
            fi
            ;;
    esac
}

_handle_click_or_dblclick() {
    local click_row="$1" click_col="$2"
    local now
    now=$(date +%s%3N 2>/dev/null || date +%s)

    if (( now - LAST_CLICK_TIME < 400 )) && [[ $click_row -eq $LAST_CLICK_ROW ]]; then
        case $CURRENT_VIEW in
            $VIEW_SEARCH)
                if [[ ${#SEARCH_RESULTS[@]} -gt 0 ]]; then
                    IFS='|' read -r url title channel dur <<< "${SEARCH_RESULTS[$SELECTED_IDX]}"
                    queue_add "$url" || true; reload_queue
                    local qi; for qi in "${!QUEUE[@]}"; do
                        [[ "${QUEUE[$qi]}" == "$url" ]] && { CURRENT_INDEX=$qi; break; }
                    done
                    play_track "$url"; _switch_view $VIEW_PLAYING
                fi ;;
            $VIEW_QUEUE)
                if [[ ${#QUEUE[@]} -gt 0 ]]; then
                    CURRENT_INDEX=$SELECTED_IDX
                    play_track "${QUEUE[$CURRENT_INDEX]}"; _switch_view $VIEW_PLAYING
                fi ;;
        esac
        LAST_CLICK_TIME=0; LAST_CLICK_ROW=-1; return
    fi

    LAST_CLICK_TIME=$now; LAST_CLICK_ROW=$click_row
    [[ "$MOUSE_CLICK_SELECT" == "true" ]] && _handle_click "$click_row" "$click_col"
}

# ---- Input handlers ----
_input_search() {
    local key="$1"
    if [[ "$SEARCH_FOCUSED" == "true" ]]; then
        case "$key" in
            ENTER)
                if [[ -n "$SEARCH_QUERY" ]]; then
                    SEARCH_FOCUSED=false
                    SEARCH_LOADING=true
                    SEARCH_DONE=false
                    SEARCH_RESULTS=()
                    SEARCH_LAST_COUNT=0
                    SELECTED_IDX=0
                    set_status "loading" "Searching for '$SEARCH_QUERY'..."
                    search_tracks_async "$SEARCH_QUERY"
                    NEEDS_FULL_REDRAW=true
                fi ;;
            BACKSPACE)
                SEARCH_QUERY="${SEARCH_QUERY%?}"
                NEEDS_SEARCHBAR_REDRAW=true   # Only redraw search bar, no flicker
                ;;
            DOWN|SCROLL_DOWN)
                SEARCH_FOCUSED=false
                NEEDS_FULL_REDRAW=true
                ;;
            ESC)
                SEARCH_QUERY=""
                NEEDS_SEARCHBAR_REDRAW=true
                ;;
            *)
                if [[ ${#key} -eq 1 ]]; then
                    SEARCH_QUERY+="$key"
                    NEEDS_SEARCHBAR_REDRAW=true
                    log_debug "TYPING" "Added '$key', query='$SEARCH_QUERY', focused=$SEARCH_FOCUSED, flag=$NEEDS_SEARCHBAR_REDRAW"
                fi
                ;;
        esac
    else
        case "$key" in
            UP|SCROLL_UP)     _do_scroll_up ;;
            DOWN|SCROLL_DOWN) _do_scroll_down ;;
            ENTER)
                if [[ ${#SEARCH_RESULTS[@]} -gt 0 ]]; then
                    IFS='|' read -r url title channel dur <<< "${SEARCH_RESULTS[$SELECTED_IDX]}"
                    set_status "loading" "Loading: $title..."
                    queue_add "$url" || true; reload_queue
                    local qi; for qi in "${!QUEUE[@]}"; do
                        [[ "${QUEUE[$qi]}" == "$url" ]] && { CURRENT_INDEX=$qi; break; }
                    done
                    play_track "$url"
                    set_status "success" "▶ $title" 3
                    _switch_view $VIEW_PLAYING
                fi ;;
            '/') SEARCH_FOCUSED=true; NEEDS_FULL_REDRAW=true ;;
        esac
    fi
}

_input_queue() {
    local key="$1"
    local vis
    vis=$(_get_visible_count)

    case "$key" in
        UP|SCROLL_UP)
            _do_scroll_up
            ;;
        DOWN|SCROLL_DOWN)
            _do_scroll_down
            ;;
        HOME|g)
            SELECTED_IDX=0
            SCROLL_OFF=0
            NEEDS_FULL_REDRAW=true
            ;;
        END|G)
            SELECTED_IDX=$(( ${#QUEUE[@]} - 1 ))
            SCROLL_OFF=$(( ${#QUEUE[@]} - vis ))
            [[ $SCROLL_OFF -lt 0 ]] && SCROLL_OFF=0
            NEEDS_FULL_REDRAW=true
            ;;
        PGUP)
            SELECTED_IDX=$(( SELECTED_IDX - vis ))
            [[ $SELECTED_IDX -lt 0 ]] && SELECTED_IDX=0
            SCROLL_OFF=$(( SCROLL_OFF - vis ))
            [[ $SCROLL_OFF -lt 0 ]] && SCROLL_OFF=0
            NEEDS_FULL_REDRAW=true
            ;;
        PGDN)
            SELECTED_IDX=$(( SELECTED_IDX + vis ))
            (( SELECTED_IDX >= ${#QUEUE[@]} )) && SELECTED_IDX=$(( ${#QUEUE[@]} - 1 ))
            SCROLL_OFF=$(( SCROLL_OFF + vis ))
            (( SCROLL_OFF + vis > ${#QUEUE[@]} )) && SCROLL_OFF=$(( ${#QUEUE[@]} - vis ))
            (( SCROLL_OFF < 0 )) && SCROLL_OFF=0
            NEEDS_FULL_REDRAW=true
            ;;
        ENTER)
            if [[ ${#QUEUE[@]} -gt 0 ]]; then
                CURRENT_INDEX=$SELECTED_IDX
                set_status "loading" "Loading track..."
                play_track "${QUEUE[$CURRENT_INDEX]}"
                set_status "success" "Now playing: $CURRENT_TITLE" 3
                _switch_view $VIEW_PLAYING
            fi
            ;;
        d)
            if [[ ${#QUEUE[@]} -gt 0 ]]; then
                queue_remove "$SELECTED_IDX"
                reload_queue
                (( SELECTED_IDX >= ${#QUEUE[@]} && SELECTED_IDX > 0 )) && (( SELECTED_IDX-- ))
                set_status "success" "Removed from queue" 2
                NEEDS_FULL_REDRAW=true
            fi
            ;;
        D)
            queue_clear
            SELECTED_IDX=0
            SCROLL_OFF=0
            set_status "success" "Queue cleared" 2
            NEEDS_FULL_REDRAW=true
            ;;
    esac
}

_handle_input() {
    local key="$1"

    # ====================================================
    # MODAL OPEN: only Esc / ? closes it
    # ====================================================
    if [[ "$SHOW_HELP_MODAL" == "true" ]]; then
        case "$key" in
            ESC|'?'|q|Q)
                _hide_help
                ;;
        esac
        return
    fi

    # ====================================================
    # INPUT MODE — typing in search bar
    # Only Tab and Esc work as shortcuts
    # ====================================================
    if [[ "$SEARCH_FOCUSED" == "true" ]]; then
        case "$key" in
            TAB)
                _switch_view $(( (CURRENT_VIEW+1) % 3 ))
                return
                ;;
            ESC)
                SEARCH_FOCUSED=false
                NEEDS_FULL_REDRAW=true
                set_status "info" "Nav mode" 2
                return
                ;;
            *)
                _input_search "$key"
                return
                ;;
        esac
    fi

    # ====================================================
    # NAV MODE — shortcuts active
    # ====================================================
    case "$key" in
        # ---- Navigation ----
        TAB)
            _switch_view $(( (CURRENT_VIEW+1) % 3 ))
            return
            ;;
        ESC)
            if [[ $CURRENT_VIEW -eq $VIEW_SEARCH ]]; then
                SEARCH_FOCUSED=true
                NEEDS_FULL_REDRAW=true
                set_status "info" "Input mode" 2
            else
                _switch_view $VIEW_SEARCH
                SEARCH_FOCUSED=true
                NEEDS_FULL_REDRAW=true
            fi
            return
            ;;
        q|Q)
            exit 0
            ;;
        '?')
            _show_help
            return
            ;;
        $'\x13')   # Ctrl+S
            _take_snapshot
            set_status "success" "Snapshot saved" 3
            return
            ;;

        # ---- Playback ----
        ' ')
            toggle_pause
            [[ "$IS_PAUSED" == "true" ]] \
                && set_status "info" "Paused" 2 \
                || set_status "info" "Playing" 2
            NEEDS_FULL_REDRAW=true
            return
            ;;
        N)
            set_status "loading" "Loading next..."
            play_next
            set_status "success" "Next: $CURRENT_TITLE" 3
            NEEDS_FULL_REDRAW=true
            return
            ;;
        P)
            set_status "loading" "Loading previous..."
            play_prev
            set_status "success" "Prev: $CURRENT_TITLE" 3
            NEEDS_FULL_REDRAW=true
            return
            ;;
        LEFT)
            seek -5
            set_status "info" "−5s" 1
            return
            ;;
        RIGHT)
            seek 5
            set_status "info" "+5s" 1
            return
            ;;
        m|M)
            mpv_cmd 'cycle mute'
            set_status "info" "Mute toggled" 2
            return
            ;;

        # ---- Up/Down: volume in Now Playing, navigation elsewhere ----
        UP)
            if [[ $CURRENT_VIEW -eq $VIEW_PLAYING ]]; then
                mpv_cmd 'add volume 5'
                set_status "info" "Volume +5" 1
                return
            fi
            ;;
        DOWN)
            if [[ $CURRENT_VIEW -eq $VIEW_PLAYING ]]; then
                mpv_cmd 'add volume -5'
                set_status "info" "Volume −5" 1
                return
            fi
            ;;
    esac

    # ====================================================
    # VIEW-SPECIFIC
    # ====================================================
    case $CURRENT_VIEW in
        $VIEW_SEARCH)
            case "$key" in
                /)
                    SEARCH_FOCUSED=true
                    NEEDS_FULL_REDRAW=true
                    set_status "info" "Input mode" 2
                    return
                    ;;
            esac
            _input_search "$key"
            ;;
        $VIEW_QUEUE)
            _input_queue "$key"
            ;;
        $VIEW_PLAYING)
            :
            ;;
    esac
}

# ====================================================
# Help overlay — shows full shortcut list in status line
# ====================================================
# ====================================================
# Help Modal — centered overlay window
# ====================================================
_show_help() {
    SHOW_HELP_MODAL=true
    NEEDS_FULL_REDRAW=true
}

_hide_help() {
    SHOW_HELP_MODAL=false
    NEEDS_FULL_REDRAW=true
}

# Draw the help modal box
_draw_help_modal() {
    # Box dimensions
    local box_w=64
    local box_h=22
    local box_x=$(( (TERM_W - box_w) / 2 ))
    local box_y=$(( (TERM_H - box_h) / 2 ))

    # Make sure it fits
    [[ $box_x -lt 1 ]] && box_x=1
    [[ $box_y -lt 1 ]] && box_y=1

    # Build the box border characters
    local top_border="+"
    local bot_border="+"
    local i
    for ((i=0; i<box_w-2; i++)); do
        top_border+="-"
        bot_border+="-"
    done
    top_border+="+"
    bot_border+="+"

    # Title bar
    local title=" Keyboard Shortcuts "
    local title_pad=$(( (box_w - ${#title} - 2) / 2 ))
    local title_line="+"
    for ((i=0; i<title_pad; i++)); do title_line+="-"; done
    title_line+="${title}"
    for ((i=0; i<box_w - title_pad - ${#title} - 2; i++)); do title_line+="-"; done
    title_line+="+"

    # Draw top border with title
    _at "$box_y" "$box_x"
    printf "%b%s%b" "${C_PRIMARY}${C_BOLD}" "$title_line" "${C_RESET}"

    # Help content rows
    local rows=(
        ""
        "  ${C_ACCENT}${C_BOLD}NAVIGATION${C_RESET}"
        "    Tab          Cycle Search -> Playing -> Queue"
        "    Esc          Toggle input/nav mode | jump to Search"
        "    /            Focus search input"
        "    q            Quit"
        ""
        "  ${C_ACCENT}${C_BOLD}PLAYBACK${C_RESET}"
        "    Space        Play / Pause"
        "    Shift+N      Next track"
        "    Shift+P      Previous track"
        "    <- / ->      Seek -/+ 5 seconds"
        "    Up / Down    Volume (in Now Playing) | Navigate (in lists)"
        "    m            Mute toggle"
        ""
        "  ${C_ACCENT}${C_BOLD}QUEUE${C_RESET}"
        "    Enter        Play selected"
        "    d            Delete from queue"
        "    Shift+D      Clear all queue"
        "    g / G        Jump to top / bottom"
        "    PgUp / PgDn  Page navigation"
        ""
        "  ${C_ACCENT}${C_BOLD}MISC${C_RESET}"
        "    ?            Show this help"
        "    Ctrl+S       Save TUI snapshot"
        ""
    )

    # Draw rows
    local r=$((box_y + 1))
    local row_content
    for row_content in "${rows[@]}"; do
        _at $r $box_x
        # Print left border
        printf "%b|%b" "${C_PRIMARY}" "${C_RESET}"

        # Strip ANSI to count visible length
        local stripped
        stripped=$(echo -e "$row_content" | sed 's/\x1b\[[0-9;]*m//g')
        local visible_len=${#stripped}
        local fill=$((box_w - 2 - visible_len))
        [[ $fill -lt 0 ]] && fill=0

        # Print content
        printf "%b" "$row_content"
        # Padding
        printf "%*s" $fill ""
        # Right border
        printf "%b|%b" "${C_PRIMARY}" "${C_RESET}"

        r=$((r + 1))
        [[ $r -ge $((box_y + box_h - 1)) ]] && break
    done

    # Footer with hint
    local footer="  Press ${C_BOLD}Esc${C_RESET}${C_MUTED} or ${C_BOLD}?${C_RESET}${C_MUTED} to close"
    _at $((box_y + box_h - 2)) $box_x
    printf "%b|%b" "${C_PRIMARY}" "${C_RESET}"
    local f_stripped
    f_stripped=$(echo -e "$footer" | sed 's/\x1b\[[0-9;]*m//g')
    printf "%b%b" "${C_MUTED}" "$footer"
    local f_fill=$((box_w - 2 - ${#f_stripped}))
    [[ $f_fill -lt 0 ]] && f_fill=0
    printf "%*s%b" $f_fill "" "${C_RESET}"
    printf "%b|%b" "${C_PRIMARY}" "${C_RESET}"

    # Bottom border
    _at $((box_y + box_h - 1)) $box_x
    printf "%b%s%b" "${C_PRIMARY}" "$bot_border" "${C_RESET}"
}

# ---- Parse mouse ----
_parse_mouse() {
    local seq="$1"
    if [[ "$seq" =~ ^\<([0-9]+)\;([0-9]+)\;([0-9]+)([Mm])$ ]]; then
        local btn="${BASH_REMATCH[1]}"
        local col="${BASH_REMATCH[2]}"
        local row="${BASH_REMATCH[3]}"
        local action="${BASH_REMATCH[4]}"
        if [[ "$action" == "M" ]]; then
            case "$btn" in
                0)  echo "CLICK:${row}:${col}" ;;
                64) echo "SCROLL_UP" ;;
                65) echo "SCROLL_DOWN" ;;
            esac
        fi
    fi
}

_read_input() {
    local raw=""
    IFS= read -r -s -N1 -t 0.5 raw 2>/dev/null || return 1
    [[ -z "$raw" ]] && return 1
    if [[ "$raw" == $'\x1b' ]]; then
        local c1=""
        IFS= read -r -s -N1 -t 0.05 c1 2>/dev/null || { echo "ESC"; return 0; }
        if [[ "$c1" == "[" ]]; then
            local csi=""
            while true; do
                local ch=""
                IFS= read -r -s -N1 -t 0.05 ch 2>/dev/null || break
                csi+="$ch"
                [[ "$ch" =~ [A-Za-z~] ]] && break
                [[ ${#csi} -gt 20 ]] && break
            done
            case "$csi" in
                A)      echo "UP" ;;
                B)      echo "DOWN" ;;
                C)      echo "RIGHT" ;;
                D)      echo "LEFT" ;;
                H|1~)   echo "HOME" ;;
                F|4~)   echo "END" ;;
                5~)     echo "PGUP" ;;
                6~)     echo "PGDN" ;;
                *)      _parse_mouse "$csi" ;;
            esac
        else echo "ESC"; fi
    else
        case "$raw" in
            $'\n'|$'\r') echo "ENTER" ;; $'\x7f'|$'\x08') echo "BACKSPACE" ;;
            $'\t') echo "TAB" ;; *) echo "$raw" ;;
        esac
    fi
    return 0
}

# ---- Main ----

# ---- Partial redraw: just the search bar ----
_redraw_searchbar_only() {
    [[ "$IS_DRAWING" == "true" ]] && return
    IS_DRAWING=true
    _draw_search_bar
    tput sc; tput rc   # Force flush
    IS_DRAWING=false
}

# ---- Partial redraw: just the results area ----
_redraw_results_only() {
    [[ "$IS_DRAWING" == "true" ]] && return
    IS_DRAWING=true
    local r
    for ((r=CONTENT_Y+2; r<STATUS_Y-1; r++)); do
        _at "$r" 0; _clr
        SCREEN_BUF[$r]=""
    done
    _draw_search_results
    tput sc; tput rc
    IS_DRAWING=false
}

main() {
    setup_logger
    log_section "TUI Start"
    log_system_info

    # CRITICAL: Redirect ALL stderr to log file
    # This prevents bash errors from corrupting the TUI
    exec 2>>"${LOG_FILE:-/dev/null}"

    _setup_term
    load_state
    load_metadata_cache

    [[ "$IS_PLAYING" != "true" ]] && { IS_PLAYING=false; IS_PAUSED=false; CURRENT_INDEX=-1; }

    _draw

    while true; do
        local key
        key=$(_read_input)

        if [[ -n "$key" ]]; then
            if [[ "$key" =~ ^CLICK:([0-9]+):([0-9]+)$ ]]; then
                _handle_click_or_dblclick "$((${BASH_REMATCH[1]} - 1))" "$((${BASH_REMATCH[2]} - 1))"
            elif [[ "$key" == "SCROLL_UP" || "$key" == "SCROLL_DOWN" ]]; then
                _handle_input "$key"
                _drain_input
            else
                _handle_input "$key"
            fi
        fi

        check_track_ended

        # Poll async search if running
        if [[ "$SEARCH_LOADING" == "true" ]]; then
            if poll_search_results; then
                NEEDS_RESULTS_REDRAW=true
            fi
            if is_search_done; then
                SEARCH_LOADING=false
                SEARCH_DONE=true
                NEEDS_RESULTS_REDRAW=true
                if [[ ${#SEARCH_RESULTS[@]} -gt 0 ]]; then
                    set_status "success" "Found ${#SEARCH_RESULTS[@]} results" 3
                else
                    set_status "error" "No results found" 5
                fi
                log_info "TUI" "Search done: ${#SEARCH_RESULTS[@]} results"
            fi
        fi

        # Redraw logic — process all flags every iteration
        local did_redraw=false

        if [[ "$NEEDS_FULL_REDRAW" == "true" ]]; then
            log_debug "REDRAW" "FULL"
            _draw
            NEEDS_FULL_REDRAW=false
            NEEDS_SEARCHBAR_REDRAW=false
            NEEDS_RESULTS_REDRAW=false
            did_redraw=true
        else
            # Partial redraws (can stack)
            if [[ "$NEEDS_SEARCHBAR_REDRAW" == "true" ]]; then
                log_debug "REDRAW" "SEARCHBAR"
                _redraw_searchbar_only
                NEEDS_SEARCHBAR_REDRAW=false
                did_redraw=true
            fi
            if [[ "$NEEDS_RESULTS_REDRAW" == "true" && $CURRENT_VIEW -eq $VIEW_SEARCH ]]; then
                _redraw_results_only
                _draw_nav
                NEEDS_RESULTS_REDRAW=false
                did_redraw=true
            fi
        fi

        # Background updates (always run, regardless of redraws)
        (( TICK++ ))

        # Animate loader spinner every tick
        if [[ "$STATUS_TYPE" == "loading" ]]; then
            _draw_status_line
        fi

        # Check status expiry
        if check_status_expiry; then
            _draw_status_line
        fi

        # Periodic player bar update (progress)
        if (( TICK >= 4 )); then
            TICK=0
            if [[ "$did_redraw" == "false" ]]; then
                _update_player_only
                _draw_nav
            fi
        fi
    done
}

main "$@"
