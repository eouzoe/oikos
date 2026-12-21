#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
task_name="${1:-example}"
state_root="${OIKOS_STATE_DIR:-/var/lib/oikos/tasks}"
state_dir="${state_root}/${task_name}"
mkdir -p "$state_dir"
runner="$(nix-build --no-out-link -A taskRunner)"
env_digest="$(nix-instantiate --eval --strict --json -E '(import ./default.nix {}).taskSystem.drvPath')"
timeout_seconds="$(nix-instantiate --eval --strict --json -E '(import ./tasks/example.nix).timeoutSeconds' | tr -d '"')"
started_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
set +e
timeout "$timeout_seconds" "${runner}/bin/microvm-run" > "${state_dir}/console.log" 2>&1
status=$?
set -e
output_hash="$(sha256sum "${state_dir}/console.log" | cut -d' ' -f1)"
jq -n \
  --arg name "$task_name" \
  --arg envDigest "$env_digest" \
  --arg startedAt "$started_at" \
  --arg outputHash "$output_hash" \
  --argjson status "$status" \
  '{name: $name, envDigest: $envDigest, startedAt: $startedAt, outputHash: $outputHash, status: $status}' \
  > "${state_dir}/record.json"
exit "$status"
