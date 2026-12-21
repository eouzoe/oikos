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
    system_path="${systemPath}"
    status=0
    for target in "$@"; do
      previous="$(ssh "$target" readlink /run/current-system || true)"
      nix copy --substitute-on-destination --to "ssh://''${target}" "$system_path"
      ssh "$target" "''${system_path}/bin/switch-to-configuration" switch
      if ! ssh -o ConnectTimeout=10 "$target" true; then
        if [ -n "$previous" ]; then
          ssh "$target" "''${previous}/bin/switch-to-configuration" switch || true
        fi
        echo "FAILED ''${target}" >&2
        status=1
        break
      fi
      echo "OK ''${target}"
    done
    exit "$status"
  '';
}
