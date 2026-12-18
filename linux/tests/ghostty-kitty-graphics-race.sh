#!/usr/bin/env bash
# RED-first repro for the Kitty-graphics placement race in the Ghostty
# shim — the crash that took the daily down four times on 2026-12-18
# while Claude Code drew PNG thumbnails (SIGABRT, `index out of bounds`
# in renderer/image.zig State.draw).
#
# The race: State.kittyUpdate rebuilds kitty_placements on the renderer
# thread under the terminal-state mutex only, while State.draw reads the
# list and its two stored bounds on the GTK thread under draw_mutex only
# — no common lock, so a draw can slice a freshly SHRUNK list with the
# old bounds. Upstream fixed it in ghostty caec9e04d (issue #10680,
# "kitty image update requires draw_mutex"); the fork's linux-gtk-embed
# branch predated that.
#
# Like the latch suite this targets the conditions, not a deterministic
# trigger: a helper keeps placing/deleting/re-placing tiny images in all
# three z buckets while the screen scrolls, for KITTY_RACE_SECONDS. A
# racy shim panics (ReleaseSafe and Debug keep the bounds checks); a
# fixed one survives and the churn runs to completion.
#
#   linux/tests/ghostty-kitty-graphics-race.sh [--keep]
#   KITTY_RACE_SECONDS=120 …            # longer churn (default 45)
#   CMUX_TEST_SHIM_DIR=<prefix> …       # load <prefix>/lib/libghostty-gtk.so
#                                       # instead of the binary's RUNPATH shim
#
# CMUX_TEST_SHIM_DIR is the A/B knob: the binary's shim path is a RUNPATH,
# which LD_LIBRARY_PATH overrides, so ONE binary can be tested against the
# canonical shim (red) and a side-built one (green) without relinking —
# the same pairing swap-shim.sh + promote.sh will run. Needs the shim
# build; standalone, not in run-all's VTE gate.
SUITE_NAME="ghostty-kitty-graphics-race"
APP_ID_SUFFIX="kittyrace"
PAGE_PORT=0
source "$(dirname "$0")/lib.sh"

RUN_SECONDS="${KITTY_RACE_SECONDS:-45}"
CHURN="$TESTS_DIR/helpers/kitty-placement-churn.py"
MARKER="/tmp/cmux-$APP_ID_SUFFIX-churn.done"
rm -f "$MARKER"

INSTANCE_ENV=(CMUX_TERM=ghostty)
if [ -n "${CMUX_TEST_SHIM_DIR:-}" ]; then
    [ -f "$CMUX_TEST_SHIM_DIR/lib/libghostty-gtk.so" ] || {
        echo "$SUITE_NAME: no shim at $CMUX_TEST_SHIM_DIR/lib/libghostty-gtk.so" >&2
        exit 2
    }
    INSTANCE_ENV+=(LD_LIBRARY_PATH="$CMUX_TEST_SHIM_DIR/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}")
fi
start_xvfb
start_instance || exit 2

APP_PID=""
for pid in $(pgrep -x cmux-adw 2>/dev/null); do
    tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null \
        | grep -q "^CMUX_APP_ID=$APP_ID$" && { APP_PID="$pid"; break; }
done
[ -n "$APP_PID" ] || { echo "$SUITE_NAME: instance pid not found" >&2; exit 2; }
# Ask the RUNNING instance what it mapped rather than `ldd "$APP"`: the Nix
# set's bin/cmux-adw is a shell wrapper with no DT_NEEDED of its own, and
# the map is the truth about which shim is under test anyway.
SHIM=""
for _ in $(seq 1 10); do
    SHIM=$(grep -o '/[^ ]*libghostty-gtk\.so' "/proc/$APP_PID/maps" 2>/dev/null | sort -u | head -1)
    [ -n "$SHIM" ] && break
    sleep 0.5
done
if [ -z "$SHIM" ]; then
    skip "kitty placement race" "the instance did not load libghostty-gtk.so (VTE-only build? CMUX_GHOSTTY=1 swift build)"
    finish
fi
info "pid $APP_PID, shim loaded from $SHIM"

WS=$(cx current-workspace 2>/dev/null | grep -oE 'workspace:[0-9]+' | head -1)
SURF=$(first_surface_ref "$WS")
if [ -z "$SURF" ] || ! wait_for_shell "$SURF"; then
    bad "precondition" "the first pane's shell never answered (surface ${SURF:-none})"
    finish
fi
BACKEND=$(v2 '{"id":1,"method":"debug.surfaces"}' 2>/dev/null | python3 -c '
import json, sys
d = json.load(sys.stdin)
print(next((s.get("backend", "") for s in d.get("result", {}).get("surfaces", [])), ""))' 2>/dev/null)
if [ "$BACKEND" != "ghostty" ]; then
    skip "kitty placement race" "first surface backend is '${BACKEND:-?}', not ghostty"
    finish
fi

info "churning Kitty placements in $SURF for ${RUN_SECONDS}s"
cx send --surface "$SURF" "python3 -I '$CHURN' $RUN_SECONDS '$MARKER'\n" >/dev/null 2>&1

# Poll, don't sleep: stop as soon as the app dies or the churn finishes.
died=0
deadline=$(( $(date +%s) + RUN_SECONDS + 30 ))
while [ "$(date +%s)" -lt "$deadline" ]; do
    kill -0 "$APP_PID" 2>/dev/null || { died=1; break; }
    [ -s "$MARKER" ] && break
    sleep 1
done

if [ "$died" = "0" ] && cx ping 2>/dev/null | grep -q PONG; then
    ok "instance survived ${RUN_SECONDS}s of Kitty placement churn"
else
    bad "instance survived ${RUN_SECONDS}s of Kitty placement churn" \
        "cmux-adw (pid $APP_PID) died — the placement race; coredumpctl info $APP_PID"
fi

if [ -s "$MARKER" ]; then
    ok "churn ran to completion inside the Ghostty pane ($(tr -d '\n' < "$MARKER") iterations)"
else
    bad "churn ran to completion inside the Ghostty pane" "no completion marker at $MARKER"
fi

PANIC=$(grep -m3 -E 'panic|index out of bounds|is larger than end index' "$LOG" 2>/dev/null)
if [ -z "$PANIC" ]; then
    ok "no renderer panic in the instance log"
else
    bad "no renderer panic in the instance log" "$(echo "$PANIC" | tr '\n' ' ')"
fi

finish
