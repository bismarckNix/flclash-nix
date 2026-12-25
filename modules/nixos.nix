{ packages }:

{ config, lib, pkgs, user, ... }:

let
  cfg = config.programs.flclash;
  package = packages.x86_64-linux.default;

  userName = user;
  userGroup = config.users.users.${userName}.group or "users";
  escapedUser = lib.escapeShellArg userName;

  helperLauncher = pkgs.writeShellScript "flclash-helper-launcher" ''
    set -eu

    export FLCLASH_HELPER_OWNER_UID="$(${pkgs.coreutils}/bin/id -u ${escapedUser})"
    export FLCLASH_HELPER_OWNER_GID="$(${pkgs.coreutils}/bin/id -g ${escapedUser})"

    export LD_LIBRARY_PATH="${package}/opt/FlClash/lib:${lib.makeLibraryPath [
      pkgs.stdenv.cc.cc.lib
    ]}"

    exec ${package}/opt/FlClash/FlClashHelperService
  '';
in
{
  options.programs.flclash = {
    enable = lib.mkEnableOption "FLClash proxy client";

    serviceMode = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Run FLClash's privileged Helper as a declarative systemd system service.
        This is the helper used by FLClash to launch its Mihomo core with the
        privileges required for TUN mode.
      '';
    };

    tunMode = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Load the Linux TUN kernel module. TUN must also be enabled in FLClash's
        own network/profile settings.
      '';
    };

    autoStart = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Start FLClash with the graphical session using a systemd user service.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = pkgs.stdenv.hostPlatform.system == "x86_64-linux";
        message = "This FLClash package currently supports x86_64-linux only.";
      }
      {
        assertion = builtins.hasAttr userName config.users.users;
        message = "programs.flclash requires the flake's `user` argument to name an account declared in users.users.";
      }
    ];

    environment.systemPackages = [ package ];

    boot.kernelModules = lib.mkIf cfg.tunMode [ "tun" ];

    systemd.services.flclash-helper = lib.mkIf cfg.serviceMode {
      description = "FLClash privileged Mihomo helper";
      wantedBy = [ "multi-user.target" ];
      after = [ "local-fs.target" ];

      environment = {
        LD_LIBRARY_PATH = lib.makeLibraryPath [
          pkgs.stdenv.cc.cc.lib
        ];
      };

      unitConfig = {
        StartLimitIntervalSec = "60s";
        StartLimitBurst = 5;
      };

      serviceConfig = {
        Type = "simple";
        User = "root";
        Group = userGroup;

        ExecStart = helperLauncher;

        RuntimeDirectory = "flclash";
        RuntimeDirectoryMode = "0755";

        Restart = "on-failure";
        RestartSec = "5s";
      };
    };

    systemd.user.services.flclash = {
      description = "FlClash";

      path = [ pkgs.glib.bin ];

      wantedBy = [ "graphical-session.target" ];
      after = [ "graphical-session.target" ];
      partOf = [ "graphical-session.target" ];

      unitConfig = {
        Requisite = "graphical-session.target";
      };

      serviceConfig = {
        Type = "simple";
        ExecStart = "${package}/bin/flclash";
        Restart = "on-failure";
        RestartSec = 3;
      };
    };
  };
}
