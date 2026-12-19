{
  config,
  lib,
  osConfig ? null,
  pkgs,
  ...
}:

let
  mediaEnabled = if osConfig != null then (osConfig.custom.desktop.media.enable or false) else true;
  surroundEnabled = config.custom.audio.virtualSurround.enable or false;

  # Modern anime / video GLSL shaders
  artcnn = pkgs.fetchFromGitHub {
    owner = "Artoriuz";
    repo = "ArtCNN";
    rev = "v1.6.2";
    hash = "sha256-/cNJj7ah2Jux8pWGngPEjdhKRG1JsPBmb6EsJnQCCAM=";
  };

  cfl = pkgs.fetchFromGitHub {
    owner = "Artoriuz";
    repo = "glsl-chroma-from-luma-prediction";
    rev = "066dff964b83aa34e893de25d590874bf8c8e94f";
    hash = "sha256-DsO/tfpuOyh2OYyyTgcE1A+mPoyuN1leT4Ns89lxfC4=";
  };

  ssimDownscaler = pkgs.fetchurl {
    url = "https://gist.githubusercontent.com/igv/36508af3ffc84410fe39761d6969be10/raw/38992bce7f9ff844f800820df0908692b65bb74a/SSimDownscaler.glsl";
    hash = "sha256-9G9HEKFi0XBYudgu2GEFiLDATXvgfO9r8qjEB3go+AQ=";
  };

  # Presets (CfL hooks chroma, ArtCNN hooks luma >=1.3x scale, SSim hooks downscale)
  cflShader = "${cfl}/CfL_Prediction.glsl";

  shadersDS = [
    cflShader
    "${artcnn}/GLSL/ArtCNN_C4F32_DS.glsl" # Denoise + Sharpen (Web/Streaming default)
    ssimDownscaler
  ];

  shadersDN = [
    cflShader
    "${artcnn}/GLSL/ArtCNN_C4F32_DN.glsl" # Heavy Denoise + Soften (Blocky YouTube)
    ssimDownscaler
  ];

  shadersNeutral = [
    cflShader
    "${artcnn}/GLSL/ArtCNN_C4F32.glsl" # Faithful 2x (Clean Blu-ray / Remux)
    ssimDownscaler
  ];

  shadersLight = [
    cflShader
    "${artcnn}/GLSL/ArtCNN_C4F16_DS.glsl" # Lightweight 2x (Low GPU / Battery)
    ssimDownscaler
  ];

  shadersChromaOnly = [
    cflShader
    ssimDownscaler
  ];

  joinShaders = builtins.concatStringsSep ":";

  setShaders =
    list:
    "no-osd change-list glsl-shaders clr \"\""
    + lib.optionalString (list != [ ]) (
      "; " + lib.concatMapStringsSep "; " (s: "no-osd change-list glsl-shaders append \"${s}\"") list
    );
