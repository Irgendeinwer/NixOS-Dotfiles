_: prev:
let
  inherit (prev) lib;
  version = "0.6.1";
in
{
  # Temporary until nixpkgs#606604 (xone 0.6.2) reaches nixos-unstable.
  # Overrides pkgs.linuxPackages_latest.xone (portals); junixos uses
  # nix-cachyos-kernel's own nixpkgs pin (see modules/nixos/kernel.nix).
  linuxPackages_latest = prev.linuxPackages_latest.extend (
    _: kpPrev: {
      xone =
        if lib.versionOlder kpPrev.xone.version version then
          kpPrev.xone.overrideAttrs {
            inherit version;
            src = prev.fetchFromGitHub {
              owner = "dlundqvist";
              repo = "xone";
              rev = "v${version}";
              # From gabrielaguiar96's comment on nixpkgs#606604; verify on build.
              hash = "sha256-fSxR+lW9yH1CElmBn95wKSxJcXIxQgpsTzxrglc09rU=";
            };
          }
        else
          throw "modules/overlays/xone.nix: upstream linuxPackages_latest.xone is now ${kpPrev.xone.version}; remove this temporary overlay (nixpkgs#606604).";
    }
  );
}
