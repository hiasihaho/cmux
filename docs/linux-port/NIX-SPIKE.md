# Nix spike: cmux-adw as a pinned Nix set (2026-12-18)

Branch `nix-spike` (worktree `~/cmux-nix`). Asked for by hias after the
Fedora 45 upgrade broke the build three separate ways in one week (GLib
flag enums, Swift ABI for the CLI, zig 0.16 replacing 0.15) and after the
day's shim work showed how much hand-made machinery the binary sets need
(dev slots, `swap-shim.sh`, `promote.sh`, the Flatpak build).

## Question and success criteria

Does a Nix-built set make the port independent of the host distro and
make switching/rolling back binaries simpler — without losing what the
current workflow gets right? Agreed criteria before switching anything:

1. Ghostty and WebKit run smoothly from the Nix build on the real Fedora
   desktop (AMD Strix Halo GPU), not only headless.
2. The suites pass against the Nix set.
3. Switch and rollback by Nix profile generations can replace the binary
   half of `swap-shim.sh` + `promote.sh`.

Out of scope from the start: Flatpak via Nix (Flatpak has its own SDK
runtime and stays its own path), moving the host to NixOS, and the
instance-isolation/host-survival rules (`start.sh`, `scratch.sh`, app ids,
sockets, session save on restart) — those are runtime concerns Nix does
not touch.

## What was built

`linux/nix/flake.nix` (inputs: nixos-unstable; the shim source
`github:hiasihaho/ghostty/<rev>` pinned to the commit the parent's
submodule points to):

- `#shim` (`shim.nix`) — `zig build lib-gtk`, ReleaseSafe, zig_0_15 from
  nixpkgs, offline from the fork's `build.zig.zon.nix`, plus
  `share/ghostty` + `share/terminfo` from a full `zig build install` of the
  same source.
- `#cmux` (`cmux.nix`, the default) — `cmux-adw` + `cmux` (Debug, like the
  daily) via nixpkgs' `fetchSwiftPMDeps` + `swiftpmHook`, linked against
  `#shim`. Only ~5 MB of the repo is its source (a `lib.fileset`): linux/,
  CLI/, the seven top-level Sources/ files CmuxCLI symlinks, and the four
  local packages under Packages/macOS.

The set's layout: `libexec/cmux/{cmux-adw,cmux}` (real ELFs),
`bin/{cmux-adw,cmux}` (wrappers), `debug -> bin` (so
`CMUX_TEST_BUILD_DIR=<set>` drives the suites), and
`share/cmux/build-info.json` (`flavor: nix`, git/ghostty/nixpkgs revs).

`linux/scripts/nix-set.sh` — the slot: `build` (a new profile generation),
`list`, `switch <N>`, `rollback`, `start`/`stop` (app id
`com.manaflow.cmux.nix`, socket `$XDG_RUNTIME_DIR/cmux-nix.sock`, session
in `~/.local/state/cmux/nix/`), `status`, `env`, `prune`.

## What it took (each a trap worth knowing)

