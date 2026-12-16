{
  callPackage,
  makeRustPlatform,
  rust-bin,
  src,
}:

let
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
