# portals

Install, display and update runbook for `portals` (KDE Plasma 6 on Wayland,
unencrypted Btrfs via disko, key-only SSH on `portals.local`, boot-staged
updates from `main`). Feature selection lives in `hosts/portals/`.

`plasma-manager` runs with `overrideConfig = false`: declared settings
(wallpaper, no idle lock/blank/suspend) are applied while other changes made
in System Settings survive rebuilds. Zen Browser is not managed by Nix here.

## First installation

### 1. Set the disk and pre-generate the host key

On any machine with `nix` (e.g. `junixos` or the installer):

```bash
# Pick the real disk from `ls -l /dev/disk/by-id/` in the installer and replace
# `/dev/disk/by-id/nvme-CHANGE-ME` in hosts/portals/disk-config.nix.

# Pre-generate an ed25519 host key so sops works on the very first boot.
# /etc/ssh must stay 0755 (nixos-anywhere preserves directory modes, and
# setup-etc.pl does not chmod existing dirs) so users can read ssh_config and
# ssh_known_hosts; only the private key is 0600.
install -d -m 0755 /tmp/portals-install/etc/ssh
ssh-keygen -t ed25519 -N "" -C "root@portals" \
  -f /tmp/portals-install/etc/ssh/ssh_host_ed25519_key
chmod 0600 /tmp/portals-install/etc/ssh/ssh_host_ed25519_key
nix run nixpkgs#ssh-to-age < /tmp/portals-install/etc/ssh/ssh_host_ed25519_key.pub
```

Put that `age1...` key in `.sops.yaml`:

