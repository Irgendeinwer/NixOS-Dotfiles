# Contributing

Rules for working in this repository, for humans and coding agents.
Keep changes small, consistent with the existing structure, and verified.

## Ground rules

- Flakes only see git-tracked files: `git add` new files before evaluating.
- Format all Nix code with the repo formatter (`nix fmt`); CI rejects unformatted files.
- Before committing, formatting/linting must pass and all hosts and checks must evaluate:
  - `nix fmt -- --ci`
  - `nix build .#nixosConfigurations.<host>.config.system.build.toplevel --dry-run` (for `junixos`, `junixbook`, `junixsrv`, `portals`), plus `.#nixosConfigurations.junixsrv.config.system.build.tarball --dry-run`
  - `nix flake check --no-build`
  - All `.#checks.x86_64-linux.*` targets (built sequentially to bound memory, matching `.github/actions/verify-flake/action.yml`): `nix eval --raw .#checks.x86_64-linux --apply 'cs: builtins.concatStringsSep "\n" (builtins.attrNames cs)' | while IFS= read -r c; do nix build ".#checks.x86_64-linux.$c" --no-link; done`
  - The static checks in `.github/workflows/lint.yml` (`statix`, `deadnix`, `actionlint`, `zizmor`, `shellcheck`, `ruff`)
- Prefer packages from nixpkgs; do not vendor, download or version-pin upstream tools without a concrete reason.
- Use sops-encrypted files under `secrets/` for new secrets.

## Modules

- Custom options live under `custom.<domain>.<feature>` (domains: `system`, `desktop`, `hardware`, `services`, `theme`, `audio`). See [docs/options.md](docs/options.md) for their scopes and exceptions.
- Feature modules generally expose `options.custom.<...>.enable` (default off); preserve and document deliberate default-on or derived defaults. A nested name alone does not imply a parent gate.
- `modules/nixos/`, `modules/services/` and `modules/home-manager/` are scanned recursively for `.nix` files. These modules are auto-imported and must be safe on every host. The scanner skips every `default.nix` and symlink. Keep pure data and helpers outside scanned directories.
- Put explicitly imported, opt-in configurations under `modules/profiles/`. Use `<name>.nix` for single-file profiles and `<name>/default.nix` alongside related files for multi-file profiles. Do not create top-level directories under `modules/` for individual applications or desktop environments.
- Host files (`hosts/<host>/`) contain only toggles and host-specific facts. Shared behaviour belongs in `modules/`; refer to the host through options, not by importing host files.
- Home Manager modules read host toggles through `osConfig` where behaviour depends on them; standalone Home Manager (no `osConfig`) must still evaluate with its documented defaults.
- Themed programs take their colours from `custom.theme.palette`; do not add hardcoded theme colours. A palette override must contain all required roles and 16 ANSI entries.
- Whatever a feature toggle installs or opens, its consumers respect the same toggle: autostarts, firewall ports and dependent config live behind it too.
- Existing application data needs a read-only preflight before Home Manager's
  write boundary, a `DRY_RUN`-aware mutation phase, collision-safe recovery and
  appropriate application locking. Pin externally fetched assets and document
  any runtime update path. For Zen, follow [docs/zen-browser.md](docs/zen-browser.md)
  before activating.

## Commits

- Format: `<type>([scope][/sub-scope]): <subject>`
- Types: `feat`, `fix`, `style`, `refactor`, `chore`, `pkg`, `revert`, `meta`.
- Common scopes: `nixos`, `services[/name]`, `hm[/area]`, `host/<host>`, `nixvim`, `flake`, `pkgs`. Omit the scope only for truly global changes.
- Imperative mood, lowercase subject, no trailing period, concise.
- One logical change per commit. Keep history linear and clean: amend or rewrite unmerged commits instead of stacking fixups on top of mistakes.
