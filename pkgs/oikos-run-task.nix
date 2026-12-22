{
  lib,
  pkgs,
  task,
  # envRecord：shared/sandbox.nix 產生的 JSON 檔 derivation，內容僅
  # {env_digest, drvPath} 兩欄位（env_digest 定義見該檔註解）。launcher
  # 啟動時讀 env_digest 寫入 record，不得在 launcher 端重算 closure。
  envRecord,
  # env 的 declaredRunner package 路徑（含 bin/microvm-run）：per-run
  # 實例目錄的 current symlink 指向它（host module 模板單位
  # microvm@.service 以 /var/lib/microvms/%i/current/bin/microvm-run
  # 啟動，%i 即 run_id）。
  runnerPath,
  workspaceStaging,
  stateDirRoot ? "/var/lib/oikos/tasks",
  # 必須與 host module 的 microvm.stateDir 預設一致。
  microvmStateDir ? "/var/lib/microvms",
}:
let
  # guest 輸出 byte 上界（參數化，預設 10MiB 明示於此）：
  # task 可在 tasks/<name>.nix 以 `maxOutputBytes = <int>;` 覆寫（host 端）。
  # 界限不在 FC serial 層強制（serial 只送完成標記）：故由 guest writer
  # （shared/task-guest.nix 的 `head -c` 回推）與下方 host importer
  # （O_NOFOLLOW 串流截斷）兩端強制；超限截斷並在 record.json 標
  # `truncated=true`，不無界寫入 host。
  # 注意：guest 端預設值在 task-guest.nix 同名參數，兩端預設同值。
  maxOutputBytes = task.maxOutputBytes or 10485760;

  # kernel-contract 介面欄位（集中定義，schema 正本：
  # formal/runtime-spec.schema.json 的 $defs.kernelContractRecord）：
  #   env_digest     通用 guest closure 內容 digest（SHA256，見
  #                  shared/sandbox.nix；只隨 env/ 與工具集變更）
  #   vm_spec_digest 本次 run 的 runtime spec canonical JSON
  #                  （jq -cS 排序鍵、緊湊輸出）的 SHA256
  #   task_id        任務識別（deprecated 路徑取 task.name）
  #   run_id         每 run 一個 uuid（/proc/sys/kernel/random/uuid），
  #                  同時是 microvm@<runid> 實例名與實例目錄名
  #   status         guest 回傳狀態碼（host 最終狀態；spec 無效為 65）
  #   outputHash     output.log 的 SHA256 hex
  #   truncated      guest 輸出是否超 byte 上界被截斷（bool）
  # runtime spec 本體欄位（task_id, run_id, timeout_seconds, vcpu,
  # mem_mib, command, workspace, account）見同 schema 的
  # $defs.runtimeSpec，由下方 launcher 啟動時產生、經 input volume
  # 注入 guest。

  # host 側匯入 helper：guest 回寫的 .oikos-status / .oikos-output.log
  # 先由下方 debugfs 自 output volume image 抽出為 host 暫存檔（抽出前
  # 已以 debugfs stat 拒絕 symlink/非 regular 類型），本 helper 再以
  # os.open(O_RDONLY|O_NOFOLLOW) 原子開啟暫存檔（尾端元件為 symlink 時
  # 以 ELOOP 拒絕），以 os.fstat 確認 regular file，串流複製至 host
  # 隔離目錄（state_dir/imported，0700、O_EXCL 建立），驗證後才複製為
  # output.log。exit 73 表示拒絕（symlink 或非 regular file）。
  # formal/test_model.py 以 OIKOS_IMPORT_HELPER 標記抽取本段做整合測試。
  importHelper = pkgs.writeText "oikos-guest-import.py" ''
    # OIKOS_IMPORT_HELPER_START
    import os
    import stat
    import sys


    def refuse(message):
        print(message, file=sys.stderr)
        return 73


    def write_all(fd, data):
        view = memoryview(data)
        while view:
            written = os.write(fd, view)
            view = view[written:]


    def main(argv):
        mode = argv[1]
        src = argv[2]
        try:
            flags = os.O_RDONLY | os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0)
            fd = os.open(src, flags)
        except OSError as exc:
            return refuse(
                "refused(" + mode + "): open(O_NOFOLLOW) failed: " + src + ": " + str(exc)
            )
        try:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode):
                return refuse("refused(" + mode + "): not a regular file: " + src)
            if mode == "status":
                # 狀態檔至多讀 8192 bytes：guest 寫入超大 regular file 亦不全讀。
                text = os.read(fd, 8192).decode("ascii", "replace")
                token = "".join(text.split())
                if token and token.isdigit():
                    print(token)
                return 0
            if mode == "output":
                dst = argv[3]
                remaining = int(argv[4])
                out_fd = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
                truncated = False
                try:
                    while True:
                        chunk = os.read(fd, 65536)
                        if not chunk:
                            break
                        if len(chunk) > remaining:
                            if remaining > 0:
                                write_all(out_fd, chunk[:remaining])
                            truncated = True
                            break
                        write_all(out_fd, chunk)
                        remaining -= len(chunk)
                finally:
                    os.close(out_fd)
                print("true" if truncated else "false")
                return 0
            return refuse("unknown mode: " + mode)
        finally:
            os.close(fd)


    if __name__ == "__main__":
        raise SystemExit(main(sys.argv))
    # OIKOS_IMPORT_HELPER_END
  '';
