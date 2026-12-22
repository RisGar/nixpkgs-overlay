{
  pkgs,
  lib,
  stdenv,
  cmake,
  ninja,
  pkg-config,
  whisper-cpp,
  tesseract,
  leptonica,
  libarchive,
  openblas,
  curl,
  llama-cpp,
  perl, # openssl-src runs OpenSSL's perl Configure
  gcc,
  ccache,
  mold,
  rustc,
  cargo,
  rustPlatform,
  qt6,
  kdePackages,
  pipewire,
  libxcb,
  libsecret,
  libpulseaudio,
  glib,
  xkeyboard_config,
  gst_all_1,
  libnice,
  hunspell,
  stdenvNoCC,
  fetchurl,
  openssl,
  libicns,
  withBuildAccelerators ? false,
  withRustBackend ? true,
  # rust/Cargo.toml's release profile is lto = true with codegen-units = 1,
  # which is what the published packages use and takes hours on one machine.
  # A source build gets thin LTO and parallel codegen unless it asks for the
  # packaging profile; Cargo.toml itself, and so CI packaging, is unchanged.
  withFullLto ? false,
  fetchFromGitHub,
}:

let
  gst =
    with gst_all_1;
    [
      gstreamer
      gst-plugins-base
      gst-plugins-good
      gst-plugins-bad
      libnice # makeSearchPathOutput falls back to .out
    ]
    ++ lib.optionals stdenv.hostPlatform.isLinux [
      # pipewire ships libgstpipewire (pipewiresrc); screen share needs it.
      pipewire
    ];
  # Spell checking on Linux: Lightning dlopens libhunspell and NixOS has no
  # global library path, so the store path is compiled in, as is the
  # dictionary directory. Both are referenced from the binary, so they are
  # runtime dependencies. The user's own dictionaries (environment.systemPackages,
  # the profile, $DICPATH) are searched as well. macOS uses NSSpellChecker.
  spellDictionaries = import ./spell-dictionaries.nix {
    inherit lib stdenvNoCC fetchurl;
  };
  # Local AI runtimes ship as separate executables in libexec/lightning.
  # The pinned nixpkgs engines are required (ON), not AUTO, so a package
  # either carries them or fails to configure; whisper.cpp is version-pinned
  # in cmake/LightningAiRuntimes.cmake. Bergamot exists only on Linux x86_64;
  # elsewhere the lane is explicitly OFF, never an AUTO pass.
  aiLane = stdenv.hostPlatform.isLinux;
  bergamotLane = aiLane && stdenv.hostPlatform.isx86_64;
  bergamot = if bergamotLane then import ./bergamot.nix { inherit pkgs; } else null;
