{
  description = "Overlay for nixpkgs";
  outputs =
    {
      self,
      nixpkgs,
      nix-gleam,
      rust-overlay,
      ...
    }:
    let
      forAllSystems = nixpkgs.lib.genAttrs nixpkgs.lib.systems.flakeExposed;

      drs150-bridge-src = fetchTree {
        type = "github";
        owner = "RisGar";
        repo = "drs150-bridge";
        rev = "3db7825736ec92878438c2c103c93f8ac8624658";
        narHash = "sha256-dR0aLMSANhqNWAgLybEcMKRf5ZNa4NVpm9hBx5p9hFA=";
      };

      patchedNixpkgs = nixpkgs.lib.filter (p: nixpkgs.lib.hasSuffix ".patch" (baseNameOf p)) (
        nixpkgs.lib.filesystem.listFilesRecursive ./patches
      );
    in
    {
      nixosModules = rec {
        anilist-mal-sync = ./modules/anilist-mal-sync.nix;
        margin = ./modules/margin.nix;

        default = {
          imports = [
            anilist-mal-sync
            margin
          ];
        };
      };

      homeManagerModules = rec {
        jellyfin-mpv-shim = ./modules/jellyfin-mpv-shim.nix;
        drs150-bridge = import "${drs150-bridge-src}/nix/module.nix";

        default = {
          imports = [
            jellyfin-mpv-shim
            drs150-bridge
          ];
        };
      };

      overlays.default = nixpkgs.lib.composeManyExtensions [
        # TODO: can i not move this overlay to the file of the canon bridge?
        rust-overlay.overlays.default
        (final: prev: {
          jellyfin-mpv-shim = prev.callPackage ./pkgs/jellyfin-mpv-shim { };
          lightning-matrix-client = prev.callPackage ./pkgs/lightning-matrix-client { };
          dragterm = prev.callPackage ./pkgs/dragterm.nix { };
          nvim = prev.callPackage ./pkgs/nvim-config.nix { };
          nixln-edit = prev.callPackage ./pkgs/nixln-edit.nix { };
          print-cli-rs = prev.callPackage ./pkgs/print-cli-rs.nix { };
          nerdfont-cheatsheet = prev.callPackage ./pkgs/nerdfont-cheatsheet.nix { inherit nix-gleam; };
          vorssaint = prev.callPackage ./pkgs/vorssaint.nix { };
          reasonix = prev.callPackage ./pkgs/reasonix.nix { };
          deepseek-harness = prev.callPackage ./pkgs/deepseek-harness { };
          drs150-bridge = prev.callPackage ./pkgs/drs150-bridge.nix { src = drs150-bridge-src; };
          margin = prev.callPackage ./pkgs/margin.nix { };
          anilist-mal-sync = prev.callPackage ./pkgs/anilist-mal-sync.nix { };
          airband = prev.callPackage ./pkgs/airband.nix { };

          vimPlugins = prev.vimPlugins // {
            sense-nvim = prev.callPackage ./pkgs/sense-nvim.nix { };
          };

          # TODO:
          drucktool-utils = prev.callPackage ./pkgs/drucktool-utils.nix { };
          create-thesis = prev.lib.addMetaAttrs { mainProgram = "create-thesis"; } final.drucktool-utils;
          autonup = prev.lib.addMetaAttrs { mainProgram = "autonup"; } final.drucktool-utils;

          signal-desktop = prev.signal-desktop.override {
            withAppleEmojis = true;
          };
        })
      ];

      packages = forAllSystems (
        system:
        let
          pkgs = import nixpkgs {
            inherit system;
            overlays = [ self.overlays.default ];
            config.allowUnfree = true;
            config.allowBroken = true;
          };
          pkgs' = self.overlays.default pkgs pkgs;
        in
        pkgs.lib.filterAttrs (
          name: pkg: pkgs.lib.isDerivation pkg && pkgs.lib.meta.availableOn pkgs.stdenv.hostPlatform pkg
        ) pkgs'
      );

      nixpkgs-patched = forAllSystems (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        pkgs.runCommand "nixpkgs-patched"
          {
            nativeBuildInputs = [ pkgs.git ];
          }
          ''
            cp -R ${nixpkgs} $out
            chmod -R u+w $out
            cd $out
            ${nixpkgs.lib.concatMapStringsSep "\n"
              (patch: "git apply --whitespace=nowarn ${nixpkgs.lib.escapeShellArg "${patch}"}")
              nixpkgs.lib.filter
              (p: nixpkgs.lib.hasSuffix ".patch" (baseNameOf p))
              (nixpkgs.lib.filesystem.listFilesRecursive ./patches)
            }
          ''
      );
    };
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    nix-gleam.url = "github:arnarg/nix-gleam/main";
    nix-gleam.inputs.nixpkgs.follows = "nixpkgs";
    rust-overlay.url = "github:oxalica/rust-overlay";
    rust-overlay.inputs.nixpkgs.follows = "nixpkgs";
  };
}
