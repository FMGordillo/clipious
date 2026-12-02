{
  description = "Flickloft — Invidious client for Linux and web";

  inputs = {
    nixpkgs-build.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs = {
    self,
    nixpkgs-build,
  }: let
    systems = ["x86_64-linux"];
    forAllSystems = f: nixpkgs-build.lib.genAttrs systems (system: f nixpkgs-build.legacyPackages.${system});
    deprecated = output: nixpkgs-build.lib.warn "${output}.clipious is deprecated; use ${output}.flickloft";
  in {
    packages = forAllSystems (pkgs: rec {
      flickloft = pkgs.callPackage ./nix/clipious-linux.nix {};
      flickloft-web = pkgs.callPackage ./nix/flickloft-web.nix {};
      clipious = deprecated "packages" flickloft;
      default = flickloft;
    });

    apps = forAllSystems (pkgs: rec {
      flickloft = {
        type = "app";
        program = "${self.packages.${pkgs.stdenv.hostPlatform.system}.flickloft}/bin/clipious";
      };
      clipious = deprecated "apps" flickloft;
      default = flickloft;
    });

    homeManagerModules = rec {
      flickloft = { config, lib, pkgs, ... }: {
        imports = [
          (lib.mkRenamedOptionModule ["programs" "clipious" "enable"] ["programs" "flickloft" "enable"])
        ];
        options.programs.flickloft.enable = lib.mkEnableOption "Flickloft";

        config = lib.mkIf config.programs.flickloft.enable {
          home.packages = [self.packages.${pkgs.stdenv.hostPlatform.system}.flickloft];
        };
      };
      clipious = deprecated "homeManagerModules" flickloft;
      default = flickloft;
    };
  };
}
