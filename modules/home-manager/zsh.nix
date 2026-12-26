{ config, lib, ... }:
{
  programs.zsh = {
    enable = true;
    enableCompletion = true;
    autosuggestion.enable = true;
    syntaxHighlighting.enable = true;

    shellAliases = {
      config = "cd ~/dotfiles/ && nvim hosts/$HOST/configuration.nix";
      hconfig = "cd ~/dotfiles/ && nvim hosts/$HOST/hardware-configuration.nix";
      flake = "cd ~/dotfiles/ && nvim flake.nix";
      home = "cd ~/dotfiles/ && nvim hosts/$HOST/home.nix";
      hypr = "cd ~/dotfiles/ && nvim modules/home-manager/hypr/";

      # yt-dlp aliases
      dl-music = ''yt-dlp -f bestaudio -x --audio-format opus --add-metadata --parse-metadata "playlist_index:%(track_number)s" --embed-thumbnail -o "%(title)s.%(ext)s"'';
    };

    history = {
      size = 10000;
      path = "${config.xdg.dataHome}/zsh/history";
    };

    oh-my-zsh = {
      enable = true;
      plugins = [
        "git"
        "direnv"
      ];
      theme = "robbyrussell";
    };

    # Keep robbyrussell unchanged locally; prepend host/shell context only over SSH or inside a Nix shell.
    initContent = lib.mkOrder 1500 ''
      _junix_prompt_context() {
        local parts=""
        if [ -n "''${SSH_CONNECTION:-}" ] || [ -n "''${SSH_TTY:-}" ]; then
          parts+="%B%F{yellow}%n@%m%f%b "
        fi
        if [ -n "''${IN_NIX_SHELL:-}" ]; then
          parts+="%F{magenta}nix:''${IN_NIX_SHELL}%f "
        fi
        printf '%s' "$parts"
      }
      setopt PROMPT_SUBST
      PROMPT='$(_junix_prompt_context)'"$PROMPT"
    '';
  };
}
