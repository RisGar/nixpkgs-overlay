{
  callPackage,
  fetchFromGitHub,
}:

let
  src = fetchFromGitHub {
    owner = "RisGar";
    repo = "nvim-config";
    rev = "271cec091a688ae3ae137e98b136dc476fb6d6d0";
    hash = "sha256-2/mIyXV3V4qpSfNl7knI0P7Enn97DPVYMDxRInZ+9Ds=";
  };
in
(callPackage "${src}/default.nix" { }).overrideAttrs (old: {
  pname = "nvim-config";
  inherit src;
})
