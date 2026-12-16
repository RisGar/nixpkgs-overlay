{
  stdenv,
  swift,
  swiftpm,
  fetchFromTangled,
  fetchSwiftPMDeps,
}:

stdenv.mkDerivation (finalAttrs: {
  pname = "airband";
  version = "1.3.0";

  src = fetchFromTangled {
    did = "did:plc:zezgnuosvfetf5p2h3nkgg4f";
    tag = "v${finalAttrs.version}";
    hash = "sha256-LCbFV4dWLrOZrTs5zalUjlJQ9imLT0xWaTACpw35w+w=";
  };

  nativeBuildInputs = [
    swift
    swiftpm
  ];

  swiftpmDeps = fetchSwiftPMDeps {
    inherit (finalAttrs) pname version src;
    hash = "sha256-TIh6EUqvXCQjlqjCb0J1a1Twvds/uhXjfh23aiZzKU0=";
  };

  swiftpmFlags = [
    "--build-system"
    "native"
  ];

  installPhase = ''
    runHook preInstall

    binPath="$(swiftpmBinPath)"
    mkdir -p $out/bin
    cp $binPath/airband $out/bin/

    runHook postInstall
  '';
})
