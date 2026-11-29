(
  final: prev:
  let
    brokenElectronVersion = "45.4.1";
    targetElectronVersion = "44.11.4";
  in
  {
    obsidian = prev.obsidian.override (
      old:
      assert final.lib.assertMsg (old.electron.version == brokenElectronVersion)
        "obsidian now uses electron ${old.electron.version} instead of ${brokenElectronVersion}; remove this overlay.";
      {
        electron = final.electron_44-bin.overrideAttrs (
          finalAttrs: _previousAttrs: {
            version = targetElectronVersion;

            src = final.fetchurl {
              url = "https://github.com/electron/electron/releases/download/v${finalAttrs.version}/electron-v${finalAttrs.version}-linux-x64.zip";
              hash = "sha256-C0zwxA2YXXIFo3NBA7pwi1emxjIef54VzjzjJsjIZOY=";
            };
          }
        );
      }
    );
  }
)
