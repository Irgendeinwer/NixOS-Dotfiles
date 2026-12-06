{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.custom.system.autoUpgrade;
  flakeGitSsh = import ../../lib/flake-git-ssh.nix { inherit lib; };

  secretsExist = builtins.pathExists cfg.secretsFile;
  active = cfg.enable && secretsExist;

  secretNameFor = repo: "auto_upgrade_${flakeGitSsh.sanitizeRepoName repo}";
  # config.sops.secrets.<name>.path only exists when active.
  keyPathFor =
    repo:
    let
      name = secretNameFor repo;
    in
    if active then config.sops.secrets.${name}.path else "/run/secrets/${name}";

  otherRepos = builtins.attrNames (builtins.removeAttrs cfg.deployKeys [ cfg.primaryRepo ]);
  entries = [
    {
      repo = cfg.primaryRepo;
      alias = "github-flake-0";
      keyPath = keyPathFor cfg.primaryRepo;
    }
  ]
  ++ lib.imap0 (i: repo: {
    inherit repo;
    alias = "github-flake-${toString (i + 1)}";
    keyPath = keyPathFor repo;
  }) otherRepos;

  sshConfig = pkgs.writeText "nixos-auto-upgrade-ssh-config" (
    flakeGitSsh.mkSshConfig {
      inherit entries;
      defaultKeyPath = keyPathFor cfg.primaryRepo;
    }
  );
in
{
  options.custom.system.autoUpgrade = {
    enable = lib.mkEnableOption "pull-based automatic NixOS upgrades from the committed flake.lock on main";

    flake = lib.mkOption {
      type = lib.types.str;
      default = "github:Irgendeinwer/NixOS-Dotfiles#${config.networking.hostName}";
      defaultText = lib.literalExpression ''"github:Irgendeinwer/NixOS-Dotfiles#''${config.networking.hostName}"'';
      description = "Flake URI (including #host) rebuilt by system.autoUpgrade.";
    };

    dates = lib.mkOption {
      type = lib.types.str;
      default = "06:45";
      description = ''
        systemd.time(7) schedule in local time. Defaults to 06:45, after the build
        server's 02:15 nightly window (up to 5m jitter plus its 4h timeout).
      '';
    };

    randomizedDelaySec = lib.mkOption {
      type = lib.types.str;
      default = "15m";
      description = "Randomized delay added to each scheduled upgrade run.";
    };

    operation = lib.mkOption {
      type = lib.types.enum [
        "boot"
        "switch"
      ];
      default = "boot";
      description = ''
        `boot` stages the new generation for the next reboot without disrupting a
        running desktop session; `switch` activates it immediately.
      '';
    };

    persistent = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Catch up on a missed run after the next boot when the machine was off.";
    };

    allowReboot = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Allow nixos-upgrade to reboot automatically when the kernel or initrd changed.";
    };

    secretsFile = lib.mkOption {
      type = lib.types.path;
      default = ../../secrets + "/${config.networking.hostName}.yaml";
      defaultText = lib.literalExpression ''../../secrets + "/''${config.networking.hostName}.yaml"'';
      description = ''
        sops file holding the read-only GitHub deploy keys for private flake
        inputs. If the file does not exist yet, a warning is emitted and the
        upgrade timer stays disabled so first-boot activation can still succeed.
      '';
    };

    deployKeys = lib.mkOption {
      type = lib.types.attrsOf lib.types.nonEmptyStr;
      default = {
        "Irgendeinwer/wallpaper" = "wallpaper_deploy_key";
        "Irgendeinwer/nix-private" = "nix_private_deploy_key";
      };
      example = {
        "Irgendeinwer/wallpaper" = "wallpaper_deploy_key";
      };
      description = ''
        Private GitHub repositories (`owner/repo`) fetched during flake evaluation,
        mapped to sops secret keys in `secretsFile`. Each gets a dedicated SSH
        host alias and Git `insteadOf` rewrite.
      '';
    };

    primaryRepo = lib.mkOption {
      type = lib.types.str;
      default = "Irgendeinwer/wallpaper";
      description = ''
        Repository (must be a key of `deployKeys`) whose deploy key also serves
        plain `github.com` URLs in the generated SSH config.
      '';
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      warnings = lib.optional (!secretsExist) (
        "custom.system.autoUpgrade: ${toString cfg.secretsFile} does not exist; "
        + "automatic updates stay disabled until it is created with the deployKeys secrets."
      );

      assertions = [
        {
          assertion = cfg.deployKeys != { };
          message = "custom.system.autoUpgrade.deployKeys must not be empty when autoUpgrade is enabled.";
        }
        {
          assertion = lib.all flakeGitSsh.validGithubRepo (builtins.attrNames cfg.deployKeys);
          message = "custom.system.autoUpgrade.deployKeys: attribute names must be GitHub 'owner/repo' slugs without a '.git' suffix.";
        }
        {
          assertion = cfg.deployKeys ? ${cfg.primaryRepo};
          message = "custom.system.autoUpgrade.primaryRepo (${cfg.primaryRepo}) must be a key of deployKeys.";
        }
      ];
    })

    (lib.mkIf active {
      system.autoUpgrade = {
        enable = true;
        inherit (cfg)
          flake
          dates
          randomizedDelaySec
          operation
          persistent
          allowReboot
          ;
        # Honour the lockfile tested and pushed by junixsrv's nightly job.
        upgrade = false;
      };

      sops.secrets = builtins.listToAttrs (
        map (repo: {
          name = secretNameFor repo;
          value = {
            sopsFile = cfg.secretsFile;
            key = cfg.deployKeys.${repo};
            owner = "root";
            mode = "0400";
          };
        }) (builtins.attrNames cfg.deployKeys)
      );

      systemd.services.nixos-upgrade = {
        after = [ "sops-install-secrets.service" ];
        wants = [ "sops-install-secrets.service" ];
        environment = flakeGitSsh.mkGitEnvironment {
          inherit entries;
          sshConfigFile = sshConfig;
        };
        preStart = ''
          for key_path in ${lib.escapeShellArgs (map (entry: entry.keyPath) entries)}; do
            if [ ! -s "$key_path" ]; then
              echo "nixos-upgrade: error: deploy key missing or empty at $key_path" >&2
              exit 1
            fi
          done
        '';
      };
    })
  ];
}
