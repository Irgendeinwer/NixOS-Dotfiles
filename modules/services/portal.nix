{
  config,
  lib,
  pkgs,
  utils,
  ...
}:
let
  cfg = config.custom.services.portal;
  user = config.custom.user or "irgendeinwer";
  p = config.custom.theme.palette or (import ../theme/gruvbox-material-mix-dark-medium.nix);
  inherit (import ../theme/lib.nix { inherit lib; }) rgba;

  sopsFile = ../../secrets + "/${config.networking.hostName}.yaml";
  useSopsTls = cfg.enable && cfg.tls.enable && cfg.tls.certificateFile == null;
  tlsCertPath =
    if cfg.tls.certificateFile != null then
      "${cfg.tls.certificateFile}"
    else if useSopsTls then
      config.sops.secrets.portal_tls_cert.path
    else
      "/run/secrets/portal_tls_cert";
  tlsKeyPath =
    if cfg.tls.keyFile != null then
      "${cfg.tls.keyFile}"
    else if useSopsTls then
      config.sops.secrets.portal_tls_key.path
    else
      "/run/secrets/portal_tls_key";

  nightlyEnabled =
    (config.custom.services.buildServer.enable or false)
    && (config.custom.services.buildServer.nightly.enable or false);

  reservedLocations = [
    "/"
    "/index.html"
    "/style.css"
    "/app.js"
    "/portal-config.json"
    "/icon.svg"
    "/favicon.svg"
    "/api/status"
  ];

  validProjectName = name: builtins.match "[a-z0-9][a-z0-9_-]{0,22}" name != null;
  validSubdomain = name: builtins.match "[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?" name != null;

  activeServices = lib.filterAttrs (_: s: s.enable) cfg.services;
  activeProjects = lib.filterAttrs (_: prj: prj.enable) cfg.projects;
  subdomainServices = lib.filterAttrs (_: s: s.subdomain != null) activeServices;

  projectLocation = name: prj: if prj.location != null then prj.location else "/${name}/";
  projectUnit =
    name: prj:
    if prj.systemdUnit != null then
      prj.systemdUnit
    else if prj.execStart != null then
      "portal-project-${name}.service"
    else
      null;
  projectProxyPass =
    prj:
    if prj.stripPrefix then
      "http://127.0.0.1:${toString prj.port}/"
    else
      "http://127.0.0.1:${toString prj.port}";

  serviceCards = lib.mapAttrsToList (id: s: {
    inherit id;
    inherit (s)
      title
      description
      category
      badge
      icon
      order
      systemdUnit
      hintCommand
      location
      fallbackPath
      port
      path
      url
      ;
    vhost = if s.subdomain != null then "${s.subdomain}.${cfg.domainSuffix}" else null;
    scheme = if s.subdomain != null then (if cfg.tls.enable then "https" else "http") else s.scheme;
  }) activeServices;

  projectCards = lib.mapAttrsToList (name: prj: {
    id = "project-${name}";
    title = if prj.title != null then prj.title else name;
    inherit (prj)
      description
      category
      badge
      icon
      order
      ;
    systemdUnit = projectUnit name prj;
    hintCommand = null;
    location = projectLocation name prj;
    fallbackPath = null;
    vhost = null;
    port = null;
    scheme = if cfg.tls.enable then "https" else "http";
    path = "/";
    url = null;
  }) activeProjects;

  allCards = serviceCards ++ projectCards;

  mkExtraConfig =
    s:
    lib.optionalAttrs (s.extraProxyConfig != "") {
      extraConfig = s.extraProxyConfig;
    };

  tlsVhostAttrs = {
    forceSSL = cfg.tls.enable;
    sslCertificate = lib.mkIf cfg.tls.enable tlsCertPath;
    sslCertificateKey = lib.mkIf cfg.tls.enable tlsKeyPath;
    extraConfig = lib.optionalString cfg.tls.enable ''
      ssl_stapling off;
      ssl_stapling_verify off;
    '';
  };

  proxiedServiceLocations = lib.mapAttrs' (
    _: s:
    lib.nameValuePair s.location (
      {
        inherit (s) proxyPass proxyWebsockets;
      }
      // mkExtraConfig s
    )
  ) (lib.filterAttrs (_: s: s.proxyPass != null && s.location != null) activeServices);

  proxiedProjectLocations = lib.mapAttrs' (
    name: prj:
    lib.nameValuePair (projectLocation name prj) {
      proxyPass = projectProxyPass prj;
      inherit (prj) proxyWebsockets;
    }
  ) activeProjects;

  subdomainVirtualHosts = lib.mapAttrs' (
    _: s:
    lib.nameValuePair "${s.subdomain}.${cfg.domainSuffix}" (
      tlsVhostAttrs
      // lib.optionalAttrs (s.webRoot != null) {
        root = "${s.webRoot}";
        locations."/" = {
          tryFiles = "$uri /index.html";
        }
        // mkExtraConfig s;
      }
      // lib.optionalAttrs (s.proxyPass != null) {
        locations."/" = {
          inherit (s) proxyPass proxyWebsockets;
        }
        // mkExtraConfig s;
      }
    )
  ) subdomainServices;

  allProxyLocations =
    map (s: s.location) (
      builtins.filter (s: s.proxyPass != null && s.location != null) (builtins.attrValues activeServices)
    )
    ++ lib.mapAttrsToList projectLocation activeProjects
    ++ builtins.attrNames cfg.extraLocations;

  allSubdomains = map (s: s.subdomain) (builtins.attrValues subdomainServices);
  subdomainHosts = map (s: "${s.subdomain}.${cfg.domainSuffix}") (
    builtins.attrValues subdomainServices
  );
  primaryHosts = [ cfg.serverName ] ++ cfg.serverAliases;

  managedProjects = lib.filterAttrs (_: prj: prj.execStart != null) activeProjects;

  cardUnits = builtins.filter (u: u != null) (map (c: c.systemdUnit) allCards);
  trackedUnits = lib.unique (cardUnits ++ cfg.monitoredUnits);

  portalConfigJson = pkgs.writeText "portal-config.json" (
    builtins.toJSON {
      hostName = config.networking.hostName;
      inherit nightlyEnabled;
      services = allCards;
      infraUnits = cfg.monitoredUnits;
    }
  );

  optColor = c: fb: if c != null then c else fb;
  bg2Color = optColor (p.bg2 or null) p.bg1;
  bgVisualGreen = optColor (p.bg_visual_green or null) (rgba p.green "0.18");
  bgVisualBlue = optColor (p.bg_visual_blue or null) (rgba p.aqua "0.18");
  bgVisualPurple = optColor (p.bg_visual_purple or null) (rgba p.purple "0.18");

  svgColorTokens = [
    "@bg0@"
    "@bg1@"
    "@bg5@"
    "@fg0@"
    "@grey0@"
    "@grey1@"
    "@yellow@"
    "@orange@"
    "@red@"
    "@purple@"
    "@blue@"
    "@aqua@"
    "@green@"
  ];
  svgColorValues = [
    p.bg0
    p.bg1
    p.bg5
    p.fg0
    p.grey0
    p.grey1
    p.yellow
    p.orange
    p.red
    p.purple
    p.blue
    p.aqua
    p.green
  ];
  renderSvgTemplate =
    name: path:
    let
      raw = builtins.readFile path;
      withSnowflake = builtins.replaceStrings [ "@nix_snowflake_paths@" ] [ nixSnowflakePaths ] raw;
    in
    pkgs.writeText name (builtins.replaceStrings svgColorTokens svgColorValues withSnowflake);

  nixSnowflakePaths = builtins.replaceStrings svgColorTokens svgColorValues (
    builtins.readFile ./portal/icons/nix-snowflake.paths.svg
  );

  faviconSvg = renderSvgTemplate "portal-favicon.svg" ./portal/favicon.svg;

  iconSvgs = lib.genAttrs [
    "music"
    "sync"
    "package"
    "code"
    "globe"
    "tasks"
    "calendar"
    "chat"
    "bot"
  ] (name: renderSvgTemplate "portal-icon-${name}.svg" (./portal/icons + "/${name}.svg"));

  styleTokens = ''
    :root {
      color-scheme: dark;
      --bg-dim: ${p.bg_dim};
      --bg0: ${p.bg0};
      --bg1: ${p.bg1};
      --bg2: ${bg2Color};
      --bg-hover: ${p.bg_statusline2};
      --bg3: ${p.bg3};
      --bg5: ${p.bg5};
      --fg0: ${p.fg0};
      --fg1: ${p.fg1};
      --grey0: ${p.grey0};
      --grey1: ${p.grey1};
      --grey2: ${p.grey2};
      --accent: ${p.accent};
      --green: ${p.green};
      --aqua: ${p.aqua};
      --blue: ${p.blue};
      --yellow: ${p.yellow};
      --orange: ${p.orange};
      --red: ${p.red};
      --purple: ${p.purple};
      --border: ${p.bg3};
      --border-strong: ${p.bg5};
      --border-hover: ${p.accent};
      --card-shadow: 0 8px 22px rgba(0, 0, 0, 0.28);
      --font-sans: "Inter", "Noto Sans", "Noto Sans CJK JP", system-ui, -apple-system, sans-serif;
      --font-mono: "Fira Code Nerd Font Mono", "Fira Code", ui-monospace, monospace;
      --bg-visual-green: ${bgVisualGreen};
      --bg-visual-blue: ${bgVisualBlue};
      --bg-visual-purple: ${bgVisualPurple};
      --bg-visual-yellow: ${p.bg_visual_yellow};
      --bg-visual-red: ${p.bg_visual_red};
      --aqua-45: ${rgba p.aqua "0.45"};
      --green-45: ${rgba p.green "0.45"};
      --blue-45: ${rgba p.blue "0.45"};
      --purple-45: ${rgba p.purple "0.45"};
      --yellow-45: ${rgba p.yellow "0.45"};
      --red-50: ${rgba p.red "0.50"};
    }

  '';
  styleCss = pkgs.writeText "portal-style.css" (styleTokens + builtins.readFile ./portal/style.css);

  indexHtml = pkgs.writeText "portal-index.html" (
    builtins.replaceStrings [ "@hostname@" ] [ config.networking.hostName ] (
      builtins.readFile ./portal/index.html
    )
  );

  iconNames = builtins.attrNames iconSvgs;
  iconType = lib.types.enum iconNames;

  webRoot = pkgs.linkFarm "junix-portal-webroot" (
    lib.mapAttrsToList (name: path: { inherit name path; }) (
      {
        "index.html" = indexHtml;
        "style.css" = styleCss;
        "app.js" = ./scripts/portal-app.js;
        "portal-config.json" = portalConfigJson;
        "icon.svg" = ../../assets/icon.svg;
        "favicon.svg" = faviconSvg;
      }
      // lib.mapAttrs' (name: svg: lib.nameValuePair "icons/${name}.svg" svg) iconSvgs
    )
  );

  serviceSubmodule = lib.types.submodule {
    options = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Whether to display (and, if configured, proxy) this service entry.";
      };

      title = lib.mkOption {
        type = lib.types.nonEmptyStr;
        description = "Display title shown on the overview card.";
      };

      description = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "Short description displayed on the card.";
      };

      category = lib.mkOption {
        type = lib.types.nonEmptyStr;
        default = "Services";
        description = "Section heading under which this card is grouped.";
      };

      badge = lib.mkOption {
        type = lib.types.nullOr lib.types.nonEmptyStr;
        default = null;
        description = "Optional compact tag shown on the card (for example `TCP 4533`).";
      };

      icon = lib.mkOption {
        type = iconType;
        default = "globe";
        description = ''
          Built-in icon identifier (${lib.concatMapStringsSep ", " (k: "`${k}`") iconNames}).
        '';
      };

      order = lib.mkOption {
        type = lib.types.int;
        default = 100;
        description = "Sort priority within its category (lower numbers appear first).";
      };

      systemdUnit = lib.mkOption {
        type = lib.types.nullOr lib.types.nonEmptyStr;
        default = null;
        description = "Optional systemd unit queried for live health on the card.";
      };

      hintCommand = lib.mkOption {
        type = lib.types.nullOr lib.types.nonEmptyStr;
        default = null;
        description = ''
          Optional CLI snippet displayed on internal-only (non-linked) cards;
          `{host}` is replaced in the browser with the active hostname.
        '';
      };

      subdomain = lib.mkOption {
        type = lib.types.nullOr lib.types.nonEmptyStr;
        default = null;
        example = "music";
        description = ''
          Dedicated Nginx virtual host prefix (`<subdomain>.<domainSuffix>`)
          reverse-proxying `/` to `proxyPass` with the portal TLS certificate.
        '';
      };

      location = lib.mkOption {
        type = lib.types.nullOr lib.types.nonEmptyStr;
        default = null;
        description = "Portal subpath (starting with `/`) to link to and optionally reverse-proxy.";
      };

      fallbackPath = lib.mkOption {
        type = lib.types.nullOr lib.types.nonEmptyStr;
        default = null;
        example = "/chat/";
        description = ''
          Optional same-origin path on the default portal virtual host used
          adaptively when the dashboard is opened via a raw IP address (for
          example `https://100.110.103.47` on mobile devices without split-DNS).
        '';
      };

      proxyPass = lib.mkOption {
        type = lib.types.nullOr lib.types.nonEmptyStr;
        default = null;
        description = "Optional upstream URL for Nginx `proxy_pass` at `location` or `subdomain`.";
      };

      webRoot = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          Optional static directory root served on a `subdomain` virtual host
          when `proxyPass` is null (for static SPAs such as Cinny).
        '';
      };

      proxyWebsockets = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Forward WebSocket upgrade headers when `proxyPass` is set.";
      };

      extraProxyConfig = lib.mkOption {
        type = lib.types.lines;
        default = "";
        description = "Additional Nginx directives appended to the proxied location block.";
      };

      port = lib.mkOption {
        type = lib.types.nullOr lib.types.port;
        default = null;
        description = ''
          Direct service TCP port resolved dynamically against the browser's
          current hostname (`junixsrv.local` on LAN vs `junixsrv.internal` on Tailscale).
        '';
      };

      scheme = lib.mkOption {
        type = lib.types.enum [
          "http"
          "https"
        ];
        default = "http";
        description = "URL scheme used when linking to `port`.";
      };

      path = lib.mkOption {
        type = lib.types.nonEmptyStr;
        default = "/";
        description = "URL path appended when linking to `port`.";
      };

      url = lib.mkOption {
        type = lib.types.nullOr lib.types.nonEmptyStr;
        default = null;
        description = "Explicit static URL when linking to an external address.";
      };
    };
  };

  projectSubmodule = lib.types.submodule {
    options = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Whether to enable, reverse-proxy, and list this project.";
      };

      title = lib.mkOption {
        type = lib.types.nullOr lib.types.nonEmptyStr;
        default = null;
        description = "Card title (defaults to the project attribute name).";
      };

      description = lib.mkOption {
        type = lib.types.str;
        default = "";
        description = "Short description displayed on the landing page.";
      };

      category = lib.mkOption {
        type = lib.types.nonEmptyStr;
        default = "Projects";
        description = "Section heading under which this project card is grouped.";
      };

      badge = lib.mkOption {
        type = lib.types.nullOr lib.types.nonEmptyStr;
        default = "Project";
        description = "Compact tag displayed on the project card.";
      };

      icon = lib.mkOption {
        type = iconType;
        default = "code";
        description = ''
          Built-in icon identifier (${lib.concatMapStringsSep ", " (k: "`${k}`") iconNames}).
        '';
      };

      order = lib.mkOption {
        type = lib.types.int;
        default = 200;
        description = "Sort priority within its category.";
      };

      port = lib.mkOption {
        type = lib.types.port;
        description = "Loopback TCP port (`127.0.0.1:<port>`) where the project listens.";
      };

      location = lib.mkOption {
        type = lib.types.nullOr lib.types.nonEmptyStr;
        default = null;
        description = "Nginx subpath (defaults to `/<name>/`).";
      };

      stripPrefix = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Strip `location` prefix when proxying to `127.0.0.1:<port>/`.";
      };

      proxyWebsockets = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Forward WebSocket upgrade headers to the project.";
      };

      execStart = lib.mkOption {
        type = lib.types.nullOr lib.types.nonEmptyStr;
        default = null;
        description = ''
          Optional command to supervise as `portal-project-<name>.service`
          with `HOST=127.0.0.1` and `PORT=<port>`. Leave null when managed by a
          separate systemd unit.
        '';
      };

      workingDirectory = lib.mkOption {
        type = lib.types.nullOr lib.types.nonEmptyStr;
        default = null;
        description = "Working directory for the managed service (defaults to `/var/lib/portal-project-<name>`).";
      };

      environment = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = { };
        description = "Extra environment variables passed to the managed project service.";
      };

      environmentFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "Optional sops environment file passed to the managed project service.";
      };

      systemdUnit = lib.mkOption {
        type = lib.types.nullOr lib.types.nonEmptyStr;
        default = null;
        description = "Systemd unit monitored on the card (defaults to `portal-project-<name>.service` when `execStart` is set).";
      };
    };
  };

  statusUnitFlags = lib.concatMap (u: [
    "--unit"
    u
  ]) trackedUnits;
