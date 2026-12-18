# Sourced by the set's bin/cmux-adw wrapper BEFORE it changes anything.
#
# Records what the wrapper is about to change, so cmux-adw can hand the
# user's processes (pane shells, Dock controls, xdg-open) the HOST values:
#   CMUX_WRAPPER_ENV       ':'-separated names the wrapper changes
#   CMUX_HOST_ENV_<NAME>   a name's value now; absent when it is unset
# (PaneEnvironment.swift / ghostty src/os/wrapper_env.zig apply it.)
#
# CMUX_WRAPPED_NAMES is set by the wrapper itself: the names cmux.nix
# derived from the wrapper's own --set/--prefix/… arguments at build time,
# minus PATH (panes SHOULD find the set's cmux CLI).
#
# A name already recorded by an outer wrapper keeps the outer record — that
# one holds the true host value.
for __cmux_n in $CMUX_WRAPPED_NAMES; do
    case ":${CMUX_WRAPPER_ENV-}:" in
        *":$__cmux_n:"*) continue ;;
    esac
    if declare -p "$__cmux_n" >/dev/null 2>&1; then
        export "CMUX_HOST_ENV_$__cmux_n=${!__cmux_n}"
    fi
    CMUX_WRAPPER_ENV="${CMUX_WRAPPER_ENV:+$CMUX_WRAPPER_ENV:}$__cmux_n"
done
export CMUX_WRAPPER_ENV
unset __cmux_n CMUX_WRAPPED_NAMES
