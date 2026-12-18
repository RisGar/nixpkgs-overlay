{
  description = "Overlay for nixpkgs";
  outputs =
    {
      direnv-instant,
      disko,
      drs150-bridge,
      home-manager,
      homebrew-cask,
      homebrew-core,
      lix,
      llm-agents,
      nerdfont-cheatsheet,
      nix-homebrew,
      nix-index-database,
      nixln-edit,
      nixpkgs,
      nvim-config,
      print-cli-rs,
      rust-overlay,
      self,
      sops-nix,
      stylix,
      tangled,
      yumak,
      ...
    }:
    let
      # not lib.systems.flakeExposed: several inputs (llm-agents, tangled, the
      # gleam/haskell chain behind nerdfont-cheatsheet) cannot even be evaluated
      # for the exotic systems it lists, which breaks `nix flake check`
      systems = [
        "aarch64-darwin"
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = nixpkgs.lib.genAttrs systems;
    in
    {
      nixosModules = {
        anilist-mal-sync = ./modules/anilist-mal-sync.nix;

        default = {
          imports = [
            ./modules/anilist-mal-sync.nix
            sops-nix.nixosModules.sops
            yumak.nixosModules.knot-static
            tangled.nixosModules.spindle
            disko.nixosModules.default
          ];
        };
      };

      darwinModules = {
        default = {
          imports = [
            home-manager.darwinModules.default
            nix-homebrew.darwinModules.default
            lix.darwinModules.default
            sops-nix.darwinModules.sops
          ];
        };
      };

      homeModules = {
        jellyfin-mpv-shim = ./modules/jellyfin-mpv-shim.nix;
        drs150-bridge = drs150-bridge.homeModules.drs150-bridge;

        default = {
          imports = [
            ./modules/jellyfin-mpv-shim.nix
            drs150-bridge.homeModules.drs150-bridge
            sops-nix.homeModules.sops
            nix-index-database.homeModules.default
            direnv-instant.homeModules.direnv-instant
            stylix.homeModules.stylix
          ];
        };
      };

      overlays.default = nixpkgs.lib.composeManyExtensions [
        # TODO: can i not move this overlay to the file of the canon bridge?
        rust-overlay.overlays.default
        (
          final: prev:
          let
            system = prev.stdenv.hostPlatform.system;
            yumakPkgs = yumak.packages.${system} or { };
          in
          {
            airband = prev.callPackage ./pkgs/airband.nix { };
            anilist-mal-sync = prev.callPackage ./pkgs/anilist-mal-sync.nix { };
            deepseek-harness = prev.callPackage ./pkgs/deepseek-harness { };
            dragterm = prev.callPackage ./pkgs/dragterm.nix { };
            drs150-bridge = drs150-bridge.packages.${system}.default or null;
            jellyfin-mpv-shim = prev.callPackage ./pkgs/jellyfin-mpv-shim { };
            lightning-matrix-client = prev.callPackage ./pkgs/lightning-matrix-client { };
            nerdfont-cheatsheet = nerdfont-cheatsheet.packages.${system}.nerdfonts-cheatsheet;
            nixln-edit = nixln-edit.packages.${system}.nixln-edit;
            nvim = nvim-config.packages.${system}.nvim;
            print-cli-rs = print-cli-rs.packages.${system}.print-cli-rs;
            reasonix = llm-agents.packages.${system}.reasonix or null;
            spindle = tangled.packages.${system}.spindle or null;
            spindle-nixos-image = tangled.packages.${system}.spindle-nixos-image or null;
            vorssaint = prev.callPackage ./pkgs/vorssaint.nix { };

            # TODO: remove when https://tangled.org/ptr.pet/yumak/pulls/3/ is merged
            knot-static =
              if yumakPkgs ? knot-static then
                yumakPkgs.knot-static.overrideAttrs (old: {
                  buildInputs = (
                    (old.buildInputs or [ ])
                    ++ [
                      prev.aws-lc
                      prev.zstd
                    ]
                  );
                })
              else
                null;
            knot-static-firehose = yumakPkgs.knot-static-firehose or null;

            # TODO:
            # drucktool-utils = prev.callPackage ./pkgs/drucktool-utils.nix { };
            # create-thesis = prev.lib.addMetaAttrs { mainProgram = "create-thesis"; } final.drucktool-utils;
            # autonup = prev.lib.addMetaAttrs { mainProgram = "autonup"; } final.drucktool-utils;

            signal-desktop = prev.signal-desktop.override {
              withAppleEmojis = true;
            };
          }
        )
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

      taps = { inherit homebrew-core homebrew-cask; };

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
    yumak = {
      url = "git+https://tangled.org/did:plc:amxsvho4opuwe53msnkbwa5j?ref=main";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.fenix.inputs.nixpkgs.follows = "nixpkgs";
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
    lix = {
      url = "https://git.lix.systems/lix-project/lix/archive/main.tar.gz";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    direnv-instant = {
      url = "github:Mic92/direnv-instant";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-index-database = {
      url = "github:nix-community/nix-index-database";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    stylix = {
      url = "github:nix-community/stylix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko/pull/1277/head"; # TODO: wait for merge
      inputs.nixpkgs.follows = "nixpkgs";
    };
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nix-homebrew = {
      url = "github:zhaofengli/nix-homebrew";
    };
    homebrew-core = {
      url = "github:homebrew/homebrew-core";
      flake = false;
    };
    homebrew-cask = {
      url = "github:homebrew/homebrew-cask";
      flake = false;
    };
  };
}
