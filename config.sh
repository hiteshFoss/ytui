#!/bin/bash
# YTMusic - Config

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Data directory inside project (override with YTMUSIC_DIR env var)
YTMUSIC_DIR="${YTMUSIC_DIR:-${SCRIPT_DIR}/data}"
QUEUE_FILE="${YTMUSIC_DIR}/queue"
HISTORY_FILE="${YTMUSIC_DIR}/history"
STATE_FILE="${YTMUSIC_DIR}/state"
METADATA_CACHE="${YTMUSIC_DIR}/metadata"
SOCKET_FILE="/tmp/ytmusic-mpv-socket"
LOG_DIR="${YTMUSIC_DIR}/logs"
SNAPSHOT_DIR="${YTMUSIC_DIR}/snapshots"

MAX_QUEUE=100
SEARCH_RESULTS_COUNT=5
AUDIO_FORMAT='bestaudio[ext=m4a]/bestaudio[ext=webm]/bestaudio'
YTMUSIC_DEBUG=${YTMUSIC_DEBUG:-0}

YTDLP_COMMON_FLAGS="--no-warnings --remote-components ejs:github"

# Mouse settings
MOUSE_CLICK_SELECT=true    # Click to select items in lists
SCROLL_COOLDOWN_MS=80      # Minimum ms between scroll events

mkdir -p "${YTMUSIC_DIR}" "${LOG_DIR}"
touch "${METADATA_CACHE}"

source "${SCRIPT_DIR}/logger.sh"
