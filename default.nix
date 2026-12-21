{
  sources ? import ./npins,
  system ? builtins.currentSystem,
  homeDirectory ? "",
}:
let
  oikosLib = import ./lib.nix { inherit sources system; };
  pkgs = import sources.nixpkgs { inherit system; };
  hmLib = import "${sources.home-manager}/lib" { lib = pkgs.lib; };
  hostNames = builtins.attrNames (builtins.readDir ./hosts);
  hostFacts = builtins.listToAttrs (
    map (name: {
      inherit name;
      value = import ./hosts/${name}/facts.nix;
    }) hostNames
  );
  nixosHosts = pkgs.lib.filterAttrs (
    _: facts: (facts.systemLayer or "none") == "nixos"
  ) hostFacts;
  evalHosts = builtins.mapAttrs (name: _: oikosLib.evalHost name) nixosHosts;
  homes = builtins.mapAttrs (
    name: facts:
    (hmLib.homeManagerConfiguration {
      inherit pkgs;
      modules = [ ./shared/home.nix ];
      extraSpecialArgs = {
        envFiles = oikosLib.envFiles;
        inherit facts;
        homeDirectoryOverride = homeDirectory;
      };
    }).activationPackage
  ) hostFacts;
in
{
  systems = builtins.mapAttrs (_: eval: eval.system) evalHosts;
  vms = builtins.mapAttrs (_: eval: eval.vm) evalHosts;
  inherit homes;
  rollout = pkgs.callPackage ./pkgs/oikos-rollout.nix {
    systemPath = evalHosts.agent-001.system;
  };
  newHost = pkgs.callPackage ./pkgs/oikos-new-host.nix { };
  pushCache = pkgs.callPackage ./pkgs/oikos-push-cache.nix {
    repoRoot = ./.;
    systemPath = evalHosts.agent-001.system;
  };
  shell = pkgs.mkShell {
    packages = with pkgs; [ npins ];
  };
}
