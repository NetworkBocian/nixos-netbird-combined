{
  description = "NixOS module for NetBird's combined server (netbird-server)";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs =
    { self, nixpkgs }:
    let
      # the VM test needs KVM; checks are defined for Linux only
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      nixosModules = {
        default = ./modules/combined.nix;
        netbird-combined = ./modules/combined.nix;
      };

      checks = forAllSystems (pkgs: import ./tests { inherit pkgs; });
    };
}
