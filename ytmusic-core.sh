#!/bin/bash
# YTMusic - Core logic

[[ -n "${YTMUSIC_CORE_LOADED:-}" ]] && return
YTMUSIC_CORE_LOADED=1

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/config.sh"
source "${SCRIPT_DIR}/themes/modern.sh"

# ---- Status Line State ----
# Messages shown in TUI status line
STATUS_MSG=""
STATUS_TYPE="info"      # info | loading | success | error
STATUS_EXPIRE=0         # Unix timestamp; 0 = persistent (loader)
STATUS_SPINNER_FRAME=0

# Set status message
# Usage: set_status "loading" "Fetching..." [duration_seconds]
set_status() {
    local type="$1"
    local msg="$2"
    local duration="${3:-0}"

    STATUS_TYPE="$type"
    STATUS_MSG="$msg"

    if [[ $duration -gt 0 ]]; then
        STATUS_EXPIRE=$(( $(date +%s) + duration ))
    else
        STATUS_EXPIRE=0  # Persistent
    fi

    # Also log it
    case "$type" in
        error)   log_error "STATUS" "$msg" ;;
        success) log_info  "STATUS" "$msg" ;;
        loading) log_debug "STATUS" "$msg" ;;
        *)       log_info  "STATUS" "$msg" ;;
    esac
}

# Clear status
clear_status() {
    STATUS_MSG=""
    STATUS_TYPE="info"
    STATUS_EXPIRE=0
}

# Check if status should expire
check_status_expiry() {
    if [[ $STATUS_EXPIRE -gt 0 && $(date +%s) -ge $STATUS_EXPIRE ]]; then
        clear_status
        return 0   # Changed (expired)
    fi
    return 1
}

# ---- State ----
declare -a QUEUE=()
declare -a SEARCH_RESULTS=()
declare -A METADATA=()  # Associative array: URL -> "title|artist|duration"
CURRENT_INDEX=-1
IS_PLAYING=false
IS_PAUSED=false
CURRENT_TRACK=""
CURRENT_TITLE="Nothing Playing"
CURRENT_ARTIST=""
CURRENT_DURATION=0
CURRENT_POSITION=0
MPV_PID=""
RECS_PID=""

