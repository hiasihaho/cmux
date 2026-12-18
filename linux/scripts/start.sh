#!/usr/bin/env bash
# Launcher for the cmux Linux port (see docs/linux-port/INSIDE-CMUX.md).
#
#   start.sh [daily]            start the daily instance (default socket/session)
#   start.sh launch             desktop starter: start the daily, or bring its
#                               window forward if it already runs (no 2nd process)
#   start.sh use nix|fedora     choose which build the daily line runs (persistent)
#   start.sh dev [--vte]        start the isolated dev instance
#   start.sh dev2 [--vte]       second isolated slot (when dev hosts a session)
#   start.sh stop-dev[2]        stop ONLY that dev instance (never the daily)
#   start.sh status             show which instances are running
#
# Terminal backend: shim-linked binaries (CMUX_GHOSTTY=1 swift build)
# default to GHOSTTY terminals; pass --vte to force the VTE fallback.
# VTE-only binaries always use VTE. --ghostty is accepted for
# backward compatibility (explicit CMUX_TERM=ghostty).
# Shim build: cd ghostty && zig build lib-gtk -Dapp-runtime=gtk \
#   -Dversion-string=1.3.0-dev
#
# Flavor — WHICH build a slot runs (2026-12-18, NIX-SPIKE.md):
#   fedora  linux/.build/debug (swift build against the host's libraries)
#   nix     the current generation of the Nix set profile
#           (linux/scripts/nix-set.sh build; rollback/switch there)
# The daily line's flavor is persistent (`start.sh use nix|fedora`, file
# $LOG_DIR/daily-flavor) so this script, promote.sh and the desktop starter
# agree. Dev slots stay fedora — they exist to try a fresh swift build.
# --nix / --fedora override either for one call.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOG_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/cmux"
FLAVOR_FILE="$LOG_DIR/daily-flavor"
NIX_PROFILE="$LOG_DIR/nix/profile"
mkdir -p "$LOG_DIR"

cmd="${1:-daily}"
shift || true
ghostty=false
vte=false
fresh=false
flavor=""
for arg in "$@"; do
    [ "$arg" = "--ghostty" ] && ghostty=true
    [ "$arg" = "--vte" ] && vte=true
    [ "$arg" = "--fresh" ] && fresh=true
    [ "$arg" = "--nix" ] && flavor=nix
    [ "$arg" = "--fedora" ] && flavor=fedora
done
if [ -z "$flavor" ]; then
    case "$cmd" in
        daily | launch | status) flavor=$(cat "$FLAVOR_FILE" 2>/dev/null || echo fedora) ;;
        *) flavor=fedora ;;
    esac
fi
case "$flavor" in
    nix)
        # bin/ holds wrappers (env + exec); ldd and shim-guard need the ELF.
        BIN="$NIX_PROFILE/bin/cmux-adw"
        CLI="$NIX_PROFILE/bin/cmux"
        ELF="$NIX_PROFILE/libexec/cmux/cmux-adw"
        ;;
    *)
        flavor=fedora
        BIN="$ROOT/linux/.build/debug/cmux-adw"
        CLI="$ROOT/linux/.build/debug/cmux"
        ELF="$BIN"
        ;;
esac

linked_ghostty() { ldd "$ELF" 2>/dev/null | grep -q libghostty-gtk; }

term_label() {
    if $vte; then echo vte
    elif $ghostty; then echo ghostty
    elif linked_ghostty; then echo "ghostty(default)"
    else echo vte
    fi
}

require_binary() {
    if [ ! -x "$BIN" ]; then
        if [ "$flavor" = nix ]; then
            echo "error: no Nix set yet — run: $ROOT/linux/scripts/nix-set.sh build" >&2
        else
            echo "error: $BIN not built — run: cd $ROOT/linux && swift build" >&2
        fi
        exit 1
    fi
    # Backend match: refuse to start a shim-less binary when Ghostty is
    # what the user configured (or asked for). --vte is the deliberate
    # opt-out. Without this, the fallback below is silent — 2026-08-20.
    local want=auto
    $ghostty && want=ghostty
    $vte && want=vte
    "$ROOT/linux/scripts/shim-guard.sh" "$ELF" "$want" || exit 1
}

