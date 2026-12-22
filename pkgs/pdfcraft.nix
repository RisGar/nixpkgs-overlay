{
  pdfcraft,
  lib,
  stdenv,
}:

pdfcraft.overrideAttrs (
  finalAttrs: prevAttrs: {
    # nixpkgs only installs bin/pdfcraft; wrap it in a macOS .app bundle
    postInstall =
      (prevAttrs.postInstall or "")
      + lib.optionalString stdenv.hostPlatform.isDarwin ''
        appDir="$out/Applications/PdfCraft.app"
        mkdir -p "$appDir/Contents/MacOS" "$appDir/Contents/Resources"

        mv "$out/bin/pdfcraft" "$appDir/Contents/MacOS/PdfCraft"
        ln -s "../Applications/PdfCraft.app/Contents/MacOS/PdfCraft" "$out/bin/pdfcraft"

        cp "$src/assets/app-icon/pdfcraft.icns" "$appDir/Contents/Resources/PdfCraft.icns"
        cp "$src/packaging/macos/Credits.rtf" "$appDir/Contents/Resources/Credits.rtf"
        if [ -f "$src/NOTICE" ]; then
          cp "$src/NOTICE" "$appDir/Contents/Resources/NOTICE"
        fi

        sed \
          -e "s/@VERSION@/${finalAttrs.version}/g" \
          -e "s/@SHORT_VERSION@/${finalAttrs.version}/g" \
          -e "s/@BUILD_SHA@/unknown/g" \
          "$src/packaging/macos/Info.plist.in" > "$appDir/Contents/Info.plist"

        printf 'APPL????' > "$appDir/Contents/PkgInfo"
      '';
  }
)