# ---- Helpers ----
_truncate() {
    local s="$1" max="$2"
    if [[ ${#s} -gt $max ]]; then
        echo "${s:0:$((max-3))}..."
    else
        echo "$s"
    fi
}

_fmt_duration() {
    local t="${1:-0}"
    t="${t%.*}"
    # Validate: must be a positive integer
    if ! [[ "$t" =~ ^[0-9]+$ ]]; then
        echo "0:00"
        return
    fi
    printf "%d:%02d" $(( t / 60 )) $(( t % 60 ))
}

# ---- Metadata Cache ----
# Format: url|title|artist|duration
save_metadata() {
    local url="$1" title="$2" artist="$3" duration="$4"

    # Validate URL
    [[ -z "$url" ]] && return 1
    [[ ! "$url" =~ ^https?:// ]] && return 1

    # Sanitize: remove pipes, newlines, control chars
    title="${title//|/-}"
    artist="${artist//|/-}"
    title=$(echo "$title" | tr -d '\n\r\t\0')
    artist=$(echo "$artist" | tr -d '\n\r\t\0')

    # Validate duration is numeric, default to 0
    if ! [[ "$duration" =~ ^[0-9]+$ ]]; then
        duration="0"
    fi

    # Default empty fields
    [[ -z "$title" ]] && title="Unknown"
    [[ -z "$artist" ]] && artist="Unknown"

    # Remove existing entry
    if [[ -f "$METADATA_CACHE" ]]; then
        grep -v "^${url}|" "$METADATA_CACHE" > "${METADATA_CACHE}.tmp" 2>/dev/null || true
        mv "${METADATA_CACHE}.tmp" "$METADATA_CACHE" 2>/dev/null || true
    fi

    echo "${url}|${title}|${artist}|${duration}" >> "$METADATA_CACHE"
    METADATA["$url"]="${title}|${artist}|${duration}"
}

load_metadata_cache() {
    METADATA=()
    [[ ! -f "$METADATA_CACHE" ]] && return

    while IFS= read -r line; do
        [[ -z "$line" ]] && continue

        # Parse: url|title|artist|duration (handles extra pipes in middle)
        local url title artist duration
        url=$(echo "$line" | awk -F'|' '{print $1}')
        duration=$(echo "$line" | awk -F'|' '{print $NF}')
        title=$(echo "$line" | awk -F'|' '{print $2}')
        artist=$(echo "$line" | awk -F'|' '{
            if (NF >= 4) print $(NF-1);
            else print "Unknown"
        }')

        # Validate
        [[ -z "$url" ]] && continue
        [[ ! "$url" =~ ^https?:// ]] && continue

        # Validate duration
        if ! [[ "$duration" =~ ^[0-9]+$ ]]; then
            duration="0"
        fi

        [[ -z "$title" ]] && title="Unknown"
        [[ -z "$artist" ]] && artist="Unknown"

        METADATA["$url"]="${title}|${artist}|${duration}"
    done < "$METADATA_CACHE"

    log_debug "META" "Loaded ${#METADATA[@]} entries"
}

get_cached_title() {
    local url="$1"
    local meta="${METADATA[$url]:-}"
    if [[ -n "$meta" ]]; then
        local t
        t=$(echo "$meta" | awk -F'|' '{print $1}')
        [[ -z "$t" ]] && t="Loading..."
        echo "$t"
    else
        # Return shortened URL as fallback
        echo "$url" | sed -e 's|https://www\.youtube\.com/watch?v=||' -e 's|https://youtu\.be/||'
    fi
}

get_cached_artist() {
    local url="$1"
    local meta="${METADATA[$url]:-}"
    if [[ -n "$meta" ]]; then
        local a
        a=$(echo "$meta" | awk -F'|' '{print $2}')
        [[ -z "$a" ]] && a="Unknown"
        echo "$a"
    else
        echo "..."
    fi
}

get_cached_duration() {
    local url="$1"
    local meta="${METADATA[$url]:-}"
    if [[ -n "$meta" ]]; then
        local d
        d=$(echo "$meta" | awk -F'|' '{print $NF}')
        # Validate
        if [[ "$d" =~ ^[0-9]+$ ]]; then
            echo "$d"
        else
            echo "0"
        fi
    else
        echo "0"
    fi
}

# Fetch and cache metadata for a URL (if not already cached)
fetch_and_cache_metadata() {
    local url="$1"
    [[ -n "${METADATA[$url]:-}" ]] && return 0  # Already cached
    
    log_debug "META" "Fetching uncached: $url"
    local json
    json=$(yt-dlp $YTDLP_COMMON_FLAGS --dump-json --no-playlist "$url" 2>/dev/null)
    if [[ -n "$json" ]]; then
        local title artist duration
        title=$(echo "$json" | jq -r '.title // "Unknown"')
        artist=$(echo "$json" | jq -r '.artist // .uploader // .channel // "Unknown"')
        duration=$(echo "$json" | jq -r '.duration // 0')
        save_metadata "$url" "$title" "$artist" "$duration"
    fi
}

# ---- Reload queue from disk ----
reload_queue() {
    if [[ -f "$QUEUE_FILE" ]]; then
        local old_count=${#QUEUE[@]}
        mapfile -t QUEUE < "$QUEUE_FILE"
        local clean=()
        for item in "${QUEUE[@]}"; do
            [[ -n "$item" ]] && clean+=("$item")
        done
        QUEUE=("${clean[@]}")
        if [[ ${#QUEUE[@]} -ne $old_count ]]; then
            log_debug "CORE" "Queue reloaded: $old_count -> ${#QUEUE[@]}"
        fi
    fi
}

# ---- State persistence ----
save_state() {
    log_debug "CORE" "Saving (idx=$CURRENT_INDEX queue=${#QUEUE[@]} playing=$IS_PLAYING)"
    cat > "$STATE_FILE" << EOF
CURRENT_INDEX=$CURRENT_INDEX
IS_PLAYING=$IS_PLAYING
IS_PAUSED=$IS_PAUSED
CURRENT_TRACK='$CURRENT_TRACK'
CURRENT_TITLE='$(echo "$CURRENT_TITLE" | sed "s/'/\\\\'/g")'
CURRENT_ARTIST='$(echo "$CURRENT_ARTIST" | sed "s/'/\\\\'/g")'
CURRENT_DURATION=$CURRENT_DURATION
EOF
    printf '%s\n' "${QUEUE[@]}" > "$QUEUE_FILE"
}

load_state() {
    log_debug "CORE" "Loading state"
    [[ -f "$STATE_FILE" ]] && source "$STATE_FILE"
    reload_queue
    load_metadata_cache
    log_info "CORE" "Loaded: ${#QUEUE[@]} tracks, ${#METADATA[@]} metadata, index=$CURRENT_INDEX"
}

# ---- Search (streaming, async) ----
SEARCH_RESULTS_FILE="${YTMUSIC_DIR}/search_results"
SEARCH_DONE_FILE="${YTMUSIC_DIR}/search_done"
SEARCH_PID=""

# Background search worker
_search_worker() {
    local query="$1"
    local results_file="$2"
    local done_file="$3"
    local meta_file="$4"
    local log_file="$5"
    local ytdlp_flags="$6"
    local count="$7"

    # Clean previous results
    : > "$results_file"
    rm -f "$done_file"

    if [[ "$query" =~ ^https?:// ]]; then
        # Direct URL - single result
        local json
        json=$(yt-dlp $ytdlp_flags --dump-json --no-playlist "$query" 2>/dev/null)
        if [[ -n "$json" ]]; then
            local title channel dur_str dur_sec
            title=$(echo "$json" | jq -r '.title // "Unknown"' 2>/dev/null)
            channel=$(echo "$json" | jq -r '.channel // .uploader // "Direct"' 2>/dev/null)
            dur_str=$(echo "$json" | jq -r '.duration_string // "--"' 2>/dev/null)
            dur_sec=$(echo "$json" | jq -r '.duration // 0' 2>/dev/null)
            dur_sec="${dur_sec%.*}"
            title="${title//|/-}"
            channel="${channel//|/-}"
            echo "${query}|${title}|${channel}|${dur_str}" >> "$results_file"
            # Cache
            if ! grep -qF "${query}|" "$meta_file" 2>/dev/null; then
                echo "${query}|${title}|${channel}|${dur_sec}" >> "$meta_file"
            fi
        fi
    else
        # Stream results line by line
        yt-dlp $ytdlp_flags \
            "ytsearch${count}:${query}" \
            --print "%(webpage_url)s|%(title)s|%(channel)s|%(duration_string)s|%(duration)s" \
            --no-playlist \
            2>>"$log_file" | \
        while IFS= read -r line; do
            [[ -z "$line" ]] && continue
            [[ "$line" =~ ^WARNING ]] && continue
            [[ "$line" =~ ^ERROR ]] && continue

            # Parse and split
            local url title channel dur_str dur_sec
            IFS='|' read -r url title channel dur_str dur_sec <<< "$line"

            # Sanitize
            title="${title//|/-}"
            channel="${channel//|/-}"

            # Write to results file (line by line)
            echo "${url}|${title}|${channel}|${dur_str}" >> "$results_file"

            # Cache metadata immediately
            if ! grep -qF "${url}|" "$meta_file" 2>/dev/null; then
                echo "${url}|${title}|${channel}|${dur_sec:-0}" >> "$meta_file"
            fi

            echo "[$(date +'%H:%M:%S')][INFO ][SEARCH-BG] Got: $title" >> "$log_file"
        done
    fi

    # Mark done
    touch "$done_file"
    echo "[$(date +'%H:%M:%S')][INFO ][SEARCH-BG] Complete" >> "$log_file"
}

# Start search in background (non-blocking)
search_tracks_async() {
    local query="$1"

    # Kill previous search if running
    if [[ -n "${SEARCH_PID:-}" ]] && kill -0 "$SEARCH_PID" 2>/dev/null; then
        kill "$SEARCH_PID" 2>/dev/null
        wait "$SEARCH_PID" 2>/dev/null
    fi

    log_section "Search"
    log_info "SEARCH" "Async query: '$query'"

    # Clear in-memory results
    SEARCH_RESULTS=()

    # Launch background worker
    (
        _search_worker "$query" "$SEARCH_RESULTS_FILE" "$SEARCH_DONE_FILE" \
            "$METADATA_CACHE" "$LOG_FILE" "$YTDLP_COMMON_FLAGS" "$SEARCH_RESULTS_COUNT"
    ) &
    SEARCH_PID=$!
    log_info "SEARCH" "BG PID: $SEARCH_PID"
}

# Check if search has new results / is done
poll_search_results() {
    local changed=false

    if [[ -f "$SEARCH_RESULTS_FILE" ]]; then
        local current_count=${#SEARCH_RESULTS[@]}
        # Reload from file
        mapfile -t new_results < "$SEARCH_RESULTS_FILE"
        # Filter empty
        local clean=()
        for r in "${new_results[@]}"; do
            [[ -n "$r" ]] && clean+=("$r")
        done

        if [[ ${#clean[@]} -ne $current_count ]]; then
            SEARCH_RESULTS=("${clean[@]}")
            changed=true
        fi
    fi

    [[ "$changed" == "true" ]] && return 0 || return 1
}

is_search_done() {
    [[ -f "$SEARCH_DONE_FILE" ]]
}

# Keep old synchronous version for backwards compat (rarely used)
search_tracks() {
    search_tracks_async "$1"
    # Wait for completion
    while ! is_search_done; do
        sleep 0.1
    done
    poll_search_results
}

# ---- Queue ----
queue_add() {
    local url="$1"
    reload_queue
    for item in "${QUEUE[@]}"; do
        [[ "$item" == "$url" ]] && return 1
    done
    QUEUE+=("$url")
    log_info "QUEUE" "Added (total: ${#QUEUE[@]})"
    save_state
}

queue_remove() {
    local idx="$1"
    if [[ $idx -ge 0 && $idx -lt ${#QUEUE[@]} ]]; then
        log_info "QUEUE" "Removing $idx"
        unset 'QUEUE[$idx]'
        QUEUE=("${QUEUE[@]}")
        [[ $CURRENT_INDEX -ge $idx && $CURRENT_INDEX -gt 0 ]] && ((CURRENT_INDEX--))
        save_state
        return 0
    fi
    return 1
}

queue_clear() {
    log_info "QUEUE" "Clearing"
    QUEUE=()
    CURRENT_INDEX=-1
    save_state
}

# ---- Metadata ----
get_metadata() {
    local url="$1"
    log_info "META" "Fetching: $url"
    local json
    json=$(yt-dlp $YTDLP_COMMON_FLAGS --dump-json --no-playlist "$url" 2>>"${LOG_FILE:-/dev/null}")
    if [[ $? -ne 0 || -z "$json" ]]; then
        log_error "META" "Failed"
        CURRENT_TITLE="Unknown"
        CURRENT_ARTIST="Unknown"
        CURRENT_DURATION=0
        return 1
    fi
    CURRENT_TITLE=$(echo "$json" | jq -r '.title // "Unknown"')
    CURRENT_ARTIST=$(echo "$json" | jq -r '.artist // .uploader // .channel // "Unknown"')
    CURRENT_DURATION=$(echo "$json" | jq -r '.duration // 0')
    CURRENT_DURATION="${CURRENT_DURATION%.*}"
    log_info "META" "$CURRENT_TITLE - $CURRENT_ARTIST (${CURRENT_DURATION}s)"
    # Cache it
    save_metadata "$url" "$CURRENT_TITLE" "$CURRENT_ARTIST" "$CURRENT_DURATION"
}

# ---- Recommendations (writes to files directly) ----
_fetch_recs_bg() {
    local video_id="$1"
    local queue_file="$2"
    local metadata_file="$3"
    local log_file="$4"
    local max_queue="$5"
    local ytdlp_flags="$6"

    local current_count=0
    [[ -f "$queue_file" ]] && current_count=$(wc -l < "$queue_file")
    [[ $current_count -ge $max_queue ]] && exit 0

    echo "[$(date +'%H:%M:%S')][INFO ][RECS-BG] Getting URLs..." >> "$log_file"

    # Step 1: Get URLs only (fast, flat playlist)
    local urls
    urls=$(yt-dlp $ytdlp_flags \
        --flat-playlist \
        --print "%(url)s" \
        "https://youtube.com/watch?v=${video_id}&list=RD${video_id}" \
        2>>"$log_file" | head -n 20 | shuf -n 10)

    # Step 2: Fetch FULL metadata for each URL (one at a time, slow but accurate)
    # This runs in background so user doesn't notice
    echo "[$(date +'%H:%M:%S')][INFO ][RECS-BG] Fetching metadata for new tracks..." >> "$log_file"

    local added=0
    while IFS= read -r url; do
        [[ -z "$url" ]] && continue
        [[ ! "$url" =~ ^https?:// ]] && continue

        # Skip if already in queue
        if [[ -f "$queue_file" ]] && grep -qF "$url" "$queue_file"; then
            continue
        fi

        # Fetch real metadata via --dump-json
        local json
        json=$(yt-dlp $ytdlp_flags --dump-json --no-playlist "$url" 2>/dev/null)

        local title artist duration
        if [[ -n "$json" ]]; then
            title=$(echo "$json" | jq -r '.title // "Unknown"' 2>/dev/null)
            artist=$(echo "$json" | jq -r '.artist // .uploader // .channel // "Unknown"' 2>/dev/null)
            duration=$(echo "$json" | jq -r '.duration // 0' 2>/dev/null)
            duration="${duration%.*}"
        else
            title="Unknown"
            artist="Unknown"
            duration="0"
        fi

        # Sanitize
        title="${title//|/-}"
        artist="${artist//|/-}"
        title=$(echo "$title" | tr -d '\n\r\t\0')
        artist=$(echo "$artist" | tr -d '\n\r\t\0')
        [[ ! "$duration" =~ ^[0-9]+$ ]] && duration="0"
        [[ -z "$title" ]] && title="Unknown"
        [[ -z "$artist" ]] && artist="Unknown"

        # Add to queue
        echo "$url" >> "$queue_file"

        # Cache metadata
        if ! grep -qF "${url}|" "$metadata_file" 2>/dev/null; then
            echo "${url}|${title}|${artist}|${duration}" >> "$metadata_file"
        fi

        ((added++))
        echo "[$(date +'%H:%M:%S')][INFO ][RECS-BG] +$title" >> "$log_file"
    done <<< "$urls"

    echo "[$(date +'%H:%M:%S')][INFO ][RECS] Added $added recommendations (bg)" >> "$log_file"
}

fetch_recommendations() {
    local video_id="$1"
    [[ -z "$video_id" ]] && return

    if [[ -n "${RECS_PID:-}" ]] && kill -0 "$RECS_PID" 2>/dev/null; then
        kill "$RECS_PID" 2>/dev/null
    fi

    log_info "RECS" "Starting bg fetch for $video_id"

    (
        _fetch_recs_bg "$video_id" "$QUEUE_FILE" "$METADATA_CACHE" "$LOG_FILE" "$MAX_QUEUE" "$YTDLP_COMMON_FLAGS"
    ) &
    RECS_PID=$!
    log_info "RECS" "BG PID: $RECS_PID"
}

# ---- MPV Control ----
mpv_cmd() {
    echo "$*" | socat - "$SOCKET_FILE" 2>/dev/null
}

get_position() {
    local response
    response=$(printf '{"command":["get_property","time-pos"]}\n' \
        | socat - "$SOCKET_FILE" 2>/dev/null)
    if [[ -n "$response" ]]; then
        local pos
        pos=$(echo "$response" | jq -r '.data // 0' 2>/dev/null)
        echo "${pos%.*}"
    else
        echo "0"
    fi
}

is_mpv_alive() {
    [[ -n "${MPV_PID:-}" ]] && kill -0 "$MPV_PID" 2>/dev/null
}

# ---- Playback ----
play_track() {
    local url="$1"
    log_section "Play Track"
    log_info "PLAYER" "URL: $url (idx=$CURRENT_INDEX, queue=${#QUEUE[@]})"

    if is_mpv_alive; then
        log_info "PLAYER" "Killing old MPV ($MPV_PID)"
        kill "$MPV_PID" 2>/dev/null
        wait "$MPV_PID" 2>/dev/null
    fi
    rm -f "$SOCKET_FILE"

    CURRENT_TRACK="$url"
    IS_PLAYING=true
    IS_PAUSED=false
    CURRENT_POSITION=0

    get_metadata "$url"
    echo "$(date +%s)|$url|$CURRENT_TITLE|$CURRENT_ARTIST" >> "$HISTORY_FILE"

    log_info "PLAYER" "Launching pipeline"
    yt-dlp $YTDLP_COMMON_FLAGS \
        -f "$AUDIO_FORMAT" \
        --no-part -q -o - "$url" 2>>"${LOG_FILE:-/dev/null}" | \
    mpv --no-video \
        --gapless-audio=yes \
        --cache=yes \
        --volume=100 \
        --really-quiet \
        --input-ipc-server="$SOCKET_FILE" \
        - >>"${LOG_FILE:-/dev/null}" 2>&1 &
    MPV_PID=$!
    log_info "PLAYER" "MPV PID: $MPV_PID"

    sleep 0.5

    if ! is_mpv_alive; then
        log_error "PLAYER" "MPV died immediately!"
        IS_PLAYING=false
        MPV_PID=""
        return 1
    fi
    log_info "PLAYER" "MPV alive"

    local video_id
    video_id=$(yt-dlp $YTDLP_COMMON_FLAGS --get-id -q "$url" 2>/dev/null)
    [[ -n "$video_id" ]] && fetch_recommendations "$video_id"

    save_state
}

play_next() {
    log_info "PLAYER" "Next (idx=$CURRENT_INDEX, queue=${#QUEUE[@]})"
    reload_queue
    load_metadata_cache  # Reload metadata from bg recs

    local next_idx=$((CURRENT_INDEX + 1))
    if [[ $next_idx -lt ${#QUEUE[@]} ]]; then
        CURRENT_INDEX=$next_idx
        log_info "PLAYER" "Playing [$CURRENT_INDEX]: ${QUEUE[$CURRENT_INDEX]}"
        play_track "${QUEUE[$CURRENT_INDEX]}"
        return 0
    fi
    log_warn "PLAYER" "End of queue"
    return 1
}

play_prev() {
    log_info "PLAYER" "Prev (idx=$CURRENT_INDEX)"
    local prev_idx=$((CURRENT_INDEX - 1))
    if [[ $prev_idx -ge 0 ]]; then
        CURRENT_INDEX=$prev_idx
        play_track "${QUEUE[$CURRENT_INDEX]}"
        return 0
    fi
    log_warn "PLAYER" "At start"
    return 1
}

toggle_pause() {
    mpv_cmd 'cycle pause'
    [[ "$IS_PAUSED" == "true" ]] && IS_PAUSED=false || IS_PAUSED=true
    log_info "PLAYER" "Paused: $IS_PAUSED"
    save_state
}

seek() {
    mpv_cmd "seek $1"
}


# ---- Background metadata enricher ----
# Walks through queue, fetches metadata for any uncached tracks
# Runs as a daemon, one track at a time so it doesn't block
ENRICHER_PID=""
ENRICHER_FLAG_FILE="${YTMUSIC_DIR}/enricher.flag"

_enricher_loop() {
    local queue_file="$1"
    local metadata_file="$2"
    local log_file="$3"
    local ytdlp_flags="$4"

    while [[ -f "$ENRICHER_FLAG_FILE" ]]; do
        # Read queue
        if [[ ! -f "$queue_file" ]]; then
            sleep 2
            continue
        fi

        local found_uncached=false
        while IFS= read -r url; do
            [[ -z "$url" ]] && continue
            [[ ! -f "$ENRICHER_FLAG_FILE" ]] && return 0

            # Check if already cached with real title (not just video ID)
            local cached_title=""
            if [[ -f "$metadata_file" ]]; then
                cached_title=$(grep -F "${url}|" "$metadata_file" 2>/dev/null | head -1 | awk -F'|' '{print $2}')
            fi

            # Extract video ID from URL
            local vid=""
            if [[ "$url" =~ v=([a-zA-Z0-9_-]+) ]]; then
                vid="${BASH_REMATCH[1]}"
            elif [[ "$url" =~ youtu\.be/([a-zA-Z0-9_-]+) ]]; then
                vid="${BASH_REMATCH[1]}"
            fi

            # Skip if title is real (not empty, not just the video ID)
            if [[ -n "$cached_title" && "$cached_title" != "$vid" && "$cached_title" != "Unknown" && "$cached_title" != "Loading..." ]]; then
                continue
            fi

            # Fetch real metadata for this URL
            echo "[$(date +'%H:%M:%S')][INFO ][ENRICH] Fetching: $url" >> "$log_file"

            local json
            json=$(yt-dlp $ytdlp_flags --dump-json --no-playlist "$url" 2>/dev/null)

            if [[ -n "$json" ]]; then
                local title artist duration
                title=$(echo "$json" | jq -r '.title // "Unknown"' 2>/dev/null)
                artist=$(echo "$json" | jq -r '.artist // .uploader // .channel // "Unknown"' 2>/dev/null)
                duration=$(echo "$json" | jq -r '.duration // 0' 2>/dev/null)
                duration="${duration%.*}"

                # Sanitize
                title="${title//|/-}"
                artist="${artist//|/-}"
                title=$(echo "$title" | tr -d '\n\r\t\0')
                artist=$(echo "$artist" | tr -d '\n\r\t\0')
                [[ ! "$duration" =~ ^[0-9]+$ ]] && duration="0"
                [[ -z "$title" ]] && title="Unknown"
                [[ -z "$artist" ]] && artist="Unknown"

                # Remove old entry and add new one
                if [[ -f "$metadata_file" ]]; then
                    grep -v "^${url}|" "$metadata_file" > "${metadata_file}.tmp" 2>/dev/null || true
                    mv "${metadata_file}.tmp" "$metadata_file" 2>/dev/null || true
                fi
                echo "${url}|${title}|${artist}|${duration}" >> "$metadata_file"

                echo "[$(date +'%H:%M:%S')][INFO ][ENRICH] Cached: $title" >> "$log_file"
                found_uncached=true
            fi

            # Small delay between fetches (don't hammer YouTube)
            sleep 0.5
            [[ ! -f "$ENRICHER_FLAG_FILE" ]] && return 0
        done < "$queue_file"

        # If nothing to enrich, wait longer
        if [[ "$found_uncached" == "false" ]]; then
            sleep 5
        else
            sleep 1
        fi
    done
}

start_enricher() {
    # Already running?
    if [[ -n "${ENRICHER_PID:-}" ]] && kill -0 "$ENRICHER_PID" 2>/dev/null; then
        return
    fi

    # Create flag file
    touch "$ENRICHER_FLAG_FILE"

    log_info "ENRICH" "Starting background metadata enricher"

    (
        _enricher_loop "$QUEUE_FILE" "$METADATA_CACHE" "$LOG_FILE" "$YTDLP_COMMON_FLAGS"
    ) &
    ENRICHER_PID=$!
    log_info "ENRICH" "Enricher PID: $ENRICHER_PID"
}

stop_enricher() {
    rm -f "$ENRICHER_FLAG_FILE"
    if [[ -n "${ENRICHER_PID:-}" ]] && kill -0 "$ENRICHER_PID" 2>/dev/null; then
        kill "$ENRICHER_PID" 2>/dev/null
    fi
    ENRICHER_PID=""
    log_info "ENRICH" "Stopped"
}

# ---- Auto-advance ----
check_track_ended() {
    if [[ "$IS_PLAYING" == "true" && -n "${MPV_PID:-}" ]]; then
        if ! kill -0 "$MPV_PID" 2>/dev/null; then
            log_info "PLAYER" "Track ended"
            IS_PLAYING=false
            IS_PAUSED=false
            MPV_PID=""
            rm -f "$SOCKET_FILE"
            reload_queue
            load_metadata_cache
            play_next || {
                log_info "PLAYER" "Queue exhausted"
                IS_PLAYING=false
                save_state
            }
        fi
    fi
}


# ---- Error capture wrapper ----
# Wraps a command and shows errors in status line
capture_errors() {
    local label="$1"
    shift

    local output
    output=$("$@" 2>&1)
    local ec=$?

    if [[ $ec -ne 0 ]]; then
        set_status "error" "$label failed: $(echo "$output" | head -1)" 5
        log_error "CAPTURE" "$label failed (exit $ec): $output"
    fi

    return $ec
}

# Use status updates in key operations
# Override get_metadata to update status
_original_get_metadata=$(declare -f get_metadata)