in
{
  options.custom.services.portal = {
    enable = lib.mkEnableOption "HTTPS overview dashboard, status API, and modular reverse proxy";

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Open HTTP (TCP 80) and, when TLS is enabled, HTTPS (TCP 443) in the firewall.";
    };

    serverName = lib.mkOption {
      type = lib.types.nonEmptyStr;
      default = config.networking.hostName;
      defaultText = lib.literalExpression "config.networking.hostName";
      description = "Primary Nginx virtualHost name (marked as the default vhost).";
    };

    serverAliases = lib.mkOption {
      type = lib.types.listOf lib.types.nonEmptyStr;
      default = [
        "${config.networking.hostName}.local"
        "${config.networking.hostName}.internal"
      ];
      defaultText = lib.literalExpression ''[ "<hostName>.local" "<hostName>.internal" ]'';
      description = "Additional server names served by the portal virtual host.";
    };

    domainSuffix = lib.mkOption {
      type = lib.types.nonEmptyStr;
      default = "${config.networking.hostName}.internal";
      defaultText = lib.literalExpression ''"<hostName>.internal"'';
      description = "Base domain suffix appended to `services.<name>.subdomain` virtual hosts.";
    };

    extraLocations = lib.mkOption {
      type = lib.types.attrsOf lib.types.anything;
      default = { };
      description = "Additional Nginx location blocks attached to the default portal virtual host.";
    };

    statusPort = lib.mkOption {
      type = lib.types.port;
      default = 18080;
      description = "Loopback TCP port for the internal read-only JSON status daemon.";
    };

    monitoredUnits = lib.mkOption {
      type = lib.types.listOf lib.types.nonEmptyStr;
      default = [
        "sshd.service"
        "nginx.service"
        "nix-daemon.socket"
      ]
      ++ lib.optional (config.services.tailscale.enable or false) "tailscaled.service";
      defaultText = lib.literalExpression ''[ "sshd.service" "nginx.service" ... ]'';
      description = "Core infrastructure systemd units displayed in the portal footer.";
    };

    tls = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Serve the portal over HTTPS on TCP 443 and redirect HTTP on TCP 80.
          Uses `portal_tls_cert` and `portal_tls_key` from the host's sops
          secrets file unless `certificateFile` and `keyFile` are set explicitly.
        '';
      };

      certificateFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "Explicit TLS certificate PEM path; null reads `portal_tls_cert` from sops.";
      };

      keyFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "Explicit TLS private key PEM path; null reads `portal_tls_key` from sops.";
      };
    };

    services = lib.mkOption {
      type = lib.types.attrsOf serviceSubmodule;
      default = { };
      description = "Service cards and optional reverse-proxy routes shown on the landing page.";
    };

    projects = lib.mkOption {
      type = lib.types.attrsOf projectSubmodule;
      default = { };
      description = "Small web projects supervised on loopback and reverse-proxied under the portal.";
    };
  };

  config = lib.mkMerge [
    # Default service cards when the matching repository services are enabled on the host.
    {
      custom.services.portal = {
        services = {
          navidrome =
            let
              navCfg = config.custom.services.navidrome or { };
              navPort = navCfg.port or 4533;
              navProxied = (navCfg.reverseProxy.enable or false) && cfg.enable;
            in
            lib.mkIf (navCfg.enable or false) {
              title = lib.mkDefault "Navidrome";
              description = lib.mkDefault "Self-hosted music streaming server and Subsonic API";
              category = lib.mkDefault "Media & Sync";
              badge = lib.mkDefault (if navProxied then "HTTPS · Subsonic" else "TCP ${toString navPort}");
              icon = lib.mkDefault "music";
              subdomain = lib.mkIf navProxied (lib.mkDefault (navCfg.reverseProxy.subdomain or "music"));
              proxyPass = lib.mkIf navProxied (lib.mkDefault "http://127.0.0.1:${toString navPort}");
              extraProxyConfig = lib.mkIf navProxied (
                lib.mkDefault ''
                  proxy_buffering off;
                  client_max_body_size 32M;
                ''
              );
              port = lib.mkIf (!navProxied) (lib.mkDefault navPort);
              path = lib.mkDefault "/app/";
              fallbackPath = lib.mkIf (navProxied && (navCfg.reverseProxy.mobileSubsonicPath or false)) (
                lib.mkDefault "/app/"
              );
              systemdUnit = lib.mkDefault "navidrome.service";
              order = lib.mkDefault 10;
            };

          syncthing = lib.mkIf (config.custom.services.syncthing.enable or false) {
            title = lib.mkDefault "Syncthing";
            description = lib.mkDefault "P2P folder sync; web GUI bound to loopback only";
            category = lib.mkDefault "Media & Sync";
            badge = lib.mkDefault "127.0.0.1:8384";
            icon = lib.mkDefault "sync";
            systemdUnit = lib.mkDefault "syncthing.service";
            hintCommand = lib.mkDefault "ssh -N -L 8384:127.0.0.1:8384 ${user}@{host}";
            order = lib.mkDefault 20;
          };

          harmonia = lib.mkIf (config.custom.services.buildServer.enable or false) {
            title = lib.mkDefault "Harmonia Cache";
            description = lib.mkDefault "Signed Nix binary cache serving pre-built host closures";
            category = lib.mkDefault "Infrastructure";
            badge = lib.mkDefault "TCP 5000";
            icon = lib.mkDefault "package";
            port = lib.mkDefault 5000;
            path = lib.mkDefault "/nix-cache-info";
            systemdUnit = lib.mkDefault "harmonia.service";
            order = lib.mkDefault 30;
          };

          litellm =
            let
              aiCfg = config.custom.services.ai or { };
              litellmCfg = aiCfg.litellm or { };
              pStr = toString (litellmCfg.port or 4000);
              litellmSettings = (config.services.litellm or { }).settings or { };
              fallbacks = litellmSettings.router_settings.fallbacks or [ ];
              modelNames = lib.unique (
                lib.filter builtins.isString (
                  map (m: m.model_name or null) (litellmSettings.model_list or [ ])
                )
              );
              fallbackText =
                if modelNames != [ ] then lib.concatStringsSep ", " modelNames else "AI model";
              modelSummary =
                if fallbacks != [ ] then
                  let
                    entry = builtins.head fallbacks;
                    names = if builtins.isAttrs entry then builtins.attrNames entry else [ ];
                  in
                  if names != [ ] then
                    let
                      primary = builtins.head names;
                      targets = lib.filter builtins.isString (lib.toList (entry.${primary} or [ ]));
                    in
                    if targets != [ ] then
                      "${primary} (${lib.concatStringsSep ", " targets} fallback)"
                    else
                      primary
                  else
                    fallbackText
                else
                  fallbackText;
            in
            lib.mkIf (litellmCfg.enable or false) {
              title = lib.mkDefault "LiteLLM Gateway";
              description = lib.mkDefault "Rotated ${modelSummary} proxy bound to loopback";
              category = lib.mkDefault "Infrastructure";
              badge = lib.mkDefault "127.0.0.1:${pStr}";
              icon = lib.mkDefault "code";
              systemdUnit = lib.mkDefault "litellm.service";
              hintCommand = lib.mkDefault "ssh -N -L ${pStr}:127.0.0.1:${pStr} ${user}@{host}";
              order = lib.mkDefault 35;
            };
        };

        extraLocations =
          let
            navCfg = config.custom.services.navidrome or { };
            navPort = navCfg.port or 4533;
            enableMobileSubsonic =
              cfg.enable
              && (navCfg.enable or false)
              && (navCfg.reverseProxy.enable or false)
              && (navCfg.reverseProxy.mobileSubsonicPath or false);
          in
          lib.mkIf enableMobileSubsonic (
            let
              navUpstream = "http://127.0.0.1:${toString navPort}";
              mkNavProxy = {
                proxyPass = navUpstream;
                extraConfig = ''
                  proxy_buffering off;
                  client_max_body_size 32M;
                '';
              };
            in
            {
              "= /app".return = "308 /app/";
              "/app/" = mkNavProxy;
              "/auth/" = mkNavProxy;
              "/api/" = mkNavProxy;
              "/rest/" = mkNavProxy;
              "/share/" = mkNavProxy;
              "/backgrounds/" = mkNavProxy;
              "/music/rest/" = {
                proxyPass = "${navUpstream}/rest/";
                extraConfig = ''
                  proxy_buffering off;
                '';
              };
              "/music/share/" = {
                proxyPass = "${navUpstream}/share/";
                extraConfig = ''
                  proxy_buffering off;
                '';
              };
            }
          );
      };
    }

    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = (cfg.tls.certificateFile == null) == (cfg.tls.keyFile == null);
          message = "custom.services.portal.tls: certificateFile and keyFile must either both be set or both be null (sops-backed).";
        }
        {
          assertion = lib.all validProjectName (builtins.attrNames cfg.projects);
          message = "custom.services.portal.projects: names must match [a-z0-9][a-z0-9_-]{0,22}.";
        }
        {
          assertion = lib.all (
            s:
            let
              targets =
                lib.optional (s.subdomain != null) "subdomain"
                ++ lib.optional (s.location != null) "location"
                ++ lib.optional (s.port != null) "port"
                ++ lib.optional (s.url != null) "url";
            in
            (s.proxyPass != null -> (s.location != null || s.subdomain != null))
            && (s.webRoot != null -> s.subdomain != null)
            && (s.fallbackPath != null -> lib.hasPrefix "/" s.fallbackPath)
            && (
              s.subdomain != null
              -> (((s.proxyPass != null) != (s.webRoot != null)) && validSubdomain s.subdomain)
            )
            && builtins.length targets <= 1
          ) (builtins.attrValues activeServices);
          message = "custom.services.portal.services: each entry may set at most one of subdomain, location, port, or url; subdomain must be a valid DNS label with either proxyPass or webRoot set.";
        }
        {
          assertion = builtins.length allSubdomains == builtins.length (lib.unique allSubdomains);
          message = "custom.services.portal.services: duplicate subdomain across active services.";
        }
        {
          assertion = lib.all (h: !(builtins.elem h primaryHosts)) subdomainHosts;
          message = "custom.services.portal.services: subdomain virtual host must not collide with serverName or serverAliases.";
        }
        {
          assertion = lib.all (
            loc:
            let
              norm = lib.removePrefix "= " loc;
            in
            lib.hasPrefix "/" norm
            && norm != "/icons"
            && !(lib.hasPrefix "/icons/" norm)
            && !(builtins.elem norm reservedLocations)
            && !(builtins.elem loc reservedLocations)
          ) allProxyLocations;
          message = "custom.services.portal: proxied service/project locations must start with '/' and not collide with reserved portal paths.";
        }
        {
          assertion = lib.all (
            name:
            let
              prj = activeProjects.${name};
            in
            prj.stripPrefix -> lib.hasSuffix "/" (projectLocation name prj)
          ) (builtins.attrNames activeProjects);
          message = "custom.services.portal.projects: location must end with '/' when stripPrefix is true.";
        }
        {
          assertion = builtins.length allProxyLocations == builtins.length (lib.unique allProxyLocations);
          message = "custom.services.portal: duplicate Nginx location across services/projects.";
        }
        {
          assertion =
            let
              projectPorts = map (prj: prj.port) (builtins.attrValues activeProjects);
            in
            !(builtins.elem cfg.statusPort projectPorts)
            && builtins.length projectPorts == builtins.length (lib.unique projectPorts);
          message = "custom.services.portal.projects: project ports must be unique and must not collide with statusPort.";
        }
      ];

      users.groups = {
        junix-portal = { };
      }
      // lib.mapAttrs' (name: _: lib.nameValuePair "portal-${name}" { }) managedProjects;

      users.users = {
        junix-portal = {
          isSystemUser = true;
          group = "junix-portal";
        };
      }
      // lib.mapAttrs' (
        name: _:
        lib.nameValuePair "portal-${name}" {
          isSystemUser = true;
          group = "portal-${name}";
        }
      ) managedProjects;

      sops.secrets = lib.mkIf useSopsTls {
        portal_tls_cert = {
          inherit sopsFile;
          key = "portal_tls_cert";
          owner = config.services.nginx.user;
          group = config.services.nginx.group;
          mode = "0400";
          reloadUnits = [ "nginx.service" ];
        };
        portal_tls_key = {
          inherit sopsFile;
          key = "portal_tls_key";
          owner = config.services.nginx.user;
          group = config.services.nginx.group;
          mode = "0400";
          reloadUnits = [ "nginx.service" ];
        };
      };

      networking.firewall = lib.mkIf cfg.openFirewall {
        allowedTCPPorts = [ 80 ] ++ lib.optional cfg.tls.enable 443;
      };

      services.nginx = {
        enable = true;
        recommendedProxySettings = lib.mkDefault true;
        recommendedTlsSettings = lib.mkDefault true;
        recommendedOptimisation = lib.mkDefault true;
        recommendedGzipSettings = lib.mkDefault true;

        virtualHosts = {
          ${cfg.serverName} = tlsVhostAttrs // {
            default = true;
            inherit (cfg) serverAliases;
            root = "${webRoot}";
            locations = {
              "/" = {
                index = "index.html";
                tryFiles = "$uri $uri/ =404";
                extraConfig = ''
                  add_header X-Content-Type-Options "nosniff" always;
                  add_header X-Frame-Options "DENY" always;
                  add_header Referrer-Policy "no-referrer" always;
                  add_header Content-Security-Policy "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'self';" always;
                '';
              };
              "= /api/status" = {
                proxyPass = "http://127.0.0.1:${toString cfg.statusPort}/api/status";
                extraConfig = ''
                  add_header X-Content-Type-Options "nosniff" always;
                '';
              };
            }
            // cfg.extraLocations
            // proxiedServiceLocations
            // proxiedProjectLocations;
          };
        }
        // subdomainVirtualHosts;
      };

      systemd.services = {
        junix-portal-status = {
          description = "Read-only JSON status daemon for ${config.networking.hostName} overview portal";
          wantedBy = [ "multi-user.target" ];
          after = [ "network.target" ];
          serviceConfig = {
            User = "junix-portal";
            Group = "junix-portal";
            ExecStart = utils.escapeSystemdExecArgs (
              [
                (lib.getExe pkgs.python3)
                "-B"
                "${./scripts/portal-status.py}"
                "--bind"
                "127.0.0.1"
                "--port"
                (toString cfg.statusPort)
                "--hostname"
                config.networking.hostName
                "--nightly-enabled"
                (if nightlyEnabled then "1" else "0")
                "--systemctl"
                "${config.systemd.package}/bin/systemctl"
              ]
              ++ statusUnitFlags
            );
            Restart = "on-failure";
            RestartSec = "2s";
            NoNewPrivileges = true;
            PrivateTmp = true;
            PrivateDevices = true;
            PrivateUsers = !config.boot.isContainer;
            ProtectSystem = "strict";
            ProtectHome = true;
            ProtectKernelTunables = true;
            ProtectKernelModules = true;
            ProtectKernelLogs = true;
            ProtectControlGroups = true;
            CapabilityBoundingSet = "";
            AmbientCapabilities = "";
            RestrictAddressFamilies = [
              "AF_UNIX"
              "AF_INET"
              "AF_INET6"
            ];
          };
        };
      }
      // lib.mapAttrs' (
        name: prj:
        lib.nameValuePair "portal-project-${name}" {
          description = "Managed portal web project (${name})";
          wantedBy = [ "multi-user.target" ];
          after = [ "network.target" ];
          environment = {
            HOST = "127.0.0.1";
            PORT = toString prj.port;
          }
          // prj.environment;
          serviceConfig = {
            User = "portal-${name}";
            Group = "portal-${name}";
            StateDirectory = "portal-project-${name}";
            StateDirectoryMode = "0700";
            WorkingDirectory =
              if prj.workingDirectory != null then prj.workingDirectory else "/var/lib/portal-project-${name}";
            ExecStart = prj.execStart;
            Restart = "on-failure";
            RestartSec = "3s";
            NoNewPrivileges = true;
            PrivateTmp = true;
            PrivateDevices = true;
            PrivateUsers = !config.boot.isContainer;
            ProtectSystem = "strict";
            ProtectHome = true;
          }
          // lib.optionalAttrs (prj.environmentFile != null) {
            EnvironmentFile = prj.environmentFile;
          };
        }
      ) managedProjects;
    })
  ];
}
