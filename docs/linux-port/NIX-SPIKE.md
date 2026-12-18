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

RESULTS_PLACEHOLDER