in
stdenv.mkDerivation rec {
  pname = "lightning-matrix-client";
  version = "0.11.0";

  src = fetchFromGitHub {
    owner = "lightning-matrix";
    repo = "lightning";
    rev = "v${version}";
    hash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
  };

  cargoRoot = "rust";
  # Newer nixpkgs makes cargoSetupHook force system libraries; that breaks
  # aws-lc-sys and would swap the bundled SQLite (FTS5 search) for the system one.
  dontCargoUseSystemLibs = true;
  cargoDeps = rustPlatform.importCargoLock {
    lockFile = ./Cargo.lock;
  };

  nativeBuildInputs = [
    cmake
    ninja
    pkg-config
    perl
    qt6.qttools
    qt6.wrapQtAppsHook
    rustPlatform.cargoSetupHook
  ]
  ++ lib.optionals stdenv.hostPlatform.isLinux [ gcc ]
  ++ lib.optionals stdenv.hostPlatform.isDarwin [ libicns ]
  ++ lib.optionals withRustBackend [
    rustc
    cargo
  ]
  ++ lib.optionals withBuildAccelerators (
    [ ccache ] ++ lib.optionals stdenv.hostPlatform.isLinux [ mold ]
  );
  buildInputs = [
    qt6.qtbase
    qt6.qtdeclarative
    qt6.qtsvg
    qt6.qtmultimedia
    qt6.qtimageformats # webp
    glib
    openssl
  ]
  ++ lib.optionals stdenv.hostPlatform.isLinux [
    qt6.qtwayland
    pipewire
    libsecret
    libpulseaudio
    xkeyboard_config
    kdePackages.kimageformats # jxl
  ]
  ++ gst
  ++ lib.optionals aiLane [
    whisper-cpp
    tesseract
    leptonica
    # Transitive tesseract/leptonica deps: direct buildInputs so patchelf keeps them in RUNPATH.
    libarchive
    openblas
    curl
    llama-cpp
  ]
  ++ lib.optionals bergamotLane [ bergamot ];

  cmakeFlags = [
    (lib.cmakeBool "ENABLE_RUST_SDK_BACKEND" withRustBackend)
  ]
  ++ lib.optionals stdenv.hostPlatform.isLinux [
    (lib.cmakeFeature "LIGHTNING_HUNSPELL_LIBRARY" "${lib.getLib hunspell}/lib/libhunspell-1.7.so.0")
    (lib.cmakeFeature "LIGHTNING_SPELL_DICTIONARY_DIRS" "${spellDictionaries}/share/hunspell")
  ]
  ++ lib.optionals withBuildAccelerators [
    (lib.cmakeFeature "CMAKE_CXX_COMPILER_LAUNCHER" "ccache")
  ]
  ++ lib.optionals (withBuildAccelerators && stdenv.hostPlatform.isLinux) [
    (lib.cmakeFeature "CMAKE_LINKER_TYPE" "MOLD")
  ]
  ++ lib.optionals stdenv.hostPlatform.isDarwin [
    (lib.cmakeBool "LIGHTNING_REQUIRE_WEBRTC" true)
  ]
  ++ lib.optionals aiLane [
    (lib.cmakeFeature "LIGHTNING_AI_WHISPER" "ON")
    (lib.cmakeFeature "LIGHTNING_AI_TESSERACT" "ON")
    (lib.cmakeFeature "LIGHTNING_AI_LLAMA" "ON")
  ]
  ++ [
    (lib.cmakeFeature "LIGHTNING_AI_BERGAMOT" (if bergamotLane then "ON" else "OFF"))
  ]
  ++ lib.optionals bergamotLane [
    (lib.cmakeFeature "Bergamot_ROOT" "${bergamot}")
  ];

  # Ninja's -j only limits CMake tasks; Cargo needs its own job budget.
  # Set it at build time, after stdenv normalizes NIX_BUILD_CORES, and keep
  # explicit package overrides of CARGO_BUILD_JOBS authoritative.
  preBuild =
    lib.optionalString withRustBackend ''
      export CARGO_BUILD_JOBS="''${CARGO_BUILD_JOBS:-$NIX_BUILD_CORES}"
    ''
    + lib.optionalString (withRustBackend && !withFullLto) ''
      export CARGO_PROFILE_RELEASE_LTO="''${CARGO_PROFILE_RELEASE_LTO:-thin}"
      export CARGO_PROFILE_RELEASE_CODEGEN_UNITS="''${CARGO_PROFILE_RELEASE_CODEGEN_UNITS:-16}"
    '';

  preConfigure = lib.optionalString stdenv.hostPlatform.isDarwin ''
    cmakeFlagsArray+=(-DCMAKE_EXE_LINKER_FLAGS="-framework Security -framework CoreFoundation")
  '';

  postFixup = lib.optionalString stdenv.hostPlatform.isDarwin ''
    app="$out/Applications/Lightning.app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp "$out/bin/lightning-matrix" "$app/Contents/MacOS/Lightning"
    chmod 0755 "$app/Contents/MacOS/Lightning"

    icon_src() { printf '%s/data/icons/hicolor/%sx%s/apps/lightning.png' "$src" "$1" "$1"; }
    png2icns "$app/Contents/Resources/Lightning.icns" \
        "$(icon_src 16)" "$(icon_src 32)" "$(icon_src 128)" "$(icon_src 256)" "$(icon_src 512)"

    cat >"$app/Contents/Info.plist" <<PLIST
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
        <key>CFBundleDevelopmentRegion</key><string>en</string>
        <key>CFBundleDisplayName</key><string>Lightning</string>
        <key>CFBundleExecutable</key><string>Lightning</string>
        <key>CFBundleIconFile</key><string>Lightning</string>
        <key>CFBundleIdentifier</key><string>net.smetonis.lightning</string>
        <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
        <key>CFBundleName</key><string>Lightning</string>
        <key>CFBundlePackageType</key><string>APPL</string>
        <key>CFBundleShortVersionString</key><string>${version}</string>
        <key>CFBundleVersion</key><string>${version}</string>
        <key>LSMinimumSystemVersion</key><string>${stdenv.hostPlatform.darwinMinVersion}</string>
        <key>LSApplicationCategoryType</key><string>public.app-category.social-networking</string>
        <key>NSHighResolutionCapable</key><true/>
        <key>NSHumanReadableCopyright</key><string>Copyright (C) 2026 Rokas Smetonis. GPL-3.0-or-later.</string>
        <key>NSMicrophoneUsageDescription</key><string>Lightning needs the microphone to record voice messages.</string>
        <key>NSAudioCaptureUsageDescription</key><string>Lightning captures system audio only when you share your screen with sound.</string>
        <key>NSCameraUsageDescription</key><string>Lightning needs the camera only if you attach a photo or video you capture.</string>
    </dict>
    </plist>
    PLIST
    printf 'APPL????' >"$app/Contents/PkgInfo"
  '';

  qtWrapperArgs = [
    "--prefix GST_PLUGIN_PATH : ${lib.makeSearchPathOutput "lib" "lib/gstreamer-1.0" gst}"
  ]
  ++ lib.optionals stdenv.hostPlatform.isLinux [
    "--prefix LD_LIBRARY_PATH : ${
      lib.makeLibraryPath [
        # Fix qt.multimedia.symbolsresolver not loading pipewire library
        # from https://github.com/NixOS/nixpkgs/issues/409850#issuecomment-3795701197
        pipewire
        # A host VA driver would otherwise map its own older
        # libgstcodecparsers and stop nvcodec loading (see devShells.nix).
        gst_all_1.gst-plugins-bad
        # X11 window sharing dlopens libxcb-composite by soname.
        libxcb
      ]
    }"
  ];

  meta = {
    homepage = "https://www.lightning-matrix.org";
    description = "Native Qt 6/QML Matrix desktop client (C++20 + official Rust Matrix SDK)";
    license = lib.licenses.gpl3Plus;
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
      "x86_64-darwin"
      "aarch64-darwin"
    ];
    mainProgram = "lightning-matrix";
  };
}
