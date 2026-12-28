_: prev: {
  # Add the hand-tuned MilkDrop remix to Feishin's bundled Butterchurn list.
  # and interpolate MPRIS Position between periodic player updates.
  # This intentionally patches the version pinned by nixpkgs; refresh the patch
  # context when updating the nixpkgs input if Feishin moves these files.
  # The upstream component directory is misspelled "butternchurn"; keep that
  # spelling unless Feishin itself renames the directory.
  feishin = prev.feishin.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ./feishin-royal-mashup.patch
      ./feishin-mpris-position.patch
    ];

    postPatch = (old.postPatch or "") + ''
      cp ${../../assets/presets/royal-mashup-remix.butterchurn.ts} \
        src/renderer/features/visualizer/components/butternchurn/royal-mashup-remix.ts
    '';
  });
}
