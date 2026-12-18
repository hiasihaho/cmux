import CVte
import Foundation

/// The environment the USER's processes start from — pane shells, Dock
/// controls, respawned commands.
///
/// A launcher that wraps cmux-adw (the Nix set's `bin/cmux-adw`, nixGL, an
/// AppImage) sets variables the APP needs — Mesa vendor files, GIO
/// modules, XDG_DATA_DIRS — that host programs started from a pane must
/// not see: they ran on the wrapper's Mesa (NIX-SPIKE.md trap 6), and Nix
/// Mesa paths in an environment crashed a host Xvfb. Convention:
///
///     CMUX_WRAPPER_ENV       ':'-separated names the launcher changed
///     CMUX_HOST_ENV_<NAME>   a name's value before the launcher; absent
///                            when the name was unset
///
/// Each listed name is restored or removed, and the bookkeeping never
/// reaches a pane. The app's own environment is left alone: WebKit's GPU
/// and network processes need the wrapper's values. The Ghostty shim
/// applies the same rule to its terminals and to xdg-open
/// (ghostty fork, `src/os/wrapper_env.zig`) — keep the two in step.
enum PaneEnvironment {
    static let wrapperListKey = "CMUX_WRAPPER_ENV"
    static let hostPrefix = "CMUX_HOST_ENV_"

    /// `environment` with a launcher wrapper's changes undone.
    static func restoringHost(_ environment: [String: String]) -> [String: String] {
        var env = environment
        if let list = env[wrapperListKey] {
            for name in list.split(separator: ":").map(String.init) where !name.isEmpty {
                if let host = env[hostPrefix + name] {
                    env[name] = host
                } else {
                    env.removeValue(forKey: name)
                }
            }
        }
        env.removeValue(forKey: wrapperListKey)
        return env.filter { !$0.key.hasPrefix(hostPrefix) }
    }

    /// The process environment as a pane shell should see it.
    static var forPanes: [String: String] {
        restoringHost(ProcessInfo.processInfo.environment)
    }

    /// VTE MERGES envv into the parent environment, so a removal only
    /// sticks with VTE_SPAWN_NO_PARENT_ENVV (vtepty.h, 1 << 25). Every
    /// caller passes a complete environment, so nothing else is lost.
    static let vteSpawnFlags = GSpawnFlags(rawValue: 1 << 25)
}
