{
  lib,
  pkgs,
  task,
  workspaceStaging,
}:
pkgs.writeShellApplication {
  name = "oikos-run-task-${task.name}";
  runtimeInputs = with pkgs; [
    coreutils
    jq
    systemd
  ];
  text = ''
    set -euo pipefail
    state_dir="/var/lib/oikos/tasks/${task.name}"
    accounts_root="/var/lib/oikos/accounts"
    workspace_dir="''${state_dir}/workspace"
    mkdir -p "$workspace_dir/creds"
    cp -r ${workspaceStaging}/. "$workspace_dir/"
    if [ -f "''${accounts_root}/${task.account}.json" ]; then
      install -m 0644 "''${accounts_root}/${task.account}.json" "''${workspace_dir}/creds/claude-credentials.json"
    fi
    printf '%s' ${lib.escapeShellArg task.command} > "''${workspace_dir}/.oikos-command"
    started_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    systemctl start microvm@${task.name}.service || true
    deadline=$((SECONDS + ${toString task.timeoutSeconds}))
    while [ ! -f "''${workspace_dir}/.oikos-status" ] && [ $SECONDS -lt $deadline ]; do
      systemctl is-active --quiet microvm@${task.name}.service || break
      sleep 2
    done
    systemctl stop microvm@${task.name}.service || true
    guest_status=""
    if [ -f "''${workspace_dir}/.oikos-status" ]; then
      guest_status="$(tr -d ' \r\n' < "''${workspace_dir}/.oikos-status")"
    fi
    if [ -s "''${workspace_dir}/.oikos-output.log" ]; then
      cp "''${workspace_dir}/.oikos-output.log" "''${state_dir}/output.log"
    else
      : > "''${state_dir}/output.log"
    fi
    output_hash="$(sha256sum "''${state_dir}/output.log" | cut -d' ' -f1)"
    status="''${guest_status:-124}"
    jq -n \
      --arg name ${lib.escapeShellArg task.name} \
      --arg account ${lib.escapeShellArg task.account} \
      --arg startedAt "$started_at" \
      --arg outputHash "$output_hash" \
      --argjson status "$status" \
      '{name: $name, account: $account, startedAt: $startedAt, outputHash: $outputHash, status: $status}' \
      > "''${state_dir}/record.json"
    rm -rf "$workspace_dir"
    exit "$status"
  '';
}
