{
  description = "FLClash packaged for NixOS, with a declarative helper service";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs, ... }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
      flclash = pkgs.callPackage ./package.nix { };
    in
    {
      packages.${system} = {
        default = flclash;
        inherit flclash;
      };

      nixosModules.default = import ./modules/nixos.nix {
        inherit (self) packages;
      };
    };
}
