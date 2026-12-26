{
  config,
  lib,
  osConfig ? null,
  pkgs,
  ...
}:
let
  toolsEnabled = if osConfig != null then (osConfig.custom.desktop.tools.enable or false) else true;
  p = config.custom.theme.palette;
in
lib.mkIf toolsEnabled {
  programs.yazi = {
    enable = true;
    enableZshIntegration = true;
    shellWrapperName = "y";

    extraPackages = with pkgs; [
      fd
      ffmpeg
      fzf
      imagemagick
      jq
      poppler-utils
      resvg
      _7zz
      ripgrep
      unar
    ];

    settings = {
      mgr = {
        ratio = [
          1
          3
          4
        ];
        sort_by = "natural";
        sort_dir_first = true;
        sort_sensitive = false;
        linemode = "size";
        show_hidden = false;
        show_symlink = true;
        scrolloff = 5;
        mouse_events = [
          "click"
          "scroll"
          "touch"
        ];
        title_format = "yazi: {cwd}";
      };

      preview = {
        max_width = 1600;
        max_height = 1200;
        image_filter = "lanczos3";
        image_quality = 80;
        image_delay = 20;
      };

      opener = {
        edit = [
          {
            run = "\${EDITOR:-nvim} %s";
            block = true;
            desc = "Edit in $EDITOR";
            for = "unix";
          }
        ];
        open = [
          {
            run = "xdg-open %s";
            orphan = true;
            desc = "Open";
            for = "unix";
          }
        ];
      };

      open.prepend_rules = [
        {
          mime = "**/text/*";
          use = [
            "edit"
            "reveal"
          ];
        }
        {
          mime = "**/application/{json,toml,xml,x-shellscript}";
          use = [
            "edit"
            "reveal"
          ];
        }
        {
          mime = "**/application/pdf";
          use = [
            "open"
            "reveal"
          ];
        }
        {
          mime = "**/{image,audio,video}/*";
          use = [
            "open"
            "reveal"
          ];
        }
      ];
    };

    keymap.mgr.prepend_keymap = [
      {
        on = [
          "g"
          "f"
        ];
        run = "cd ~/dotfiles";
        desc = "Go to dotfiles";
      }
      {
        on = [
          "g"
          "D"
        ];
        run = "cd ~/Documents";
        desc = "Go to Documents";
      }
      {
        on = [
          "g"
          "m"
        ];
        run = "cd ~/music";
        desc = "Go to music";
      }
      {
        on = [
          "g"
          "p"
        ];
        run = "cd ~/Screenshots";
        desc = "Go to Screenshots";
      }
    ];

    theme = {
      mgr = {
        cwd = {
          fg = p.aqua;
          bold = true;
        };
        find_keyword = {
          fg = p.yellow;
          bold = true;
          underline = true;
        };
        find_position = {
          fg = p.purple;
          bold = true;
        };
        symlink_target = {
          fg = p.grey1;
          italic = true;
        };
        marker_copied = {
          fg = p.green;
          bg = p.green;
        };
        marker_cut = {
          fg = p.red;
          bg = p.red;
        };
        marker_marked = {
          fg = p.blue;
          bg = p.blue;
        };
        marker_selected = {
          fg = p.accent;
          bg = p.accent;
        };
        marker_symbol = "┃";
        count_copied = {
          fg = p.bg0;
          bg = p.green;
          bold = true;
        };
        count_cut = {
          fg = p.bg0;
          bg = p.red;
          bold = true;
        };
        count_selected = {
          fg = p.bg0;
          bg = p.accent;
          bold = true;
        };
        border_symbol = "│";
        border_style = {
          fg = p.bg3;
        };
      };

      indicator = {
        parent = {
          fg = p.fg0;
          bg = p.bg1;
        };
        current = {
          fg = p.fg1;
          bg = p.bg3;
          bold = true;
        };
        preview = {
          underline = true;
        };
        padding = {
          open = " ";
          close = " ";
        };
      };

      tabs = {
        active = {
          fg = p.bg0;
          bg = p.accent;
          bold = true;
        };
        inactive = {
          fg = p.grey2;
          bg = p.bg1;
        };
        sep_inner = {
          open = "";
          close = "";
        };
        sep_outer = {
          open = "";
          close = "";
        };
      };

      mode = {
        normal_main = {
          fg = p.bg0;
          bg = p.accent;
          bold = true;
        };
        normal_alt = {
          fg = p.fg0;
          bg = p.bg3;
        };
        select_main = {
          fg = p.bg0;
          bg = p.aqua;
          bold = true;
        };
        select_alt = {
          fg = p.fg0;
          bg = p.bg3;
        };
        unset_main = {
          fg = p.bg0;
          bg = p.red;
          bold = true;
        };
        unset_alt = {
          fg = p.fg0;
          bg = p.bg3;
        };
      };

      status = {
        overall = {
          fg = p.fg0;
          bg = p.bg1;
        };
        sep_left = {
          open = "";
          close = "";
        };
        sep_right = {
          open = "";
          close = "";
        };
        perm_sep = {
          fg = p.grey0;
        };
        perm_type = {
          fg = p.aqua;
        };
        perm_read = {
          fg = p.yellow;
        };
        perm_write = {
          fg = p.red;
        };
        perm_exec = {
          fg = p.green;
        };
        progress_label = {
          fg = p.fg1;
          bold = true;
        };
        progress_normal = {
          fg = p.accent;
          bg = p.bg3;
        };
        progress_error = {
          fg = p.red;
          bg = p.bg3;
        };
      };

      which = {
        mask = {
          bg = p.bg_dim;
        };
        cand = {
          fg = p.accent;
          bold = true;
        };
        rest = {
          fg = p.grey1;
        };
        desc = {
          fg = p.fg0;
        };
        separator = "  ";
        separator_style = {
          fg = p.bg5;
        };
      };

      confirm = {
        border = {
          fg = p.bg5;
        };
        title = {
          fg = p.accent;
          bold = true;
        };
        content = {
          fg = p.fg0;
        };
        btn_yes = {
          fg = p.bg0;
          bg = p.accent;
          bold = true;
        };
        btn_no = {
          fg = p.fg0;
          bg = p.bg3;
        };
      };

      input = {
        border = {
          fg = p.accent;
        };
        title = {
          fg = p.fg1;
        };
        value = {
          fg = p.fg0;
        };
        selected = {
          bg = p.bg3;
          fg = p.fg1;
        };
      };

      pick = {
        border = {
          fg = p.bg5;
        };
        active = {
          fg = p.accent;
          bold = true;
        };
        inactive = {
          fg = p.fg0;
        };
      };

      spot = {
        border = {
          fg = p.bg5;
        };
        title = {
          fg = p.accent;
          bold = true;
        };
        tbl_col = {
          fg = p.grey2;
        };
        tbl_cell = {
          fg = p.fg0;
          bg = p.bg3;
        };
      };

      notify = {
        title_info = {
          fg = p.aqua;
        };
        title_warn = {
          fg = p.yellow;
        };
        title_error = {
          fg = p.red;
        };
      };

      tasks = {
        border = {
          fg = p.bg5;
        };
        title = {
          fg = p.accent;
          bold = true;
        };
        hovered = {
          fg = p.fg1;
          bg = p.bg3;
        };
      };

      cmp = {
        border = {
          fg = p.bg5;
        };
        active = {
          fg = p.bg0;
          bg = p.accent;
        };
        inactive = {
          fg = p.fg0;
        };
      };

      help = {
        on = {
          fg = p.accent;
        };
        run = {
          fg = p.aqua;
        };
        desc = {
          fg = p.grey2;
        };
        hovered = {
          bg = p.bg3;
          fg = p.fg1;
        };
        footer = {
          fg = p.bg0;
          bg = p.fg0;
        };
      };

      filetype.rules = [
        {
          mime = "**/image/*";
          fg = p.purple;
        }
        {
          mime = "**/{audio,video}/*";
          fg = p.orange;
        }
        {
          mime = "**/application/{zip,rar,7z*,tar,gzip,xz,zstd,bzip*,lzma,x-tar,x-7z-compressed}";
          fg = p.red;
        }
        {
          mime = "**/application/pdf";
          fg = p.yellow;
        }
        {
          url = "*";
          is = "exec";
          fg = p.green;
        }
        {
          url = "*";
          is = "orphan";
          fg = p.red;
          crossed = true;
        }
        {
          url = "*";
          is = "link";
          fg = p.grey1;
          italic = true;
        }
        {
          url = "*/";
          fg = p.blue;
          bold = true;
        }
      ];
    };
  };
}
