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
    observe_seconds=30
    probe_unit="sshd"
    usage() {
      printf '%s\n' "usage: oikos-rollout [--canary N] [--observe-seconds S] [--probe-unit UNIT] TARGET..."
    }
    normalize_decimal() {
      local stripped="''${1:-}"
      while :; do
        case "$stripped" in
          0?*) stripped="''${stripped:1}" ;;
          *) break ;;
        esac
      done
      printf '%s\n' "$stripped"
    }
    targets=()
    while [ "$#" -gt 0 ]; do
      case "''${1:-}" in
        --canary)
          canary_raw="''${2:-}"
          case "$canary_raw" in
            ""|*[!0-9]*) usage >&2; exit 2 ;;
          esac
          canary_count="$(normalize_decimal "$canary_raw")"
          if [ "$canary_count" -eq 0 ]; then usage >&2; exit 2; fi
          shift 2
          ;;
        --observe-seconds)
          observe_raw="''${2:-}"
          case "$observe_raw" in
            ""|*[!0-9]*) usage >&2; exit 2 ;;
          esac
          observe_seconds="$(normalize_decimal "$observe_raw")"
          shift 2
          ;;
        --probe-unit)
          probe_raw="''${2:-}"
          if [ -z "$probe_raw" ]; then usage >&2; exit 2; fi
          probe_unit="$probe_raw"
          shift 2
          ;;
        --help|-h)
          usage
          exit 0
          ;;
        --*)
          usage >&2
          exit 2
          ;;
        *)
          targets+=("''${1:-}")
          shift
          ;;
      esac
    done
    if [ "''${#targets[@]}" -eq 0 ]; then usage >&2; exit 2; fi
    system_path="''${OIKOS_SYSTEM_PATH:-${systemPath}}"
    case "$system_path" in
      /nix/store/*) ;;
      *) echo "invalid system path: $system_path" >&2; exit 2 ;;
    esac
    probe_ok() {
      local target="''${1:-}"
      local expected="''${2:-}"
      local current=""
      local active=""
      if [ -z "$target" ] || [ -z "$expected" ]; then return 1; fi
      ssh -o ConnectTimeout=10 "$target" true || return 1
      current="$(ssh -o ConnectTimeout=10 "$target" readlink /run/current-system)" || return 1
      if [ "$current" != "$expected" ]; then return 1; fi
      active="$(ssh -o ConnectTimeout=10 "$target" systemctl is-active "$probe_unit")" || return 1
      if [ "$active" != "active" ]; then return 1; fi
    }
    rollback_target() {
      local target="''${1:-}"
      local previous="''${2:-}"
      if [ -z "$target" ] || [ -z "$previous" ]; then
        echo "ROLLBACK FAILED ''${target} no previous system" >&2
        return 1
      fi
      if ! ssh "$target" nix-env -p /nix/var/nix/profiles/system --set "$previous"; then
        echo "ROLLBACK FAILED ''${target} nix-env --set ''${previous}" >&2
        return 1
      fi
      if ! ssh "$target" "''${previous}/bin/switch-to-configuration" switch; then
        echo "ROLLBACK FAILED ''${target} switch ''${previous}" >&2
        return 1
      fi
      if ! probe_ok "$target" "$previous"; then
        echo "ROLLBACK FAILED ''${target} probe ''${previous}" >&2
        return 1
      fi
      echo "ROLLBACK OK ''${target} ''${previous}"
    }
    deploy_previous_current=""
    deploy_one() {
      local target="''${1:-}"
      local previous_profile=""
      local previous_current=""
      if [ -z "$target" ]; then echo "FAILED empty target" >&2; return 1; fi
      previous_profile="$(ssh "$target" readlink /nix/var/nix/profiles/system)" || previous_profile=""
      previous_current="$(ssh "$target" readlink /run/current-system)" || previous_current=""
      deploy_previous_current="$previous_current"
      if ! nix copy --substitute-on-destination --to "ssh://''${target}" "$system_path"; then
        echo "FAILED ''${target} copy" >&2
        return 1
      fi
      if ! ssh "$target" nix-env -p /nix/var/nix/profiles/system --set "$system_path"; then
        echo "FAILED ''${target} nix-env --set" >&2
        return 1
      fi
      if ! ssh "$target" "''${system_path}/bin/switch-to-configuration" switch; then
        echo "FAILED ''${target} switch" >&2
        if ! rollback_target "$target" "$previous_current"; then
          echo "ROLLBACK FAILED ''${target}" >&2
          return 1
        fi
        return 1
      fi
      if ! probe_ok "$target" "$system_path"; then
        echo "FAILED ''${target} probe" >&2
        if ! rollback_target "$target" "$previous_current"; then
          echo "ROLLBACK FAILED ''${target}" >&2
          return 1
        fi
        return 1
      fi
      echo "OK ''${target} ''${previous_current} ''${previous_profile}"
    }
    canary_targets=("''${targets[@]:0:$canary_count}")
    rest_targets=("''${targets[@]:$canary_count}")
    canary_prevs=()
    for target in "''${canary_targets[@]}"; do
      deploy_one "$target"
      canary_prevs+=("''${deploy_previous_current:-}")
    done
    waited=0
    while [ "$waited" -lt "$observe_seconds" ]; do
      step_seconds=5
      remaining_seconds=$((observe_seconds - waited))
      if [ "$remaining_seconds" -lt "$step_seconds" ]; then step_seconds="$remaining_seconds"; fi
      sleep "$step_seconds"
      waited=$((waited + step_seconds))
      index=0
      for target in "''${canary_targets[@]}"; do
        if ! probe_ok "$target" "$system_path"; then
          echo "FAILED ''${target} probe" >&2
          if ! rollback_target "$target" "''${canary_prevs[$index]:-}"; then
            echo "ROLLBACK FAILED ''${target}" >&2
            exit 1
          fi
          exit 1
        fi
        index=$((index + 1))
      done
    done
    if [ "''${#rest_targets[@]}" -gt 0 ]; then
      if [ "''${OIKOS_ROLLOUT_CONTINUE:-}" != "1" ]; then
        echo "canary done; set OIKOS_ROLLOUT_CONTINUE=1 for: ''${rest_targets[*]}"
        exit 0
      fi
      for target in "''${rest_targets[@]}"; do
        deploy_one "$target"
      done
    fi
  '';
}
