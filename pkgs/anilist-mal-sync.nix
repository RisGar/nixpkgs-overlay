{
  lib,
  buildGoModule,
  fetchFromGitHub,
}:

buildGoModule rec {
  pname = "anilist-mal-sync";
  version = "0.29.0";

  src = fetchFromGitHub {
    owner = "bigspawn";
    repo = "anilist-mal-sync";
    tag = "v${version}";
    hash = "sha256-QH+zB0ouu7VvzQ2oJUrItPyfScmm93SBPeWbf88uTPY=";
  };

  vendorHash = null;

  ldflags = [
    "-s"
    "-w"
    "-X main.version=v${version}"
  ];

  meta = {
    description = "Synchronize AniList and MyAnimeList anime/manga lists";
    homepage = "https://github.com/bigspawn/anilist-mal-sync";
    license = lib.licenses.mit;
    mainProgram = "anilist-mal-sync";
  };
}
