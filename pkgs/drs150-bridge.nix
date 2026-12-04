{
  callPackage,
  fetchFromGitHub,
  makeRustPlatform,
  rust-bin,
}:

let
  src = fetchFromGitHub {
    owner = "RisGar";
    repo = "drs150-bridge";
    rev = "8b6e66d88d00bb9b1fd5390bb2c5d8c2f1bc19b8";
    hash = "sha256-upFzofRJ3+VCjV3eB4EzUFTN3oxGlecol/O8P3xRa6c=";
  };

  rust = rust-bin.stable.latest.default.override {
    targets = [ "x86_64-apple-darwin" ];
  };
in
(callPackage "${src}/default.nix" {
  rustPlatform = makeRustPlatform {
    cargo = rust;
    rustc = rust;
  };
}).default.overrideAttrs
  (_: {
    inherit src;
  })