# Generation of the Nix profile the daily line would run ("-" for fedora).
nix_generation() {
    readlink "$NIX_PROFILE" 2>/dev/null | sed -n 's/.*profile-\([0-9]*\)-link$/\1/p'
}

# The daily's socket, mirroring the app's own default
# (ControlSocketServer.defaultSocketPath) — same rule as promote.sh. NOT the
# CLI's implicit resolution: a Debug CLI reports bundle id
# com.cmuxterm.app.debug, tries /tmp/cmux-debug.sock plus marker files the
# Linux app never writes, and so never found a running daily from outside
# cmux (desktop starter, plain terminal) — `start.sh daily` then started a
# second one (2026-12-18).
daily_socket() {
    if [ -n "${XDG_RUNTIME_DIR:-}" ]; then
        echo "$XDG_RUNTIME_DIR/cmux.sock"
    else
        echo "/tmp/cmux-$(id -u).sock"
    fi
}

ping_daily() {
    # Strip pane identity so this works from inside a cmux terminal too.
    env -u CMUX_WORKSPACE_ID -u CMUX_SURFACE_ID \
        CMUX_SOCKET_PATH="$(daily_socket)" "$CLI" ping 2>/dev/null | grep -q PONG
}

ping_dev() { # $1 = slot (dev|dev2)
    env -u CMUX_WORKSPACE_ID -u CMUX_SURFACE_ID \
        CMUX_SOCKET_PATH="/tmp/cmux-$1.sock" "$CLI" ping 2>/dev/null | grep -q PONG
}

# Terminal-backend env: ghostty is the default in shim-linked binaries.
ghostty_env() {
    if $vte; then
        echo "CMUX_TERM=vte"
        return
    fi
    $ghostty && echo "CMUX_TERM=ghostty"
    # A Nix set's wrapper sets its OWN resources (same build as its shim).
    [ "$flavor" = nix ] && return
    if linked_ghostty; then
        local res="$ROOT/ghostty/zig-out/share/ghostty"
        [ -d "$res" ] && echo "GHOSTTY_RESOURCES_DIR=$res"
    fi
}

# Print "<pid> <app-id-or-daily>" for every running cmux-adw.
instances() {
    for pid in $(pgrep -x cmux-adw); do
        local app_id
        app_id=$(tr '\0' '\n' </proc/"$pid"/environ 2>/dev/null \
            | sed -n 's/^CMUX_APP_ID=//p')
        echo "$pid ${app_id:-daily}"
    done
}

case "$cmd" in
daily)
    require_binary
    if ping_daily; then
        echo "daily instance already running — refusing a second one" >&2
        echo "(its socket would be hijacked; close it first if you mean to restart)" >&2
        exit 1
    fi
    log="$LOG_DIR/daily.log"
    mapfile -t term_env < <(ghostty_env)
    env -u CMUX_WORKSPACE_ID -u CMUX_SURFACE_ID -u CMUX_SOCKET_PATH \
        "${term_env[@]}" \
        setsid nohup "$BIN" >>"$log" 2>&1 &
    disown
    echo "daily instance started (pid $!, flavor: $flavor$([ "$flavor" = nix ] && echo " generation $(nix_generation)"), terminals: $(term_label))"
    echo "log: $log"
    ;;
launch)
    # The desktop starter. A running daily is raised over its OWN socket
    # (window.focus → gtk_window_present), never by starting a second
    # process and never via GApplication Activate:
    #  - a second process of a binary before 29c89a432 takes the running
    #    instance's control socket over in its init (second-launch-smoke);
    #  - every GApplication activation re-runs adwaita-swift's scene setup
    #    and opens ANOTHER main window (measured on dev2: 3 → 4 windows
    #    per D-Bus Activate). window.focus does not (4 → 4).
    if ping_daily; then
        env -u CMUX_WORKSPACE_ID -u CMUX_SURFACE_ID \
            CMUX_SOCKET_PATH="$(daily_socket)" "$CLI" --json rpc window.focus '{}' >/dev/null 2>&1 \
            && echo "daily instance already running — brought its window forward" \
            || echo "daily instance already running (could not focus it)"
        exit 0
    fi
    exec "$0" daily "$@"
    ;;
