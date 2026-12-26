{ pkgs, ... }:
let
  sources = import ./npins;
  system = pkgs.stdenv.system;
  oikosLib = import ./lib.nix { inherit sources system; };
  oikosPkgs = import sources.nixpkgs { inherit system; };
  hmLib = import "${sources.home-manager}/lib" { lib = oikosPkgs.lib; };
  hostNames = builtins.attrNames (builtins.readDir ./hosts);
  hostFacts = builtins.listToAttrs (
    map (name: {
      inherit name;
      value = import ./hosts/${name}/facts.nix;
    }) hostNames
  );
  nixosHosts = oikosPkgs.lib.filterAttrs (
    _: facts: (facts.systemLayer or "none") == "nixos"
  ) hostFacts;
  evalHosts = builtins.mapAttrs (name: _: oikosLib.evalHost name) nixosHosts;
  homePkgs = import sources.nixpkgs {
    inherit system;
    config.allowUnfreePredicate =
      pkg: oikosPkgs.lib.getName pkg == "claude-code";
  };
  homes = builtins.mapAttrs (
    name: facts:
    (hmLib.homeManagerConfiguration {
      pkgs = homePkgs;
      modules = [ ./shared/home.nix ];
      extraSpecialArgs = {
        envFiles = oikosLib.envFiles;
        inherit facts;
        homeDirectoryOverride = "";
      };
    }).activationPackage
  ) hostFacts;
  runTaskHosts = oikosPkgs.lib.filterAttrs (
    _: facts: (facts.sandboxTasks or [ ]) != [ ]
  ) hostFacts;
in
{
  packages = with pkgs; [
    nushell
    jq
  ];

  processes.verify-eval = {
    exec = "nu .nu/verify-eval.nu";
    start.enable = false;
  };

  processes.verify-fetch = {
    exec = "nu .nu/verify-fetch.nu";
    start.enable = false;
  };

  processes.verify-boot = {
    exec = "nu .nu/verify-boot.nu";
    start.enable = false;
  };

  processes.verify-task = {
    exec = "nu .nu/verify-task.nu";
    start.enable = false;
  };

  outputs =
    builtins.listToAttrs (
      map (
        name:
        {
          name = "systems-${name}";
          value = evalHosts.${name}.system;
        }
      ) (builtins.attrNames evalHosts)
      ++ map (
        name:
        {
          name = "vms-${name}";
          value = evalHosts.${name}.vm;
        }
      ) (builtins.attrNames evalHosts)
      ++ map (
        name:
        {
          name = "homes-${name}";
          value = homes.${name};
        }
      ) (builtins.attrNames homes)
      ++ map (
        name:
        {
          name = "rollouts-${name}";
          value = oikosPkgs.callPackage ./pkgs/oikos-rollout.nix {
            systemPath = evalHosts.${name}.system;
          };
        }
      ) (builtins.attrNames evalHosts)
      ++ map (
        name:
        {
          name = "pushCaches-${name}";
          value = oikosPkgs.callPackage ./pkgs/oikos-push-cache.nix {
            repoRoot = ./.;
            host = name;
            systemPath = evalHosts.${name}.system;
          };
        }
      ) (builtins.attrNames evalHosts)
      ++ builtins.concatMap (
        name:
        map (task: {
          name = "runTasks-${name}-${task.name}";
          value = oikosLib.mkTaskRunner {
            hostName = name;
            inherit task;
          };
        }) runTaskHosts.${name}.sandboxTasks
      ) (builtins.attrNames runTaskHosts)
    )
    // {
      bundle = oikosPkgs.callPackage ./pkgs/oikos-bundle.nix { };
      bundleRust = oikosPkgs.callPackage ./pkgs/oikos-bundle-rust.nix { };
      newHost = oikosPkgs.callPackage ./pkgs/oikos-new-host.nix { };
      newAccount = oikosPkgs.callPackage ./pkgs/oikos-new-account.nix { };
      installSystem = oikosPkgs.callPackage ./pkgs/oikos-install.nix { repoRoot = ./.; };
    };
}