in
lib.mkIf mediaEnabled {
  programs.mpv = {
    enable = true;

    defaultProfiles = [ "high-quality" ];

    scripts = with pkgs.mpvScripts; [
      uosc
      mpris
      thumbfast
      sponsorblock
      quality-menu
    ];

    profiles =
      lib.optionalAttrs surroundEnabled {
        multichannel = {
          profile-cond = "(p[\"audio-params/channel-count\"] or 0) > 2";
          profile-restore = "copy";
          audio-device = "pipewire/effect_input.virtual-surround-7.1-hesuvi";
        };
      }
      // {
        # Keep 10-bit HDR clean: disable 8-bit debanding on all HDR (including 4K HDR)
        hdr = {
          profile-cond = "video_params and (video_params['gamma'] == 'pq' or video_params['gamma'] == 'hlg')";
          profile-restore = "copy";
          deband = "no";
        };

        # Disable SDR anime upscalers on sub-4K HDR (kept separate from native4k to avoid restore clashes)
        hdr-shaders = {
          profile-cond = "video_params and (video_params['gamma'] == 'pq' or video_params['gamma'] == 'hlg') and ((video_params['w'] or 0) < 3840 and (video_params['h'] or 0) < 2160)";
          profile-restore = "copy";
          glsl-shaders = joinShaders shadersChromaOnly;
        };

        # Skip upscaling/downscaling shaders on native 4K while preserving debanding
        native4k = {
          profile-cond = "video_params and ((video_params['w'] or 0) >= 3840 or (video_params['h'] or 0) >= 2160)";
          profile-restore = "copy";
          glsl-shaders = "";
          dscale = "hermite";
          linear-downscaling = "yes";
        };
      };

    config = {
      # Renderer & Hardware
      vo = "gpu-next";
      gpu-api = "vulkan";
      gpu-context = "waylandvk";
      hwdec = "auto-safe";
      deinterlace = "no";
      target-colorspace-hint = "yes";
      "inverse-tone-mapping" = "no";

      # Scaling & Modern Shaders
      glsl-shaders = joinShaders shadersDS;
      scale = "ewa_lanczossharp";
      scale-antiring = 0.7;
      dscale = "mitchell"; # Tuned for SSimDownscaler
      linear-downscaling = "no"; # Required by SSimDownscaler
      correct-downscaling = "yes";
      dither-depth = "auto";

      # Tuned Debanding
      deband = "yes";
      deband-iterations = 2;
      deband-threshold = 40;
      deband-range = 20;
      deband-grain = 12;

      # Playback Behaviour
      loop-file = "no";
      shuffle = "no";
      keep-open = "yes";
      save-position-on-quit = "yes";
      pause = "no";

      # Audio
      ao = "pipewire";
      audio-channels = "auto-safe";
      gapless-audio = "yes";
      volume-max = 100;

      # UI (Delegated to uosc)
      osc = "no";
      osd-bar = "no";
      border = "no";
      cursor-autohide = 500;

      # YouTube / Streaming
      ytdl-format = "bestvideo+bestaudio/best";
      cache = "yes";
      demuxer-max-bytes = "400M";
      demuxer-max-back-bytes = "150M";

      sub-auto = "fuzzy";
      subs-with-matching-audio = "no";
      demuxer-mkv-subtitle-preroll = "yes";
      embeddedfonts = "yes";
      sub-ass-use-video-data = "all";
      sub-font-size = 44;
      sub-border-size = 2.8;
      sub-blur = 0.2;
    };

    bindings = {
      # uosc menus
      "tab" = "script-binding uosc/menu";
      "MBTN_RIGHT" = "script-binding uosc/menu";
      "c" = "script-binding uosc/chapters";
      "p" = "script-binding uosc/playlist";
      "s" = "script-binding uosc/subtitles";
      "a" = "script-binding uosc/audio";
      "Q" = "script-binding uosc/stream-quality";

      # Window & Playback Controls
      "q" = "quit";
      "SPACE" = "cycle pause";
      "MBTN_LEFT" = "cycle pause";
      "f" = "cycle fullscreen";
      "MBTN_LEFT_DBL" = "cycle fullscreen";

      # Seeking
      "right" = "seek 5";
      "left" = "seek -5";
      "shift+right" = "seek 1 exact";
      "shift+left" = "seek -1 exact";

      # Volume
      "WHEEL_UP" = "add volume 5";
      "up" = "add volume 5";
      "WHEEL_DOWN" = "add volume -5";
      "down" = "add volume -5";

      # Speed Control
      "[" = "add speed -0.1";
      "]" = "add speed 0.1";
      "BS" = "set speed 1.0";

      # Subtitle Position
      "t" = "add sub-pos +1";
      "shift+t" = "add sub-pos -1";
      "ctrl+t" = "set sub-pos 100";

      # Video Adjustments
      "r" = "cycle_values video-rotate 90 180 270 0";
      "h" = "cycle deband; show-text \"Deband: \${deband}\"";
      "d" = "cycle deinterlace; show-text \"Deinterlace: \${deinterlace}\"";
      "H" =
        "set deband-iterations 3; set deband-threshold 60; set deband-range 28; set deband-grain 18; show-text \"Deband: Heavy (Blocky Web)\"";
      "ctrl+h" =
        "set deband-iterations 2; set deband-threshold 40; set deband-range 20; set deband-grain 12; show-text \"Deband: Normal\"";

      # Information & Utilities
      "i" = "show-text \"\${path}\" 3000";
      "I" = "script-binding stats/display-stats";
      "ctrl+i" = "script-binding stats/display-stats-toggle";

      # Modern Shader Presets
      "ctrl+1" = "${setShaders shadersDS}; show-text \"Shaders: ArtCNN DS (Web / Streaming)\"";
      "ctrl+3" = "${setShaders shadersDN}; show-text \"Shaders: ArtCNN DN (Heavy Denoise)\"";
      "ctrl+4" = "${setShaders shadersNeutral}; show-text \"Shaders: ArtCNN Neutral (Blu-ray)\"";
      "ctrl+5" = "${setShaders shadersLight}; show-text \"Shaders: ArtCNN Light (C4F16 DS)\"";
      "ctrl+0" = "${setShaders shadersChromaOnly}; show-text \"Shaders: CfL Chroma Only (Live-Action)\"";
      "ctrl+BS" = "${setShaders [ ]}; show-text \"Shaders: OFF (Raw)\"";

      # HDR Controls
      "ctrl+2" = "cycle inverse-tone-mapping; show-text \"SDR-to-HDR Upmap: \${inverse-tone-mapping}\"";
      "ctrl+alt+2" =
        "cycle_values tone-mapping spline bt.2446a; show-text \"ITM Curve: \${tone-mapping}\"";
    };
  };
}