use)
    choice="${1:-}"
    case "$choice" in
        nix)
            [ -x "$NIX_PROFILE/bin/cmux-adw" ] || {
                echo "error: no Nix set yet — run: $ROOT/linux/scripts/nix-set.sh build" >&2
                exit 1
            }
            ;;
        fedora) ;;
        *) echo "usage: start.sh use nix|fedora   (now: $(cat "$FLAVOR_FILE" 2>/dev/null || echo fedora))" >&2; exit 2 ;;
    esac
    echo "$choice" > "$FLAVOR_FILE"
    echo "daily line now runs: $choice$([ "$choice" = nix ] && echo " (Nix profile, generation $(nix_generation))")"
    echo "takes effect at the next start — the running daily is untouched (restart: promote.sh --no-build)"
    ;;
dev | dev2)
    slot="$cmd"
    require_binary
    if ping_dev "$slot"; then
        echo "$slot instance already running on /tmp/cmux-$slot.sock" >&2
        exit 1
    fi
    # The stale socket always goes; the SESSION does not. This used to be
    # deleted on every start, which made the instance forget its panes and
    # working directories every launch — fine when dev was a throwaway
    # verification instance, wrong once it is somebody's environment.
    # `--fresh` restores the old clean-slate behaviour for a test run.
    rm -f "/tmp/cmux-$slot.sock"
    session="$LOG_DIR/$slot-session.json"
    $fresh && rm -f "$session"
    log="$LOG_DIR/$slot.log"
    mapfile -t term_env < <(ghostty_env)
    env -u CMUX_WORKSPACE_ID -u CMUX_SURFACE_ID \
        CMUX_APP_ID="com.manaflow.cmux.$slot" \
        CMUX_SOCKET_PATH="/tmp/cmux-$slot.sock" \
        CMUX_SESSION_PATH="$session" \
        "${term_env[@]}" \
        setsid nohup "$BIN" >>"$log" 2>&1 &
    disown
    echo "$slot instance started (pid $!, terminals: $(term_label))"
    echo "log: $log"
    echo "session: $session"
    echo "talk to it: CMUX_SOCKET_PATH=/tmp/cmux-$slot.sock cmux ping"
    ;;
stop-dev | stop-dev2)
    slot="${cmd#stop-}"
    # Kill strictly by CMUX_APP_ID match — never the daily instance.
    stopped=false
    while read -r pid app_id; do
        if [ "$app_id" = "com.manaflow.cmux.$slot" ]; then
            kill "$pid" && echo "stopped $slot instance (pid $pid)"
            stopped=true
        fi
    done < <(instances)
    $stopped || echo "no $slot instance running"
    rm -f "/tmp/cmux-$slot.sock" "/tmp/cmux-$slot-session.json"
    ;;
status)
    found=false
    while read -r pid app_id; do
        found=true
        term=$(tr '\0' '\n' </proc/"$pid"/environ 2>/dev/null \
            | sed -n 's/^CMUX_TERM=//p')
        if [ -z "$term" ]; then
            # No explicit override: shim-linked binaries default to ghostty.
            # Check the live process image, not /proc/pid/exe — after a
            # rebuild replaces the on-disk binary, exe reads "(deleted)"
            # and ldd on it fails, misreporting a ghostty daily as vte.
            if grep -q libghostty-gtk "/proc/$pid/maps" 2>/dev/null; then
                term="ghostty(default)"
            else
                term=vte
            fi
        fi
        echo "pid $pid  $app_id  terminals=$term"
    done < <(instances)
    $found || echo "no cmux-adw running"
    echo "daily line flavor: $flavor$([ "$flavor" = nix ] && echo " (generation $(nix_generation))")"
    if ping_daily; then echo "daily socket: responding"; fi
    if ping_dev dev; then echo "dev socket:   responding (/tmp/cmux-dev.sock)"; fi
    if ping_dev dev2; then echo "dev2 socket:  responding (/tmp/cmux-dev2.sock)"; fi
    ;;
*)
    echo "usage: start.sh [daily|launch|use nix|fedora|dev|dev2|stop-dev|stop-dev2|status] [--vte|--ghostty] [--nix|--fedora] [--fresh]" >&2
    exit 2
    ;;
esac
