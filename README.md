<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/readme/header-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="assets/readme/header-light.svg">
  <img alt="NixOS Dotfiles" src="assets/readme/header-dark.svg">
</picture>

Personal NixOS, Home Manager and Nixvim flake on `nixos-unstable` (`x86_64-linux`,
Lix, sops-nix). Host files only set hardware facts, disko layouts and
`custom.*` toggles; shared defaults live in `modules/` and are scanned by
directory. See [docs/options.md](docs/options.md) for the full option list.

## Hosts

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/readme/hosts-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="assets/readme/hosts-light.svg">
  <img alt="junixsrv runs Harmonia and serves builds to junixos, junixbook and portals" src="assets/readme/hosts-dark.svg">
</picture>

`junixsrv` builds every host in `hostModuleLists` (`flake.nix`) and serves them
from its Harmonia binary cache to the other machines.

## Theme

`custom.theme.palette` defaults to Gruvbox Material Mix dark medium in
`modules/theme/`. The console, Neovim, Kitty, GTK, rofi, mako, Hyprland and the
web portal all read from it; a host can swap in any complete palette.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/readme/palette-dark.svg">
  <source media="(prefers-color-scheme: light)" srcset="assets/readme/palette-light.svg">
  <img alt="Gruvbox Material Mix accent hex values and neutral attribute names" src="assets/readme/palette-dark.svg">
</picture>

## Layout

```
.
├── flake.nix         # Inputs, hostModuleLists, checks, packages
├── hosts/            # Hardware config, disko layout, custom.* toggles
├── lib/              # Module scanner and shared helpers
├── modules/          # nixos, services, home-manager, profiles, nixvim, overlays, theme
├── pkgs/             # listen, zip2opus, lrclib-upload, plan, without-userns
├── scripts/          # Host provisioning helpers (hermes-box)
├── tests/            # Option evaluations and runtime checks
├── secrets/          # sops-nix files (.sops.yaml)
├── assets/           # Certs, audio IRs, presets, icons
└── docs/             # Notes and reinstall steps
```

## Usage

Keep the checkout in `~/dotfiles`; some scripts assume that path. Evaluating
the flake needs SSH access to the private `wallpaper` and `nix-private` inputs.
Back up your browser profile before enabling Zen profile adoption.

```bash
git clone <repo-url> ~/dotfiles
cd ~/dotfiles

nh os switch
nh os switch -H junixsrv --target-host root@junixsrv.local

nix fmt
nix flake check
nix build .#checks.x86_64-linux.desktop-options

nix run .#listen
```

## Docs

[Options](docs/options.md) · [Portal & PKI](docs/portal.md) ·
[Planner](docs/planner.md) · [Hermes](docs/hermes.md) ·
[Zen Browser](docs/zen-browser.md) · [Tailscale](docs/tailscale.md) ·
[portals](docs/portals.md) · [Recovery](docs/recovery.md) ·
[Contributing](CONTRIBUTING.md) · [AGENTS.md](AGENTS.md)
