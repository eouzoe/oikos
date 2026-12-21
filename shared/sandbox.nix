{ pkgs, sources, facts, ... }:
let
  oikosLib = import ../lib.nix {
    inherit sources;
    system = pkgs.stdenv.hostPlatform.system;
  };
  guestPkgs = import sources.nixpkgs {
    system = pkgs.stdenv.hostPlatform.system;
  };
in
{
  imports = [ "${sources.microvm}/nixos-modules/host" ];

  environment.systemPackages = map (
    task:
    pkgs.callPackage ../pkgs/oikos-run-task.nix {
      inherit task;
      envDigest = builtins.unsafeDiscardStringContext (
        (oikosLib.evalGuest task).system.drvPath
      );
      workspaceStaging = pkgs.runCommand "${task.name}-workspace" { } ''
        cp -r ${task.workspace} $out
      '';
    }
  ) facts.sandboxTasks;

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
          taskTimeoutSeconds = task.timeoutSeconds;
          vcpu = task.vcpu;
        };
        config = import ./task-guest.nix;
      };
    }) facts.sandboxTasks
  );
}
