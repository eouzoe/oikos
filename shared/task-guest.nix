{ config, lib, pkgs, sources, envFiles, ... }:
let
  genericMemMib = 2048;
  genericVcpu = 2;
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
  environment.systemPackages = [
    pkgs.findutils
    pkgs.python3
  ];

  environment.etc =
    {
      "oikos-guest-bridge.py" = {
        source = ../pkgs/oikos-guest-bridge.py;
        mode = "0444";
      };
    } // builtins.listToAttrs (
      map (f: {
        name = "oikos/claude/${f.relPath}";
        value.source = f.source;
      }) envFiles
    );

  assertions = [
    {
      assertion = config.microvm.interfaces == [ ];
      message = "microvm.interfaces == []";
    }
    {
      assertion = !config.networking.wireless.enable;
      message = "networking.wireless.enable == false";
    }
  ];

  microvm.hypervisor = "firecracker";
  microvm.interfaces = [ ];
  microvm.mem = genericMemMib;
  microvm.storeDiskType = "erofs";
  microvm.storeOnDisk = true;
  microvm.shares = [ ];
  microvm.volumes = [
    {
      image = "input.img";
      mountPoint = "/workspace";
      readOnly = false;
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
    {
      image = "secrets.img";
      mountPoint = "/run/secrets";
      readOnly = true;
      autoCreate = false;
      size = 16;
      fsType = "ext4";
    }
  ];
  microvm.vcpu = genericVcpu;
  microvm.vsock.cid = 3;

  documentation.enable = false;

  networking.hostName = "task";
  networking.wireless.enable = false;

  programs.command-not-found.enable = false;

  system.stateVersion = "26.11";

  systemd.services.oikos-guest-bridge = {
    wantedBy = [ "multi-user.target" ];
    after = [ "network.target" ];
    serviceConfig = {
      ExecStart = "${pkgs.python3}/bin/python3 /etc/oikos-guest-bridge.py";
      Restart = "on-failure";
    };
  };

  systemd.services.oikos-task = {
    wantedBy = [ "multi-user.target" ];
    after = [
      "local-fs.target"
      "workspace.mount"
      "oikos-out.mount"
      "run-secrets.mount"
    ];
    wants = [
      "workspace.mount"
      "oikos-out.mount"
      "run-secrets.mount"
    ];
    serviceConfig.Type = "oneshot";
    script = ''
      set -eu
      # OIKOS_GUEST_SCRIPT_START
      spec=''${OIKOS_SPEC_PATH:-/workspace/runtime-spec.json}
      workspace_root=''${OIKOS_WORKSPACE_ROOT:-/workspace}
      out_root=''${OIKOS_OUT_ROOT:-/oikos-out}
      state_file="$workspace_root/.oikos-state.json"
      jq=${pkgs.jq}/bin/jq
      coreutils=${pkgs.coreutils}/bin
      runuser_bin=${pkgs.util-linux}/bin/runuser
      max_output_bytes=''${OIKOS_MAX_OUTPUT_BYTES:-${toString maxOutputBytes}}
      fail_spec() {
        echo "oikos-task: runtime spec invalid: $1" >&2
        "$coreutils/rm" -f "$out_root/.oikos-status" "$out_root/.oikos-output.log"
        printf '%s\n' "oikos-task: runtime spec invalid: $1" > "$out_root/.oikos-output.log"
        printf '65' > "$out_root/.oikos-status"
        "$coreutils/sync"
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
      "$jq" -e 'getpath(["timeout_seconds"]) <= 3600' "$spec" > /dev/null 2>&1 || fail_spec "timeout_seconds must be <= 3600"
      check_positive_int vcpu
      check_positive_int mem_mib
      [ "$("$jq" -r '.workspace' "$spec")" = "/workspace" ] || fail_spec "workspace must be /workspace"
      timeout_seconds=$("$jq" -r '.timeout_seconds' "$spec")
      task_command=$("$jq" -r '.command' "$spec")
      task_id=$("$jq" -r '.task_id' "$spec")
      run_id=$("$jq" -r '.run_id' "$spec")
      remint_file="$workspace_root/identity-remint.json"
      machine_id_value=""
      hostname_value=""
      random_seed_hex=""
      steps_json=$("$jq" -c '.steps // null' "$spec")
      pause_after=$("$jq" -r '.pause_after_step // empty' "$spec")
      steps_total=0
      if [ "$steps_json" != "null" ]; then
        "$jq" -e '(.steps | type == "array") and (.steps | (length >= 1)) and (([.steps[] | select((type != "string") or (length == 0))] | length) == 0)' "$spec" > /dev/null 2>&1 || fail_spec "steps must be a non-empty array of non-empty strings"
        steps_total=$("$jq" '.steps | length' "$spec")
      fi
      if [ -n "$pause_after" ]; then
        "$jq" -e '(.pause_after_step | type == "number") and (.pause_after_step >= 0) and (.pause_after_step == (.pause_after_step | floor))' "$spec" > /dev/null 2>&1 || fail_spec "pause_after_step must be a non-negative integer"
        [ "$steps_json" != "null" ] || fail_spec "pause_after_step requires steps"
      fi
      "$jq" -e '(.egressAllow // []) as $a | ($a | type == "array") and ([$a[] | select((type != "string") or (length == 0))] | length == 0)' "$spec" > /dev/null 2>&1 || fail_spec "egressAllow must be an array of non-empty strings"
      egress_count=$("$jq" '(.egressAllow // []) | length' "$spec")
      proxy_url=""
      if [ "$egress_count" -gt 0 ]; then
        proxy_url="http://127.0.0.1:3128"
      fi
      steps_done='[]'
      last_completed_step='null'
      resumed_from_run_id='null'
      if [ -f "$state_file" ]; then
        "$jq" -e 'type == "object"' "$state_file" > /dev/null 2>&1 || fail_spec "existing .oikos-state.json is not a JSON object"
        "$jq" -e '((.steps_done // []) | type == "array") and (([(.steps_done // [])[] | select(type != "number")] | length) == 0)' "$state_file" > /dev/null 2>&1 || fail_spec "state steps_done invalid"
        steps_done=$("$jq" -c '.steps_done // []' "$state_file")
        last_completed_step=$("$jq" -c '.last_completed_step // null' "$state_file")
        prior_run_id=$("$jq" -r '.run_id // empty' "$state_file")
        if [ -n "$prior_run_id" ] && [ "$prior_run_id" != "$run_id" ]; then
          resumed_from_run_id=$("$jq" -cn --arg r "$prior_run_id" '$r')
        fi
      fi
      apply_identity_remint() {
        [ -f "$remint_file" ] || return 0
        "$jq" -e 'type == "object"' "$remint_file" > /dev/null 2>&1 || fail_spec "identity-remint.json is not a JSON object"
        remint_format=$("$jq" -r '.format // empty' "$remint_file")
        [ "$remint_format" = "oikos-identity-remint/1" ] || fail_spec "identity-remint.json format unsupported"
        remint_run_id=$("$jq" -r '.run_id // empty' "$remint_file")
        [ "$remint_run_id" = "$run_id" ] || fail_spec "identity-remint.json run_id mismatch"
        machine_id_value=$("$jq" -r '.machine_id // empty' "$remint_file")
        hostname_value=$("$jq" -r '.hostname // empty' "$remint_file")
        random_seed_hex=$("$jq" -r '.random_seed_hex // empty' "$remint_file")
        case "$machine_id_value" in *[!0-9a-f]*|"") fail_spec "identity-remint.json machine_id invalid" ;; esac
        [ ''${#machine_id_value} -eq 32 ] || fail_spec "identity-remint.json machine_id length invalid"
        case "$hostname_value" in *[!a-z0-9-]*|""|-|-*|*-) fail_spec "identity-remint.json hostname invalid" ;; esac
        [ ''${#hostname_value} -ge 1 ] || fail_spec "identity-remint.json hostname invalid"
        [ ''${#hostname_value} -le 63 ] || fail_spec "identity-remint.json hostname invalid"
        case "$random_seed_hex" in *[!0-9a-f]*|"") fail_spec "identity-remint.json random_seed_hex invalid" ;; esac
        [ ''${#random_seed_hex} -eq 512 ] || fail_spec "identity-remint.json random_seed_hex length invalid"
        if command -v find > /dev/null 2>&1; then
          find "$workspace_root" -type f \( -name '*credential*' -o -name 'session-token*' -o -name 'session_token*' -o -name 'auth-token*' -o -name 'auth_token*' -o -name 'token.json' -o -name '*.token' \) -delete
          find "$workspace_root" -type l \( -name '*credential*' -o -name 'ssh_host_*_key*' \) -delete
        fi
        "$coreutils/mkdir" -p "$workspace_root/creds"
        printf '{"credential_mode":"pending_reauth","state":"pending-reauth"}\n' > "$workspace_root/creds/pending-reauth.json"
        "$coreutils/chmod" 0600 "$workspace_root/creds/pending-reauth.json"
        for key_file in /etc/ssh/ssh_host_*_key /etc/ssh/ssh_host_*_key.pub; do
          [ -e "$key_file" ] || continue
          "$coreutils/rm" -f "$key_file"
        done
        if command -v ssh-keygen > /dev/null 2>&1; then
          ssh-keygen -A > /dev/null 2>&1 || true
        fi
        "$coreutils/rm" -f /etc/machine-id
        printf '%s\n' "$machine_id_value" > /etc/machine-id
        "$coreutils/chmod" 0444 /etc/machine-id
        if [ -f /var/lib/dbus/machine-id ] && [ ! -L /var/lib/dbus/machine-id ]; then
          printf '%s\n' "$machine_id_value" > /var/lib/dbus/machine-id
          "$coreutils/chmod" 0444 /var/lib/dbus/machine-id
        fi
        "$coreutils/rm" -f /etc/hostname
        printf '%s\n' "$hostname_value" > /etc/hostname
        "$coreutils/chmod" 0644 /etc/hostname
        printf '%s' "$hostname_value" > /proc/sys/kernel/hostname
        "$coreutils/mkdir" -p /var/lib/systemd
        seed_remaining="$random_seed_hex"
        seed_format=""
        while [ -n "$seed_remaining" ]; do
          seed_pair=$(printf '%s' "$seed_remaining" | "$coreutils/cut" -c1-2)
          seed_remaining=$(printf '%s' "$seed_remaining" | "$coreutils/cut" -c3-)
          seed_format="$seed_format\\x$seed_pair"
        done
        "$coreutils/printf" "$seed_format" > /var/lib/systemd/random-seed
        "$coreutils/chmod" 0600 /var/lib/systemd/random-seed
      }
      write_state() {
        ws_phase="$1"
        tmp_state="$state_file.tmp"
        "$jq" -cn \
          --arg task_id "$task_id" \
          --arg run_id "$run_id" \
          --arg phase "$ws_phase" \
          --argjson steps_done "$steps_done" \
          --argjson last_completed_step "$last_completed_step" \
          --argjson resumed_from_run_id "$resumed_from_run_id" \
          --argjson steps_total "$steps_total" \
          --arg updated_at "$("$coreutils/date" -u +%Y-%m-%dT%H:%M:%SZ)" \
          '{task_id: $task_id, run_id: $run_id, phase: $phase, steps_done: $steps_done, last_completed_step: $last_completed_step, resumed_from_run_id: $resumed_from_run_id, steps_total: $steps_total, updated_at: $updated_at}' \
          > "$tmp_state"
        "$coreutils/mv" -f "$tmp_state" "$state_file"
        "$coreutils/sync"
      }
      rm -f "$out_root/.oikos-status" "$out_root/.oikos-output.log"
      : > "$out_root/.oikos-output.log"
      out_bytes=0
      append_output() {
        remaining=$((max_output_bytes - out_bytes))
        if [ "$remaining" -gt 0 ]; then
          "$coreutils/head" -c "$remaining" "$1" >> "$out_root/.oikos-output.log"
          out_bytes=$("$coreutils/stat" -c %s "$out_root/.oikos-output.log")
        fi
      }
      append_truncation_marker() {
        discarded_bytes=$("$coreutils/cat" "$1" 2>/dev/null || printf '0')
        if [ "$discarded_bytes" -gt 0 ] 2>/dev/null; then
          marker_text="[oikos-task: output truncated]"
          room=$((max_output_bytes - out_bytes))
          if [ "$room" -ge 32 ]; then
            printf '\n%s\n' "$marker_text" >> "$out_root/.oikos-output.log"
            out_bytes=$("$coreutils/stat" -c %s "$out_root/.oikos-output.log")
          fi
        fi
      }
      run_as_task() {
        step_index="$1"
        step_command="$2"
        capture_file="$3"
        rc_file="$4"
        discard_file="$5"
        remaining=$((max_output_bytes - out_bytes))
        if [ "$remaining" -lt 0 ]; then remaining=0; fi
        capture_limit=0
        if [ "$remaining" -gt 64 ]; then capture_limit=$((remaining - 64)); fi
        printf '0' > "$rc_file"
        printf '0' > "$discard_file"
        if [ -n "$proxy_url" ]; then
          { PATH="/run/current-system/sw/bin:$PATH" "$runuser_bin" -u task -- "$coreutils/env" OIKOS_RUN_ID="$run_id" OIKOS_STEP_INDEX="$step_index" OIKOS_MACHINE_ID="$machine_id_value" OIKOS_HOSTNAME="$hostname_value" HTTP_PROXY="$proxy_url" HTTPS_PROXY="$proxy_url" http_proxy="$proxy_url" https_proxy="$proxy_url" NO_PROXY="127.0.0.1,localhost" no_proxy="127.0.0.1,localhost" "$coreutils/timeout" "$timeout_seconds" /bin/sh -c "$step_command"; step_status=$?; printf '%s' "$step_status" > "$rc_file"; } 2>&1 | { "$coreutils/head" -c "$capture_limit" > "$capture_file"; discarded_bytes=$("$coreutils/cat" | "$coreutils/wc" -c | "$coreutils/tr" -d ' '); printf '%s' "$discarded_bytes" > "$discard_file"; }
        else
          { PATH="/run/current-system/sw/bin:$PATH" "$runuser_bin" -u task -- "$coreutils/env" OIKOS_RUN_ID="$run_id" OIKOS_STEP_INDEX="$step_index" OIKOS_MACHINE_ID="$machine_id_value" OIKOS_HOSTNAME="$hostname_value" "$coreutils/timeout" "$timeout_seconds" /bin/sh -c "$step_command"; step_status=$?; printf '%s' "$step_status" > "$rc_file"; } 2>&1 | { "$coreutils/head" -c "$capture_limit" > "$capture_file"; discarded_bytes=$("$coreutils/cat" | "$coreutils/wc" -c | "$coreutils/tr" -d ' '); printf '%s' "$discarded_bytes" > "$discard_file"; }
        fi
      }
      prepare_secrets_mount() {
        [ -d /run/secrets ] || return 0
        "$coreutils/chown" task:users /run/secrets > /dev/null 2>&1 || true
        "$coreutils/chmod" 0500 /run/secrets > /dev/null 2>&1 || true
      }
      apply_identity_remint
      prepare_secrets_mount
      write_state running
      "$coreutils/chown" task "$out_root"
      "$coreutils/mkdir" -p "$workspace_root/work"
      "$coreutils/chown" task "$workspace_root/work"
      outcome_phase=done
      outcome_rc=0
      export OIKOS_RUN_ID="$run_id"
      if [ "$steps_json" = "null" ]; then
        tmp_out=$("$coreutils/mktemp")
        tmp_rc=$("$coreutils/mktemp")
        tmp_discard=$("$coreutils/mktemp")
        set +e
        run_as_task -1 "$task_command" "$tmp_out" "$tmp_rc" "$tmp_discard"
        run_status=$?
        set -e
        rc=$("$coreutils/cat" "$tmp_rc")
        if [ -z "$rc" ]; then rc="$run_status"; fi
        append_output "$tmp_out"
        append_truncation_marker "$tmp_discard"
        "$coreutils/rm" -f "$tmp_out" "$tmp_rc" "$tmp_discard"
        if [ "$rc" -ne 0 ]; then outcome_phase=failed; outcome_rc="$rc"; fi
      else
        if [ -n "$pause_after" ]; then
          initial_done=$(printf '%s' "$steps_done" | "$jq" 'length')
          if [ "$initial_done" -ge "$pause_after" ] && [ "$initial_done" -lt "$steps_total" ]; then
            outcome_phase=paused
            outcome_rc=86
          fi
        fi
        step_index=0
        while [ "$outcome_phase" != "paused" ] && [ "$step_index" -lt "$steps_total" ]; do
          already=$(printf '%s' "$steps_done" | "$jq" -c --argjson idx "$step_index" 'index($idx) != null')
          if [ "$already" = "true" ]; then
            step_index=$((step_index + 1))
            continue
          fi
          step_command=$("$jq" -r --argjson idx "$step_index" '.steps[$idx]' "$spec")
          tmp_out=$("$coreutils/mktemp")
          tmp_rc=$("$coreutils/mktemp")
          tmp_discard=$("$coreutils/mktemp")
          set +e
          run_as_task "$step_index" "$step_command" "$tmp_out" "$tmp_rc" "$tmp_discard"
          run_status=$?
          set -e
          rc=$("$coreutils/cat" "$tmp_rc")
          if [ -z "$rc" ]; then rc="$run_status"; fi
          append_output "$tmp_out"
          append_truncation_marker "$tmp_discard"
          "$coreutils/rm" -f "$tmp_out" "$tmp_rc" "$tmp_discard"
          if [ "$rc" -ne 0 ]; then
            outcome_phase=failed
            outcome_rc="$rc"
            break
          fi
          steps_done=$(printf '%s' "$steps_done" | "$jq" -c --argjson idx "$step_index" '. + [$idx]')
          last_completed_step="$step_index"
          done_count=$(printf '%s' "$steps_done" | "$jq" 'length')
          if [ -n "$pause_after" ] && [ "$done_count" -ge "$pause_after" ] && [ "$done_count" -lt "$steps_total" ]; then
            outcome_phase=paused
            outcome_rc=86
            break
          fi
          write_state running
          step_index=$((step_index + 1))
        done
      fi
      write_state "$outcome_phase"
      printf '%s' "$outcome_rc" > "$out_root/.oikos-status"
      "$coreutils/sync"
      if [ "$outcome_phase" = "paused" ]; then
        printf 'OIKOS_TASK_PAUSED steps_done=%s\n' "$steps_done" > /dev/console || true
      fi
      printf 'OIKOS_TASK_DONE rc=%s\n' "$outcome_rc" > /dev/console || true
      # OIKOS_GUEST_SCRIPT_END
    '';
  };
  systemd.tmpfiles.rules = [
    "d /home/task/.claude 0755 task users -"
  ]
  ++ linkRules
  ++ [
    "L /home/task/.claude/.credentials.json - - - - /workspace/creds/claude-credentials.json"
  ];

  users.users.task = {
    isNormalUser = true;
    uid = 1000;
  };
}
