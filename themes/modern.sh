#!/bin/bash
# YTMusic - Theme

# ---- Color detection ----
if [[ -t 1 && -n "${TERM:-}" && "$TERM" != "dumb" ]]; then
    COLOR_SUPPORT=$(tput colors 2>/dev/null || echo 0)
else
    COLOR_SUPPORT=0
fi

# ---- Unicode detection ----
UNICODE_SUPPORT=0
if [[ "${LANG:-}" =~ UTF-8 ]] || [[ "${LC_ALL:-}" =~ UTF-8 ]] || [[ "${LC_CTYPE:-}" =~ UTF-8 ]]; then
    UNICODE_SUPPORT=1
fi

# ---- Colors ----
C_RESET=$'\033[0m'
C_BOLD=$'\033[1m'
C_DIM=$'\033[2m'
C_UNDERLINE=$'\033[4m'

if [[ "$COLOR_SUPPORT" -ge 256 ]]; then
    C_PRIMARY=$'\033[38;5;39m'
    C_SECONDARY=$'\033[38;5;213m'
    C_ACCENT=$'\033[38;5;156m'
    C_MUTED=$'\033[38;5;245m'
    C_SUCCESS=$'\033[38;5;82m'
    C_WARNING=$'\033[38;5;214m'
    C_ERROR=$'\033[38;5;196m'
    C_SEL_BG=$'\033[48;5;236m'
    C_PLAY_BG=$'\033[48;5;22m'
    C_BORDER=$'\033[38;5;240m'
    C_HEADER=$'\033[38;5;39m'
    C_FOOTER=$'\033[38;5;245m'
elif [[ "$COLOR_SUPPORT" -ge 8 ]]; then
    C_PRIMARY=$'\033[36m'
    C_SECONDARY=$'\033[35m'
    C_ACCENT=$'\033[32m'
    C_MUTED=$'\033[37m'
    C_SUCCESS=$'\033[32m'
    C_WARNING=$'\033[33m'
    C_ERROR=$'\033[31m'
    C_SEL_BG=$'\033[7m'
    C_PLAY_BG=$'\033[42m'
    C_BORDER=$'\033[37m'
    C_HEADER=$'\033[36m'
    C_FOOTER=$'\033[37m'
else
    C_PRIMARY=$'\033[1m'
    C_SECONDARY=$'\033[1m'
    C_ACCENT=$'\033[4m'
    C_MUTED=''
    C_SUCCESS=$'\033[1m'
    C_WARNING=$'\033[1m'
    C_ERROR=$'\033[1m'
    C_SEL_BG=$'\033[7m'
    C_PLAY_BG=$'\033[7m'
    C_BORDER=''
    C_HEADER=$'\033[1m'
    C_FOOTER=''
fi

# ---- Icons ----
if [[ "$UNICODE_SUPPORT" -eq 1 ]]; then
    ICON_PLAY="▶"
    ICON_PAUSE="⏸"
    ICON_NEXT="⏭"
    ICON_PREV="⏮"
    ICON_SEARCH="/"
    ICON_MUSIC="♫"
    ICON_QUEUE="☰"
    ICON_BAR_FULL="█"
    ICON_BAR_HALF="▓"
    ICON_BAR_EMPTY="░"
    ICON_DOT="●"
    ICON_ARROW=">"
    ICON_NOTE="♪"
    BOX_TL="+"
    BOX_TR="+"
    BOX_BL="+"
    BOX_BR="+"
    BOX_H="-"
    BOX_V="|"
    SPINNER_CHARS=('/' '-' '\' '|')
else
    ICON_PLAY=">"
    ICON_PAUSE="||"
    ICON_NEXT=">>"
    ICON_PREV="<<"
    ICON_SEARCH="[S]"
    ICON_MUSIC="#"
    ICON_QUEUE="="
    ICON_BAR_FULL="#"
    ICON_BAR_HALF="="
    ICON_BAR_EMPTY="-"
    ICON_DOT="*"
    ICON_ARROW=">"
    ICON_NOTE="~"
    BOX_TL="+"
    BOX_TR="+"
    BOX_BL="+"
    BOX_BR="+"
    BOX_H="-"
    BOX_V="|"
    SPINNER_CHARS=('-' '\' '|' '/')
fi

# ---- Helper: draw a horizontal line ----
# Avoids tr with multibyte chars
draw_hline() {
    local width=${1:-$COLUMNS}
    local char="${2:-$BOX_H}"
    local i
    for ((i=0; i<width; i++)); do
        printf '%s' "$char"
    done
}
