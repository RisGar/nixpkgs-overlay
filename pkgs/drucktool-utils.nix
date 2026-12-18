{
  lib,
  python3Packages,
  texlive,
  pdftk,
  ghostscript,
}:

let
  tex = texlive.withPackages (
    ps: with ps; [
      scheme-basic
      latexmk
      geometry
      pgf
      pdfjam
      pdfbook2
    ]
  );
in
python3Packages.buildPythonApplication {
  pname = "drucktool-utils";
  version = "1.2.2";
  format = "setuptools";

  # repo needs credentials, so it cannot be a hash-pinned fetchgit
  src = fetchGit {
    url = "https://git.fs.tum.de/drucktool/drucktool-utils.git";
    rev = "d1d28719b28b79d0927c0b417c4b3898d721b1ea";
  };

  postUnpack = ''
    sourceRoot=$sourceRoot/source
  '';

  postPatch = ''
    sed -i 's/packages = find_packages()/scripts=["create-thesis", "autonup"]/g' setup.py
  '';

  makeWrapperArgs = [
    "--prefix"
    "PATH"
    ":"
    (lib.makeBinPath [
      pdftk
      ghostscript
      tex
    ])
  ];

  meta = {
    description = "Scripts for formatting theses";
    homepage = "https://git.fs.tum.de/drucktool/create-thesis";
    mainProgram = "drucktool-utils";
  };
}
