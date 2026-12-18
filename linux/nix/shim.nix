# libghostty-gtk — the Ghostty GTK embedding shim, built from the fork
# (hiasihaho/ghostty, branch linux-gtk-embed) with the toolchain and libs
# of this flake's nixpkgs instead of whatever the host distro ships.
#
# Same recipe as the host build (GHOSTTY-SHIM.md "Build"): `zig build
# lib-gtk`, ReleaseSafe, zig 0.15.x — here zig_0_15 from nixpkgs, so a
# distro moving its zig (Fedora 45: 0.16) cannot break it. The zig package
# cache comes from the fork's own build.zig.zon.nix (offline build).
#
# NOT `--system <deps>` like Ghostty's own nix/package.nix: that flag also
# turns on every system-library integration, so freetype & co. link from
# nixpkgs — and for the SHARED shim lld then fails on an .so path recorded
# inside the static libdcimgui.a ("archive member … libfreetype.so is
# neither ET_REL nor LLVM bitcode"; found 2026-12-18). Instead the
# prefetched packages are laid out as zig's global package cache (p/), so
# the build is offline AND bundles its C libraries exactly like the host
# build the daily runs.
#
# A second `zig build install` of the full app supplies share/ghostty
# (shell integration, themes) and share/terminfo from the SAME source;
# lib-gtk installs only lib/ + include/. Its binary is discarded.
{
  lib,
  stdenv,
  callPackage,
  pkgs,
  zig_0_15,
  pkg-config,
  git,
  ncurses,
  pandoc,
  gettext,
  libxml2,
  blueprint-compiler,
  gobject-introspection,
  wayland-scanner,
  wayland-protocols,
  removeReferencesTo,
  patchelf,
  libglvnd,
  src,
  rev ? "unknown",
}:
let
  deps = callPackage "${src}/build.zig.zon.nix" { name = "ghostty-shim-zig-cache"; };
  flags = [
    "-Dapp-runtime=gtk"
    "-Doptimize=ReleaseSafe"
    "-Dversion-string=1.3.0-dev"
    "-Dcpu=baseline"
  ];
in
stdenv.mkDerivation {
  pname = "libghostty-gtk";
  version = "1.3.0-dev-${builtins.substring 0 9 rev}";
  inherit src;

  nativeBuildInputs = [
    zig_0_15
    pkg-config
    git
    ncurses
    pandoc
    gettext
    libxml2
    blueprint-compiler
    gobject-introspection
    wayland-scanner
    wayland-protocols
    removeReferencesTo
    patchelf
  ];
  buildInputs = import "${src}/nix/build-support/build-inputs.nix" {
    inherit pkgs lib stdenv;
  };

  dontSetZigDefaultFlags = true;
  dontConfigure = true;
  # ReleaseSafe keeps the safety checks; stripping would drop the panic
  # stack traces that made the 2026-12-18 Kitty race diagnosable.
  dontStrip = true;

  buildPhase = ''
    runHook preBuild
    export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-global-cache"
    mkdir -p "$ZIG_GLOBAL_CACHE_DIR"
    # A real copy (-L: build.zig.zon.nix is a linkFarm of per-package store
    # links), not a symlink: uucode runs its table generator via a
    # path relative to its package dir (./../../../source/.zig-cache/…),
    # which resolves to nowhere once p/ is a link into /nix/store.
    cp -rL --no-preserve=mode ${deps} "$ZIG_GLOBAL_CACHE_DIR/p"
    zig build lib-gtk ${lib.escapeShellArgs flags} --prefix "$out"
    zig build install ${lib.escapeShellArgs flags} --prefix "$TMPDIR/full"
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/share"
    cp -r "$TMPDIR/full/share/ghostty" "$out/share/"
    cp -r "$TMPDIR/full/share/terminfo" "$out/share/"
    test -f "$out/lib/libghostty-gtk.so"
    test -f "$out/include/ghostty_gtk_embed.h"
    # The kept debug info names zig's own sources (lib/zig/libunwind/…),
    # which made the whole 381 MB compiler a RUNTIME dependency. Blank the
    # hashes; Ghostty's own source lines in a panic stay readable.
    remove-references-to -t ${zig_0_15} "$out/lib/libghostty-gtk.so"
    runHook postInstall
  '';

  # Ghostty's glad loader dlopen()s libGL.so.1 / libOpenGL.so.0 /
  # libEGL.so.1 BY NAME, and the shim has no DT_NEEDED on any of them, so
  # in a Nix process that only resolves if something else happened to load
  # libglvnd first. On Fedora /etc/ld.so.cache always finds it; here it
  # failed nondeterministically: eight GLInitFailed surfaces after a
  # browser+terminal session restore (2026-12-18, browser-profile-smoke).
  # dlopen searches the CALLING object's RUNPATH, so libglvnd goes into the
  # shim's — after fixupPhase, whose shrink-rpath would drop a directory
  # no DT_NEEDED entry uses.
  postFixup = ''
    patchelf --add-rpath ${libglvnd}/lib "$out/lib/libghostty-gtk.so"
  '';

  meta.description = "Ghostty GTK embedding shim for cmux-adw";
}
