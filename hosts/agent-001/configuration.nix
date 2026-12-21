{ lib, pkgs, sources, ... }:
let
  facts = import ./facts.nix;
  oikosLib = import ../../lib.nix { inherit sources; };
  task = import ../../tasks/example.nix;
in
{
  imports = [
    ../../shared/base.nix
    "${sources.microvm}/nixos-modules/host"
  ];

  environment.systemPackages = [
    (pkgs.callPackage ../../pkgs/oikos-run-task.nix {
      inherit task;
      workspaceStaging = pkgs.runCommand "${task.name}-workspace" { } ''
        cp -r ${task.workspace} $out
      '';
    })
  ];

  fileSystems."/" = {
    device = facts.rootDevice;
    fsType = facts.fsType;
  };

  microvm.vms.task = {
    pkgs = import sources.nixpkgs { system = "x86_64-linux"; };
    specialArgs = {
      inherit sources;
      envFiles = oikosLib.envFiles;
      memMib = task.memMib;
      taskName = task.name;
      vcpu = task.vcpu;
    };
    config = import ../../shared/task-guest.nix;
  };

  networking.hostName = facts.hostName;
}
