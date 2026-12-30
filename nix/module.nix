{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkOption types;
  cfg = config.services.berghain;
  format = pkgs.formats.yaml { };
  socket = "/run/berghain/spop.sock";
  configFile = format.generate "berghain.yaml" cfg.settings;

  # Captcha levels verify tokens with their provider over HTTPS.
  levels =
    (cfg.settings.default.levels or [ ])
    ++ lib.concatMap (frontend: frontend.levels or [ ]) (lib.attrValues (cfg.settings.frontend or { }));
  needsNetwork = lib.any (
    level:
    !(lib.elem (level.type or null) [
      "none"
      "pow"
    ])
  ) levels;

  # The agent reads its secret only from the configuration file and rejects a quoted value.
  writeConfig = pkgs.writeShellApplication {
    name = "berghain-write-config";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      umask 077
      rm -f ${socket}
      secret=$(< "$CREDENTIALS_DIRECTORY/secret")

      if [[ ! $secret =~ ^[A-Za-z0-9+/]{43}=$ ]]; then
        echo "the secret must be 32 bytes in standard base64" >&2
        exit 1
      fi

      {
        cat ${configFile}
        # The agent logs the lines around a faulty value, so keep the secret away from the settings.
        for _ in {1..10}; do echo; done
        printf 'secret: %s\n' "$secret"
      } > "$RUNTIME_DIRECTORY/config.yaml"
    '';
  };
in
{
  options.services.berghain = {
    enable = lib.mkEnableOption "Berghain, an HAProxy SPOE agent that challenges bots";

    package = lib.mkPackageOption pkgs "berghain" { };

    settings = mkOption {
      type = types.submodule {
        freeformType = format.type;
        options.listen = mkOption {
          type = types.str;
          default = "unix://${socket}";
          readOnly = true;
          description = "Address the agent listens on for HAProxy.";
        };
      };
      default = { };
      example = lib.literalExpression ''
        {
          default.levels = [
            {
              type = "pow";
              duration = "24h";
              countdown = 0;
            }
          ];
        }
      '';
      description = ''
        Configuration of the agent, written as YAML. See
        <https://github.com/DropMorePackets/berghain/blob/master/cmd/spop/config.yaml>.

        Set the secret through {option}`services.berghain.secretFile`. Everything
        here, including the `secret` of a captcha level, is readable by every user
        in the Nix store.
      '';
    };

    secretFile = mkOption {
      type = types.externalPath;
      example = "/run/secrets/berghain";
      description = ''
        File holding the key that signs cookies: 32 bytes in standard base64.
        It must be outside the Nix store. The service reads it when it starts, so
        restart it after changing the file.
      '';
    };

    group = mkOption {
      type = types.str;
      default = "berghain";
      description = ''
        Group of the service. Its members can connect to
        {file}`${socket}`, so add HAProxy to it. A group other than
        `berghain` has to exist already.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = !(cfg.settings ? secret);
        message = "services.berghain.settings.secret would end up in the Nix store; use services.berghain.secretFile.";
      }
    ];

    users.users.berghain = {
      isSystemUser = true;
      inherit (cfg) group;
    };

    users.groups = lib.mkIf (cfg.group == "berghain") { berghain = { }; };

    systemd.services.berghain = {
      description = "Berghain SPOE agent";
      wantedBy = [ "multi-user.target" ];
      after = [ "network.target" ];
      startLimitIntervalSec = 0;
      stopIfChanged = false;

      serviceConfig = {
        ExecStartPre = lib.getExe writeConfig;
        ExecStart = "${lib.getExe cfg.package} -config /run/berghain/config.yaml";
        LoadCredential = "secret:${cfg.secretFile}";
        User = "berghain";
        Group = cfg.group;
        RuntimeDirectory = "berghain";
        RuntimeDirectoryMode = "0750";
        # Connecting to a socket needs write permission on it.
        UMask = "0007";
        # The agent shuts down cleanly on SIGINT only.
        KillSignal = "SIGINT";
        Restart = "always";
        RestartSec = 1;

        CapabilityBoundingSet = "";
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateNetwork = !needsNetwork;
        PrivateTmp = true;
        PrivateUsers = true;
        ProcSubset = "pid";
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHome = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectProc = "invisible";
        ProtectSystem = "strict";
        RestrictAddressFamilies = [
          "AF_UNIX"
        ]
        ++ lib.optionals needsNetwork [
          "AF_INET"
          "AF_INET6"
          "AF_NETLINK"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [
          "@system-service"
          "~@privileged @resources"
        ];
      };
    };
  };
}
