#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
host_name="${1:-agent-001}"
target="${2:-root@${host_name}}"
system_path="$(nix-build --no-out-link -A "systems.${host_name}")"
previous="$(ssh "$target" readlink /run/current-system || true)"
nix copy --substitute-on-destination --to "ssh://${target}" "$system_path"
ssh "$target" "${system_path}/bin/switch-to-configuration" switch
if ! ssh -o ConnectTimeout=10 "$target" true; then
  if [ -n "$previous" ]; then
    ssh "$target" "${previous}/bin/switch-to-configuration" switch || true
  fi
  exit 1
fi
