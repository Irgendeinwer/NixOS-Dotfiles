{
  nixpkgs,
  sopsModule,
  system,
  pkgs,
}:
let
  inherit (nixpkgs) lib;
  flakeGitSsh = import ../lib/flake-git-ssh.nix { inherit lib; };

  defaultDeployKeys = {
    "Irgendeinwer/wallpaper" = "wallpaper_deploy_key";
    "Irgendeinwer/nix-private" = "nix_private_deploy_key";
  };

  evalAutoUpgrade =
    {
      enable,
      secretsFile ? ../secrets/common.yaml,
      primaryRepo ? "Irgendeinwer/wallpaper",
      deployKeys ? defaultDeployKeys,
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
    deployKeys = defaultDeployKeys // {
      "Irgendeinwer/nix-private.git" = "nix_private_deploy_key";
    };
  };
  emptyKeys = evalAutoUpgrade {
    enable = true;
    deployKeys = { };
  };

  env = enabled.systemd.services.nixos-upgrade.environment;
  sshConfigPath = lib.removePrefix "ssh -F " env.GIT_SSH_COMMAND;
  wallpaperSecret = enabled.sops.secrets.auto_upgrade_Irgendeinwer_wallpaper;
  privateSecret = enabled.sops.secrets.auto_upgrade_Irgendeinwer_nix_private;

  pureSshConfig = flakeGitSsh.mkSshConfig {
    entries = [
      {
        repo = "Irgendeinwer/wallpaper";
        alias = "github-flake-0";
        keyPath = "/run/secrets/wallpaper";
      }
      {
        repo = "Irgendeinwer/nix-private";
        alias = "github-flake-1";
        keyPath = "/run/secrets/private";
      }
    ];
    defaultKeyPath = "/run/secrets/wallpaper";
  };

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
assert lib.hasPrefix "ssh -F /nix/store/" env.GIT_SSH_COMMAND;
assert lib.hasInfix "nixos-auto-upgrade-ssh-config" env.GIT_SSH_COMMAND;
assert env.NIX_SSHOPTS == "-F ${sshConfigPath}";
assert lib.elem "sops-install-secrets.service" enabled.systemd.services.nixos-upgrade.after;
assert lib.hasInfix wallpaperSecret.path enabled.systemd.services.nixos-upgrade.preStart;
assert lib.hasInfix privateSecret.path enabled.systemd.services.nixos-upgrade.preStart;

# Pure helper output: aliases must pin github.com keys via HostKeyAlias, never TOFU.
assert lib.hasInfix "Host github-flake-0\n" pureSshConfig;
assert lib.hasInfix "Host github-flake-1\n" pureSshConfig;
assert lib.hasInfix "Host github.com\n" pureSshConfig;
assert lib.hasInfix "IdentityFile /run/secrets/wallpaper" pureSshConfig;
assert lib.hasInfix "IdentityFile /run/secrets/private" pureSshConfig;
assert lib.hasInfix "HostKeyAlias github.com" pureSshConfig;
assert lib.hasInfix "UserKnownHostsFile " pureSshConfig;
assert lib.hasInfix "github-known-hosts" pureSshConfig;
assert lib.hasInfix "StrictHostKeyChecking yes" pureSshConfig;
assert lib.hasInfix "UpdateHostKeys no" pureSshConfig;
assert !lib.hasInfix "accept-new" pureSshConfig;

assert !missingSecrets.system.autoUpgrade.enable;
assert missingSecrets.sops.secrets == { };
assert lib.any (lib.hasInfix "does not exist") missingSecrets.warnings;

assert
  !disabled.system.autoUpgrade.enable && disabled.sops.secrets == { } && disabled.warnings == [ ];
assert !disabledMissingSecrets.system.autoUpgrade.enable && disabledMissingSecrets.warnings == [ ];
assert hasFailedAssertion "custom.system.autoUpgrade.primaryRepo" badPrimary;
assert hasFailedAssertion "custom.system.autoUpgrade.deployKeys:" badSlug;
assert !hasFailedAssertion "custom.system.autoUpgrade.primaryRepo" badSlug;
assert hasFailedAssertion "custom.system.autoUpgrade.deployKeys must not be empty" emptyKeys;

pkgs.runCommand "auto-upgrade-option-combinations" { nativeBuildInputs = [ pkgs.openssh ]; } ''
  grep -q '^Host github-flake-0$' ${sshConfigPath}
  grep -q '^Host github-flake-1$' ${sshConfigPath}
  grep -q '^Host github.com$' ${sshConfigPath}
  grep -q '^  HostKeyAlias github.com$' ${sshConfigPath}
  grep -q '^  IdentityFile ${wallpaperSecret.path}$' ${sshConfigPath}
  grep -q '^  IdentityFile ${privateSecret.path}$' ${sshConfigPath}
  grep -q '^  StrictHostKeyChecking yes$' ${sshConfigPath}
  grep -q '^  UpdateHostKeys no$' ${sshConfigPath}
  ! grep -q 'accept-new' ${sshConfigPath}

  fingerprints="$(${lib.getExe' pkgs.openssh "ssh-keygen"} -lf ${../lib/github-known-hosts})"
  printf '%s\n' "$fingerprints" | grep -q 'SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU'
  printf '%s\n' "$fingerprints" | grep -q 'SHA256:p2QAMXNIC1TJYWeIOttrVc98/R1BUFWu3/LiyKgUfQM'
  printf '%s\n' "$fingerprints" | grep -q 'SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s'

  mkdir -p "$out"
''
