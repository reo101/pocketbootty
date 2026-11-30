inputs:
inputs.flake-parts.lib.mkFlake { inherit inputs; } (
  {
    withSystem,
    flake-parts-lib,
    lib,
    config,
    ...
  }:
  {
    systems = import inputs.systems.outPath;

    imports = [
      inputs.flake-file.flakeModules.default
    ];

    flake-file = {
      nixConfig = {
        commit-lockfile-summary = "chore(flake): update `flake.lock`";
        extra-experimental-features = [
          "pipe-operators"
        ];
      };

      inputs = {
        systems = {
          url = "github:nix-systems/default";
        };

        nixpkgs = {
          url = "github:nixos/nixpkgs/nixos-unstable";
        };

        flake-file = {
          url = "github:denful/flake-file";
        };

        flake-parts = {
          url = "github:hercules-ci/flake-parts";
          inputs.nixpkgs-lib.follows = "nixpkgs";
        };

        zig-flake = {
          url = "github:silversquirl/zig-flake";
          inputs.nixpkgs.follows = "nixpkgs";
        };

        zls = {
          url = "github:zigtools/zls/0.17.0";
          inputs.nixpkgs.follows = "nixpkgs";
          inputs.zig-flake.follows = "zig-flake";
        };
      };
    };

    debug = true;

    perSystem =
      {
        inputs',
        pkgs,
        system,
        ...
      }:
      let
        zig = inputs'.zig-flake.packages.zig_0_17_1;
        nativeInputs = [
          # pkgs.some-libraries
        ];
        nativeLibraryPath = lib.makeLibraryPath nativeInputs;
        nativeIncludePath = lib.makeSearchPathOutput "dev" "include" nativeInputs;
        nativePkgConfigPath = lib.makeSearchPathOutput "dev" "lib/pkgconfig" nativeInputs;
      in
      {
        devShells.default = pkgs.mkShell {
          packages = [
            zig
            inputs'.zls.packages.default

            pkgs.pkg-config
          ];
          buildInputs = nativeInputs;

          env = {
            PKG_CONFIG_PATH = nativePkgConfigPath;
            C_INCLUDE_PATH = nativeIncludePath;
            LIBRARY_PATH = nativeLibraryPath;
            LD_LIBRARY_PATH = nativeLibraryPath;
          };
        };
      };
  }
)
