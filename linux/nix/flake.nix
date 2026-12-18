{
  # cmux-adw (the Linux port) as ONE pinned set: Ghostty shim + cmux-adw +
  # cmux CLI, built against this flake's nixpkgs instead of the host
  # distro. Spike, 2026-12-18 — see docs/linux-port/NIX-SPIKE.md.
  #
  #   nix build ./linux/nix#shim        # libghostty-gtk.so + header + resources
  #   nix build ./linux/nix#cmux        # the set (default)
  description = "cmux-adw Linux port as a pinned Nix set";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # The shim source: the fork's linux-gtk-embed at the commit the parent
    # repo's ghostty submodule points to. Bump the two together.
    ghostty-src = {
      url = "github:hiasihaho/ghostty/2bb232f7920749fd09ab47d8fdecfcac8565a5af";
      flake = false;
    };
  };

  outputs =
    { self, nixpkgs, ghostty-src }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      lib = pkgs.lib;
      shim = pkgs.callPackage ./shim.nix {
        src = ghostty-src;
        rev = ghostty-src.rev or "unknown";
      };
      # Only what the Linux build reads: linux/, the shared CLI sources it
      # symlinks (CLI/, a few top-level Sources/ files) and the four local
      # Swift packages. ~5 MB of a ~96 MB repo; editing anything else
      # (web/, macOS app) does not rebuild the set.
      root = ../..;
      src = lib.fileset.toSource {
        inherit root;
        fileset = lib.fileset.unions [
          (root + "/linux/Package.swift")
          (root + "/linux/Package.resolved")
          (root + "/linux/Sources")
          (root + "/CLI")
          (root + "/Sources/AgentHibernation/AgentHibernationLifecycleState.swift")
          (root + "/Sources/JSONCObjectEditor+Remove.swift")
          (root + "/Sources/JSONCObjectEditor+Set.swift")
          (root + "/Sources/JSONCParser.swift")
          (root + "/Sources/RemoteInteractiveShellBootstrapBuilder.swift")
          (root + "/Sources/RemoteRelayZshBootstrap.swift")
          (root + "/Sources/SentryEventScrubber.swift")
          (root + "/Packages/macOS/CmuxFoundation")
          (root + "/Packages/macOS/CmuxSettings")
          (root + "/Packages/macOS/CMUXAgentLaunch")
          (root + "/Packages/macOS/CmuxControlSocket")
        ];
      };
      icuFix = pkgs.callPackage ./icu-fix.nix {
        inherit (pkgs.swiftPackages) swift-corelibs-foundation swift-foundation;
      };
      cmux = pkgs.callPackage ./cmux.nix {
        inherit shim icuFix src;
        inherit (pkgs.swiftPackages) swiftc;
        gitRev = self.rev or self.dirtyRev or "unknown";
        ghosttyRev = ghostty-src.rev or "unknown";
        nixpkgsRev = nixpkgs.rev or "unknown";
        # Bump when linux/Package.resolved changes (build once with
        # lib.fakeHash; the mismatch error prints the new value).
        depsHash = "sha256-IBeV6DFSS7Kl/aEFZ23Ed7pP1A+vFhjDfFn411NCIjQ=";
      };
    in
    {
      packages.${system} = {
        inherit shim icuFix cmux;
        default = cmux;
      };
    };
}
