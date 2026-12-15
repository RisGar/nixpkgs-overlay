{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.margin;

  databaseUrl =
    if cfg.database.url != null then
      cfg.database.url
    else
      "postgresql://${cfg.database.user}@/${cfg.database.name}?host=/run/postgresql";

  commonHardening = {
    NoNewPrivileges = true;
    PrivateTmp = true;
    ProtectSystem = "strict";
    ProtectHome = true;
    ProtectClock = true;
    ProtectKernelTunables = true;
    ProtectKernelModules = true;
    ProtectControlGroups = true;
    RestrictSUIDSGID = true;
    LockPersonality = true;
    RestrictAddressFamilies = [
      "AF_UNIX"
      "AF_INET"
      "AF_INET6"
    ];
  };

  # DIDs end up inside an SQL literal, so quotes have to be doubled.
  sqlLiteral = value: "'${lib.replaceStrings [ "'" ] [ "''" ] value}'";
in
{
  options.services.margin = {
    enable = lib.mkEnableOption "the Margin web annotation service";

    package = lib.mkPackageOption pkgs "margin" { };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8080;
      description = ''
        Port of the Astro web front end. It proxies `/api` and `/auth` to the API server and
        is the only port that should be reachable from outside.
      '';
    };

    host = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = ''
        Address the web front end binds to. Loopback by default, meant to sit behind a reverse
        proxy.
      '';
    };

    apiPort = lib.mkOption {
      type = lib.types.port;
      default = 8081;
      description = ''
        Port of the API server. Upstream always binds it on all interfaces, so keep it
        firewalled and let public traffic go through {option}`port`.
      '';
    };

    baseUrl = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "https://annotate.example.org";
      description = ''
        Public URL of the instance, passed as `BASE_URL`. Upstream uses it for the OAuth client
        metadata and to decide which web origins may make credentialed CORS requests; without
        it only browser extension origins are allowed.

        Unset, upstream derives the URL from the request's `Host`/`X-Forwarded-*` headers.
      '';
    };

    adminDids = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "did:plc:0123456789abcdefghijklmn" ];
      description = "DIDs that get admin rights, passed as `ADMIN_DIDS`.";
    };

    proDids = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "did:plc:0123456789abcdefghijklmn" ];
      description = ''
        DIDs to grant Margin Pro to on this instance. They are written straight into the
        `reading_room_subscriptions` table by a oneshot unit that waits for the API to come up,
        so this needs {option}`database.createLocally`.
      '';
    };

    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      example = "/run/secrets/margin-env";
      description = ''
        Optional file of extra environment variables for the API server, in systemd
        `KEY=value` form. Secret provisioning is left to the host, e.g. with sops-nix:

        ```nix
        sops.secrets."margin/token-encryption-key" = { };
        sops.templates."margin-env".content = '''
          TOKEN_ENCRYPTION_KEY=''${config.sops.placeholder."margin/token-encryption-key"}
        ''';
        services.margin.environmentFile = config.sops.templates."margin-env".path;
        ```
      '';
    };

    database = {
      createLocally = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Whether to enable and configure the local PostgreSQL server for Margin: it creates the
          {option}`database.name` database and a role named {option}`database.user` owning it,
          which the services connect to over the local socket.

          Set to `false` to use an existing server and point {option}`database.url` at it.
        '';
      };

      name = lib.mkOption {
        type = lib.types.str;
        default = "margin";
        description = "Database Margin stores its data in.";
      };

      user = lib.mkOption {
        type = lib.types.str;
        default = "margin";
        description = ''
          Database role the Margin services connect as. The services also run as a user of
          this name, which is what makes peer authentication over the local socket work.
        '';
      };

      url = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "postgresql://margin:secret@db.example.org:5432/margin";
        description = ''
          Connection string for `DATABASE_URL`. When unset, the API connects to
          {option}`database.name` as {option}`database.user` over the local PostgreSQL socket.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.proDids == [ ] || cfg.database.createLocally;
        message = "services.margin: `proDids` is seeded through the local psql, so it needs `database.createLocally`.";
      }
    ];

    services.postgresql = lib.mkIf cfg.database.createLocally {
      enable = true;
      ensureDatabases = [ cfg.database.name ];
      ensureUsers = [
        {
          name = cfg.database.user;
          ensureDBOwnership = true;
        }
      ];
    };

    systemd.services.margin-api = {
      description = "Margin API";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [
        "network-online.target"
        "postgresql.service"
      ];

      environment = {
        PORT = toString cfg.apiPort;
        DATABASE_URL = databaseUrl;
        OAUTH_KEY_PATH = "/var/lib/margin/oauth_private_key.pem";
      }
      // lib.optionalAttrs (cfg.baseUrl != null) { BASE_URL = cfg.baseUrl; }
      // lib.optionalAttrs (cfg.adminDids != [ ]) {
        ADMIN_DIDS = lib.concatStringsSep "," cfg.adminDids;
      };

      serviceConfig = {
        DynamicUser = true;
        User = cfg.database.user;
        StateDirectory = "margin";
        EnvironmentFile = lib.mkIf (cfg.environmentFile != null) cfg.environmentFile;
        ExecStart = lib.getExe' cfg.package "margin-server";

        Restart = "on-failure";
        RestartSec = "5s";
      }
      // commonHardening
      // {
        MemoryDenyWriteExecute = true; # fine for Go, the web server below needs it off
      };
    };

    systemd.services.margin-web = {
      description = "Margin web (Astro SSR)";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [
        "network-online.target"
        "margin-api.service"
      ];

      environment = {
        HOST = cfg.host;
        PORT = toString cfg.port;
        API_URL = "http://127.0.0.1:${toString cfg.apiPort}";
      };

      serviceConfig = {
        DynamicUser = true;
        User = cfg.database.user;
        ExecStart = lib.getExe' cfg.package "margin-web";
        WorkingDirectory = "${cfg.package}/share/margin"; # cwd-relative asset lookups

        Restart = "on-failure";
        RestartSec = "5s";
      }
      // commonHardening; # no MemoryDenyWriteExecute: V8 wants W^X
    };

    systemd.services.margin-pro-seed = lib.mkIf (cfg.proDids != [ ]) {
      description = "Grant Margin Pro on the local instance";
      wantedBy = [ "multi-user.target" ];
      after = [
        "margin-api.service"
        "postgresql.service"
      ];

      script = ''
        for _ in $(seq 150); do
          ${lib.getExe pkgs.curl} -fsS "http://127.0.0.1:${toString cfg.apiPort}/health" >/dev/null && break
          sleep 2
        done

        ${config.services.postgresql.package}/bin/psql --dbname ${lib.escapeShellArg cfg.database.name} --set ON_ERROR_STOP=1 --command "
          INSERT INTO reading_room_subscriptions (did, status, plan)
          VALUES ${
            lib.concatStringsSep ", " (map (did: "(${sqlLiteral did}, 'active', 'monthly')") cfg.proDids)
          }
          ON CONFLICT (did) DO UPDATE
            SET status = 'active', current_period_end = NULL, updated_at = NOW();
        "
      '';

      serviceConfig = {
        Type = "oneshot";
        DynamicUser = true;
        User = cfg.database.user;
        RemainAfterExit = true;
      };
    };
  };
}
