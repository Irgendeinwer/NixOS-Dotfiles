{
  config,
  lib,
  pkgs,
  ...
}:
let
  secretsDir = ../../secrets;
  hostSecretsFile = secretsDir + "/${config.networking.hostName}.yaml";
  commonSecretsFile = secretsDir + "/common.yaml";
  hasGithubToken =
    builtins.pathExists commonSecretsFile
    && lib.any (lib.hasPrefix "github_token:") (
      lib.splitString "\n" (builtins.readFile commonSecretsFile)
    );
in
{
  warnings = lib.optional (!hasGithubToken) (
    "modules/nixos/sops.nix: ${toString commonSecretsFile} does not define github_token; "
    + "Nix GitHub access-tokens stays disabled until it is added."
  );

  sops = {
    defaultSopsFormat = "yaml";

    # Use host SSH key as age identity
    age = {
      sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];
    };

    # Choose host-specific secret file if it exists, otherwise common
    defaultSopsFile =
      if builtins.pathExists hostSecretsFile then
        hostSecretsFile
      else if builtins.pathExists commonSecretsFile then
        commonSecretsFile
      else
        null;

    secrets = lib.mkIf hasGithubToken {
      github_token.sopsFile = commonSecretsFile;
    };

    # Render with explicit nix.conf syntax so a raw token cannot break nix CLI parsing.
    templates = lib.mkIf hasGithubToken {
      "nix-access-tokens.conf" = {
        owner = config.custom.user;
        mode = "0400";
        content = ''
          access-tokens = github.com=${config.sops.placeholder.github_token}
        '';
      };
    };
  };

  nix.extraOptions = lib.mkIf hasGithubToken ''
    !include ${config.sops.templates."nix-access-tokens.conf".path}
  '';

  # Make sops CLI available on the system
  environment.systemPackages = with pkgs; [
    sops
    age
    ssh-to-age
  ];
}
