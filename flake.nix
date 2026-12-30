{
  description = "A Go and HAProxy-powered bouncer, ensuring that only the coolest browsers get access to the backend party!";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      forAllSystems = nixpkgs.lib.genAttrs [
        "x86_64-linux"
        "aarch64-linux"
      ];
    in
    {
      packages = forAllSystems (system: {
        default = nixpkgs.legacyPackages.${system}.callPackage ./nix/package.nix { };
      });

      nixosModules.default =
        { lib, pkgs, ... }:
        {
          imports = [ ./nix/module.nix ];
          services.berghain.package = lib.mkDefault self.packages.${pkgs.stdenv.hostPlatform.system}.default;
        };

      checks = forAllSystems (system: {
        package = self.packages.${system}.default;
        nixos-module = import ./nix/test.nix {
          inherit self;
          pkgs = nixpkgs.legacyPackages.${system};
        };
      });
    };
}
