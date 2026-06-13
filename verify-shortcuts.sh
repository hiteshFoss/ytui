#!/bin/bash
# Verify all shortcuts are properly applied in ytmusic-tui.sh

FILE="ytmusic-tui.sh"
PASS=0
FAIL=0

check() {
    local desc="$1"
    local pattern="$2"
    local should_exist="${3:-true}"

    # Use grep -E and count matching lines safely (single integer)
    local count
    count=$(grep -cE "$pattern" "$FILE" 2>/dev/null)
    # Sanitize: keep only first integer
    count="${count%%[!0-9]*}"
    [[ -z "$count" ]] && count=0

    if [[ "$should_exist" == "true" ]]; then
        if [[ "$count" -gt 0 ]]; then
            echo "  ✓ $desc"
            PASS=$((PASS+1))
        else
            echo "  ✗ $desc  (expected, NOT FOUND)"
            FAIL=$((FAIL+1))
        fi
    else
        if [[ "$count" -eq 0 ]]; then
            echo "  ✓ $desc  (correctly removed)"
            PASS=$((PASS+1))
        else
            echo "  ✗ $desc  (should be removed, still present: $count)"
            FAIL=$((FAIL+1))
        fi
    fi
}

echo "================================================"
echo " YTMusic TUI Shortcut Verification"
echo "================================================"
echo ""

echo "[1] Syntax check"
if bash -n "$FILE" 2>/dev/null; then
    echo "  ✓ No syntax errors"
    PASS=$((PASS+1))
else
    echo "  ✗ SYNTAX ERROR"
    bash -n "$FILE"
    exit 1
fi
echo ""

echo "[2] Global shortcuts (should exist):"
check "TAB cycles views"             'CURRENT_VIEW\+1.*% 3'
check "ESC toggles to input mode"    'SEARCH_FOCUSED=true'
check "ESC toggles to nav mode"      'SEARCH_FOCUSED=false'
check "q/Q quits"                    'q\|Q\) *$'
check "? shows help"                 "'\\\\?'\\)"
check "Ctrl+S snapshot"             '_take_snapshot'
echo ""

echo "[3] Playback shortcuts (should exist):"
check "SPACE play/pause"             "' '\\)"
check "Shift+N next"                 '^[[:space:]]*N\)[[:space:]]*$'
check "Shift+P prev"                 '^[[:space:]]*P\)[[:space:]]*$'
check "LEFT seek -5"                 'LEFT\).*$'
check "RIGHT seek +5"                'RIGHT\).*$'
check "m mute"                       'm\|M\)'
check "UP volume in Playing"         'UP\).*'
check "DOWN volume in Playing"       'DOWN\).*'
echo ""

echo "[4] Queue shortcuts (should exist):"
check "g/HOME jump top"              'HOME\|g\)'
check "G/END jump bottom"            'END\|G\)'
check "PGUP page up"                 'PGUP\)'
check "PGDN page down"               'PGDN\)'
check "d delete"                     '^[[:space:]]*d\)[[:space:]]*$'
check "D clear queue"                '^[[:space:]]*D\)[[:space:]]*$'
check "ENTER plays selected"         'ENTER\)'
echo ""

echo "[5] Search shortcuts (should exist):"
check "/ focuses input"              '^[[:space:]]*/\)[[:space:]]*$'
echo ""

echo "[6] Help function:"
check "_show_help defined"           '^_show_help\(\)'
check "Help mentions TAB"            'help_msg.*TAB'
check "Help mentions SPACE"          'help_msg.*SPACE'
check "Help mentions N:next"        'help_msg.*N:next'
echo ""

echo "[7] Removed shortcuts (should NOT exist):"
check "k for play/pause"             "' '\\|k\\|K\\)"                  false
check "j for seek"                   '^[[:space:]]*j\|J\)'             false
check "l for seek"                   '^[[:space:]]*l\|L\)'             false
check "SHIFT_LEFT seek"              'SHIFT_LEFT\)'                    false
check "SHIFT_RIGHT seek"             'SHIFT_RIGHT\)'                   false
check "0-9 % jump"                   '0\|1\|2\|3\|4\|5\|6\|7\|8\|9\)' false
check "1/2/3 view switch"            '^[[:space:]]*[123]\)[[:space:]]*$' false
echo ""

echo "[8] Key parser supports navigation keys:"
check "HOME key parsed"              'H\|1~\).*HOME'
check "END key parsed"               'F\|4~\).*END'
check "PGUP key parsed"              '5~\).*PGUP'
check "PGDN key parsed"              '6~\).*PGDN'
echo ""

echo "================================================"
echo " Results: $PASS passed, $FAIL failed"
echo "================================================"

if [[ $FAIL -eq 0 ]]; then
    echo "✓ All shortcuts correctly configured!"
    exit 0
else
    echo "✗ Some checks failed - review above"
    exit 1
fi
