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
    rev = "3db7825736ec92878438c2c103c93f8ac8624658";
    hash = "sha256-dR0aLMSANhqNWAgLybEcMKRf5ZNa4NVpm9hBx5p9hFA=";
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
