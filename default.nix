{
  sources ? import ./npins,
  system ? builtins.currentSystem,
}:
let
  oikosLib = import ./lib.nix { inherit sources; };
  pkgs = import sources.nixpkgs { inherit system; };
  hostNames = builtins.attrNames (builtins.readDir ./hosts);
  hosts = builtins.listToAttrs (
    map (name: {
      inherit name;
      value = oikosLib.evalHost name;
    }) hostNames
  );
in
{
  systems = builtins.mapAttrs (_: eval: eval.system) hosts;
  rollout = pkgs.callPackage ./pkgs/oikos-rollout.nix {
    systemPath = hosts.agent-001.system;
  };
  newHost = pkgs.callPackage ./pkgs/oikos-new-host.nix { };
  pushCache = pkgs.callPackage ./pkgs/oikos-push-cache.nix {
    systemPath = hosts.agent-001.system;
  };
  vms = builtins.mapAttrs (_: eval: eval.vm) hosts;
  shell = pkgs.mkShell {
    packages = with pkgs; [ npins ];
  };
}
