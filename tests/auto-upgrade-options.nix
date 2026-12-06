{
  nixpkgs,
  sopsModule,
  system,
  pkgs,
}:
let
  inherit (nixpkgs) lib;

  evalAutoUpgrade =
    {
      enable,
      secretsFile ? ../secrets/common.yaml,
      primaryRepo ? "Irgendeinwer/wallpaper",
      deployKeys ? {
        "Irgendeinwer/wallpaper" = "wallpaper_deploy_key";
        "Irgendeinwer/nix-private" = "nix_private_deploy_key";
      },
      operation ? "boot",
    }:
    (lib.nixosSystem {
      inherit system;
      modules = [
        sopsModule
        ../modules/nixos/auto-update.nix
        {
          networking.hostName = "upgrade-test";
          system.stateVersion = "27.05";
          custom.system.autoUpgrade = {
            inherit
              enable
              secretsFile
              primaryRepo
              deployKeys
              operation
              ;
          };
        }
      ];
    }).config;

  enabled = evalAutoUpgrade { enable = true; };
  liveSwitch = evalAutoUpgrade {
    enable = true;
    operation = "switch";
  };
  disabled = evalAutoUpgrade { enable = false; };
  # Must stay inside the flake tree: pure evaluation rejects pathExists on
  # absolute paths outside the flake's allowed source paths.
  missingSecrets = evalAutoUpgrade {
    enable = true;
    secretsFile = ../secrets/nonexistent-test-host.yaml;
  };
  disabledMissingSecrets = evalAutoUpgrade {
    enable = false;
    secretsFile = ../secrets/nonexistent-test-host.yaml;
  };
  badPrimary = evalAutoUpgrade {
    enable = true;
    primaryRepo = "Irgendeinwer/other";
  };
  badSlug = evalAutoUpgrade {
    enable = true;
    deployKeys."Irgendeinwer/nix-private.git" = "nix_private_deploy_key";
  };

  env = enabled.systemd.services.nixos-upgrade.environment;
  wallpaperSecret = enabled.sops.secrets.auto_upgrade_Irgendeinwer_wallpaper;
  privateSecret = enabled.sops.secrets.auto_upgrade_Irgendeinwer_nix_private;

  hasFailedAssertion =
    prefix: cfg: lib.any (a: !a.assertion && lib.hasPrefix prefix a.message) cfg.assertions;
in
assert enabled.system.autoUpgrade.enable;
assert !enabled.system.autoUpgrade.upgrade;
assert enabled.system.autoUpgrade.operation == "boot";
assert !enabled.system.autoUpgrade.allowReboot;
assert enabled.system.autoUpgrade.persistent;
assert enabled.system.autoUpgrade.dates == "06:45";
assert enabled.system.autoUpgrade.flake == "github:Irgendeinwer/NixOS-Dotfiles#upgrade-test";
assert liveSwitch.system.autoUpgrade.operation == "switch";
assert enabled.warnings == [ ];

assert wallpaperSecret.key == "wallpaper_deploy_key";
assert wallpaperSecret.owner == "root" && wallpaperSecret.mode == "0400";
assert privateSecret.key == "nix_private_deploy_key";
assert privateSecret.mode == "0400";

assert env.GIT_CONFIG_COUNT == "4";
assert env.GIT_CONFIG_KEY_0 == "url.ssh://git@github-flake-0/Irgendeinwer/wallpaper.insteadOf";
assert env.GIT_CONFIG_VALUE_0 == "ssh://git@github.com/Irgendeinwer/wallpaper";
assert env.GIT_CONFIG_VALUE_1 == "git@github.com:Irgendeinwer/wallpaper";
assert env.GIT_CONFIG_KEY_2 == "url.ssh://git@github-flake-1/Irgendeinwer/nix-private.insteadOf";
assert env.GIT_CONFIG_VALUE_2 == "ssh://git@github.com/Irgendeinwer/nix-private";
assert lib.hasInfix "nixos-auto-upgrade-ssh-config" env.GIT_SSH_COMMAND;
assert lib.hasPrefix "ssh -F " env.GIT_SSH_COMMAND;
assert lib.hasPrefix "-F " env.NIX_SSHOPTS;
assert lib.elem "sops-install-secrets.service" enabled.systemd.services.nixos-upgrade.after;
assert lib.hasInfix wallpaperSecret.path enabled.systemd.services.nixos-upgrade.preStart;
assert lib.hasInfix privateSecret.path enabled.systemd.services.nixos-upgrade.preStart;

assert !missingSecrets.system.autoUpgrade.enable;
assert missingSecrets.sops.secrets == { };
assert lib.any (lib.hasInfix "does not exist") missingSecrets.warnings;

assert
  !disabled.system.autoUpgrade.enable
  && disabled.sops.secrets == { }
  && disabled.warnings == [ ];
assert
  !disabledMissingSecrets.system.autoUpgrade.enable
  && disabledMissingSecrets.warnings == [ ];
assert hasFailedAssertion "custom.system.autoUpgrade.primaryRepo" badPrimary;
assert hasFailedAssertion "custom.system.autoUpgrade.deployKeys:" badSlug;

pkgs.runCommand "auto-upgrade-option-combinations" { } ''
  mkdir -p "$out"
''
