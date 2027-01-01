_: prev: {
  # Temporary workaround: nixpkgs bumped libzen to 0.4.42 while libmediainfo
  # stayed at 26.10 (ZenLib 0.4.42 refactored BitStream_Fast::BufferUnderRun).
  # Remove this overlay once nixpkgs updates libmediainfo or reverts libzen.
  libzen =
    assert prev.lib.assertMsg (prev.libmediainfo.version == "26.10" && prev.libzen.version == "0.4.42")
      "modules/overlays/libzen.nix is obsolete (nixpkgs has libzen ${prev.libzen.version}, libmediainfo ${prev.libmediainfo.version}); remove it.";
    prev.libzen.overrideAttrs {
      version = "0.4.41";
      src = prev.fetchurl {
        url = "https://mediaarea.net/download/source/libzen/0.4.41/libzen_0.4.41.tar.xz";
        hash = "sha256-kzutO37NKdxr3IioNkXIPf0JjBWwuQ1hd6N/oVNnBOg=";
      };
    };
}
