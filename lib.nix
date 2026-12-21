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
  # 通用 guest（新路徑）：每個 env 只建一次，不接受任何 task 欄位。
  # taskName/timeoutSeconds/command/vcpu/memMib/account 一律不進 guest
  # evaluation，改由 launcher 啟動時產生的 runtime spec JSON 經 workspace
  # 通道傳入（見 pkgs/oikos-run-task.nix 與 shared/task-guest.nix）。
  # 因此改 timeout/command 只換 runtime spec，不換 guest closure。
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
  # DEPRECATED（向後相容保留）：舊簽名 evalGuest(task) 僅保留銜接，
  # 參數 _task 的任何欄位都不再傳入 guest（timeout 等已改走 runtime
  # spec）；新程式碼請直接用 evalGuestEnv。
  evalGuest = _task: evalGuestEnv;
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
  inherit evalHost evalGuest evalGuestEnv envFiles;
}
