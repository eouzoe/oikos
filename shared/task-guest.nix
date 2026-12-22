{ lib, pkgs, sources, envFiles, ... }:
let
  # 通用 guest 的 evaluation 時資源預設（UNDECIDED-RES）：
  # pinned microvm.nix 的 firecracker runner 在 evaluation 時即把
  # vcpu/mem 寫入 FC 的 JSON config（machine-config.vcpu_count /
  # mem_size_mib，見 lib/runners/firecracker.nix），runner 的
  # microvm-run 腳本只在命令列後附加 extraArgsScript 的 runtime args，
  # 沒有 vcpu/mem 的環境變數覆寫入口。故 runtime spec 的
  # vcpu/mem_mib 目前只作型別驗證與記錄，實際生效值仍是此處 generic
  # 預設；改此預設才換 guest closure。數值沿用既有 example task 的
  # 宣告（2048MiB、2 vcpu）。
  genericMemMib = 2048;
  genericVcpu = 2;
  # Phase 2（本段不實作）：Firecracker snapshot clone——先備一台已開機
  # 的 full snapshot，per-run 以 MAP_PRIVATE copy-on-write restore 出
  # 多個 clone（上游 firecracker docs/snapshot-support.md）。巢狀虛擬化
  # 情景有 cliff，eager UFFD copy-all 為官方文件外實測優化，屆時再評估。
  # guest 輸出 byte 上界（bytes）：與 pkgs/oikos-run-task.nix 的 host 端預設
  # 同值（10MiB）。NixOS module 參數無法以 `?` 預設（未經 specialArgs 提供
  # 即缺失），故以常數置於此；host 端已參數化（task.maxOutputBytes），
  # 日後 per-task 覆寫 guest 端需經 sandbox/lib 的 specialArgs 接線。
  maxOutputBytes = 10485760;
  topFiles = builtins.filter (f: !(lib.hasInfix "/" f.relPath)) envFiles;
  topDirs =
    lib.unique (
      map (
        f:
        let
          parts = lib.splitString "/" f.relPath;
        in
        if builtins.length parts > 1 then builtins.head parts else ""
      ) envFiles
    );
  linkRules =
    map (
      f: "L /home/task/.claude/${f.relPath} - - - - /etc/oikos/claude/${f.relPath}"
    ) topFiles
    ++ map (
      d: "L /home/task/.claude/${d} - - - - /etc/oikos/claude/${d}"
    ) (builtins.filter (d: d != "") topDirs);
