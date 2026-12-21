{ pkgs }:
pkgs.writeShellApplication {
  name = "oikos-new-host";
  runtimeInputs = with pkgs; [ coreutils openssh ];
  text = ''
    set -euo pipefail
    name="''${1:?usage: oikos-new-host <hostname> [root-device]}"
    case "$name" in
      *[!a-z0-9-]*|/*) echo "invalid hostname: $name" >&2; exit 2 ;;
    esac
    if [ ! -d hosts/agent-001 ]; then
      echo "run from the oikos repository root" >&2
      exit 2
    fi
    hosts_dir="hosts"
    target_dir="''${hosts_dir}/''${name}"
    if [ -e "$target_dir" ]; then
      echo "host already exists: $target_dir" >&2
      exit 1
    fi
    mkdir -p "$target_dir"
    root_device="''${2:-''${OIKOS_ROOT_DEVICE:-}}"
    if [ -z "$root_device" ]; then
      echo "no root device given; pass it as argument 2 or OIKOS_ROOT_DEVICE" >&2
      root_device="/dev/disk/by-id/REPLACE_ME"
    fi
    home_user="''${OIKOS_HOME_USER:-$USER}"
    if [ ! -f "$target_dir/id_ed25519" ]; then
      ssh-keygen -t ed25519 -N "" -C "''${name}@oikos" -f "$target_dir/id_ed25519" >/dev/null
    fi
    ssh_key="$(cat "$target_dir/id_ed25519.pub")"
    cache_url="''${OIKOS_CACHE_URL:-}"
    cache_key="''${OIKOS_CACHE_KEY:-}"
    cat > "''${target_dir}/facts.nix" <<EOF
    {
      agentTools = [ ];
      binaryCacheKey = "$cache_key";
      binaryCacheUrl = "$cache_url";
      fsType = "ext4";
      homeUser = "$home_user";
      hostName = "$name";
      rootDevice = "$root_device";
      sandboxTasks = [ ];
      sshAuthorizedKey = "$ssh_key";
      systemLayer = "none";
    }
    EOF
    cp hosts/agent-001/configuration.nix "''${target_dir}/configuration.nix"
    cp hosts/agent-001/system.nix "''${target_dir}/system.nix"
    echo "host scaffolded: $target_dir (rootDevice=$root_device)"
  '';
}
