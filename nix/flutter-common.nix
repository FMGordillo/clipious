{lib}: let
  versionLine = lib.findFirst (lib.hasPrefix "version:") (throw "Missing version in pubspec.yaml") (lib.splitString "\n" (builtins.readFile ../pubspec.yaml));
in {
  version = lib.head (lib.splitString "+" (lib.trim (lib.removePrefix "version:" versionLine)));
  pubspecLock = lib.importJSON ./pubspec-lock.json;

  gitHashes = {
    river_player = "sha256-mmDK2C2Etdrpe/JBSzEaPz3Ng1pQKWiyrc7nYCVKcNk=";
    receive_sharing_intent = "sha256-8D5ZENARPZ7FGrdIErxOoV3Ao35/XoQ2tleegI42ZUY=";
  };

  # Flutter 3.44 + dartConfigHook can leave package_graph.json incomplete.
  # Ship a graph from `flutter pub get`.
  preBuild = ''
    mkdir -p .dart_tool
    cp ${./package_graph.json} .dart_tool/package_graph.json
  '';
}
