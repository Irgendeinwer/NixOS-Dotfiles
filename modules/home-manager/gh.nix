{
  lib,
  osConfig ? null,
  ...
}:
let
  isContainer =
    if osConfig != null then (osConfig.custom.system.container.enable or false) else false;
in
{
  programs.gh = {
    enable = lib.mkDefault (!isContainer);
    gitCredentialHelper.enable = false;
    settings = {
      git_protocol = "ssh";
      prompt = "enabled";
    };
  };
}
