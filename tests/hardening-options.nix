{
  nixpkgs,
  system,
  pkgs,
}:
let
  inherit (nixpkgs) lib;

  evalHardening =
    {
      enable ? true,
      defaultDomain ? "translated",
      lockdownEmergencyShell ? false,
    }:
    (lib.nixosSystem {
      inherit system;
      modules = [
        ../modules/nixos/hardening.nix
        {
          networking.hostName = "hardening-test";
          system.stateVersion = "27.05";
          # Upstream defaults this to false; set a baseline so lockdown's
          # mkForce false is tested against an enabled emergency shell.
          boot.initrd.systemd.emergencyAccess = lib.mkDefault true;
          custom.system.security.hardening = {
            inherit enable lockdownEmergencyShell;
            iommu.defaultDomain = defaultDomain;
          };
        }
      ];
    }).config;

  disabled = evalHardening { enable = false; };
  disabledLockdown = evalHardening {
    enable = false;
    lockdownEmergencyShell = true;
  };
  defaults = evalHardening { };
  lockdown = evalHardening { lockdownEmergencyShell = true; };
  passthrough = evalHardening { defaultDomain = "passthrough"; };
  passthroughLockdown = evalHardening {
    defaultDomain = "passthrough";
    lockdownEmergencyShell = true;
  };

  iommuParams =
    cfg:
    lib.filter (
      p: lib.hasPrefix "iommu" p || lib.hasPrefix "amd_iommu=" p || lib.hasPrefix "intel_iommu=" p
    ) cfg.boot.kernelParams;
  passthroughParams = cfg: lib.filter (lib.hasPrefix "iommu.passthrough=") cfg.boot.kernelParams;
in
assert iommuParams disabled == [ ];
assert !disabled.services.hardware.bolt.enable;
assert disabledLockdown.boot.initrd.systemd.emergencyAccess;
assert iommuParams disabledLockdown == [ ];

assert defaults.custom.system.security.hardening.iommu.defaultDomain == "translated";
assert
  iommuParams defaults == [
    "intel_iommu=on"
    "amd_iommu=force_isolation"
    "iommu=force"
    "iommu.strict=1"
    "iommu.passthrough=0"
  ];
assert passthroughParams defaults == [ "iommu.passthrough=0" ];
assert !(lib.elem "iommu=pt" defaults.boot.kernelParams);
assert !(lib.elem "boot.panic_on_fail" defaults.boot.kernelParams);
assert defaults.boot.initrd.systemd.emergencyAccess;
assert defaults.services.hardware.bolt.enable;
assert defaults.networking.networkmanager.wifi.macAddress == "stable";
assert defaults.boot.kernel.sysctl."kernel.kptr_restrict" == 2;
assert defaults.boot.kernel.sysctl."kernel.dmesg_restrict" == 1;
assert defaults.boot.kernel.sysctl."kernel.kexec_load_disabled" == 1;
assert defaults.boot.kernel.sysctl."kernel.unprivileged_bpf_disabled" == 1;
assert defaults.boot.kernel.sysctl."net.core.bpf_jit_harden" == 2;
assert defaults.boot.kernel.sysctl."kernel.yama.ptrace_scope" == 1;

assert !lockdown.boot.initrd.systemd.emergencyAccess;
assert
  lib.elem "boot.panic_on_fail" lockdown.boot.kernelParams
  && lib.elem "panic=10" lockdown.boot.kernelParams;
assert passthroughParams lockdown == [ "iommu.passthrough=0" ];

assert passthrough.custom.system.security.hardening.iommu.defaultDomain == "passthrough";
assert
  iommuParams passthrough == [
    "intel_iommu=on"
    "amd_iommu=force_isolation"
    "iommu=force"
    "iommu.strict=1"
    "iommu.passthrough=1"
  ];
assert passthroughParams passthrough == [ "iommu.passthrough=1" ];
assert !(lib.elem "iommu.passthrough=0" passthrough.boot.kernelParams);
assert !(lib.elem "iommu=pt" passthrough.boot.kernelParams);
assert passthrough.services.hardware.bolt.enable;
assert passthrough.networking.networkmanager.wifi.macAddress == "stable";
assert passthrough.boot.kernel.sysctl == defaults.boot.kernel.sysctl;
assert passthrough.boot.initrd.systemd.emergencyAccess;

assert !passthroughLockdown.boot.initrd.systemd.emergencyAccess;
assert passthroughParams passthroughLockdown == [ "iommu.passthrough=1" ];
assert !(lib.elem "iommu.passthrough=0" passthroughLockdown.boot.kernelParams);
assert
  lib.elem "boot.panic_on_fail" passthroughLockdown.boot.kernelParams
  && lib.elem "panic=10" passthroughLockdown.boot.kernelParams;

pkgs.runCommand "hardening-option-combinations" { } ''
  mkdir -p "$out"
''
