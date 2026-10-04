{
  description = "Screenshot-Mess development tools and runtime dependencies";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-26.05-darwin";
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      treefmt-nix,
    }:
    let
      system = "aarch64-darwin";
      pkgs = nixpkgs.legacyPackages.${system};
      formatting = treefmt-nix.lib.evalModule pkgs ./treefmt.nix;
      nixSources = pkgs.lib.fileset.toSource {
        root = ./.;
        fileset = pkgs.lib.fileset.unions [
          ./flake.nix
          ./treefmt.nix
        ];
      };
    in
    {
      formatter.${system} = formatting.config.build.wrapper;

      # Host Apple Swift/SDK is deliberately outside this shell's closure.
      # Do not add pkgs.swift (5.10) or a competing SDK to PATH.
      devShells.${system}.default = pkgs.mkShellNoCC {
        packages = [
          pkgs.just
          pkgs.swiftlint
          pkgs.exiftool
          pkgs.nixfmt
          pkgs.statix
          pkgs.deadnix
          pkgs.shellcheck
          formatting.config.build.wrapper
        ];
      };

      # Useful independently of the dev shell. The app package comes later.
      packages.${system}.runtime-tools = pkgs.symlinkJoin {
        name = "screenshot-mess-runtime-tools";
        paths = [ pkgs.exiftool ];
      };

      checks.${system} = {
        formatting = formatting.config.build.check self;
        nix-lint =
          pkgs.runCommand "screenshot-mess-nix-lint"
            {
              nativeBuildInputs = [
                pkgs.statix
                pkgs.deadnix
              ];
            }
            ''
              cd ${nixSources}
              statix check .
              deadnix --fail .
              touch "$out"
            '';
      };
    };
}
