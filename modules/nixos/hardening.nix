{
  config,
  lib,
  ...
}:
let
  cfg = config.custom.system.security.hardening;
in
{
  options.custom.system.security.hardening = {
    enable = lib.mkEnableOption "System security hardening (IOMMU protection, kernel pointer protection, stable MAC randomization)";

    iommu.defaultDomain = lib.mkOption {
      type = lib.types.enum [
        "translated"
        "passthrough"
      ];
      default = "translated";
      description = ''
        Default IOMMU domain for trusted devices when hardening is enabled.
        "translated" emits `iommu.passthrough=0` so trusted devices use DMA
        translation; "passthrough" emits `iommu.passthrough=1` instead (never
        both) so trusted devices use identity mappings by default. Group
        isolation (`amd_iommu=force_isolation`), synchronous TLB invalidation
        (`iommu.strict=1`), and translated, bounce-buffered domains for
        untrusted devices stay active in both modes. Only use "passthrough"
        on hosts whose hardware faults under translated DMA, such as Radeon
        dGPUs failing PSP firmware init in translated AMD-Vi v2 domains.
      '';
    };

    lockdownEmergencyShell = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Disable emergency rescue shells in initrd (reboots on boot failure instead of opening a root shell). Only enable after LUKS/Lanzaboote rollout is validated.";
    };
  };

  config = lib.mkIf cfg.enable {
    # 1. IOMMU enablement, device isolation & default DMA domain (Intel VT-d & AMD-Vi)
    boot.kernelParams = [
      "intel_iommu=on"
      "amd_iommu=force_isolation"
      "iommu=force"
      "iommu.strict=1"
      (if cfg.iommu.defaultDomain == "passthrough" then "iommu.passthrough=1" else "iommu.passthrough=0")
    ]
    ++ lib.optionals cfg.lockdownEmergencyShell [
      "boot.panic_on_fail"
      "panic=10"
    ];

    # Explicitly lock down emergency shell only when requested (never force unauthenticated access)
    boot.initrd.systemd.emergencyAccess = lib.mkIf cfg.lockdownEmergencyShell (lib.mkForce false);

    # 2. Thunderbolt / USB4 DMA device authorization
    services.hardware.bolt.enable = true;

    # 3. Kernel hardening & pointer restriction
    # Note: We avoid 'security.protectKernelImage = true' because it injects 'nohibernate'
    # which breaks suspend-then-hibernate. We configure the sysctls directly instead.
    boot.kernel.sysctl = {
      # Hide kernel pointers from unprivileged users
      "kernel.kptr_restrict" = 2;

      # Restrict dmesg buffer access to root
      "kernel.dmesg_restrict" = 1;

      # Disable kexec (prevents live kernel replacement attacks)
      "kernel.kexec_load_disabled" = 1;

      # Restrict unprivileged eBPF & harden JIT
      "kernel.unprivileged_bpf_disabled" = 1;
      "net.core.bpf_jit_harden" = 2;

      # Restrict ptrace scope to parent processes
      "kernel.yama.ptrace_scope" = 1;
    };

    # 4. Connection-stable MAC Address Randomization
    # 'stable' derives a unique pseudorandom MAC per connection profile (stable-id + host secret),
    # preventing cross-network tracking without causing DHCP lease instability on reconnects.
    networking.networkmanager.wifi.macAddress = "stable";
  };
}
