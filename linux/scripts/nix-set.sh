#!/usr/bin/env bash
# The Nix set slot: build, switch, roll back and run cmux-adw from a pinned
# Nix set (linux/nix/flake.nix) — beside the daily, never instead of it.
# Spike, 2026-12-18 (docs/linux-port/NIX-SPIKE.md).
#
#   nix-set.sh build [flake-ref]   build the set and make it the next generation
#   nix-set.sh list                generations (the current one is marked)
#   nix-set.sh rollback            back to the previous generation
#   nix-set.sh switch <N>          to generation N
#   nix-set.sh start               run the CURRENT generation as the nix slot
#   nix-set.sh stop                stop the nix slot (by app id, nothing else)
#   nix-set.sh status              generation, build stamp, running pid
#   nix-set.sh env                 eval-able exports to point the CLI at the slot
#   nix-set.sh prune [keep]        drop all but the newest <keep> generations (5)
#
# Why generations instead of swap-shim.sh + promote.sh: a set is one
# immutable store path (shim + cmux-adw + CLI + resources, built together).
# Building never writes over a file a running instance has mapped — the
# SIGBUS that swap-shim.sh's rename dance exists to avoid cannot happen —
# and "switch"/"rollback" only move the profile symlink. A running
# instance keeps its store path until it restarts; Nix's GC treats paths
# mapped by running processes as roots.
#
# The slot is isolated like start.sh's dev slots: app id
# com.manaflow.cmux.nix, socket $XDG_RUNTIME_DIR/cmux-nix.sock, session in
# its OWN directory (browser profiles and the WebAuthn vault resolve from
# dirname(session) — the f45 slot's lesson).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/cmux/nix"
PROFILE="$STATE/profile"
APP_ID="com.manaflow.cmux.nix"
SOCK="${XDG_RUNTIME_DIR:-/tmp}/cmux-nix.sock"
SESSION="$STATE/session.json"
LOG="$STATE/app.log"
DEFAULT_REF="$ROOT/linux/nix"

mkdir -p "$STATE"

say() { printf '%s\n' "$*"; }
die() { printf 'nix-set: %s\n' "$*" >&2; exit 1; }

# The agent's pane identity must never leak into the slot's CLI calls.
cli() {
    env -u CMUX_WORKSPACE_ID -u CMUX_SURFACE_ID CMUX_SOCKET_PATH="$SOCK" \
        "$PROFILE/bin/cmux" "$@"
}
alive() { [ -x "$PROFILE/bin/cmux" ] && cli ping 2>/dev/null | grep -q PONG; }
slot_pids() {
    local pid
    for pid in $(pgrep -x cmux-adw 2>/dev/null); do
        tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null \
            | grep -qx "CMUX_APP_ID=$APP_ID" && echo "$pid"
    done
    return 0
}
current_gen() {
    readlink "$PROFILE" 2>/dev/null | sed -n 's/.*profile-\([0-9]*\)-link$/\1/p'
}

cmd="${1:-status}"
shift || true

case "$cmd" in
build)
    ref="${1:-$DEFAULT_REF}"
    say "== building $ref#cmux into a new generation of $PROFILE"
    nix build "$ref#cmux" --profile "$PROFILE" --no-link -L
    say "== generation $(current_gen): $(readlink -f "$PROFILE")"
    say "   build stamp: $(tr -d '\n' < "$PROFILE/share/cmux/build-info.json")"
    if alive; then
        say "   the running nix slot keeps its old set until: nix-set.sh stop && nix-set.sh start"
    fi
    ;;
list)
    nix-env --profile "$PROFILE" --list-generations
    ;;
rollback)
    nix-env --profile "$PROFILE" --rollback
    say "== now generation $(current_gen): $(readlink -f "$PROFILE")"
    if alive; then
        say "   restart the slot to run it: nix-set.sh stop && nix-set.sh start"
    fi
    ;;
switch)
    [ -n "${1:-}" ] || die "usage: nix-set.sh switch <generation>"
    nix-env --profile "$PROFILE" --switch-generation "$1"
    say "== now generation $(current_gen): $(readlink -f "$PROFILE")"
    ;;
start)
    [ -x "$PROFILE/bin/cmux-adw" ] || die "no set yet — run: nix-set.sh build"
    alive && die "the nix slot is already running on $SOCK"
    rm -f "$SOCK"
    # setsid + nohup like start.sh: the slot outlives the shell that started it.
    env -u CMUX_WORKSPACE_ID -u CMUX_SURFACE_ID -u CMUX_SOCKET_PATH \
        CMUX_APP_ID="$APP_ID" CMUX_SOCKET_PATH="$SOCK" CMUX_SESSION_PATH="$SESSION" \
        setsid nohup "$PROFILE/bin/cmux-adw" >>"$LOG" 2>&1 &
    disown
    for _ in $(seq 1 40); do alive && break; sleep 0.25; done
    alive || die "the slot did not answer — see $LOG"
    say "nix slot up: generation $(current_gen), socket $SOCK, log $LOG"
    ;;
stop)
    pids=$(slot_pids)
    [ -n "$pids" ] || { say "nix slot not running"; exit 0; }
    # SIGTERM by recorded pid after the environ check above — never by name.
    kill $pids
    for _ in $(seq 1 20); do [ -z "$(slot_pids)" ] && break; sleep 0.25; done
    [ -z "$(slot_pids)" ] && say "nix slot stopped" || die "still running: $(slot_pids)"
    ;;
status)
    gen=$(current_gen)
    if [ -z "$gen" ]; then say "no set built yet (nix-set.sh build)"; exit 0; fi
    say "generation $gen: $(readlink -f "$PROFILE")"
    say "stamp: $(tr -d '\n' < "$PROFILE/share/cmux/build-info.json" 2>/dev/null)"
    pids=$(slot_pids)
    if [ -n "$pids" ]; then
        for pid in $pids; do
            say "running: pid $pid  $(readlink "/proc/$pid/exe")"
        done
    else
        say "not running"
    fi
    ;;
env)
    printf 'export CMUX_SOCKET_PATH=%q\n' "$SOCK"
    printf 'export PATH=%q:"$PATH"\n' "$PROFILE/bin"
    ;;
prune)
    keep="${1:-5}"
    nix-env --profile "$PROFILE" --delete-generations "+$keep"
    say "== kept the newest $keep generations; free the store with: nix store gc"
    ;;
*)
    sed -n '2,15p' "$0"
    exit 2
    ;;
esac
