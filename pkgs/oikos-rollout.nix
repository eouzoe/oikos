{
  pkgs,
  systemPath,
}:
pkgs.writeShellApplication {
  name = "oikos-rollout";
  runtimeInputs = with pkgs; [
    coreutils
    nix
    openssh
  ];
  text = ''
    set -euo pipefail
    canary_count=1
    if [ "''${1:-}" = "--canary" ]; then
      canary_count="$2"
      shift 2
    fi
    if [ -z "$canary_count" ]; then
      echo "invalid --canary value: $canary_count" >&2
      exit 2
    fi
    case "$canary_count" in
      *[!0-9]*) echo "invalid --canary value: $canary_count" >&2; exit 2 ;;
    esac
    system_path="''${OIKOS_SYSTEM_PATH:-${systemPath}}"
    case "$system_path" in
      /nix/store/*) ;;
      *) echo "invalid system path: $system_path" >&2; exit 2 ;;
    esac
    deploy_one() {
      local target="$1"
      local previous
      previous="$(ssh "$target" readlink /run/current-system || true)"
      nix copy --substitute-on-destination --to "ssh://''${target}" "$system_path"
      ssh "$target" "''${system_path}/bin/switch-to-configuration" switch
      if ! ssh -o ConnectTimeout=10 "$target" true; then
        if [ -n "$previous" ]; then
          ssh "$target" "''${previous}/bin/switch-to-configuration" switch || true
        fi
        echo "FAILED ''${target}" >&2
        return 1
      fi
      echo "OK ''${target}"
    }
    remaining=("$@")
    canary_targets=("''${remaining[@]:0:$canary_count}")
    rest_targets=("''${remaining[@]:$canary_count}")
    for target in "''${canary_targets[@]}"; do
      deploy_one "$target"
    done
    if [ "''${#rest_targets[@]}" -gt 0 ]; then
      if [ "''${OIKOS_ROLLOUT_CONTINUE:-}" != "1" ]; then
        echo "canary done; rerun with OIKOS_ROLLOUT_CONTINUE=1 to roll out to: ''${rest_targets[*]}"
        exit 0
      fi
      for target in "''${rest_targets[@]}"; do
        deploy_one "$target"
      done
    fi
  '';
}
