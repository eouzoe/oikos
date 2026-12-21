{
  pkgs,
  repoRoot,
  systemPath,
}:
pkgs.writeShellApplication {
  name = "oikos-push-cache";
  runtimeInputs = with pkgs; [
    cachix
    coreutils
    nix
    secretspec
  ];
  text = ''
    set -euo pipefail
    cd "${repoRoot}"
    built_path="$(nix-build --no-out-link -A systems.agent-001)"
    if [ "$built_path" != "${systemPath}" ]; then
      echo "warning: built $built_path, baked $systemPath" >&2
    fi
    secretspec run -- cachix push "''${CACHIX_CACHE:-oikos}" "$built_path"
  '';
}
