{ config, pkgs, sources, facts, ... }:
let
  oikosLib = import ../lib.nix {
    inherit sources;
    system = pkgs.stdenv.hostPlatform.system;
  };
  guestPkgs = import sources.nixpkgs {
    system = pkgs.stdenv.hostPlatform.system;
  };
  genericGuest = oikosLib.evalGuestEnv;

  closureInfo = guestPkgs.closureInfo {
    rootPaths = [ genericGuest.system ];
  };
  envRecord = pkgs.runCommand "oikos-env-record.json" { } ''
    digest=$(LC_ALL=C ${pkgs.coreutils}/bin/sort ${closureInfo}/store-paths | ${pkgs.coreutils}/bin/sha256sum | ${pkgs.coreutils}/bin/cut -d" " -f1)
    printf '{"env_digest":"%s","drvPath":"%s"}\n' "$digest" "${builtins.unsafeDiscardStringContext genericGuest.system.drvPath}" > $out
  '';

  envRunner = config.microvm.vms.env.config.config.microvm.declaredRunner;

in
{
  imports = [ "${sources.microvm}/nixos-modules/host" ];

  environment.systemPackages = map (
    task:
    pkgs.callPackage ../pkgs/oikos-run-task.nix {
      inherit task envRecord;
      runnerPath = envRunner;
      workspaceStaging = pkgs.runCommand "${task.name}-workspace" { } ''
        cp -r ${task.workspace} $out
      '';
    }
  ) facts.sandboxTasks;

  microvm.host.installCommand = false;

  microvm.vms = pkgs.lib.optionalAttrs (facts.sandboxTasks != [ ]) {
    env = {
      autostart = false;
      pkgs = guestPkgs;
      specialArgs = {
        inherit sources;
        envFiles = oikosLib.envFiles;
      };
      config = import ./task-guest.nix;
    };
  };
}
