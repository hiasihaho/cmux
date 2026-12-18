# cmux-adw + the cmux CLI, built with this flake's Swift against its GTK
# stack and the shim from ./shim.nix. Spike, 2026-12-18.
#
# Layout of the result (a "set"):
#   libexec/cmux/{cmux-adw,cmux}   the real ELF binaries (Debug, like the daily)
#   bin/{cmux-adw,cmux}            wrappers: GTK/GIO env, GL from Nix mesa,
#                                  GHOSTTY_RESOURCES_DIR, set's bin on PATH
#   debug -> bin                   so CMUX_TEST_BUILD_DIR=<set> drives suites
#   share/cmux/build-info.json     the stamp `cmux rpc system.build` reports
#
# The wrapper execs libexec/cmux/cmux-adw, so the process is still named
# `cmux-adw` — start.sh, scratch.sh and every suite find instances with
# `pgrep -x cmux-adw`. wrapGAppsHook4's own wrapping would rename the
# binary to .cmux-adw-wrapped and break that, hence dontWrapGApps and a
# hand-made wrapper that reuses its computed arguments.
{
  lib,
  stdenv,
  swift,
  swiftc,
  swiftpm,
  removeReferencesTo,
  fetchSwiftPMDeps,
  pkg-config,
  makeShellWrapper,
  wrapGAppsHook4,
  writeText,
  gtk4,
  libadwaita,
  vte-gtk4,
  webkitgtk_6_0,
  glib,
  glib-networking,
  gsettings-desktop-schemas,
  adwaita-icon-theme,
  librsvg,
  dconf,
  mesa,
  patchelf,
  shim,
  icuFix,
  src,
  gitRev ? "unknown",
  ghosttyRev ? "unknown",
  nixpkgsRev ? "unknown",
  depsHash ? lib.fakeHash,
}:
let
  pcModules = "gtk4 libadwaita-1 vte-2.91-gtk4 webkitgtk-6.0 gio-2.0 gobject-2.0 glib-2.0";
  buildInfo = writeText "build-info.json" (
    builtins.toJSON {
      build = "${builtins.substring 0 11 gitRev}-nix";
      git_sha = gitRev;
      ghostty_sha = ghosttyRev;
      nixpkgs_rev = nixpkgsRev;
      flavor = "nix";
    }
  );
