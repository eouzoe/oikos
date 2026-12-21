let
  sources = import ../../npins;
in
import "${sources.nixpkgs}/nixos" {
  system = "x86_64-linux";
  configuration = ./configuration.nix;
  specialArgs = { inherit sources; };
}
