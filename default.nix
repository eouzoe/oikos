{
  sources ? import ./npins,
  system ? builtins.currentSystem,
  homeDirectory ? "",
  homeDirectoryOverride ? "",
}:
let
  effectiveHomeDirectory =
    if homeDirectoryOverride != "" then homeDirectoryOverride else homeDirectory;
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
  homePkgs = import sources.nixpkgs {
    inherit system;
    config.allowUnfreePredicate =
      pkg: pkgs.lib.getName pkg == "claude-code";
  };
  homes = builtins.mapAttrs (
    name: facts:
    (hmLib.homeManagerConfiguration {
      pkgs = homePkgs;
      modules = [ ./shared/home.nix ];
      extraSpecialArgs = {
        envFiles = oikosLib.envFiles;
        inherit facts;
        homeDirectoryOverride = effectiveHomeDirectory;
      };
    }).activationPackage
  ) hostFacts;
in
{
  systems = builtins.mapAttrs (_: eval: eval.system) evalHosts;
  vms = builtins.mapAttrs (_: eval: eval.vm) evalHosts;
  inherit homes;
  rollouts = builtins.mapAttrs (
    _: eval:
    pkgs.callPackage ./pkgs/oikos-rollout.nix {
      systemPath = eval.system;
    }
  ) evalHosts;
  runTasks = builtins.mapAttrs (
    name: facts:
    builtins.listToAttrs (
      map (task: {
        name = task.name;
        value = oikosLib.mkTaskRunner {
          hostName = name;
          inherit task;
        };
      }) facts.sandboxTasks
    )
  ) (pkgs.lib.filterAttrs (_: facts: (facts.sandboxTasks or [ ]) != [ ]) hostFacts);
  bundle = pkgs.callPackage ./pkgs/oikos-bundle.nix { };
  bundleRust = pkgs.callPackage ./pkgs/oikos-bundle-rust.nix { };
  newHost = pkgs.callPackage ./pkgs/oikos-new-host.nix { };
  newAccount = pkgs.callPackage ./pkgs/oikos-new-account.nix { };
  installSystem = pkgs.callPackage ./pkgs/oikos-install.nix { repoRoot = ./.; };
  pushCaches = builtins.mapAttrs (
    name: eval:
    pkgs.callPackage ./pkgs/oikos-push-cache.nix {
      repoRoot = ./.;
      host = name;
      systemPath = eval.system;
    }
  ) evalHosts;
  shell = pkgs.mkShell {
    packages = with pkgs; [ npins ];
  };
}
