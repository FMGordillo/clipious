{
  lib,
  flutter,
  makeDesktopItem,
  copyDesktopItems,
  mpv,
  mpv-unwrapped,
  webkitgtk_4_1,
  gtk3,
  pkg-config,
  alsa-lib,
  libpulseaudio,
}:
  flutter.buildFlutterApplication ((import ./flutter-common.nix {inherit lib;}) // {
    pname = "flickloft";

    src = lib.cleanSourceWith {
      src = ../.;
      filter = path: type: let
        base = baseNameOf path;
      in
        !(builtins.elem base [
          ".git"
          ".devenv"
          ".direnv"
          "build"
          ".dart_tool"
          "android"
          "ios"
          "macos"
          "windows"
          "web"
          "result"
        ]);
    };

    runtimeDependencies = [
      mpv
      mpv-unwrapped
      webkitgtk_4_1
    ];

    nativeBuildInputs = [copyDesktopItems pkg-config];
    buildInputs = [
      webkitgtk_4_1
      gtk3
      alsa-lib
      libpulseaudio
      mpv-unwrapped
    ];

    desktopItems = [
      (makeDesktopItem {
        name = "io.github.fmgordillo.flickloft";
        exec = "clipious";
        icon = "clipious";
        desktopName = "Flickloft";
        genericName = "Invidious client";
        comment = "Privacy-focused YouTube client via Invidious";
        categories = ["AudioVideo" "Player" "Network"];
      })
    ];

    postInstall = ''
      mkdir -p $out/share/icons/hicolor/256x256/apps
      cp ${../assets/icon-with-background.png} $out/share/icons/hicolor/256x256/apps/clipious.png
      if [ -x "$out/bin/invidious" ] && [ ! -e "$out/bin/clipious" ]; then
        ln -s invidious "$out/bin/clipious"
      fi
    '';

    meta = with lib; {
      description = "Invidious client for Linux desktop";
      homepage = "https://github.com/FMGordillo/flickloft";
      license = licenses.agpl3Plus;
      platforms = ["x86_64-linux"];
      mainProgram = "clipious";
    };
  })