in
stdenv.mkDerivation (finalAttrs: {
  pname = "cmux-adw";
  version = "0-nix-${builtins.substring 0 9 gitRev}";
  inherit src;
  sourceRoot = "source/linux";

  __structuredAttrs = true;
  strictDeps = true;

  nativeBuildInputs = [
    swift
    swiftpm
    pkg-config
    makeShellWrapper
    wrapGAppsHook4
    patchelf
    removeReferencesTo
  ];
  buildInputs = [
    gtk4
    libadwaita
    vte-gtk4
    webkitgtk_6_0
    glib
    glib-networking
    gsettings-desktop-schemas
    adwaita-icon-theme
    librsvg
    dconf
    shim
  ];

  swiftpmDeps = fetchSwiftPMDeps {
    inherit (finalAttrs) src sourceRoot;
    name = "cmux-adw-swiftpm-deps";
    hash = depsHash;
  };
  # Debug, like the daily: the port has only ever been run as a Debug
  # build, and the suites expect <build>/debug/.
  swiftpmBuildConfig = "debug";

  # The local packages (../Packages/macOS/*, ../CLI, ../Sources) sit
  # outside sourceRoot, which is the only part unpackPhase makes writable.
  postUnpack = ''
    chmod -R u+w source
  '';

  preBuild = ''
    export CMUX_GHOSTTY=1
    export CMUX_GHOSTTY_OUT=${shim}
    # adwaita-swift's C shim targets carry no pkg-config metadata, so on
    # Nix neither their headers nor link libraries are found on their own
    # (the NixOS mobile spike's dev shell needed the same two knobs).
    # Include dirs go in as -Xcc flags, NOT CPATH: under this Swift (6.4.2)
    # the C-module importer ignored an exported CPATH ('adwaita.h' file
    # not found), while explicit flags reach every clang invocation.
    for f in $(pkg-config --cflags-only-I ${pcModules}); do
      swiftpmFlags+=(-Xcc "$f")
    done
    for f in $(pkg-config --libs ${pcModules}); do
      case "$f" in -l*|-L*) swiftpmFlags+=(-Xlinker "$f") ;; esac
    done
  '';

  installPhase = ''
    runHook preInstall
    bin="$(swiftpmBinPath)"
    install -Dm755 "$bin/cmux-adw" "$out/libexec/cmux/cmux-adw"
    install -Dm755 "$bin/cmux" "$out/libexec/cmux/cmux"
    install -Dm644 ${buildInfo} "$out/share/cmux/build-info.json"
    # BuildInfo.swift looks beside the RESOLVED executable (libexec/cmux)
    # and at <bindir>/../share/cmux; the Flatpak layout assumes bin/.
    ln -s ../../share/cmux/build-info.json "$out/libexec/cmux/build-info.json"
    ln -s bin "$out/debug"
    runHook postInstall
  '';

  dontWrapGApps = true;
  # Two things are deliberately NOT done with LD_LIBRARY_PATH, because every
  # shell in every pane inherits the app's environment and host (Fedora)
  # programs started there would load Nix libraries against the host glibc:
  #  - the ICU fix goes FIRST into the binaries' RUNPATH (icu-fix.nix);
  #  - GL needs no library path at all: Mesa's EGL vendor file and Vulkan
  #    ICDs carry absolute library paths, and libglvnd is found through
  #    GTK/libepoxy's own RUNPATH. Only the two vendor variables remain.
  # GHOSTTY_RESOURCES_DIR is --set, not --set-default: an inherited value
  # (a shell or session that exports one) would otherwise silently point
  # the set at another build's shell integration — seen in the first probe.
  # A Nix-built GTK on a non-NixOS host otherwise finds no EGL vendor and
  # no Vulkan driver (the nixGL problem, solved inline and readable here).
  postFixup = ''
    for b in cmux-adw cmux; do
      # A Debug Swift binary records its compile flags (plugin paths into
      # swift/swiftc), which dragged the compiler, LLVM, LLDB and clang —
      # ~10 GiB — into the runtime closure. The runtime is stdlib-*.
      remove-references-to -t ${swift} -t ${swiftc} "$out/libexec/cmux/$b"
      patchelf --set-rpath "${icuFix}/lib:$(patchelf --print-rpath "$out/libexec/cmux/$b")" \
        "$out/libexec/cmux/$b"
    done
    glArgs=(
      --set __EGL_VENDOR_LIBRARY_FILENAMES ${mesa}/share/glvnd/egl_vendor.d/50_mesa.json
      --set VK_DRIVER_FILES "$(ls -1 ${mesa}/share/vulkan/icd.d/*.json | paste -sd:)"
    )
    appArgs=(
      "''${gappsWrapperArgs[@]}" "''${glArgs[@]}"
      --set GHOSTTY_RESOURCES_DIR ${shim}/share/ghostty
      --prefix PATH : "$out/bin"
    )
    # Everything above is for the APP. Record the names it touches (derived
    # from the arguments themselves, so the list cannot go stale) and let
    # record-host-env.sh — run first, before any change — save their host
    # values: cmux-adw then hands pane shells, Dock controls and xdg-open
    # the host environment (PaneEnvironment.swift, ghostty
    # os/wrapper_env.zig; NIX-SPIKE.md trap 6). PATH stays: panes should
    # find the set's cmux CLI.
    wrapped=()
    for ((i = 0; i < ''${#appArgs[@]}; i++)); do
      case "''${appArgs[i]}" in
        --set|--set-default|--prefix|--suffix|--unset|--prefix-each|--suffix-each|--prefix-contents|--suffix-contents)
          n="''${appArgs[i+1]}"
          if [ "$n" != PATH ] && [[ " ''${wrapped[*]} " != *" $n "* ]]; then
            wrapped+=("$n")
          fi
          ;;
      esac
    done
    echo "wrapper records host values for: ''${wrapped[*]}"
    makeShellWrapper "$out/libexec/cmux/cmux-adw" "$out/bin/cmux-adw" \
      --run "CMUX_WRAPPED_NAMES=\"''${wrapped[*]}\"; source ${./record-host-env.sh}" \
      "''${appArgs[@]}"
    makeShellWrapper "$out/libexec/cmux/cmux" "$out/bin/cmux"
  '';

  passthru = { inherit shim icuFix; };

  meta = {
    description = "cmux Linux port (GTK4/libadwaita) with the Ghostty shim, as one Nix set";
    mainProgram = "cmux-adw";
    platforms = [ "x86_64-linux" ];
  };
})
