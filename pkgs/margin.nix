{
  lib,
  stdenv,
  buildGoModule,
  bun,
  fetchFromTangled,
  nodejs_22,
  makeWrapper,
}:
let
  version = "0.3.13-unstable-2026-07-28";

  src = fetchFromTangled {
    did = "did:plc:vkuwxclzcu232btqul4nfln3";
    rev = "62853150e5d14bfe5ba3a0cf94ba2d5cceef1c5a";
    hash = "sha256-zzosyMZxJnm7sPqiO1qn1OMqYX5bKszP3oEsDWGrLe8=";
  };

  # fixed-output derivation because bun has to reach the repo
  webDeps = stdenv.mkDerivation {
    pname = "margin-web-deps";
    inherit version src;

    nativeBuildInputs = [ bun ];

    buildPhase = ''
      runHook preBuild
      cd web
      export HOME=$TMPDIR
      bun install --frozen-lockfile --no-progress
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      mv node_modules $out
      runHook postInstall
    '';

    dontFixup = true;

    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    outputHash = "sha256-4R8CkzO0ny8s3e32+WSQcJKK01P8H8oBvx4uAYtcAYA=";
  };

  # astro SSR bundle
  web = stdenv.mkDerivation {
    pname = "margin-web";
    inherit version src;

    nativeBuildInputs = [
      bun
      nodejs_22
    ];

    buildPhase = ''
      runHook preBuild
      cp -r ${webDeps} web/node_modules
      chmod -R u+w web/node_modules # vite writes its dep cache into node_modules
      cd web
      # node_modules/.bin entries are symlinks into the package dirs, so patch the tree 
      patchShebangs node_modules
      export HOME=$TMPDIR
      export ASTRO_TELEMETRY_DISABLED=1
      # the build embeds every lexicon in ../lexicons, so the whole repo is the source
      bun run build
      runHook postBuild
    '';

    installPhase = ''
      runHook preInstall
      rm -rf node_modules/.vite # vite's dep cache is build-only
      mkdir -p $out
      cp -r dist node_modules $out/
      runHook postInstall
    '';

    dontFixup = true;
  };

  backend = buildGoModule {
    pname = "margin-backend";
    inherit version;
    src = "${src}/backend";

    vendorHash = "sha256-UqT/uYfO/79dWErEw3MYQOWXLQiOGMndhXQFAYnPbro=";

    # pure Go (pgx + goose), no cgo
    env.CGO_ENABLED = "0";
    ldflags = [
      "-s"
      "-w"
    ];

    subPackages = [ "cmd/server" ];
    postInstall = ''
      mv $out/bin/server $out/bin/margin-server
    '';

    meta = {
      mainProgram = "margin-server";
      description = "Margin AT Protocol API server";
    };
  };
in
stdenv.mkDerivation {
  pname = "margin";
  # declared on the wrapper as well, so the update script and nix-update can tell which source this package follows
  inherit src version;

  dontUnpack = true;

  nativeBuildInputs = [ makeWrapper ];

  installPhase = ''
    runHook preInstall

    install -Dm755 ${backend}/bin/margin-server $out/bin/margin-server

    #  keep the image layout the Dockerfile uses
    mkdir -p $out/share/margin
    ln -s ${web}/dist $out/share/margin/dist
    ln -s ${web}/node_modules $out/share/margin/node_modules

    makeWrapper ${nodejs_22}/bin/node $out/bin/margin-web \
      --add-flags ${web}/dist/server/entry.mjs \
      --set NODE_ENV production

    runHook postInstall
  '';

  meta = {
    inherit (backend.meta) mainProgram;
    description = "Web annotation layer built on AT Protocol";
    homepage = "https://tangled.org/margin.at/margin";
    license = lib.licenses.agpl3Only;
    platforms = lib.platforms.linux;
  };
}