- replace `# - &host_portals age1...` with `- &host_portals age1...`
- uncomment `# - *host_portals` under `secrets/common\\.yaml$` and
  `secrets/portals\\.yaml$` (and optionally `secrets/users/[^/]+\\.yaml$`; Home
  Manager sops uses the user's own age key copied below).

On a machine holding your user age key (`~/.config/sops/age/keys.txt`):

```bash
sops updatekeys secrets/common.yaml
```

### 2. Prepare `secrets/portals.yaml` (auto-updates, optional at install time)

`custom.system.autoUpgrade` reads read-only GitHub deploy keys so root can
fetch the private `wallpaper` and `nix-private` flake inputs without an SSH
agent. Reuse the same read-only deploy keys configured for CI/junixsrv (or
create dedicated ones under each repo's *Settings → Deploy keys*, read-only):

```bash
sops secrets/portals.yaml
```

```yaml
wallpaper_deploy_key: |
  -----BEGIN OPENSSH PRIVATE KEY-----
  ...read-only deploy key for Irgendeinwer/wallpaper...
  -----END OPENSSH PRIVATE KEY-----
nix_private_deploy_key: |
  -----BEGIN OPENSSH PRIVATE KEY-----
  ...read-only deploy key for Irgendeinwer/nix-private...
  -----END OPENSSH PRIVATE KEY-----
```

You can install without `secrets/portals.yaml` and add it later: evaluation
then emits a warning and leaves `system.autoUpgrade.enable = false`. If you
create it before installing with `--flake .#portals`, at least `git add` it
(preferably commit and push): flakes ignore untracked files, which would
silently install with auto-updates disabled.

Once present, root gets `auto_upgrade_Irgendeinwer_wallpaper` and
`auto_upgrade_Irgendeinwer_nix_private` (`0400`), `nixos-upgrade` rewrites each
repo to its own SSH host alias against GitHub's pinned host keys
(`lib/github-known-hosts`), and the `preStart` guard fails cleanly with a
journal message if either key is empty or not yet decryptable.

Also copy your user age key into the staging tree for Home Manager sops
(`user_ssh_key` -> `~/.ssh/id_ed25519`) before installing. Keep `/home` at
`0755` and the user home at `0700` (matching NixOS `homeMode`):

```bash
install -d -m 0755 /tmp/portals-install/home
install -d -m 0700 /tmp/portals-install/home/irgendeinwer \
  /tmp/portals-install/home/irgendeinwer/.config/sops/age
install -m 0600 ~/.config/sops/age/keys.txt \
  /tmp/portals-install/home/irgendeinwer/.config/sops/age/keys.txt
```

Commit and push so remote evaluation sees the disk ID, `.sops.yaml` and
rekeyed secrets.

### 3. Install from the NixOS installer with nixos-anywhere

Boot the NixOS installer on `portals`, set a temporary password (`passwd`) or
SSH key so it is reachable, then run from a machine that can read the private
flake inputs (private repos cannot be fetched from an unauthenticated installer
without copying keys, so build locally):

```bash
nix run github:nix-community/nixos-anywhere -- \
  --flake .#portals \
  --target-host nixos@<installer-ip> \
  --build-on local \
  --extra-files /tmp/portals-install \
  --chown /home/irgendeinwer 1000:100
```

`--chown` applies recursively; `1000:100` matches the pinned primary-user UID in
`modules/nixos/base.nix` and NixOS's `users` group GID.

`--build-on local` builds on the machine running `nixos-anywhere`, using that
machine's substituters and builders (such as `junixsrv` when run from
`junixos`), then copies the closure to the installer. Rebuilds running on
`portals` itself only use `junixsrv`'s Harmonia cache and remote offload after
first boot, once `common.yaml` decrypts on `portals`.

After `portals` boots and you have checked `/run/secrets/`,
delete the staging tree from the deployer: it holds the host SSH
private key and a copy of your user age key.

```bash
rm -rf /tmp/portals-install
```

After installation, on `portals` generate the real hardware configuration and
strip disko-managed mounts before replacing
`hosts/portals/hardware-configuration.nix`:

```bash
sudo nixos-generate-config --show-hardware-config > /tmp/hw.nix
# Delete all fileSystems.* and swapDevices entries (disko owns them).
# Keep hardware.cpu.{intel,amd}.updateMicrocode and boot.kernelModules, then
# copy the result into hosts/portals/hardware-configuration.nix.
```

## DNS

`portals` leaves `custom.system.dns.dnscrypt` off (only `junixos` enables it),
so public DNS comes from DHCP via NetworkManager's default `dns` handling.
`resolved` stays off, which keeps `remote-builder`'s `junixsrv.local` +
`*.junixsrv.internal` `/etc/hosts` sync active. `custom.system.dns.mdns.enable`
enables IPv4 mDNS NSS lookup for LAN peers such as `junixos.local`, independently
of dnscrypt. Avahi also publishes `portals.local` (IPv4); builder names continue
to use the `/etc/hosts` sync. `junixsrv` itself uses
`custom.system.container`'s `resolved` + static Quad9 anycast addresses.
Central DNS on `junixsrv` (e.g. Blocky/AdGuard Home with Quad9 DoH upstreams)
only becomes useful if you later want LAN-wide filtering or
`*.junixsrv.internal` resolution for devices without `/etc/hosts` or Tailscale
MagicDNS. Re-enable `custom.system.dns.dnscrypt.enable = true` on `portals` to
switch it to the same loopback `dnscrypt-proxy` (`127.0.0.1:53`, `[::1]:53`)
Quad9 setup as `junixos`.

Check after a rebuild:

```bash
cat /etc/resolv.conf          # nameserver from DHCP (no loopback dnscrypt)
getent ahostsv4 example.com
getent ahostsv4 junixos.local  # when junixos is online and advertises mDNS
getent hosts music.junixsrv.internal   # /etc/hosts via remote-builder sync
systemctl is-enabled dnscrypt-proxy   # disabled
```

## Kernel and AMD-Vi GPU check

`portals` keeps `custom.system.security.hardening.enable = true` with
`custom.system.security.hardening.iommu.defaultDomain = "passthrough"` (and
`custom.system.kernel = "latest"`). That emits `iommu.passthrough=1` in place
of `iommu.passthrough=0` — never both — while keeping `amd_iommu=force_isolation`,
`iommu=force`, `iommu.strict=1`, Thunderbolt `bolt` authorization, hardened
sysctls and per-connection stable MAC randomization.

On this board every IOMMU group falls back to the global default domain.
Both 6.18 LTS and 7.3 pass `IOMMU_HWPT_ALLOC_PASID` when allocating default
paging domains for PASID-capable devices, so a translated fallback gives the
RX 6600's RID an AMD-Vi **v2** page table; PSP firmware DMA then logs
`AMD-Vi: Event logged [IO_PAGE_FAULT ...]` and fails probe with `PSP load kdb
failed!` / `hw_init of IP block <psp> failed -22`. (6.18 LTS was tested here
with `iommu.passthrough=0` and faulted identically; switching kernels alone
does not avoid the v2 path.) Upstream fixed v2 table-walk cache incoherency on
Cezanne CPUs (`family 19h, model 50h`) in
[`10bcc637f7a6`](https://github.com/torvalds/linux/commit/10bcc637f7a6),
which is not yet in stable `7.3.y` and does not match other CPU models.

Trade-off: trusted devices default to `identity` mappings on `portals`;
untrusted devices (such as Thunderbolt peripherals) still receive translated,
bounce-buffered `DMA` domains. Return to `"translated"` once the kernel fixes
this CPU/board combination (or if the matching upstream fix is backported).

After switching and rebooting, check that the RX 6600 probed without IOMMU
faults:

```bash
uname -r
cat /proc/cmdline             # iommu.passthrough=1 present, iommu.passthrough=0 absent
sudo dmesg | grep -iE 'Default domain type|IO_PAGE_FAULT|PSP load|hw_init of IP block|Initialized amdgpu'
ls -l /dev/dri                # card*/renderD* present
sudo grep -H . /sys/kernel/iommu_groups/*/type   # trusted groups: identity
```

## 4K TV display and 150% scale

Plasma 6 Wayland stores scale per output in `~/.config/kwinoutputconfig.json`,
keyed by the TV's EDID identifier/hash (connector name alone is not enough for
KWin to match an unknown TV).

1. On first login with the TV attached, open **System Settings → Display &
   Monitor**, set **3840 × 2160**, **60 Hz** (or the TV's preferred rate) and
   **Scale: 150%**, then Apply.
2. Leave it mutable, or optionally pin the tested file once the TV is in place:

   ```bash
   cp ~/.config/kwinoutputconfig.json ~/dotfiles/hosts/portals/kwinoutputconfig.json
   ```

   and in `hosts/portals/home.nix`:

   ```nix
   xdg.configFile."kwinoutputconfig.json".source = ./kwinoutputconfig.json;
   ```

   A Home Manager symlink is read-only; remove that line first if you swap TVs
   or edit display settings in System Settings again.

## Media clients

- **Jellyfin:** open *Jellyfin Desktop* and add the server on `junixos`
  (default port `8096`, e.g. `http://junixos.local:8096` or the LAN IP shown in
  Jellyfin's dashboard; check `custom.services.jellyfin` on `junixos`).
  Smoke-test settings dropdowns and video playback on native Wayland early:
  pinned nixpkgs ships `jellyfin-desktop` `2.1.0-pre1`, which still has upstream
  QtWebEngine/Wayland dropdown and rendering reports. If dropdowns do not open
  or the UI flickers, test `QT_QPA_PLATFORM=xcb jellyfin-desktop` before
  deciding whether to wrap the package on this host.
- **Music:** open *Feishin* and add `junixsrv`'s Navidrome server. On the LAN,
  `custom.system.remoteBuilder.extraHostAliases` maps `music.junixsrv.internal`
  to `junixsrv.local`, so `https://music.junixsrv.internal` (behind the
  `junixsrv` portal, trusted via the local Root CA) or direct Navidrome
  `:4533` if exposed works with your Navidrome username/password.

## Updates and rebuilds

`junixsrv`'s nightly job (02:15) updates `flake.lock`, pre-builds every host in
`flake.nix`'s `hostModuleLists` (including `portals`), publishes to Harmonia and
pushes `main`. `portals` then runs `nixos-upgrade.timer` daily at **06:45**
(local time, up to 15 min random delay, `Persistent = true`) with:

- `upgrade = false`: honours the exact `flake.lock` tested by `junixsrv`
- `operation = "boot"`: builds and stages the next boot entry without
  interrupting the running session
- `allowReboot = false`: reboot manually

Check status or trigger a run manually:

```bash
systemctl status nixos-upgrade.timer
sudo systemctl start nixos-upgrade.service
journalctl -u nixos-upgrade.service -n 80 --no-pager
```

Interactive rebuilds over SSH use the shared admin keys:

```bash
nh os switch ~/dotfiles -H portals --target-host root@portals.local
```

Reboot from the Plasma leave menu (or `systemctl reboot`) to enter a staged
generation.
