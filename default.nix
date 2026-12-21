{
  sources ? import ./npins,
  system ? builtins.currentSystem,
  task ? import ./tasks/example.nix,
}:
let
  hostNames = [ "agent-001" ];
  evalHost =
    name:
    import "${sources.nixpkgs}/nixos" {
      inherit system;
      configuration = ./hosts/${name}/configuration.nix;
      specialArgs = { inherit sources; };
    };
  hosts = builtins.listToAttrs (
    map (name: {
      inherit name;
      value = evalHost name;
    }) hostNames
  );
  taskGuest = import "${sources.nixpkgs}/nixos" {
    system = "x86_64-linux";
    configuration = ./shared/task-guest.nix;
    specialArgs = {
      inherit sources;
      memMib = task.memMib;
      vcpu = task.vcpu;
    };
  };
  pkgs = import sources.nixpkgs { inherit system; };
in
{
  systems = builtins.mapAttrs (_: eval: eval.system) hosts;
  inherit taskGuest;
  taskRunner = taskGuest.config.microvm.declaredRunner;
  taskSystem = taskGuest.system;
  vms = builtins.mapAttrs (_: eval: eval.vm) hosts;
  shell = pkgs.mkShell {
    packages = with pkgs; [
      npins
      git
    ];
  };
}
