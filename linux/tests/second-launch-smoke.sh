#!/usr/bin/env bash
# A second launch of the SAME app must not take the running instance's
# control socket.
#
# Clicking the desktop starter while cmux already runs starts the binary
# again. GApplication then hands the activation to the running instance
# and the second process exits — but ControlSocketServer.start() runs in
# CmuxApp.init(), BEFORE that hand-over, and it unlinked and rebound the
# socket path unconditionally. The running instance kept serving a socket
# nobody could reach: CLI, agent hooks and `cmux notify` all went dark.
# (Found 2026-12-18 while moving the desktop starter onto start.sh.)
#
#   linux/tests/second-launch-smoke.sh [--keep]
SUITE_NAME="second-launch-smoke"
APP_ID_SUFFIX="secondlaunch"
PAGE_PORT=0
source "$(dirname "$0")/lib.sh"

first_pid() {
    local pid
    for pid in $(pgrep -x cmux-adw 2>/dev/null); do
        tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null \
            | grep -qx "CMUX_APP_ID=$APP_ID" && { echo "$pid"; return; }
    done
}
# The pid that LISTENS on the socket path right now.
socket_owner() {
    ss -xlpH 2>/dev/null | awk -v p="$SOCK" '$5 == p' \
        | grep -oE 'pid=[0-9]+' | head -1 | cut -d= -f2
}

start_xvfb
start_instance || exit 2
FIRST=$(first_pid)
info "first instance pid $FIRST"
expect "the first instance answers before the second launch" "PONG" \
    "$(cx ping 2>/dev/null | grep -o PONG)"

# Launch it again exactly like a desktop starter would: same app id, same
# socket, same session, same display.
info "second launch (same app id and socket)"
env -u WAYLAND_DISPLAY DISPLAY="$XDISPLAY" GDK_BACKEND=x11 \
    CMUX_APP_ID="$APP_ID" CMUX_SOCKET_PATH="$SOCK" CMUX_SESSION_PATH="$SESSION" \
    XDG_CONFIG_HOME="/tmp/cmux-$APP_ID_SUFFIX-confighome" \
    "$APP" >"/tmp/cmux-$APP_ID_SUFFIX-second.log" 2>&1 &
SECOND=$!
for _ in $(seq 1 40); do
    kill -0 "$SECOND" 2>/dev/null || break
    sleep 0.25
done
if kill -0 "$SECOND" 2>/dev/null; then
    bad "the second launch hands over and exits" "pid $SECOND still running after 10s"
    kill "$SECOND" 2>/dev/null
else
    ok "the second launch hands over and exits"
fi
sleep 0.5

expect "the first instance is still alive" "yes" \
    "$(kill -0 "$FIRST" 2>/dev/null && echo yes || echo no)"
expect "the first instance still answers on its socket" "PONG" \
    "$(cx ping 2>/dev/null | grep -o PONG)"
expect "the socket is still served by the first instance" "$FIRST" "$(socket_owner)"

finish
