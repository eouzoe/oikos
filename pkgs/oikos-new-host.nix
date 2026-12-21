{ pkgs }:
pkgs.writeShellApplication {
  name = "oikos-new-host";
  runtimeInputs = with pkgs; [ coreutils ];
  text = ''
    set -euo pipefail
    name="''${1:?usage: oikos-new-host <hostname> [root-device]}"
    case "$name" in
      ''|*[!a-z0-9-]*|/*) echo "invalid hostname: $name" >&2; exit 2 ;;
    esac
    hosts_dir="hosts"
    target_dir="''${hosts_dir}/''${name}"
    if [ -e "$target_dir" ]; then
      echo "host already exists: $target_dir" >&2
      exit 1
    fi
    mkdir -p "$target_dir"
    root_device="''${2:-}"
    if [ -z "$root_device" ]; then
      root_device="$(ls /dev/disk/by-id/* 2>/dev/null | grep -v -- '-part' | head -1 || true)"
    fi
    if [ -z "$root_device" ]; then
      root_device="/dev/disk/by-id/REPLACE_ME"
    fi
    cache_url="''${OIKOS_CACHE_URL:-}"
    cache_key="''${OIKOS_CACHE_KEY:-}"
    cat > "''${target_dir}/facts.nix" <<EOF
    {
      binaryCacheKey = "$cache_key";
      binaryCacheUrl = "$cache_url";
      fsType = "ext4";
      homeUser = "agent";
      hostName = "$name";
      rootDevice = "$root_device";
      sandboxTasks = [ ];
      systemLayer = "none";
    }
    EOF
    cp hosts/agent-001/configuration.nix "''${target_dir}/configuration.nix"
    cp hosts/agent-001/system.nix "''${target_dir}/system.nix"
    echo "host scaffolded: $target_dir (rootDevice=$root_device)"
  '';
}