in
{
  environment.etc = builtins.listToAttrs (
    map (f: {
      name = "oikos/claude/${f.relPath}";
      value.source = f.source;
    }) envFiles
  );

  # Firecracker（官方 hypervisor 對照：no 9p/virtiofs shares，故
  # shares 必須為空，runner 直接拒絕非空 shares）。store 走官方現成
  # 的 store disk：storeOnDisk + storeDiskType（官方預設 erofs 較快；
  # erofs 以 LABEL=nix-store 經 /dev/disk/by-label 掛載，issue #605
  # 的 minix probe 撞位元組問題在 pinned 版已有建置期 blkid probe
  # 把關，本次建置實測通過；volumes 兩顆皆不設 label，改以
  # /dev/vd<letter> 識別，避開 label 命名空間碰撞）。
  microvm.hypervisor = "firecracker";
  microvm.mem = genericMemMib;
  microvm.storeDiskType = "erofs";
  microvm.storeOnDisk = true;
  microvm.shares = [ ];
  # Per-run block devices（host 在實例目錄預建 input.img，以 mke2fs -d
  # 注入 runtime-spec.json、workspace 內容與 creds/pending 指示）：
  # input 唯讀（drive readOnly，guest 掛載後唯讀讀取）、output 由
  # runner autoCreate 空 ext4，guest init 回寫狀態與輸出供 host 以
  # debugfs 抽取。image 相對實例目錄（service WorkingDirectory）。
  microvm.volumes = [
    {
      image = "input.img";
      mountPoint = "/workspace";
      readOnly = true;
      autoCreate = false;
      size = 256;
      fsType = "ext4";
    }
    {
      image = "output.img";
      mountPoint = "/oikos-out";
      readOnly = false;
      autoCreate = true;
      size = 64;
      fsType = "ext4";
    }
  ];
  microvm.vcpu = genericVcpu;

  documentation.enable = false;

  networking.hostName = "task";

  programs.command-not-found.enable = false;

  system.stateVersion = "26.11";

  systemd.services.oikos-task = {
    wantedBy = [ "multi-user.target" ];
    after = [
      "local-fs.target"
      "workspace.mount"
      "oikos-out.mount"
    ];
    wants = [
      "workspace.mount"
      "oikos-out.mount"
    ];
    serviceConfig.Type = "oneshot";
    # runtime spec 通道：launcher 啟動前以 mke2fs -d 注入 per-run
    # input volume 的 /runtime-spec.json（guest 掛載為 /workspace，
    # 唯讀；欄位與型別見 formal/runtime-spec.schema.json 的
    # runtimeSpec），本服務是唯一讀取者。舊通道 .oikos-command 已廢止
    # 且不再讀取：spec 缺失或任一欄位缺失/型別錯誤即明確失敗
    # (status 65、訊息寫入輸出檔），不回退執行任何烘入值。timeout 由
    # guest 側 timeout(1) 以 spec 的 timeout_seconds 執行（systemd
    # TimeoutStartSec 為單位層靜態值，無法讀 spec，故不以此執行
    # per-run timeout）。狀態與輸出回寫 output volume 的
    # /oikos-out/，並以 OIKOS_TASK_DONE 標記送 console（FC serial →
    # host service journal）供 launcher 偵測完成；無 marker 時 host
    # 以 deadline 後備停機。vcpu/mem_mib 只驗證型別、不強制：見上方
    # UNDECIDED-RES。
    script = ''
      set -eu
      spec=/workspace/runtime-spec.json
      jq=${pkgs.jq}/bin/jq
      fail_spec() {
        echo "oikos-task: runtime spec invalid: $1" >&2
        rm -f /oikos-out/.oikos-status /oikos-out/.oikos-output.log
        printf '%s\n' "oikos-task: runtime spec invalid: $1" > /oikos-out/.oikos-output.log
        printf '65' > /oikos-out/.oikos-status
        ${pkgs.coreutils}/bin/sync
        printf 'OIKOS_TASK_DONE rc=65\n' > /dev/console || true
        exit 65
      }
      [ -f "$spec" ] || fail_spec "missing /workspace/runtime-spec.json"
      "$jq" -e 'type == "object"' "$spec" > /dev/null 2>&1 || fail_spec "runtime-spec.json is not a JSON object"
      for field in task_id run_id timeout_seconds vcpu mem_mib command workspace account; do
        "$jq" -e --arg f "$field" 'has($f)' "$spec" > /dev/null 2>&1 || fail_spec "missing field $field"
      done
      check_string() {
        "$jq" -e --arg f "$1" 'getpath([$f]) | (type == "string" and length > 0)' "$spec" > /dev/null 2>&1 || fail_spec "$1 must be a non-empty string"
      }
      check_positive_int() {
        "$jq" -e --arg f "$1" 'getpath([$f]) | (type == "number" and . >= 1 and . == floor)' "$spec" > /dev/null 2>&1 || fail_spec "$1 must be a positive integer"
      }
      check_string task_id
      check_string run_id
      check_string command
      check_string account
      check_positive_int timeout_seconds
      check_positive_int vcpu
      check_positive_int mem_mib
      [ "$("$jq" -r '.workspace' "$spec")" = "/workspace" ] || fail_spec "workspace must be /workspace"
      timeout_seconds=$("$jq" -r '.timeout_seconds' "$spec")
      task_command=$("$jq" -r '.command' "$spec")
      # guest 側輸出 byte 上界：task 輸出先寫 guest 本地暫存（guest 根為
      # tmpfs，microvm.nix mounts.nix 的 "/" tmpfs），不直接寫 host 的
      # output volume，host 磁碟不被無界輸出灌爆；執行完僅將前
      # maxOutputBytes bytes（參數化，預設 10MiB，與 launcher 端預設同值）
      # 以 head -c 回推至 output volume 的 .oikos-output.log。host 端
      # （pkgs/oikos-run-task.nix importer）再以同一上限截斷並標
      # truncated=true，此為最終強制層。FC serial 官方無 byte cap，
      # 不在此列（serial 只送完成標記，不送 task 輸出）。
      # 先 rm -f 狀態/輸出檔：output volume 若預植同名 symlink，重導向
      # 會跟隨，先移除連結本身（不觸及目標）再由本服務建立 regular file。
      rm -f /oikos-out/.oikos-status /oikos-out/.oikos-output.log
      tmp_out="$(${pkgs.coreutils}/bin/mktemp)"
      set +e
      PATH="/run/current-system/sw:$PATH" ${pkgs.util-linux}/bin/runuser -u task -- ${pkgs.coreutils}/bin/timeout "$timeout_seconds" /bin/sh -c "$task_command" > "$tmp_out" 2>&1
      rc=$?
      set -e
      ${pkgs.coreutils}/bin/head -c ${toString maxOutputBytes} "$tmp_out" > /oikos-out/.oikos-output.log
      printf '%s' "$rc" > /oikos-out/.oikos-status
      # sync 先落盤：host 停機走 ExecStop（FC SendCtrlAltDel）實測在
      # guest i8042 模組 probe 失敗時可能未生效，後備強殺亦不遺失已
      # 寫入的狀態/輸出（實測驗證點）。
      ${pkgs.coreutils}/bin/sync
      rm -f "$tmp_out"
      printf 'OIKOS_TASK_DONE rc=%s\n' "$rc" > /dev/console || true
    '';
  };
  systemd.tmpfiles.rules = [
    "d /home/task/.claude 0755 task users -"
  ]
  ++ linkRules
  ++ [
    # 憑證通道（UNDECIDED-1 未決）：launcher 只注入 pending 指示檔
    # /workspace/creds/pending-reauth.json，明文憑證不進 image、本連結
    # 在 pending 模式下為懸空連結（task 讀到憑證缺席，需另行重認證；
    # 簽章金鑰永不進 guest）。日後改「密文信封隨包」需先定解密金鑰
    # 落點，不在此假裝實作。
    "L /home/task/.claude/.credentials.json - - - - /workspace/creds/claude-credentials.json"
  ];

  # uid 釘定為 1000：guest 內讀憑證者即此 task 使用者（runuser -u task）；
  # host launcher 安裝 0600 時以 chown 1000:1000 對齊此 uid（virtiofs
  # posix-acl 呈現 host 擁有者），收緊權限後 guest 仍可讀。
  users.users.task = {
    isNormalUser = true;
    uid = 1000;
  };
}
