{ lib }:
rec {
  validGithubRepo =
    repo:
    let
      parts = lib.splitString "/" repo;
      validSegment = seg: seg != "." && seg != ".." && !(lib.hasPrefix "." seg);
    in
    builtins.match "[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+" repo != null
    && !(lib.hasSuffix ".git" repo)
    && lib.all validSegment parts;

  sanitizeRepoName = repo: builtins.replaceStrings [ "/" "." "-" ] [ "_" "_" "_" ] repo;

  knownHostsFile = ./github-known-hosts;

  # HostKeyAlias makes per-repo aliases match `github.com` entries in the pinned
  # store known_hosts instead of falling back to TOFU under each alias name.
  # UpdateHostKeys=no avoids writes to the read-only store file.
  mkSshHostBlock = host: keyPath: ''
    Host ${host}
      HostName github.com
      HostKeyAlias github.com
      User git
      IdentityFile ${keyPath}
      IdentitiesOnly yes
      IdentityAgent none
      BatchMode yes
      UserKnownHostsFile ${knownHostsFile}
      StrictHostKeyChecking yes
      UpdateHostKeys no
  '';

  # GitHub accepts the first matching deploy key offered on github.com, so each
  # private repository needs its own host alias paired with a Git insteadOf rule.
  mkSshConfig =
    {
      entries,
      defaultKeyPath,
    }:
    lib.concatStringsSep "\n" (
      (map (entry: mkSshHostBlock entry.alias entry.keyPath) entries)
      ++ [ (mkSshHostBlock "github.com" defaultKeyPath) ]
    );

  mkGitRewritePairs =
    entries:
    lib.concatMap (entry: [
      {
        key = "url.ssh://git@${entry.alias}/${entry.repo}.insteadOf";
        value = "ssh://git@github.com/${entry.repo}";
      }
      {
        key = "url.ssh://git@${entry.alias}/${entry.repo}.insteadOf";
        value = "git@github.com:${entry.repo}";
      }
    ]) entries;

  mkGitEnvShell =
    entries:
    let
      pairs = mkGitRewritePairs entries;
    in
    lib.concatStringsSep " " (
      [ "GIT_CONFIG_COUNT=${lib.escapeShellArg (toString (builtins.length pairs))}" ]
      ++ lib.concatLists (
        lib.imap0 (i: pair: [
          "GIT_CONFIG_KEY_${toString i}=${lib.escapeShellArg pair.key}"
          "GIT_CONFIG_VALUE_${toString i}=${lib.escapeShellArg pair.value}"
        ]) pairs
      )
    );

  mkGitEnvironment =
    {
      entries,
      sshConfigFile,
    }:
    let
      pairs = mkGitRewritePairs entries;
    in
    {
      GIT_CONFIG_COUNT = toString (builtins.length pairs);
      GIT_SSH_COMMAND = "ssh -F ${sshConfigFile}";
      NIX_SSHOPTS = "-F ${sshConfigFile}";
    }
    // builtins.listToAttrs (
      lib.concatLists (
        lib.imap0 (i: pair: [
          {
            name = "GIT_CONFIG_KEY_${toString i}";
            value = pair.key;
          }
          {
            name = "GIT_CONFIG_VALUE_${toString i}";
            inherit (pair) value;
          }
        ]) pairs
      )
    );
}
