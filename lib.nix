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
  evalGuest =
    task:
    import "${sources.nixpkgs}/nixos" {
      inherit system;
      configuration = {
        imports = [
          "${sources.microvm}/nixos-modules/microvm"
          ./shared/task-guest.nix
        ];
      };
      specialArgs = {
        inherit sources envFiles;
        memMib = task.memMib;
        taskName = task.name;
        taskTimeoutSeconds = task.timeoutSeconds;
        vcpu = task.vcpu;
      };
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
  inherit evalHost evalGuest envFiles;
}