in
pkgs.writeShellApplication {
  name = "oikos-run-task-${task.name}";
  runtimeInputs = with pkgs; [
    coreutils
    e2fsprogs
    jq
    python3
    systemd
    util-linux
  ];
  text = ''
    set -euo pipefail
    state_dir="${stateDirRoot}/${task.name}"
    run_id="$(cat /proc/sys/kernel/random/uuid)"
    # Per-run 實例目錄：模板單位 microvm@<runid>.service 在此
    # WorkingDirectory 下執行 current/bin/microvm-run。launcher 須以
    # root（或 microvm:kvm 成員）執行，實例目錄歸 microvm:kvm，
    # FC 行程（User=microvm）才寫得了 socket 與 output image。
    instance_dir="${microvmStateDir}/$run_id"
    output_img="$instance_dir/output.img"
    imported_dir="$state_dir/imported"
    staging_dir=""
    max_output_bytes=${toString maxOutputBytes}
    chown_microvm() {
      if [ "$(id -u)" -eq 0 ]; then chown microvm:kvm "$1" || true; fi
    }
    # 自 output volume image 以唯讀 debugfs 抽檔：先 stat 拒絕
    # symlink/目錄等非 regular 類型（guest 可寫 input/output 兩顆
    # volume 之攻擊面在此分層防禦），再 dump 為 host 暫存檔。
    # 回傳值：0 抽出成功、1 檔案缺席、73 類型被拒。
    extract_file() {
      ef_src="$1"
      ef_dst="$2"
      [ -f "$output_img" ] || return 1
      ef_stat="$(debugfs -R "stat $ef_src" "$output_img" 2>/dev/null || true)"
      case "$ef_stat" in
        *"Type: regular"*) ;;
        *"Type: symlink"*) return 73 ;;
        "") return 1 ;;
        *) return 73 ;;
      esac
      rm -f "$ef_dst"
      debugfs -R "dump $ef_src $ef_dst" "$output_img" >/dev/null 2>&1 || return 1
    }
    mkdir -p "$state_dir" "${microvmStateDir}"
    chmod 0700 "$state_dir"
    exec 9>"$state_dir/.lock"
    flock -n 9 || { echo "task already running: ${task.name}" >&2; exit 75; }
    trap 'systemctl stop "microvm@$run_id.service" >/dev/null 2>&1 || true; rm -rf "$instance_dir"; if [ -n "''${staging_dir:-}" ]; then rm -rf "$staging_dir"; fi' EXIT
    rm -rf "$imported_dir" "$instance_dir"
    mkdir -p "$imported_dir" "$instance_dir"
    chmod 0700 "$imported_dir"
    chmod 0775 "$instance_dir"
    chown_microvm "$instance_dir"
    ln -sTf ${runnerPath} "$instance_dir/current"
    if [ "$(id -u)" -eq 0 ]; then chown -h microvm:kvm "$instance_dir/current" || true; fi
    # input image 內容暫存樹：workspace 內容＋runtime spec＋憑證指示。
    staging_dir="$(mktemp -d "$state_dir/.input-staging.XXXXXX")"
    cp -r ${workspaceStaging}/. "$staging_dir/"
    rm -f "$staging_dir/.oikos-command" "$staging_dir/.oikos-status" "$staging_dir/.oikos-output.log" "$staging_dir/runtime-spec.json" "$staging_dir/creds/claude-credentials.json"
    mkdir -p "$staging_dir/creds"
    # UNDECIDED-1（未決）：只注入 pending 指示，明文憑證不進 image。
    # 「密文信封隨包」需先定解密金鑰落點，不假裝實作；簽章金鑰永不進
    # guest（見 shared/task-guest.nix 憑證連結註）。
    printf '{"credential_mode":"pending_reauth","state":"pending-reauth"}\n' > "$staging_dir/creds/pending-reauth.json"
    # runtime spec（新路徑）：啟動時產生，經 input volume（唯讀 block
    # device）注入 guest，guest init 讀 /workspace/runtime-spec.json
    # 驗證後執行；timeout 由 guest timeout(1) 以 timeout_seconds 強制，
    # 不烘進 closure。deprecated 路徑下欄位值取自宣告的 task；schema
    # 見 formal/runtime-spec.schema.json $defs.runtimeSpec。
    # vcpu/mem_mib：UNDECIDED-RES，guest 只驗證型別（見 task-guest.nix）。
    env_digest="$(jq -r .env_digest ${envRecord})"
    jq -n \
      --arg task_id ${lib.escapeShellArg task.name} \
      --arg run_id "$run_id" \
      --argjson timeout_seconds ${toString task.timeoutSeconds} \
      --argjson vcpu ${toString task.vcpu} \
      --argjson mem_mib ${toString task.memMib} \
      --arg command ${lib.escapeShellArg task.command} \
      --arg workspace "/workspace" \
      --arg account ${lib.escapeShellArg task.account} \
      '{task_id: $task_id, run_id: $run_id, timeout_seconds: $timeout_seconds, vcpu: $vcpu, mem_mib: $mem_mib, command: $command, workspace: $workspace, account: $account}' \
      > "$staging_dir/runtime-spec.json"
    vm_spec_digest="$(jq -cS . "$staging_dir/runtime-spec.json" | sha256sum | cut -d' ' -f1)"
    chmod 0755 "$staging_dir" "$staging_dir/creds"
    chmod 0644 "$staging_dir/runtime-spec.json" "$staging_dir/creds/pending-reauth.json"
    # input image 大小依暫存樹實際用量動態定（下限 64MiB）；guest 端
    # volume size 僅為名目值（autoCreate=false 時 runner 不建圖）。
    staging_bytes="$(du -sb "$staging_dir" | cut -f1)"
    input_mib=$((staging_bytes / 1048576 + 64))
    if [ "$input_mib" -lt 64 ]; then input_mib=64; fi
    truncate -s "$input_mib"M "$instance_dir/input.img"
    mke2fs -q -t ext4 -d "$staging_dir" "$instance_dir/input.img"
    rm -rf "$staging_dir"
    staging_dir=""
    chown_microvm "$instance_dir/input.img"
    chmod 0640 "$instance_dir/input.img"
    started_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    systemctl start "microvm@$run_id.service" || true
    # host deadline 只是後備（+120 秒開機寬限）：per-run timeout 的權威
    # 強制者是 guest 端 timeout(1)。完成偵測走 guest init 經 FC serial
    # 送出的 OIKOS_TASK_DONE 標記（→ 本實例 service 的 journal）；
    # serial 官方無 byte cap，標記本身短且不含 task 輸出。
    deadline=$((SECONDS + ${toString task.timeoutSeconds} + 120))
    while [ $SECONDS -lt $deadline ]; do
      journal_out="$(journalctl --no-pager -o cat -u "microvm@$run_id.service" -g "OIKOS_TASK_DONE" 2>/dev/null || true)"
      case "$journal_out" in
        *OIKOS_TASK_DONE*) break ;;
      esac
      systemctl is-active --quiet "microvm@$run_id.service" || break
      sleep 2
    done
    systemctl stop "microvm@$run_id.service" || true
    # host 側匯入（VM 已停止，guest 無法同時改寫）：自 output volume
    # image 以 debugfs 抽出暫存檔（stat 類型檢查），再經 O_NOFOLLOW
    # helper 驗證、截斷與複製。拒絕時 exit 73 並在 record.json 寫 error。
    error=""
    truncated=false
    guest_status=""
    extract_rc=0
    extract_file "/.oikos-status" "$imported_dir/.status.raw" || extract_rc=$?
    if [ "$extract_rc" -eq 73 ]; then
      error="guest-status-refused: not a regular file in output volume"
    elif [ "$extract_rc" -eq 0 ]; then
      if status_token="$(python3 ${importHelper} status "$imported_dir/.status.raw")"; then
        guest_status="$status_token"
      else
        error="guest-status-refused: not a regular non-symlink file"
      fi
    fi
    extract_rc=0
    if [ -z "$error" ]; then
      extract_file "/.oikos-output.log" "$imported_dir/.output.raw" || extract_rc=$?
    fi
    if [ "$extract_rc" -eq 73 ]; then
      error="guest-output-refused: not a regular file in output volume"
    elif [ "$extract_rc" -eq 0 ] && [ -z "$error" ]; then
      if trunc="$(python3 ${importHelper} output "$imported_dir/.output.raw" "$imported_dir/output.log" "$max_output_bytes")"; then
        truncated="$trunc"
      else
        error="guest-output-refused: not a regular non-symlink file"
      fi
    fi
    if [ -z "$error" ] && [ -f "$imported_dir/output.log" ]; then
      cp "$imported_dir/output.log" "$state_dir/output.log"
    else
      : > "$state_dir/output.log"
    fi
    output_hash="$(sha256sum "$state_dir/output.log" | cut -d' ' -f1)"
    output_bytes="$(stat -c %s "$state_dir/output.log")"
    if [ -n "$error" ]; then
      final_status=73
    else
      final_status="''${guest_status:-124}"
    fi
    # record.json 降格（external output only）：檔案保留，但僅為外部
    # 產出、非權威；內容不含簽章，任何可寫入者可改寫其欄位，不得以本檔
    # 為 kernel-contract 驗證或排程決策的權威依據。介面欄位集中見上方
    # kernel-contract 註解與 formal/runtime-spec.schema.json
    # ($defs.kernelContractRecord)；本段產出該子集，並保留舊欄位
    # name/envDigest/startedAt/outputBytes/error 供既有讀者相容。
    jq -n \
      --arg task_id ${lib.escapeShellArg task.name} \
      --arg run_id "$run_id" \
      --arg env_digest "$env_digest" \
      --arg vm_spec_digest "$vm_spec_digest" \
      --arg name ${lib.escapeShellArg task.name} \
      --arg account ${lib.escapeShellArg task.account} \
      --arg startedAt "$started_at" \
      --arg outputHash "$output_hash" \
      --argjson status "$final_status" \
      --argjson truncated "$truncated" \
      --argjson outputBytes "$output_bytes" \
      --arg error "$error" \
      '{task_id: $task_id, run_id: $run_id, env_digest: $env_digest, vm_spec_digest: $vm_spec_digest, name: $name, account: $account, envDigest: $env_digest, startedAt: $startedAt, outputHash: $outputHash, status: $status, truncated: $truncated, outputBytes: $outputBytes, error: (if $error == "" then null else $error end)}' \
      > "$state_dir/record.json"
    rm -rf "$instance_dir"
    exit "$final_status"
  '';
}
