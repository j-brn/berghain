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

      checks = forAllSystems (system: {
        package = self.packages.${system}.default;
      });
    };
}