1. **`--system` breaks the shared shim.** Ghostty's own `nix/package.nix`
   passes `--system <deps>`, which also turns on every system-library
   integration; for the SHARED `lib-gtk` lld then fails on an .so path
   recorded inside the static `libdcimgui.a` ("archive member …
   libfreetype.so is neither ET_REL nor LLVM bitcode"). Ghostty's package
   builds the app, so it never meets this. Fix: lay the prefetched
   packages out as zig's global package cache (`p/`) and build exactly
   like the host does — offline, C libraries bundled.
2. **`build.zig.zon.nix` is a linkFarm.** Copying it with `cp -r` keeps
   per-package symlinks into /nix/store, and `uucode` runs its table
   generator through a path relative to its package dir
   (`./../../../source/.zig-cache/…`) → `FileNotFound`. `cp -rL`.
   (I first blamed the top-level symlink, then the dynamic linker — the
   nixpkgs zig is patched to find the store's loader — before the
   linkFarm explained it.)
3. **CPATH is ignored by Swift 6.4.2's C-module importer** (`'adwaita.h'
   file not found` although CPATH was exported); explicit
   `-Xcc -I<dir>` flags from pkg-config work.
4. **The ICU soname collision is still there** (first seen in the NixOS
   mobile spike): Foundation reaches Apple's ICU (unsuffixed symbols) by
   an absolute NEEDED on its libicucore, which asks for `libicuuc.so.78`
   by soname — the soname of icu4c-78 that WebKit/VTE/GTK load → `symbol
   lookup error: … libicuio.so.78: undefined symbol: ucnv_close` at
   start. `icu-fix.nix` renames Apple's ICU to private sonames and patches
   the Foundation copies; the set's binaries get that dir FIRST in their
   RUNPATH (the mobile spike used LD_LIBRARY_PATH — see 6 for why not).
   The nixpkgs layout moved since then: Foundation now lives in
   `swiftPackages.swift-corelibs-foundation` + `swift-foundation`.
5. **GL on a non-NixOS host needs exactly two variables.** Mesa's EGL
   vendor file and Vulkan ICDs in nixpkgs carry absolute library paths,
   and libglvnd is found through GTK/libepoxy's RUNPATH, so
   `__EGL_VENDOR_LIBRARY_FILENAMES` + `VK_DRIVER_FILES` replace nixGL; no
   `LD_LIBRARY_PATH`.
6. **Everything the wrapper exports leaks into the panes.** Measured with
   a probe run in a pane of the Nix slot vs. a plain shell (same Xvfb):
   host `eglinfo` and `vulkaninfo` then run on the **Nix** Mesa (LLVM
   21.1.8 instead of Fedora's 23.1.5). It works today only because
   Fedora 45 and nixpkgs both have glibc 2.44 — nothing guarantees that.
   `GIO_EXTRA_MODULES`, `GDK_PIXBUF_MODULE_FILE` and the Nix
   `XDG_DATA_DIRS` prefix leak the same way (dconf and TLS still worked in
   host tools). The Fedora build has none of this. Remedy, not built:
   the wrapper records what it injected (e.g. `CMUX_WRAPPER_ENV` with the
   original values) and the app restores those for pane shells — the
   AppImage pattern. A probe false alarm on the way: host `gsettings`
   read `'default'` instead of `'prefer-dark'` — that was scratch.sh's
   hermetic `XDG_CONFIG_HOME`, not Nix.
7. **`--set-default GHOSTTY_RESOURCES_DIR` let an inherited value win**
   (the launching shell exported one) — now `--set`: a set uses its own
   shell integration.
8. **Debug binaries drag the compiler into the runtime closure.** The set
   is 55 MB and the shim 122 MB, but the closure was **10.2 GiB**: the
   Swift binaries record their compile flags (plugin paths into
   `swift`/`swiftc` → LLVM, LLDB, clang), the ReleaseSafe shim's debug
   info names zig's libunwind sources. `remove-references-to` on both.
9. **Not needed after all:** the GTK-enum source transform the mobile
   spike had to apply (`GTK_ORIENTATION_*` "not in scope"): nixpkgs GTK
   4.24.1 imports like Fedora's 4.24.2. And Swift 6.4.2 (newer than
   Fedora's 6.3.2) compiled the tree without a single error.

## Results against the criteria

Measured 2026-12-18 on the Fedora 45 host (AMD Strix Halo), nixos-unstable
`23bf3288d87f` (Swift 6.4.2, zig 0.15.2, GTK 4.24.1, libadwaita 1.10.0,
GLib 2.90.1, VTE 0.84.1, WebKitGTK 2.54.3, Mesa 26.3.2 — next to Fedora's
Swift 6.3.2, GTK 4.24.2, same GLib/VTE/WebKit).

**Build.** Cold: ~6 min (the shim twice — lib-gtk plus the resources
install — dominates); after a cmux-only change ~2 min (cmux-adw relinks,
the shim is reused). The set is 55 MB, the shim 122 MB, the runtime
closure 2.5 GiB (Mesa's LLVM 550 MB, Mesa, WebKit, the shim) — after
trap 8; 10.2 GiB before.

**1. Real desktop — works, smoothness for hias to judge.** On GNOME
Wayland GTK picks `GskVulkanRenderer` on `AMD Radeon 8060S (RADV)` from
the Nix Mesa; `eglinfo` in a slot pane reports `radeonsi, strix_halo` —
hardware, same as Fedora's Mesa. The Kitty churn ran 45 s / 20 823
iterations on the real GPU without a panic.

**2. The gate — one real blocker.** run-all against the set: 216 passed,
2 failed, 7 skipped in 9 min. Against today's Fedora build, same session:
all green once the harness trap below was removed.
- `browser-profile-smoke` fails 3 of 3 on the set, never on Fedora: after
  the restart that restores browser AND terminal panes, eight Ghostty
  surfaces fail `GLInitFailed`, and closing that workspace then SIGSEGVs
  in `gtk_widget_unparent` ← `gtk_paned_dispose` ← `gtk_window_root_set_
  focus` ← `SurfaceRegistry.ghosttyGrabFocus` (`TerminalStackWidget.sync`).
  Ruled out: a missing GBM backend path (set for the app only — same 8
  failures), GTK's Vulkan renderer (`GSK_RENDERER=ngl` — same). Not
  ruled out: Xvfb-only (the restore flow was not replayed on the real
  desktop). Two bugs in one: why GL init fails there under the Nix Mesa,
  and that cmux-adw crashes on a workspace whose Ghostty surfaces failed —
  the second would hit the Fedora build too if a surface ever failed.
- Everything else matched or beat Fedora: webdriver 9/9 (incl. the live
  github.com leg), session-persistence 28/28, ghostty-kitty-graphics-race
  3/3, ghostty-eager-spawn-latch 2/2.
- **Harness trap found on the way (not Nix):** the suites inherit
  `GHOSTTY_RESOURCES_DIR` from the shell that runs them. Run from a
  standalone Ghostty terminal it points at THAT Ghostty's resources
  (`~/.local/share/ghostty`, July), the app's self-locate is skipped, and
  `session-persistence-smoke` fails "both split panes replay after a late
  first open" 2 of 2 on the Fedora build — 28/28 with the variable unset.
  `lib.sh` should scrub `GHOSTTY_*` like `~/.local/bin/cmux-f45` already
  does. (The daily is not affected: start.sh sets the variable itself.)

**3. Generations — yes.** `nix-set.sh build` twice gave generations 1
and 2; `list`, `rollback`, `switch 2` and `status` behave; a slot running
generation 2 kept its store path (`/proc/<pid>/exe` unchanged) through a
rollback and back — the property `swap-shim.sh`'s rename dance exists to
provide, here by construction.

## Recommendation

**Update, same evening:** blocker 1 is fixed on both sides — cmux-adw
releases window focus before dropping a closed workspace's tree (the
crash), and the shim carries libglvnd in its RUNPATH (the GL failures:
glad dlopen()s libGL.so.1 by name, which a Nix process resolved only by
luck). browser-profile-smoke on the set: 14/0, GLInitFailed 0. Blocker 2
(env leakage into panes) is what remains. hias's direction after the
spike: go fully Nix.

**Update 2: blocker 2 is fixed too** — the wrapper records what it
changes (`linux/nix/record-host-env.sh`), and cmux-adw (VTE panes, Dock,
respawn) plus the Ghostty shim (terminals, xdg-open) hand the user's
processes the host values; suite `wrapper-env-hygiene-smoke`. A pane of
the set now runs host `eglinfo`/`vulkaninfo` on Fedora's Mesa again.
Nothing measured blocks the daily any more; the switch itself (the
daily's app id/socket/session on the Nix profile, the desktop starter,
promote = `nix-set.sh build` + restart) is hias's call.

**Update 3: the switch is prepared** (`start.sh use nix`, flavor-aware
`promote.sh`, desktop starter on `start.sh launch`), rehearsed on a private
D-Bus with a copy of the real session — 16 workspaces restored from the
Nix profile. The switch itself:

    linux/scripts/start.sh use nix              # the daily line's flavor
    linux/scripts/install-desktop-entry.sh      # starter → start.sh launch
    linux/scripts/promote.sh                    # from OUTSIDE the daily:
                                                # new generation, save, restart
    # back: start.sh use fedora && promote.sh --no-build
    #   or: nix-set.sh rollback && promote.sh --no-build

**Original recommendation (both blockers since fixed): do not move the
daily to the Nix set yet; keep the flake.** It already
proves the main point — the port builds and runs on a toolchain the
distro does not control (a newer Swift and GTK than Fedora's, zero source
changes) — and the generation model is simpler than swap-shim + promote.
Two things block daily use, both fixable:

1. The restore-path crash (gate, 3/3). Fix the cmux side regardless (do
   not grab focus into a surface that failed to initialize), then find
   why GL init fails there under the Nix Mesa.
2. Environment leakage into panes (trap 6): the wrapper should record what
   it injected and cmux-adw should hand pane shells the host values — the
   AppImage pattern. Until then host GL programs started from a pane run
   on the Nix Mesa, and Mesa paths in that env have already crashed one
   host program (Xvfb, while probing GBM).

Cheap and useful meanwhile: run the gate against the Nix set before a
distro upgrade — a second, independent toolchain catches "the new Fedora
broke the build" before the host does. Not worth doing: Flatpak via Nix,
or a NixOS host.

## Not done

Release vs Debug (the set is Debug for parity), GNOME 49/50 flavours as
second nixpkgs inputs, CI, a desktop starter for the slot (`nix-set.sh
start` is enough for the spike), and replaying the restore crash on the
real desktop.
