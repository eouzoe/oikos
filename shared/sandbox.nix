{ config, pkgs, sources, facts, ... }:
let
  oikosLib = import ../lib.nix {
    inherit sources;
    system = pkgs.stdenv.hostPlatform.system;
  };
  guestPkgs = import sources.nixpkgs {
    system = pkgs.stdenv.hostPlatform.system;
  };
  # 通用 guest（新路徑）：每個 env 只建一次 closure，不再 per-task 建 VM。
  genericGuest = oikosLib.evalGuestEnv;

  # envDigest 新定義與生成方式（只記錄 digest 與 drvPath 兩個欄位，
  # 見下方 envRecord derivation 的輸出 JSON）：
  #   env_digest = SHA256( canonical closure 清單 )
  # canonical closure 清單 = 通用 guest system closure 的 store path
  # 清單，以 LC_ALL=C sort 排序、每行一條、結尾換行後取 sha256sum。
  # 清單由 nixpkgs pkgs.closureInfo 產生（其以 exportReferencesGraph
  # 匯出 rootPaths 的完整 references 閉包，輸出 $out/store-paths 每行
  # 一條路徑，等價於在已建 closure 上執行
  # `nix-store -q --requisites <guest-system>` 再排序）。
  # guest eval 不接受 task 欄位，故清單與 digest 不含
  # taskName/timeout/command/vcpu/mem；改 env/ 內容或工具集才換 digest。
  closureInfo = guestPkgs.closureInfo {
    rootPaths = [ genericGuest.system ];
  };
  envRecord = pkgs.runCommand "oikos-env-record.json" { } ''
    digest=$(LC_ALL=C ${pkgs.coreutils}/bin/sort ${closureInfo}/store-paths | ${pkgs.coreutils}/bin/sha256sum | ${pkgs.coreutils}/bin/cut -d" " -f1)
    printf '{"env_digest":"%s","drvPath":"%s"}\n' "$digest" "${builtins.unsafeDiscardStringContext genericGuest.system.drvPath}" > $out
  '';

  # env 的 declaredRunner（host module 算出的 runner package，含
  # bin/microvm-run）：per-run 實例的 current symlink 指向它，launcher
  # 不重建任何 closure。
  envRunner = config.microvm.vms.env.config.config.microvm.declaredRunner;

  # DEPRECATED（向後相容路徑）：facts.sandboxTasks 的既有寫法保留、不刪除，
  # 但只作為 launcher 的宣告來源（workspaceStaging 與 launcher 參數），
  # 不再決定 guest closure。sandboxTasks 內每個 task 的 command/
  # timeoutSeconds/vcpu/memMib/account 僅由對應 launcher 在啟動時寫入
  # runtime spec（見 pkgs/oikos-run-task.nix），改這些值不換 guest
  # drvPath、不換 env_digest。新排程請走通用路徑：以 env 的 runner 建
  # per-run 實例（microvm@<runid> template unit），不新增 per-task VM。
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

  # 每個 env 一個 generic VM 定義（microvm.vms.env），但不 autostart：
  # 實際執行是 per-run 實例——host 模板單位 microvm@.service 以
  # %i=<runid> 啟動，實例目錄 /var/lib/microvms/<runid>/ 下放
  # current→env runner 的 symlink 與 per-run volume images（見
  # pkgs/oikos-run-task.nix），systemctl start microvm@<runid>.service
  # 即可，不重建 Nix closure。env 本體若 autostart，會以缺 input
  # image 的狀態被拉起，故關閉。
  # Phase 2（不實作）：Firecracker snapshot clone（full snapshot +
  # MAP_PRIVATE CoW restore），見 shared/task-guest.nix 註。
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
