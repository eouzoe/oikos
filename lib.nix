{ sources, system }:
let
  collectEnvFiles =
    dir: rel:
    builtins.concatMap (
      name:
      let
        path = dir + "/${name}";
        relPath = if rel == "" then name else "${rel}/${name}";
      in
      if (builtins.readDir dir).${name} == "directory" then
        collectEnvFiles path relPath
      else if (builtins.readDir dir).${name} == "symlink" then
        [ ]
      else
        [
          {
            inherit relPath;
            source = path;
          }
        ]
    ) (builtins.attrNames (builtins.readDir dir));
  envFiles = collectEnvFiles ./env/claude "";
  evalGuestEnv = import "${sources.nixpkgs}/nixos" {
    inherit system;
    configuration = {
      imports = [
        "${sources.microvm}/nixos-modules/microvm"
        ./shared/task-guest.nix
      ];
    };
    specialArgs = {
      inherit sources envFiles;
    };
  };
  evalGuest = _task: evalGuestEnv;
  mkTaskRunner =
    { hostName, task }:
    let
      pkgs = import sources.nixpkgs { inherit system; };
      guestPkgs = pkgs;
      closureInfo = guestPkgs.closureInfo {
        rootPaths = [ evalGuestEnv.system ];
      };
      envRecord = pkgs.runCommand "oikos-env-record.json" { } ''
        digest=$(LC_ALL=C ${pkgs.coreutils}/bin/sort ${closureInfo}/store-paths | ${pkgs.coreutils}/bin/sha256sum | ${pkgs.coreutils}/bin/cut -d" " -f1)
        printf '{"env_digest":"%s","drvPath":"%s"}\n' "$digest" "${builtins.unsafeDiscardStringContext evalGuestEnv.system.drvPath}" > $out
      '';
      runnerPath = (evalHost hostName).config.microvm.vms.env.config.config.microvm.declaredRunner;
      workspaceStaging = pkgs.runCommand "${task.name}-workspace" { } ''
        cp -r ${task.workspace} $out
      '';
    in
    pkgs.callPackage ./pkgs/oikos-run-task.nix {
      inherit
        task
        envRecord
        runnerPath
        workspaceStaging
        ;
    };
  evalHost =
    name:
    import "${sources.nixpkgs}/nixos" {
      inherit system;
      configuration = ./hosts/${name}/configuration.nix;
      specialArgs = {
        inherit sources;
        facts = import ./hosts/${name}/facts.nix;
      };
    };
in
{
  inherit
    evalHost
    evalGuest
    evalGuestEnv
    envFiles
    mkTaskRunner
    ;
}
