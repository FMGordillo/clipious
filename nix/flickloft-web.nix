{
  lib,
  flutter,
}:
flutter.buildFlutterApplication ((import ./flutter-common.nix {inherit lib;}) // {
  pname = "flickloft-web";
  src = lib.cleanSource ../.;
  targetFlutterPlatform = "web";
  flutterMode = "release";
  flutterBuildFlags = ["--no-pub"];
})
