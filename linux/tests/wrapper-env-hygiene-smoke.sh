#!/usr/bin/env bash
# Pane shells get the HOST environment back from a launcher wrapper.
#
# A launcher that wraps cmux-adw — the Nix set's bin/cmux-adw, nixGL, an
# AppImage — sets variables the APP needs (Mesa vendor files, GIO
# modules, XDG_DATA_DIRS) and every shell in every pane used to inherit
# them: host programs started from a pane then ran on the wrapper's Mesa
# (NIX-SPIKE.md trap 6), and Nix Mesa paths in an environment crashed a
# host Xvfb. The convention this suite pins:
#
#   CMUX_WRAPPER_ENV       ':'-separated names the launcher changed
#   CMUX_HOST_ENV_<NAME>   a name's value before the launcher; absent when
#                          the name was unset
#
# Pane shells (VTE and Ghostty) get each listed name restored or unset,
# and never see the bookkeeping variables. The app process keeps the
# wrapper's values — WebKit's child processes need them.
#
#   linux/tests/wrapper-env-hygiene-smoke.sh [--keep]
#
# No real wrapper is needed: INSTANCE_ENV plays one, so this runs against
# any build (CMUX_TEST_BUILD_DIR). The Ghostty leg needs the shim.
SUITE_NAME="wrapper-env-hygiene-smoke"
APP_ID_SUFFIX="envhyg"
PAGE_PORT=0
source "$(dirname "$0")/lib.sh"

MARK="/tmp/cmux-$APP_ID_SUFFIX-pane-env"

# The launcher's story: A had a host value, B did not exist before.
WRAPPER_ENV=(
    CMUX_TEST_INJECTED_A=from-wrapper
    CMUX_TEST_INJECTED_B=from-wrapper
    CMUX_WRAPPER_ENV=CMUX_TEST_INJECTED_A:CMUX_TEST_INJECTED_B
    CMUX_HOST_ENV_CMUX_TEST_INJECTED_A=from-host
)

app_pid() {
    local pid
    for pid in $(pgrep -x cmux-adw 2>/dev/null); do
        tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null \
            | grep -qx "CMUX_APP_ID=$APP_ID" && { echo "$pid"; return; }
    done
}

# One leg per terminal backend: same assertions, different spawn path
# (cmux builds the VTE envv itself; Ghostty builds its own from the
# process environment in the shim).
leg() {
    local backend="$1" ws surf got pid
    info "backend: $backend"
    INSTANCE_ENV=(CMUX_TERM="$backend" "${WRAPPER_ENV[@]}")
    start_instance || { bad "$backend: instance" "did not start"; return; }
    pid=$(app_pid)
    if [ "$backend" = ghostty ] && ! grep -q libghostty-gtk "/proc/$pid/maps" 2>/dev/null; then
        skip "$backend leg" "the instance did not load the Ghostty shim"
        kill_instance
        return
    fi
    ws=$(cx current-workspace 2>/dev/null | grep -oE 'workspace:[0-9]+' | head -1)
    surf=$(first_surface_ref "$ws")
    if [ -z "$surf" ] || ! wait_for_shell "$surf"; then
        bad "$backend: precondition" "the pane's shell never answered"
        kill_instance
        return
    fi
    rm -f "$MARK"
    # echo, not printf: cmux send turns every \n in the text into Enter.
    cx send --surface "$surf" \
        "echo \"\${CMUX_TEST_INJECTED_A-UNSET}|\${CMUX_TEST_INJECTED_B-UNSET}|\${CMUX_WRAPPER_ENV-UNSET}|\$(env | grep -c '^CMUX_HOST_ENV_')|\${CMUX_SURFACE_ID:+set}\" > $MARK\n" \
        >/dev/null 2>&1
    for _ in $(seq 1 40); do [ -s "$MARK" ] && break; sleep 0.25; done
    got=$(cat "$MARK" 2>/dev/null)
    info "pane saw: ${got:-nothing}"
    IFS='|' read -r a b w h s <<< "$got"
    expect "$backend: a wrapped variable gets its host value back" "from-host" "$a"
    expect "$backend: a variable the host did not have is unset" "UNSET" "$b"
    expect "$backend: the bookkeeping does not reach the pane" "UNSET|0" "$w|$h"
    expect "$backend: the pane keeps its cmux identity" "set" "$s"
    # The app itself must keep the wrapper's values (WebKit children need them).
    expect "$backend: the app process keeps the wrapper's value" "CMUX_TEST_INJECTED_A=from-wrapper" \
        "$(tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null | grep '^CMUX_TEST_INJECTED_A=')"
    kill_instance
    rm -f "$SESSION"
}

start_xvfb
leg vte
leg ghostty

finish
