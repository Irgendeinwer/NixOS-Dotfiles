{
  description = "Nixos config flake";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";

    nixos-hardware = {
      url = "github:NixOS/nixos-hardware";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-cachyos-kernel.url = "github:xddxdd/nix-cachyos-kernel/release";

    nixvim = {
      url = "github:nix-community/nixvim";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    zen-browser = {
      url = "github:0xc000022070/zen-browser-flake";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        home-manager.follows = "home-manager";
      };
    };

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    lanzaboote = {
      url = "github:nix-community/lanzaboote";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    plasma-manager = {
      url = "github:nix-community/plasma-manager";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        home-manager.follows = "home-manager";
      };
    };

    hermes-agent = {
      url = "github:NousResearch/hermes-agent";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        home-manager.follows = "home-manager";
      };
    };

    missnix = {
      url = "github:Irgendeinwer/MissNix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    wallpaper = {
      url = "git+ssh://git@github.com/Irgendeinwer/wallpaper.git";
      flake = false;
    };

    private = {
      url = "git+ssh://git@github.com/Irgendeinwer/nix-private.git";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nixos-hardware,
      ...
    }@inputs:
    let
      loadOverlays =
        dir:
        if builtins.pathExists dir then
          let
            files = builtins.attrNames (builtins.readDir dir);
            nixFiles = builtins.filter (name: builtins.match ".*\\.nix" name != null) files;
          in
          map (name: import (dir + "/${name}")) nixFiles
        else
          [ ];

      inherit (nixpkgs) lib;
      myOverlays = loadOverlays ./modules/overlays;
      missnixOverlays =
        if inputs ? missnix && inputs.missnix ? overlays.default then
          [ inputs.missnix.overlays.default ]
        else
          [ ];
      hasPrivate = inputs ? private;
      privateOverlays =
        if hasPrivate && inputs.private ? overlays.default then
          [ inputs.private.overlays.default ]
        else
          [ ];
      privateNixosModulesFor =
        name:
        if hasPrivate && inputs.private ? nixosModules then
          let
            mods = inputs.private.nixosModules;
          in
          lib.optional (mods ? default) mods.default ++ lib.optional (mods ? ${name}) mods.${name}
        else
          [ ];
      privateHomeModulesFor =
        name:
        if hasPrivate && inputs.private ? homeManagerModules then
          let
            mods = inputs.private.homeManagerModules;
          in
          lib.optional (mods ? default) mods.default ++ lib.optional (mods ? ${name}) mods.${name}
        else
          [ ];

      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      customScripts = import ./pkgs/scripts { inherit pkgs; };

      # Also feeds junixsrv's nightly pre-builds via allHosts.
      hostModuleLists = {
        junixos = [
          inputs.disko.nixosModules.disko
          ./hosts/junixos/disk-config.nix
          ./hosts/junixos/configuration.nix
          nixos-hardware.nixosModules.common-cpu-intel-cpu-only
          nixos-hardware.nixosModules.common-pc-ssd
        ];

        junixbook = [
          ./hosts/junixbook/configuration.nix
          nixos-hardware.nixosModules.common-cpu-intel
          nixos-hardware.nixosModules.common-pc-ssd
          nixos-hardware.nixosModules.common-pc-laptop # TLP power management
        ];

        junixsrv = [
          ./hosts/junixsrv/configuration.nix
        ];

        portals = [
          inputs.disko.nixosModules.disko
          ./hosts/portals/disk-config.nix
          ./hosts/portals/configuration.nix
          nixos-hardware.nixosModules.common-pc-ssd
          nixos-hardware.nixosModules.common-gpu-amd
        ];
      };

      # Keep host-specific modules explicit, while sharing the integrations
      # and Home Manager setup that every host needs.
      mkHost =
        name: hostModules:
        nixpkgs.lib.nixosSystem {
          specialArgs = {
            inherit inputs;
            allHosts = builtins.attrNames hostModuleLists;
          };
          modules = [
            { nixpkgs.overlays = myOverlays ++ missnixOverlays ++ privateOverlays; }
          ]
          ++ hostModules
          ++ privateNixosModulesFor name
          ++ [
            inputs.sops-nix.nixosModules.sops
            inputs.lanzaboote.nixosModules.lanzaboote
            inputs.home-manager.nixosModules.default
            (
              { config, ... }:
              {
                home-manager = {
                  useGlobalPkgs = true;
                  useUserPackages = true;
                  backupFileExtension = "backup";
                  extraSpecialArgs = { inherit inputs; };
                  sharedModules = privateHomeModulesFor name;
                  users.${config.custom.user} = import (./hosts + "/${name}/home.nix");
                };
              }
            )
            inputs.nixvim.nixosModules.nixvim
          ];
        };
    in
    {
      # `nix fmt` formats every .nix file in the repo with nixfmt
      formatter.${system} = pkgs.nixfmt-tree;

      packages.${system} =
        customScripts
        // {
          missnix = inputs.missnix.packages.${system}.default;
          without-userns = pkgs.callPackage ./pkgs/without-userns.nix { };
        }
        // (
          if hasPrivate && inputs.private ? packages.${system} then inputs.private.packages.${system} else { }
        );

      checks.${system} = {
        custom-scripts =
          let
            entries = lib.mapAttrsToList (name: path: { inherit name path; }) customScripts;
          in
          pkgs.linkFarm "custom-scripts-check" entries;

        nightly-runtime =
          pkgs.runCommand "nightly-runtime-tests"
            {
              nativeBuildInputs = with pkgs; [
                bash
                coreutils
                git
                gnugrep
                jq
              ];
            }
            ''
              export NIGHTLY_SUMMARY_HELPER=${./modules/services/scripts/nightly-summary.sh}
              export NIGHTLY_NOTIFY_HELPER=${./modules/services/scripts/nightly-notify.sh}
              export NIGHTLY_FINISH_HELPER=${./modules/services/scripts/nightly-finish.sh}
              export NIGHTLY_GCROOTS_HELPER=${./modules/services/scripts/nightly-gcroots.sh}
              export NIGHTLY_LOG_HELPER=${./modules/services/scripts/nightly-log.sh}
              export NIGHTLY_ACTIVATE_HELPER=${./modules/services/scripts/nightly-activate.sh}
              export NIGHTLY_SIGNALS_HELPER=${./modules/services/scripts/nightly-signals.sh}
              ${lib.getExe pkgs.bash} ${./tests/nightly-notify.sh}
              ${lib.getExe pkgs.bash} ${./tests/nightly-gcroots.sh}
              ${lib.getExe pkgs.bash} ${./tests/nightly-log.sh}
              ${lib.getExe pkgs.bash} ${./tests/nightly-flow.sh}
              mkdir -p "$out"
            '';

        remote-builder-mdns =
          pkgs.runCommand "remote-builder-mdns-tests" { nativeBuildInputs = [ pkgs.python3 ]; }
            ''
              export REMOTE_BUILDER_MDNS_HELPER=${./modules/nixos/scripts/remote-builder-mdns.py}
              python3 -B ${./tests/remote-builder-mdns.py}
              mkdir -p "$out"
            '';

        portal-status = pkgs.runCommand "portal-status-tests" { nativeBuildInputs = [ pkgs.python3 ]; } ''
          export PORTAL_STATUS_HELPER=${./modules/services/scripts/portal-status.py}
          python3 -B ${./tests/portal-status.py}
          mkdir -p "$out"
        '';

        plan-engine = pkgs.runCommand "plan-engine-tests" { nativeBuildInputs = [ pkgs.python3 ]; } ''
          export JUNIX_PLAN_DIR=${./pkgs/scripts/plan}
          export JUNIX_ROFI_LAYOUT=${./modules/home-manager/rofi/layout.rasi}
          python3 -B ${./tests/plan.py}
          mkdir -p "$out"
        '';

        container-options = import ./tests/container-options.nix {
          inherit nixpkgs pkgs system;
        };

        remote-builder-options = import ./tests/remote-builder-options.nix {
          inherit nixpkgs pkgs system;
          sopsModule = inputs.sops-nix.nixosModules.sops;
        };

        build-server-options = import ./tests/build-server-options.nix {
          inherit nixpkgs pkgs system;
          sopsModule = inputs.sops-nix.nixosModules.sops;
        };

        auto-upgrade-options = import ./tests/auto-upgrade-options.nix {
          inherit nixpkgs pkgs system;
          sopsModule = inputs.sops-nix.nixosModules.sops;
        };

        ssh-options = import ./tests/ssh-options.nix {
          inherit nixpkgs pkgs system;
          sopsModule = inputs.sops-nix.nixosModules.sops;
        };

        hardening-options = import ./tests/hardening-options.nix {
          inherit nixpkgs pkgs system;
        };

        dns-options = import ./tests/dns-options.nix {
          inherit nixpkgs pkgs system;
          sopsModule = inputs.sops-nix.nixosModules.sops;
        };

        plasma-options = import ./tests/plasma-options.nix {
          inherit
            inputs
            nixpkgs
            pkgs
            system
            ;
          sopsModule = inputs.sops-nix.nixosModules.sops;
        };

        desktop-options = import ./tests/desktop-options.nix {
          inherit nixpkgs pkgs self;
          sopsModule = inputs.sops-nix.nixosModules.sops;
        };
        file-manager-options = import ./tests/file-manager-options.nix {
          inherit
            inputs
            nixpkgs
            pkgs
            self
            ;
        };
        tailscale-options = import ./tests/tailscale-options.nix { inherit nixpkgs pkgs self; };
        syncthing-options = import ./tests/syncthing-options.nix { inherit nixpkgs pkgs self; };
        navidrome-options = import ./tests/navidrome-options.nix { inherit nixpkgs pkgs self; };
        portal-options = import ./tests/portal-options.nix {
          inherit nixpkgs pkgs self;
          sopsModule = inputs.sops-nix.nixosModules.sops;
        };
        planner-options = import ./tests/planner-options.nix {
          inherit nixpkgs pkgs self;
          sopsModule = inputs.sops-nix.nixosModules.sops;
        };
        missnix-options = import ./tests/missnix-options.nix {
          inherit
            inputs
            nixpkgs
            pkgs
            self
            ;
        };
        hermes-options = import ./tests/hermes-options.nix {
          inherit nixpkgs pkgs self;
          sopsModule = inputs.sops-nix.nixosModules.sops;
          hermesModule = inputs.hermes-agent.nixosModules.default;
        };
        standalone-home = import ./tests/standalone-home.nix { inherit inputs pkgs; };
        theme-options = import ./tests/theme-options.nix { inherit nixpkgs pkgs self; };
        zen-options = import ./tests/zen-options.nix { inherit inputs pkgs self; };

        without-userns-filter = pkgs.runCommandCC "without-userns-filter-test" { } ''
          "$CC" -O2 -Wall -Wextra -Werror ${./tests/without-userns.c} -o filter-probe
          ./filter-probe ${lib.getExe (pkgs.callPackage ./pkgs/without-userns.nix { })}
          mkdir -p "$out"
        '';
      };

      nixosConfigurations = lib.mapAttrs mkHost hostModuleLists;
    };
}
