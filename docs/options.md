# Custom options and module scopes

The tables below inventory this repository's `custom.*` options. Names in a
row share the indicated prefix. Check the source module for full descriptions,
assertions and current defaults. These are repository options, not a general
NixOS module collection: the shared baseline also applies to every host.

Most `enable` options default to `false`. Exceptions are explicitly noted below.
A dotted name is a namespace, **not** an implicit dependency: for example,
`gaming.isolated.enable`, `gaming.factorioServer.enable`, and
`hardware.amdgpu.lact.enable` work without their similarly named parent
features. Where one flag actually gates another,
the table says so.

## NixOS scope

Set these in a host's `configuration.nix`. The primary user defaults to
`custom.user = "irgendeinwer"`; feature-specific `user` options generally default
to that value.

| Prefix | Options and behavior |
| --- | --- |
| `custom.system` | `android.enable`, `android.user`; `direnv.enable`, `lix.enable`, `nh.enable` (all three default **true**); `kernel` (`latest` by default, `lts` or `cachyos`; ignored for containers). |
| `custom.system.boot` | `silent.enable`; `secureboot.enable`, `secureboot.pkiBundle`. |
| `custom.system.autoUpgrade` | `enable`, `flake` (defaults to `github:Irgendeinwer/NixOS-Dotfiles#<hostName>`), `dates` (default `06:45`), `randomizedDelaySec` (default `15m`), `operation` (`boot` by default, or `switch`), `persistent` (default true), `allowReboot` (default false), `secretsFile` (defaults to `secrets/<hostName>.yaml`), `deployKeys` (`owner/repo` -> sops key name), `primaryRepo`. Pulls the committed `flake.lock` from `main` (`upgrade = false`) using per-repo SSH host aliases, Git `insteadOf` rewrites and pinned GitHub host keys (`lib/github-known-hosts`) for private inputs. If `secretsFile` does not exist yet, warns and leaves `system.autoUpgrade` disabled; see [portals](portals.md). |
| `custom.system.container` | `enable`, `authorizedKeys` (defaults to `custom.system.ssh.authorizedKeys`); sets up the nspawn baseline and the container's SSH keys. |
| `custom.system.power` | `upower.enable`, `ignorePowerKey`, `suspendThenHibernate.enable`, `suspendThenHibernate.hibernateDelaySec` (unsigned seconds, default 3600). These power features are independently selected. |
| `custom.system.remoteBuilder` | `enable`, `offload` (default true), `host`, `hostPublicKey`, `cachePublicKey`, `maxJobs` (positive), `tailscaleHost` (nullable), `tailscaleSubstituter` (default false), `tailscaleSubstituterPriority` (positive, default 50), `extraHostAliases` (additional `/etc/hosts` names synced alongside `host` via mDNS). Offload, the client key and remote builds take effect only when the feature is enabled; cache-only operation is supported. `tailscaleHost` pins SSH host keys for remote/on-demand access without moving automatic builds off the LAN, and `tailscaleSubstituter` adds Harmonia as a lower-priority fallback behind `cache.nixos.org`. |
| `custom.system.security.hardening` | `enable`, `iommu.defaultDomain` (`"translated"` by default -> `iommu.passthrough=0`; `"passthrough"` emits `iommu.passthrough=1` instead, never both, so trusted devices use identity mappings while group isolation, `iommu.strict=1`, and translated/bounce-buffered domains for untrusted devices stay active), `lockdownEmergencyShell` (default false). Emergency-shell lockdown is applied only with hardening enabled. |
| `custom.system.security.localCa` | `enable` (default **true**), `certificateFile` (defaults to `assets/junix-ca.pem` when present, else `null`). Adds the repository's private Root CA to `security.pki.certificateFiles`, Zen Browser's certificate policy, and `~/.pki/nssdb` (for Chromium/Electron apps). |
| `custom.system.ssh` | `enable`, `authorizedKeys` (shared admin ed25519 keys by default), `permitRootLogin` (default true -> `prohibit-password`), `publishMdns` (default true -> `<hostName>.local` via IPv4 Avahi). Key-only OpenSSH (`PasswordAuthentication = false`, `KbdInteractiveAuthentication = false`) for `root` and `custom.user`. |
| `custom.system.dns.mdns` | `enable` (off by default; on for `portals`). Enables Avahi and IPv4 mDNS NSS lookup for LAN `.local` peers independently of dnscrypt; `/etc/hosts` and the remote-builder sync remain in use. |
| `custom.system.dns.dnscrypt` | `enable` (off by default; on for `junixos`), `ipv6` (default true: upstream IPv6 transport only, never blocks AAAA answers), `serverNames` (defaults to Quad9 primary malware-filtering no-ECS DNSCrypt + DoH stamps over IPv4, plus IPv6 when `ipv6` is on), `bootstrapResolvers` (default `9.9.9.9:53`, `149.112.112.112:53`), `extraSettings`. Runs loopback-only `dnscrypt-proxy` (`127.0.0.1:53`, `[::1]:53`) requiring DNSSEC and no logging (`ignore_system_dns = true`), sets `networking.nameservers = [ "127.0.0.1" "::1" ]`, NetworkManager `dns = "none"` and `resolved.enable = false`, and defaults Avahi `nssmdns4 = true` when Avahi is active so `.local` peers resolve while `remote-builder` keeps syncing `junixsrv.local` + `extraHostAliases` into `/etc/hosts`. Asserts against containers, `resolved` being enabled, or NetworkManager managing DNS. `junixsrv` stays on `custom.system.container`'s `resolved` + static Quad9 anycast addresses; public DNS stays per-device so clients do not lose resolution when the build server host reboots. |
| `custom.desktop` | `enable`, `wayland.enable`, `fonts.enable`; their related defaults and independent overrides are described below. |
| `custom.desktop.hyprland` | `enable`, `layerBlur`, `monitors`. The last two affect the Hyprland session only. |
| `custom.desktop.plasma` | `enable`, `xkbLayout` (default `"de"`), `excludePackages` (default `[ ]`), `autoLogin.{enable,user}` (off by default). Enables KDE Plasma 6 on Wayland with SDDM's KWin Wayland greeter, `NIXOS_OZONE_WL=1` and `xdgOpenUsePortal`. Asserts `greetd.enable` is off. Installing Hyprland alongside it puts both sessions in SDDM's picker, but `plasma.enable` selects Plasma's Home Manager profile host-wide (mako, qtct and `custom.theme.wallpaper` stay off in both sessions). |
| `custom.desktop.greetd` | `enable`, `command`, `initialSessionCommand`, `user`. `command` defaults to `start-hyprland`; choose a different command explicitly for another session. With Hyprland and that default command, the boot auto-login defaults to starting locked. |
| `custom.desktop.fileManager` | `enable`, `package` (defaults to `nemo-with-extensions` with `nemo-emblems`, `nemo-python`, and `nemo-fileroller` when available, excluding `folder-color-switcher`), `thumbnails.enable` (default true), `setDefault` (default true), `terminal` (default `"kitty"`), `terminalExecArg` (default `"-e"`). Enables Nemo with `file-roller` (or `unfold`), `gvfs`, `udisks2`, `dconf`, `/share/nemo` action linking, freedesktop thumbnailers (video, PDF, EPUB, Office, HEIF/AVIF, WebP, SVG), `org.freedesktop.FileManager1` D-Bus activation, `SUPER+E` on Hyprland, and `inode/directory` defaults. |
| `custom.desktop.getty` | `enable`, `user`. `getty.enable` and `greetd.enable` cannot both be true. |
| `custom.desktop.gaming` | `enable`, `user` install native gaming tools; `isolated.enable` independently enables Flatpak gaming; `factorioServer.enable`/`user` independently enables its on-demand server. |
| `custom.desktop.media` | `enable`, `royalPresetProfile` (`calm`, `balanced`, `intense`; default `balanced`). The system value also selects the Home Manager visualizer preset. |
| `custom.desktop.missnix` | `enable`, `musicDirs` (defaults to `[ "/home/<user>/music" ]`), `seedPaletteAccent` (default true), `timer.{enable,onCalendar,randomizedDelaySec,notifyNewReleases}` (defaults to daily `Persistent = true` user timer with Mako notifications on new drops). Installs the MissNix desktop GUI and runs its daily headless library scan + release check. |
| `custom.desktop.planner` | `enable`, `serverDomain` (default `junixsrv.internal`), `vikunjaUrl`, `radicaleUrl`, `radicaleUser`, `radicaleCalendar`, `defaultProject`, `timezone`, `syncIntervalSec`, `autoDnd`, `credentialsFile`, `duxCalendar.enable` (default true). Enables the offline-first `plan` CLI/daemon, Gruvbox-themed Dux Calendar (`SUPER+C`, reminders delegated to `junix-plan-daemon`), Rofi Day Hub (`SUPER+A`), quick-capture (`SUPER+SHIFT+A`), upgraded `SUPER+T` HUD, and `hyprlock` Agenda Pill; see [Planner](planner.md). |
| `custom.desktop` | Independent package/feature toggles: `browsers.enable`, `flexing.enable`, `messaging.enable`, `obs.enable`, `office.enable`, `sound.enable`, `tools.enable`, `vscode.enable`. Browser selection installs the other browsers system-wide and defaults Zen on via Home Manager unless a host sets `programs.zen-browser.enable = false` (as `portals` does). |
| `custom.hardware.amdgpu` | `enable` for OpenCL; `lact.enable` independently enables the LACT daemon. |
| `custom.hardware` | `bluetooth.enable`; `xbox-controller.enable`, `xbox-controller.disableLed`. The LED rule is applied only while the controller feature is enabled. |
| `custom.services.ai` | `enable`, `user`, `secretsFile`, `geminiKeyCount` (positive, default 10), `litellm.{enable,host,port}` (defaults to `127.0.0.1:4000`), `tavily.enable`, `mcp.enable` (defaults to `enable && custom.desktop.enable`). Rotates Gemini Helium (primary, aliased as `gemini-flash`), 4 Hydrogen fallback, and 3.5 Flash-Lite auxiliary keys via LiteLLM while installing desktop MCP servers only on graphical hosts. |
| `custom.services.backup` | `enable`, `mountPoint`, `deviceUuid`, `repoName`, `startAt`, `autoTriggerOnPlug`. An enabled backup requires `deviceUuid`. |
| `custom.services.buildServer` | `enable`, `openFirewall`, `authorizedKeys`, `nightly.enable` (default true), `nightly.dates`, `nightly.hosts` (defaults to `allHosts` from `flake.nix`'s `hostModuleLists`), `nightly.extraDeployKeys`, `nightly.notify.enable` (default false). Nightly, deploy-key and notification settings take effect only when the build server and nightly updates are enabled; nightly fetches and pushes verify GitHub against pinned `lib/github-known-hosts`. Authorized build keys grant highly privileged access. |
| `custom.services.hotspot` | `enable`, `wifiInterface`, `ethernetInterface`, `ssid`, `password`, `passwordFile`. An enabled hotspot needs both interfaces and a password or password file; prefer a sops-backed `passwordFile`. |
| `custom.services.hermes` | `enable`, `package`, `environmentFile`, `useSopsSecret`, `llm.{baseUrl,primaryModel,fallbackModel,auxiliaryModel,contextLength}` (defaults: `gemini-helium`, `gemini-4-hydrogen`, `gemini-flash-lite`), `searx.{enable,port,environmentFile}`, `ssh.{enable,host,port,user,remoteCwd,privateKeyFile,timeout}`, `matrix.{enable,homeserverUrl,botLocalpart,allowedUsers,deviceId,e2eeMode,autoThread,dmAutoThread}`, `web.keylessFallback`. Runs Hermes Agent wired to LiteLLM, loopback SearXNG + Tavily, encrypted Matrix (`e2eeMode = "required"`), and the sibling Ubuntu 26.04 `hermes-box` SSH sandbox; see [Hermes Agent](hermes.md). |
| `custom.services.immich` | `enable`, `openFirewall`, `host`, `mediaLocation`. |
| `custom.services.jellyfin` | `enable`, `openFirewall`. |
| `custom.services.matrix` | `enable`, `port` (default 6167), `subdomain` (default `matrix`), `serverName` (defaults to `portal.domainSuffix`), `allowRegistration` (default false), `registrationTokenFile`, `maxRequestSize` (default 64 MiB), `mobileMatrixPath` (default true), `webClient.{enable,package,allowCustomHomeservers,mobileChatPath,mobilePackage}`. Runs Continuwuity on loopback behind `https://matrix.<domainSuffix>` with self-hosted Cinny at `/` (plus `/chat/` on the default `:443` portal vhost for mobile PWAs) and CORS/PNA headers; see [Hermes Agent](hermes.md). |
| `custom.services.navidrome` | `enable`, `reverseProxy.enable` (defaults to `portal.enable`), `reverseProxy.subdomain` (default `music`), `reverseProxy.mobileSubsonicPath` (default true), `openFirewall` (defaults to `!reverseProxy.enable`), `host` (defaults to `127.0.0.1` when reverse-proxied, else `0.0.0.0`), `port` (default 4533), `musicFolder` (defaults to `/home/<user>/music`). |
| `custom.services.planner` | `enable`, `vikunja.{enable,port,subdomain,mobileCaldavPath,enableRegistration,timeZone,environmentFile}`, `radicale.{enable,port,subdomain,mobileCaldavPath,htpasswdFile}`. Runs Vikunja and Radicale on loopback behind the portal's HTTPS virtual hosts (plus `/dav/` and `/cal/` on the default `:443` vhost for mobile `DAVx5`); see [Planner](planner.md). |
| `custom.services.portal` | `enable`, `openFirewall` (default true), `serverName`, `domainSuffix` (default `<hostName>.internal`), `serverAliases`, `statusPort` (default 18080), `monitoredUnits`, `tls.enable` (default true), `tls.certificateFile`, `tls.keyFile`, `services`, `projects`, `extraLocations`. Serves the Gruvbox overview dashboard, `/api/status` daemon, and modular Nginx subdomain/location reverse proxy; see [Server portal](portal.md). |
| `custom.services.syncthing` | `enable`, `user`, `openFirewall` (default true), `junixsrvDeviceId` (nullable), `junixsrvTailscaleHost` (defaults to `custom.system.remoteBuilder.tailscaleHost`). |
| `custom.services.tailscale` | `enable`, `openFirewall` (default true), `shieldsUp` (default true), `acceptDns` (default false), `mtu` (nullable `576..1500`), `allowedTCPPorts`, `allowedUDPPorts`, `peers`. Opens only the WireGuard UDP port when `openFirewall` is true; `tailscale0` remains untrusted. |
| `custom.services.archisteamfarm` | `enable`, `webUi`. |
| `custom.services` | Independent toggles: `meilisearch.enable`, `openrgb.enable`, `playerctl.enable`, `printing.enable`, `zapret.enable`. |
| `custom.theme` | `palette`, shared with system console, Nixvim and Home Manager by default. See [Palette](#palette). |

### Desktop and Wayland defaults

- `custom.desktop.wayland.enable` defaults to
  `custom.desktop.hyprland.enable || custom.desktop.plasma.enable`.
- `custom.desktop.enable` defaults to `custom.desktop.wayland.enable`.
- `custom.desktop.fonts.enable` defaults to `custom.desktop.enable`.

These are defaults, not forced parent dependencies. Explicit settings override
them independently. For example, an X11 session can set
`custom.desktop.enable = true` without enabling Wayland; another compatible
Wayland compositor can set `custom.desktop.wayland.enable = true` without
Hyprland. Apart from `hyprland` and `plasma`, these baseline options do not
install or select a compositor or session manager. For a non-Hyprland greetd
session, set `greetd.command` too.
The baseline does not enable XDG portals on its own. Hyprland enables its own
backend and Plasma 6 enables `xdg-desktop-portal-kde`; both use the portal for
`xdg-open`. Other sessions that need portals must supply a backend and select
it in their session configuration.

The shared desktop baseline supplies fonts, GTK styling, Kitty, rofi, Xcursor
and failure-notification templates. The Wayland baseline supplies Wayland tools
and mako; mako requires compositor support for layer-shell and is automatically
disabled when `custom.desktop.plasma.enable` is set, because Plasma provides
its own notification server. Home Manager `qt` (qtct/Fusion) is likewise
disabled on Plasma so Qt apps use Plasma's `kde` platform theme. Hosts opting
into `modules/profiles/plasma.nix` get `plasma-manager` (`overrideConfig = false`
by default, GTK icon theme and `home.pointerCursor` are bridged when defined
in Home Manager, German XKB, and KDE-only EasyEffects XDG autostart when sound
is enabled). Hyprland's own
configuration, Hyprcursor, layer blur, lock/idle/screenshot integration and
monitor rendering remain Hyprland-specific. Explicitly disabling a baseline
while enabling Hyprland is allowed, but the host then owns the missing pieces.

### Hyprland monitors

Each `custom.desktop.hyprland.monitors` entry requires `output` (an empty string
matches any output). `mode`, `position` and positive `scale` default to
`"preferred"`, `"auto"` and `1`. Optional `bitdepth` is a positive integer;
`cm` is a string and `sdrbrightness` is a nonnegative number. Mark one entry
with `hdr = true` to target it with the HDR keybind. The toggle defaults to
10-bit and `srgb` when those values are omitted, and uses brightness 1.2 for
HDR while restoring the configured `sdrbrightness` (default 1.0) on SDR.
Extra fields are allowed as metadata, but are not
rendered and produce a warning. Multiple HDR entries also warn; the first is
used. With no monitors, the renderer emits a preferred-mode fallback.

```nix
custom.desktop.hyprland.monitors = [
  { output = "eDP-1"; }
  {
    output = "DP-1";
    mode = "2560x1440@180";
    position = "2560x0";
    scale = 1;
    bitdepth = 10;
    cm = "srgb";
    hdr = true;
  }
];
```

## Home Manager scope

Set user-specific values in `hosts/<host>/home.nix`. In the integrated setup,
Home Manager reads system feature choices through `osConfig`. Standalone Home
Manager has no `osConfig`; the desktop/media modules generally default to on,
while their own explicit options still apply.

| Prefix | Options and behavior |
| --- | --- |
| `custom.theme` | `palette` follows the NixOS palette by default, or the bundled palette standalone. An explicit Home Manager override affects that user's programs only, not system Nixvim or console colors. |
| `custom.theme.wallpaper` | `path` (nullable string), `backend` (`hyprpaper` or `mpvpaper`, default `hyprpaper`). `hyprpaper` requires Hyprland; `mpvpaper` runs on compatible layer-shell Wayland compositors, with Hyprland-only autopause. A null path disables both. Ignored with an evaluation warning on KDE Plasma, where `programs.plasma.workspace.wallpaper` owns the wallpaper instead. |
| `custom.audio.virtualSurround` | `enable` defaults false; this is an independent Home Manager option. |
| `custom.desktop.fileManager` | Standalone Home Manager defaults (`enable` false, `package`, `setDefault`, `terminal`, `terminalExecArg`). Integrated NixOS uses the **system** `custom.desktop.fileManager` options instead. |
| `custom.desktop.media` | `royalPresetProfile` defaults to `balanced`. Integrated NixOS uses the **system** option and media toggle instead; the Home Manager value is for standalone use. |
| `custom.desktop.missnix` | Standalone Home Manager defaults (`enable` false, `musicDirs`, `seedPaletteAccent`, `timer.{enable,onCalendar,randomizedDelaySec,notifyNewReleases}`). Integrated NixOS uses the **system** `custom.desktop.missnix` options instead. |
| `custom.desktop.planner` | Standalone Home Manager defaults (`enable` true, `serverDomain`, `radicaleCalendar`, `defaultProject`, `timezone`, `syncIntervalSec`, `autoDnd`, `credentialsFile`, `duxCalendar.enable`). Integrated NixOS uses the **system** `custom.desktop.planner` options instead. |
| `custom.desktop.zen` | `profilePath` (nullable string) is available when importing `modules/profiles/zen`. Set it to a registered existing directory relative to `programs.zen-browser.profilesPath` to adopt it; `null` disables adoption without changing `configPath`. |

The desktop and laptop keep the upstream Home Manager option
`programs.zen-browser.configPath` set to `".zen"` even when adoption is disabled.
Standalone Home Manager does not adopt a profile by default.
See [Zen profile adoption](zen-browser.md) before switching.

## Palette

Palette colors are `#RRGGBB` strings and `ansi` must contain exactly 16 colors.
Required roles are declared in `modules/theme/palette-type.nix`; Neovim-only
roles may be omitted and fall back to related shared colors. Additional
metadata is permitted. Nixvim maps the shared roles to Gruvbox Material,
derives its 256-color fallbacks and lualine colors, and uses the shared ANSI
list for its embedded terminal. The console uses `bg0` for color zero and the
remaining ANSI entries for colors 1–15.

As with the previous palette option, setting any part of the top-level palette
replaces its option default: an incomplete alternative palette is an error,
not an implicit mix of two schemes. To make a small change, start with the
bundled palette explicitly and override the relevant roles:

```nix
{ lib, ... }:
let
  base = import ../../modules/theme/gruvbox-material-mix-dark-medium.nix;
in
{
  custom.theme.palette = base // rec {
    red = "#e05f65";
    bg_red = red;
    ansi = lib.imap0 (i: color: if i == 1 || i == 9 then red else color) base.ansi;
  };
}
```

`//` does not recompute values already derived in `base`: update `ansi`,
`accent`, and optional roles as appropriate when changing their source colors.
For a completely different scheme, supply all required roles and all 16 ANSI
colors instead of inheriting unrelated defaults.
