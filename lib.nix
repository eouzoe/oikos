{ sources }:
let
  pkgs = import sources.nixpkgs { system = "x86_64-linux"; };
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
      else
        [
          {
            inherit relPath;
            source = path;
          }
        ]
    ) (builtins.attrNames (builtins.readDir dir));
  envFiles = collectEnvFiles ./env/claude "";
  evalHost =
    name:
    import "${sources.nixpkgs}/nixos" {
      system = "x86_64-linux";
      configuration = ./hosts/${name}/configuration.nix;
      specialArgs = {
        inherit sources;
        facts = import ./hosts/${name}/facts.nix;
      };
    };
in
{
  inherit evalHost envFiles pkgs;
}
