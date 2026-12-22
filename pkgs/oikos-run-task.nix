{
  lib,
  pkgs,
  task,
  envRecord,
  runnerPath,
  workspaceStaging,
  stateDirRoot ? "/var/lib/oikos/tasks",
  microvmStateDir ? "/var/lib/microvms",
}:
let
  maxOutputBytes = task.maxOutputBytes or 10485760;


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
    instance_dir="${microvmStateDir}/$run_id"
    output_img="$instance_dir/output.img"
    imported_dir="$state_dir/imported"
    staging_dir=""
    max_output_bytes=${toString maxOutputBytes}
    chown_microvm() {
      if [ "$(id -u)" -eq 0 ]; then chown microvm:kvm "$1" || true; fi
    }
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
    staging_dir="$(mktemp -d "$state_dir/.input-staging.XXXXXX")"
    cp -r ${workspaceStaging}/. "$staging_dir/"
    rm -f "$staging_dir/.oikos-command" "$staging_dir/.oikos-status" "$staging_dir/.oikos-output.log" "$staging_dir/runtime-spec.json" "$staging_dir/creds/claude-credentials.json"
    mkdir -p "$staging_dir/creds"
    printf '{"credential_mode":"pending_reauth","state":"pending-reauth"}\n' > "$staging_dir/creds/pending-reauth.json"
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
    chmod 0700 "$staging_dir" "$staging_dir/creds"
    chmod 0600 "$staging_dir/runtime-spec.json" "$staging_dir/creds/pending-reauth.json"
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
