{
  fetchzip,
  lib,
  neovimUtils,
  neovim-unwrapped,
}:

let
  version = "1.0.1";

  src = fetchzip {
    url = "https://tangled.org/did:plc:4oh6b6mcjznprhdijxwxpxk7/archive/v${version}.tar.gz";
    hash = "sha256-I3k8811otMCTppqeCuu5buevJgDyNtn5nreFw8GFlL8=";
  };

  lua = neovim-unwrapped.lua.override {
    packageOverrides = luaself: _luaprev: {
      sense-nvim = luaself.buildLuarocksPackage {
        pname = "sense.nvim";
        inherit version;

        rockspecVersion = "scm-1";
        knownRockspec = "${src}/sense.nvim-scm-1.rockspec";
        inherit src;

        propagatedBuildInputs = [ luaself.luautf8 ];

        meta = {
          description = "Show diagnostics that are not visible in the current view with their distance";
          homepage = "https://tangled.org/boltless.me/sense.nvim";
          license = lib.licenses.gpl3Only;
        };
      };
    };
  };
in
neovimUtils.buildNeovimPlugin {
  luaAttr = lua.pkgs.sense-nvim;
}
