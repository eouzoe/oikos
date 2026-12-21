{ pkgs, sources, ... }:
let
  facts = import ./facts.nix;
  oikosLib = import ../../lib.nix { inherit sources; };
  guestPkgs = import sources.nixpkgs { system = "x86_64-linux"; };
  launchers = map (
    task:
    pkgs.callPackage ../../pkgs/oikos-run-task.nix {
      inherit task;
      workspaceStaging = pkgs.runCommand "${task.name}-workspace" { } ''
        cp -r ${task.workspace} $out
      '';
    }
  ) facts.tasks;
in
{
  imports = [
    ../../shared/base.nix
    "${sources.microvm}/nixos-modules/host"
  ];

  environment.systemPackages = launchers;

  fileSystems."/" = {
    device = facts.rootDevice;
    fsType = facts.fsType;
  };

  microvm.host.installCommand = false;

  microvm.vms = builtins.listToAttrs (
    map (task: {
      name = task.name;
      value = {
        pkgs = guestPkgs;
        specialArgs = {
          inherit sources;
          envFiles = oikosLib.envFiles;
          memMib = task.memMib;
          taskName = task.name;
          vcpu = task.vcpu;
        };
        config = import ../../shared/task-guest.nix;
      };
    }) facts.tasks
  );

  networking.hostName = facts.hostName;
}
