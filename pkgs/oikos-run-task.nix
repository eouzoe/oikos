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
  secretsDirValue = task.secretsDir or null;
  secretsDirChecked =
    if secretsDirValue == null then
      null
    else if builtins.typeOf secretsDirValue != "string" then
      throw "oikos task ${task.name} secretsDir must be a string absolute path, not a Nix path"
    else if !(lib.hasPrefix "/" secretsDirValue) then
      throw "oikos task ${task.name} secretsDir must be an absolute path string"
    else
      secretsDirValue;
  taskSteps = task.steps or null;
  taskCommand =
    task.command or (
      if taskSteps != null then
        lib.concatStringsSep " && " taskSteps
      else
        throw "oikos task ${task.name} requires command or steps"
    );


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
            if mode in ("output", "state"):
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
  hostProxy = pkgs.callPackage ./oikos-host-proxy.nix { };
in
pkgs.writeShellApplication {
  name = "oikos-run-task-${task.name}";
  runtimeInputs = with pkgs; [
    coreutils
    e2fsprogs
    findutils
    jq
    python3
    systemd
    util-linux
  ];
  text = ''
    set -euo pipefail
    state_dir="${stateDirRoot}/${task.name}"
    if [ -n "''${OIKOS_STATE_DIR:-}" ]; then state_dir="$OIKOS_STATE_DIR"; fi
    run_id="$(cat /proc/sys/kernel/random/uuid)"
    if [ -n "''${OIKOS_RUN_ID:-}" ]; then run_id="$OIKOS_RUN_ID"; fi
    instance_dir="${microvmStateDir}/$run_id"
    if [ -n "''${OIKOS_INSTANCE_DIR:-}" ]; then instance_dir="$OIKOS_INSTANCE_DIR"; fi
    input_img="$instance_dir/input.img"
    output_img="$instance_dir/output.img"
    secrets_img="$instance_dir/secrets.img"
    secrets_dir=${lib.escapeShellArg (if secretsDirChecked == null then "" else secretsDirChecked)}
    if [ -n "''${OIKOS_SECRETS_DIR:-}" ]; then secrets_dir="$OIKOS_SECRETS_DIR"; fi
    secret_staging_dir=""
    keep_instance=0
    if [ -n "''${OIKOS_KEEP_INSTANCE:-}" ]; then keep_instance="$OIKOS_KEEP_INSTANCE"; fi
    runner_pid=""
    host_proxy_pid=""
    imported_dir="$state_dir/imported"
    staging_dir=""
    max_output_bytes=${toString maxOutputBytes}
    chown_microvm() {
      if [ "$(id -u)" -eq 0 ]; then chown microvm:kvm "$1" || true; fi
    }
    extract_file() {
      ef_img="$1"
      ef_src="$2"
      ef_dst="$3"
      [ -f "$ef_img" ] || return 1
      ef_stat="$(debugfs -R "stat $ef_src" "$ef_img" 2>/dev/null || true)"
      case "$ef_stat" in
        *"Type: regular"*) ;;
        *"Type: symlink"*) return 73 ;;
        "") return 1 ;;
        *) return 73 ;;
      esac
      rm -f "$ef_dst"
      debugfs -R "dump $ef_src $ef_dst" "$ef_img" >/dev/null 2>&1 || return 1
    }
    mkdir -p "$state_dir"
    chmod 0700 "$state_dir"
    exec 9>"$state_dir/.lock"
    flock -n 9 || { echo "task already running: ${task.name}" >&2; exit 75; }
    trap 'if [ -n "''${host_proxy_pid:-}" ]; then kill "$host_proxy_pid" >/dev/null 2>&1 || true; wait "$host_proxy_pid" 2>/dev/null || true; fi; if [ -n "''${runner_pid:-}" ]; then kill "$runner_pid" >/dev/null 2>&1 || true; fi; systemctl stop "microvm@$run_id.service" >/dev/null 2>&1 || true; if [ "$keep_instance" != "1" ]; then rm -rf "$instance_dir"; fi; if [ -n "''${staging_dir:-}" ]; then rm -rf "$staging_dir"; fi; if [ -n "''${secret_staging_dir:-}" ]; then chmod -R u+w "$secret_staging_dir" >/dev/null 2>&1 || true; rm -rf "$secret_staging_dir"; fi' EXIT
    rm -rf "$imported_dir" "$instance_dir"
    mkdir -p "$imported_dir" "$instance_dir"
    chmod 0700 "$imported_dir"
    chmod 0775 "$instance_dir"
    chown_microvm "$instance_dir"
    ln -sTf ${runnerPath} "$instance_dir/current"
    if [ "$(id -u)" -eq 0 ]; then chown -h microvm:kvm "$instance_dir/current" || true; fi
    staging_dir="$(mktemp -d "$state_dir/.input-staging.XXXXXX")"
    workspace_src=""
    if [ -n "''${OIKOS_WORKSPACE_SRC:-}" ]; then workspace_src="$OIKOS_WORKSPACE_SRC"; fi
    if [ -n "$workspace_src" ]; then
      cp -r "$workspace_src/." "$staging_dir/"
    else
      cp -r ${workspaceStaging}/. "$staging_dir/"
    fi
    eff_command=${lib.escapeShellArg taskCommand}
    eff_timeout=${toString task.timeoutSeconds}
    eff_vcpu=${toString task.vcpu}
    eff_mem_mib=${toString task.memMib}
    eff_account=${lib.escapeShellArg task.account}
    eff_steps_json=${lib.escapeShellArg (if taskSteps == null then "null" else builtins.toJSON taskSteps)}
    eff_egress_json=${lib.escapeShellArg (builtins.toJSON (task.egressAllow or []))}
    if [ -n "$workspace_src" ] && [ -f "$staging_dir/runtime-spec.json" ]; then
      resume_spec_task_id="$(jq -r '.task_id // empty' "$staging_dir/runtime-spec.json")"
      if [ "$resume_spec_task_id" != "${task.name}" ]; then
        echo "resume spec task_id mismatch: $resume_spec_task_id" >&2
        exit 73
      fi
      eff_timeout="$(jq -r '.timeout_seconds' "$staging_dir/runtime-spec.json")"
      eff_vcpu="$(jq -r '.vcpu' "$staging_dir/runtime-spec.json")"
      eff_mem_mib="$(jq -r '.mem_mib' "$staging_dir/runtime-spec.json")"
      eff_command="$(jq -r '.command' "$staging_dir/runtime-spec.json")"
      eff_account="$(jq -r '.account' "$staging_dir/runtime-spec.json")"
      eff_steps_json="$(jq -c '.steps // null' "$staging_dir/runtime-spec.json")"
      eff_egress_json="$(jq -c '.egressAllow // []' "$staging_dir/runtime-spec.json")"
    fi
    if [ -n "''${OIKOS_STEPS_JSON:-}" ]; then
      steps_json_input="$OIKOS_STEPS_JSON"
      if [ -f "$steps_json_input" ]; then steps_json_input="$(cat "$steps_json_input")"; fi
      if ! eff_steps_json="$(printf '%s' "$steps_json_input" | jq -c 'if type == "array" then . else error("steps-not-array") end' 2>/dev/null)"; then
        echo "OIKOS_STEPS_JSON must contain a JSON array" >&2
        exit 73
      fi
    fi
    if [ -n "''${OIKOS_EGRESS_ALLOW_JSON:-}" ]; then
      egress_json_input="$OIKOS_EGRESS_ALLOW_JSON"
      if [ -f "$egress_json_input" ]; then egress_json_input="$(cat "$egress_json_input")"; fi
      eff_egress_json="$egress_json_input"
    fi
    if ! printf '%s' "$eff_egress_json" | jq -e 'type == "array" and ([.[] | select((type != "string") or (length == 0))] | length == 0)' >/dev/null 2>&1; then
      echo "egressAllow must be a JSON array of non-empty strings" >&2
      exit 73
    fi
    eff_egress_json="$(printf '%s' "$eff_egress_json" | jq -c '.')"
    pause_after_step=""
    if [ -n "''${OIKOS_PAUSE_AFTER_STEP:-}" ]; then pause_after_step="$OIKOS_PAUSE_AFTER_STEP"; fi
    if [ -n "$pause_after_step" ]; then
      case "$pause_after_step" in
        *[!0-9]*) echo "OIKOS_PAUSE_AFTER_STEP must be a non-negative integer" >&2; exit 73 ;;
      esac
    fi
    rm -f "$staging_dir/.oikos-command" "$staging_dir/.oikos-status" "$staging_dir/.oikos-output.log" "$staging_dir/runtime-spec.json" "$staging_dir/creds/claude-credentials.json"
    find "$staging_dir" -type f \( -name '*credential*' -o -name 'session-token*' -o -name 'session_token*' -o -name 'auth-token*' -o -name 'auth_token*' -o -name 'token.json' -o -name '*.token' -o -name 'ssh_host_*_key*' -o -name 'identity-remint.json' \) -delete
    find "$staging_dir" -type l \( -name '*credential*' -o -name 'ssh_host_*_key*' \) -delete
    if [ -z "$workspace_src" ]; then rm -f "$staging_dir/.oikos-state.json"; fi
    mkdir -p "$staging_dir/creds"
    printf '{"credential_mode":"pending_reauth","state":"pending-reauth"}\n' > "$staging_dir/creds/pending-reauth.json"
    env_digest="$(jq -r .env_digest ${envRecord})"
    jq -n \
      --arg task_id ${lib.escapeShellArg task.name} \
      --arg run_id "$run_id" \
      --argjson timeout_seconds "$eff_timeout" \
      --argjson vcpu "$eff_vcpu" \
      --argjson mem_mib "$eff_mem_mib" \
      --arg command "$eff_command" \
      --arg workspace "/workspace" \
      --arg account "$eff_account" \
      --argjson steps "$eff_steps_json" \
      --argjson egress_allow "$eff_egress_json" \
      --arg pause_after_step "$pause_after_step" \
      '{task_id: $task_id, run_id: $run_id, timeout_seconds: $timeout_seconds, vcpu: $vcpu, mem_mib: $mem_mib, command: $command, workspace: $workspace, account: $account, egressAllow: $egress_allow} + (if $steps != null then {steps: $steps} else {} end) + (if $pause_after_step != "" then {pause_after_step: ($pause_after_step | tonumber)} else {} end)' \
      > "$staging_dir/runtime-spec.json"
    vm_spec_digest="$(jq -cS . "$staging_dir/runtime-spec.json" | sha256sum | cut -d' ' -f1)"
    remint_machine_id="$(tr -d '-' < /proc/sys/kernel/random/uuid)"
    remint_hostname="oikos-$(printf %s "$run_id" | tr -d '-' | cut -c1-8)"
    remint_seed_hex="$(head -c 256 /dev/urandom | od -An -tx1 | tr -d ' \n')"
    jq -n \
      --arg run_id "$run_id" \
      --arg machine_id "$remint_machine_id" \
      --arg hostname "$remint_hostname" \
      --arg random_seed_hex "$remint_seed_hex" \
      '{format: "oikos-identity-remint/1", run_id: $run_id, machine_id: $machine_id, hostname: $hostname, credential_mode: "pending_reauth", credential_state: "pending-reauth", random_seed_hex: $random_seed_hex, seed_policy: "host-urandom-seed-guest-init-overwrite-systemd-random-seed", vmgenid: "unsupported-firecracker-guest-init-seed-overwrite", ssh_host_key_mode: "removed-pending-regeneration", reminted_paths: ["etc/machine-id", "etc/hostname", "creds/claude-credentials.json", "var/lib/systemd/random-seed"]}' \
      > "$staging_dir/identity-remint.json"
    chmod 0700 "$staging_dir" "$staging_dir/creds"
    chmod 0600 "$staging_dir/runtime-spec.json" "$staging_dir/creds/pending-reauth.json" "$staging_dir/identity-remint.json"
    staging_bytes="$(du -sb "$staging_dir" | cut -f1)"
    input_mib=$((staging_bytes / 1048576 + 64))
    if [ "$input_mib" -lt 64 ]; then input_mib=64; fi
    truncate -s "$input_mib"M "$instance_dir/input.img"
    mke2fs -q -t ext4 -d "$staging_dir" "$instance_dir/input.img"
    rm -rf "$staging_dir"
    staging_dir=""
    chown_microvm "$instance_dir/input.img"
    chmod 0640 "$instance_dir/input.img"
    secret_staging_dir="$(mktemp -d "$state_dir/.secrets-staging.XXXXXX")"
    chmod 0700 "$secret_staging_dir"
    if [ -n "$secrets_dir" ] && [ -d "$secrets_dir" ]; then
      cp -r "$secrets_dir/." "$secret_staging_dir/"
    fi
    find "$secret_staging_dir" -type l -delete
    find "$secret_staging_dir" -type f -exec chmod 0400 {} +
    find "$secret_staging_dir" -type d -exec chmod 0500 {} +
    if find "$secret_staging_dir" -name '* *' -print -quit | grep -q .; then
      echo "secrets staging: file names with spaces are refused" >&2
      exit 73
    fi
    secret_bytes="$(du -sb "$secret_staging_dir" | cut -f1)"
    secret_mib=$((secret_bytes / 1048576 + 16))
    if [ "$secret_mib" -lt 16 ]; then secret_mib=16; fi
    truncate -s "$secret_mib"M "$secrets_img"
    mke2fs -q -t ext4 -d "$secret_staging_dir" "$secrets_img"
    debugfs -w -R "sif / uid 1000" "$secrets_img" >/dev/null 2>&1
    debugfs -w -R "sif / gid 100" "$secrets_img" >/dev/null 2>&1
    debugfs -w -R "sif / mode 040500" "$secrets_img" >/dev/null 2>&1
    find "$secret_staging_dir" -mindepth 1 | sort | while IFS= read -r secret_path; do
      secret_rel="''${secret_path#"$secret_staging_dir"/}"
      if [ -d "$secret_path" ]; then secret_mode="040500"; else secret_mode="0100400"; fi
      debugfs -w -R "sif /$secret_rel uid 1000" "$secrets_img" >/dev/null 2>&1
      debugfs -w -R "sif /$secret_rel gid 100" "$secrets_img" >/dev/null 2>&1
      debugfs -w -R "sif /$secret_rel mode $secret_mode" "$secrets_img" >/dev/null 2>&1
    done
    chmod -R u+w "$secret_staging_dir"
    rm -rf "$secret_staging_dir"
    secret_staging_dir=""
    chown_microvm "$secrets_img"
    chmod 0640 "$secrets_img"
    started_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    run_mode=auto
    if [ -n "''${OIKOS_RUN_MODE:-}" ]; then run_mode="$OIKOS_RUN_MODE"; fi
    if [ "$run_mode" = "auto" ]; then
      if systemctl cat "microvm@$run_id.service" >/dev/null 2>&1; then
        run_mode=systemd
      else
        run_mode=direct
      fi
    fi
    if [ "$eff_egress_json" != "[]" ]; then
      egress_log_file="$state_dir/egress.log"
      : > "$egress_log_file"
      ${hostProxy}/bin/oikos-host-proxy --uds-base "$instance_dir/notify.vsock" --port 3128 --egress-allow-json "$eff_egress_json" --log-file "$egress_log_file" > "$state_dir/host-proxy.log" 2>&1 &
      host_proxy_pid=$!
      proxy_wait=0
      while [ "$proxy_wait" -lt 50 ]; do
        if [ -S "$instance_dir/notify.vsock_3128" ]; then break; fi
        kill -0 "$host_proxy_pid" 2>/dev/null || break
        sleep 0.1
        proxy_wait=$((proxy_wait + 1))
      done
      if ! kill -0 "$host_proxy_pid" 2>/dev/null || [ ! -S "$instance_dir/notify.vsock_3128" ]; then
        echo "host egress proxy failed to start" >&2
        cat "$state_dir/host-proxy.log" >&2 || true
        exit 73
      fi
    fi
    if [ "$run_mode" = "systemd" ]; then
      systemctl start "microvm@$run_id.service" || true
      deadline=$((SECONDS + eff_timeout + 120))
      while [ $SECONDS -lt $deadline ]; do
        journal_out="$(journalctl --no-pager -o cat -u "microvm@$run_id.service" -g "OIKOS_TASK_" 2>/dev/null || true)"
        case "$journal_out" in
          *OIKOS_TASK_DONE*|*OIKOS_TASK_PAUSED*) break ;;
        esac
        systemctl is-active --quiet "microvm@$run_id.service" || break
        sleep 2
      done
      systemctl stop "microvm@$run_id.service" || true
    else
      console_log="$state_dir/console.log"
      : > "$console_log"
      (cd "$instance_dir" && "$instance_dir/current/bin/microvm-run") > "$console_log" 2>&1 &
      runner_pid=$!
      deadline=$((SECONDS + eff_timeout + 120))
      while [ $SECONDS -lt $deadline ]; do
        console_out="$(cat "$console_log" 2>/dev/null || true)"
        case "$console_out" in
          *OIKOS_TASK_DONE*) break ;;
        esac
        kill -0 "$runner_pid" 2>/dev/null || break
        sleep 1
      done
      if kill -0 "$runner_pid" 2>/dev/null; then
        kill "$runner_pid" 2>/dev/null || true
        wait_deadline=$((SECONDS + 10))
        while [ $SECONDS -lt $wait_deadline ] && kill -0 "$runner_pid" 2>/dev/null; do
          sleep 1
        done
        kill -9 "$runner_pid" 2>/dev/null || true
      fi
      wait "$runner_pid" 2>/dev/null || true
      runner_pid=""
    fi
    if [ -n "$host_proxy_pid" ]; then
      kill "$host_proxy_pid" >/dev/null 2>&1 || true
      wait "$host_proxy_pid" 2>/dev/null || true
      host_proxy_pid=""
    fi
    error=""
    truncated=false
    guest_status=""
    extract_rc=0
    extract_file "$output_img" "/.oikos-status" "$imported_dir/.status.raw" || extract_rc=$?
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
      extract_file "$output_img" "/.oikos-output.log" "$imported_dir/.output.raw" || extract_rc=$?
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
    state_phase=""
    steps_done_json="null"
    last_completed_step_json="null"
    resumed_from_run_id_json="null"
    extract_rc=0
    extract_file "$input_img" "/.oikos-state.json" "$imported_dir/.state.raw" || extract_rc=$?
    if [ "$extract_rc" -eq 73 ]; then
      if [ -z "$error" ]; then error="guest-state-refused: not a regular file in workspace volume"; fi
    elif [ "$extract_rc" -eq 0 ] && [ -z "$error" ]; then
      if state_trunc="$(python3 ${importHelper} state "$imported_dir/.state.raw" "$imported_dir/.oikos-state.json" 65536)"; then
        if [ "$state_trunc" = "true" ]; then
          error="guest-state-refused: exceeds 65536 bytes"
        elif state_phase="$(jq -r 'if (.phase | type) == "string" then .phase else empty end' "$imported_dir/.oikos-state.json" 2>/dev/null)" && [ -n "$state_phase" ]; then
          steps_done_json="$(jq -c '.steps_done // null' "$imported_dir/.oikos-state.json")"
          last_completed_step_json="$(jq -c '.last_completed_step // null' "$imported_dir/.oikos-state.json")"
          resumed_from_run_id_json="$(jq -c '.resumed_from_run_id // null' "$imported_dir/.oikos-state.json")"
          cp "$imported_dir/.oikos-state.json" "$state_dir/.oikos-state.json"
        else
          error="guest-state-refused: invalid state json"
        fi
      else
        error="guest-state-refused: not a regular non-symlink file"
      fi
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
      --arg phase "$state_phase" \
      --argjson steps_done "$steps_done_json" \
      --argjson last_completed_step "$last_completed_step_json" \
      --argjson resumed_from_run_id "$resumed_from_run_id_json" \
      --arg error "$error" \
      '{task_id: $task_id, run_id: $run_id, env_digest: $env_digest, vm_spec_digest: $vm_spec_digest, name: $name, account: $account, envDigest: $env_digest, startedAt: $startedAt, outputHash: $outputHash, status: $status, truncated: $truncated, outputBytes: $outputBytes, phase: (if $phase == "" then null else $phase end), steps_done: $steps_done, last_completed_step: $last_completed_step, resumed_from_run_id: $resumed_from_run_id, error: (if $error == "" then null else $error end)}' \
      > "$state_dir/record.json"
    if [ "$keep_instance" != "1" ]; then rm -rf "$instance_dir"; fi
    exit "$final_status"
  '';
}
