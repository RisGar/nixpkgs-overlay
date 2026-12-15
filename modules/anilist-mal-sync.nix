{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.anilist-mal-sync;

  # systemd creates and owns both directories for the service's DynamicUser, so tokens,
  # mappings and the API caches all end up under paths the unit is allowed to write.
  stateDir = "/var/lib/anilist-mal-sync";
  cacheDir = "/var/cache/anilist-mal-sync";

  # The tool has no flag for "anime only": that is what you get by passing no media flag.
  mediaArgs = {
    anime = [ ];
    manga = [ "--manga" ];
    all = [ "--all" ];
  };

  watchArgs =
    lib.optionals cfg.syncOnStart [ "--once" ]
    ++ lib.optionals (cfg.interval != null) [
      "--interval"
      cfg.interval
    ]
    ++ lib.optionals (cfg.schedule != null) [
      "--schedule"
      cfg.schedule
    ]
    ++ lib.optionals cfg.reverseDirection [ "--reverse-direction" ]
    ++ mediaArgs.${cfg.media}
    ++ lib.optionals cfg.favorites [ "--favorites" ]
    ++ cfg.extraArgs;
in
{
  options.services.anilist-mal-sync = {
    enable = lib.mkEnableOption "the AniList/MyAnimeList sync service";

    package = lib.mkPackageOption pkgs "anilist-mal-sync" { };

    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      example = "/run/secrets/anilist-mal-sync";
      description = ''
        File providing the credentials of both services, read into the unit's environment. It
        has to define `ANILIST_CLIENT_ID`, `ANILIST_CLIENT_SECRET`, `ANILIST_USERNAME`,
        `MAL_CLIENT_ID`, `MAL_CLIENT_SECRET` and `MAL_USERNAME`.

        Secret provisioning is left to the host. With sops-nix, for example:

        ```nix
        sops.secrets."anilist-mal-sync" = { };
        services.anilist-mal-sync.environmentFile = config.sops.secrets."anilist-mal-sync".path;
        ```
      '';
    };

    interval = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "6h";
      example = "24h";
      description = ''
        Time between two syncs, `1h` to `168h`. Mutually exclusive with {option}`schedule`.
      '';
    };

    schedule = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "0 3 * * *";
      description = ''
        Cron expression to sync on instead of a fixed interval, e.g. `0 3 * * *` for daily at
        03:00. Mutually exclusive with {option}`interval`.
      '';
    };

    syncOnStart = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Sync right after the service starts instead of waiting for the first interval or
        schedule tick to pass.
      '';
    };

    reverseDirection = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Sync from MyAnimeList to AniList instead of the default AniList to MyAnimeList. The
        source service always wins, so this decides whose entries get overwritten.
      '';
    };

    media = lib.mkOption {
      type = lib.types.enum [
        "anime"
        "manga"
        "all"
      ];
      default = "anime";
      description = ''
        Which lists to sync: only anime (the tool's own default), only manga, or both.
      '';
    };

    favorites = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Also sync favorites: MyAnimeList to AniList is add-only, AniList to MyAnimeList is
        report-only. MyAnimeList favorites are read through the Jikan API.
      '';
    };

    extraArgs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "--verbose"
        "--hato-api-url"
        "https://hato.example.org"
      ];
      description = "Extra arguments appended to the `watch` command.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = (cfg.interval != null) != (cfg.schedule != null);
        message = "services.anilist-mal-sync: set exactly one of `interval` or `schedule`.";
      }
    ];

    environment.systemPackages = [ cfg.package ];

    systemd.services.anilist-mal-sync = {
      description = "AniList and MyAnimeList sync";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];

      environment = {
        # Unset, the tool derives its paths from os.UserConfigDir(). Pointing that at /var/lib
        # keeps unmapped.json inside the state directory as well.
        XDG_CONFIG_HOME = "/var/lib";
        TOKEN_FILE_PATH = "${stateDir}/token.json";
        MAPPINGS_FILE_PATH = "${stateDir}/mappings.yaml";
        OFFLINE_DATABASE_CACHE_DIR = "${cacheDir}/aod-cache";
        HATO_API_CACHE_DIR = "${cacheDir}/hato-cache";
        MANGABAKA_API_CACHE_DIR = "${cacheDir}/mangabaka-cache";
        JIKAN_API_CACHE_DIR = "${cacheDir}/jikan-cache";
      };

      serviceConfig = {
        Type = "simple";
        DynamicUser = true;
        StateDirectory = "anilist-mal-sync";
        StateDirectoryMode = "0750";
        CacheDirectory = "anilist-mal-sync";
        CacheDirectoryMode = "0750";
        EnvironmentFile = lib.mkIf (cfg.environmentFile != null) cfg.environmentFile;
        ExecStart = lib.escapeShellArgs (
          [
            (lib.getExe cfg.package)
            "watch"
          ]
          ++ watchArgs
        );
        Restart = "on-failure";
        RestartSec = "1min";

        ProtectHome = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectControlGroups = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
      };
    };
  };
}
