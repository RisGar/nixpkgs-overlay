{
  description = "Overlay for nixpkgs";
  outputs =
    {
      self,
      nixpkgs,
      rust-overlay,
      tangled,
      tranquil,
      yumak,
      drs150-bridge,
      llm-agents,
      nerdfont-cheatsheet,
      nixln-edit,
      nvim-config,
      print-cli-rs,
      sense-nvim,
      ...
    }:
    let
      forAllSystems = nixpkgs.lib.genAttrs nixpkgs.lib.systems.flakeExposed;
    in
    {
      nixosModules = rec {
        anilist-mal-sync = ./modules/anilist-mal-sync.nix;

        default = {
          imports = [
            anilist-mal-sync
            tranquil.nixosModules.default
            yumak.nixosModules.knot-static
            tangled.nixosModules.spindle
          ];
        };
      };

      # not rec: the input and the module share the name
      homeManagerModules = {
        jellyfin-mpv-shim = ./modules/jellyfin-mpv-shim.nix;
        drs150-bridge = drs150-bridge.homeModules.drs150-bridge;

        default = {
          imports = [
            ./modules/jellyfin-mpv-shim.nix
            drs150-bridge.homeModules.drs150-bridge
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
          nvim = nvim-config.packages.${prev.stdenv.hostPlatform.system}.nvim or null;
          nixln-edit = nixln-edit.packages.${prev.stdenv.hostPlatform.system}.nixln-edit or null;
          print-cli-rs = print-cli-rs.packages.${prev.stdenv.hostPlatform.system}.print-cli-rs or null;
          nerdfont-cheatsheet =
            nerdfont-cheatsheet.packages.${prev.stdenv.hostPlatform.system}.nerdfonts-cheatsheet or null;
          vorssaint = prev.callPackage ./pkgs/vorssaint.nix { };
          reasonix = llm-agents.packages.${prev.stdenv.hostPlatform.system}.reasonix or null;
          deepseek-harness = prev.callPackage ./pkgs/deepseek-harness { };
          drs150-bridge = drs150-bridge.packages.${prev.stdenv.hostPlatform.system}.default or null;
          anilist-mal-sync = prev.callPackage ./pkgs/anilist-mal-sync.nix { };
          airband = prev.callPackage ./pkgs/airband.nix { };

          spindle = tangled.packages.${prev.stdenv.hostPlatform.system}.spindle;
          spindle-nixos-image = tangled.packages.${prev.stdenv.hostPlatform.system}.spindle-nixos-image;

          # TODO: remove when https://tangled.org/ptr.pet/yumak/pulls/3/ is merged
          knot-static = yumak.packages.${prev.stdenv.hostPlatform.system}.knot-static.overrideAttrs (old: {
            buildInputs = (
              (old.buildInputs or [ ])
              ++ [
                prev.aws-lc
                prev.zstd
              ]
            );
          });
          knot-static-firehose =
            yumak.packages.${prev.stdenv.hostPlatform.system}.knot-static-firehose or null;

          vimPlugins = prev.vimPlugins // {
            sense-nvim = sense-nvim.packages.${prev.stdenv.hostPlatform.system}.nvim-plugin or null;
          };

          # TODO:
          # drucktool-utils = prev.callPackage ./pkgs/drucktool-utils.nix { };
          # create-thesis = prev.lib.addMetaAttrs { mainProgram = "create-thesis"; } final.drucktool-utils;
          # autonup = prev.lib.addMetaAttrs { mainProgram = "autonup"; } final.drucktool-utils;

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
              (
                nixpkgs.lib.filter (p: nixpkgs.lib.hasSuffix ".patch" (baseNameOf p)) (
                  nixpkgs.lib.filesystem.listFilesRecursive ./patches
                )
              )
            }
          ''
      );
    };
  inputs = {
    nixpkgs = {
      url = "https://channels.nixos.org/nixos-unstable/nixexprs.tar.zst";
    };
    nix-gleam = {
      url = "github:arnarg/nix-gleam/main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    tangled = {
      url = "git+https://tangled.org/did:plc:j5hmlfdrwkvtxm7cjmu7j2is?ref=master"; # TODO: pin to 1.20.3 when it releases
      inputs.nixpkgs.follows = "nixpkgs";
    };
    tranquil = {
      url = "git+https://tangled.org/tranquil.farm/tranquil-pds?ref=v0.10.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    yumak = {
      url = "git+https://tangled.org/did:plc:amxsvho4opuwe53msnkbwa5j?ref=main";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.fenix.inputs.nixpkgs.follows = "nixpkgs";
    };
    sense-nvim = {
      url = "git+https://tangled.org/did:plc:4oh6b6mcjznprhdijxwxpxk7?ref=main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    drs150-bridge = {
      url = "git+https://tangled.org/did:plc:wtgbpedg3wgp7xrg6cuyxkss?ref=main";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.rust-overlay.follows = "rust-overlay";
    };
    llm-agents = {
      url = "github:numtide/llm-agents.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nerdfont-cheatsheet = {
      url = "github:RisGar/nerdfont_cheatsheet";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.nix-gleam.follows = "nix-gleam";
    };
    nixln-edit = {
      url = "github:nlintn/nixln-edit";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nvim-config = {
      url = "github:RisGar/nvim-config";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    print-cli-rs = {
      url = "github:RisGar/print-cli-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };
}
