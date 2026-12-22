{
  pkgs,
  repoRoot,
  host,
  systemPath,
}:
pkgs.writeShellApplication {
  name = "oikos-push-cache-${host}";
  runtimeInputs = with pkgs; [
    cachix
    coreutils
    nix
    secretspec
  ];
  text = ''
    set -euo pipefail
    cd "${repoRoot}"
    built_path="$(nix-build --no-out-link -A systems.${host})"
    if [ "$built_path" != "${systemPath}" ]; then
      echo "built $built_path, baked ${systemPath}" >&2
      exit 1
    fi
    token="$(secretspec get CACHIX_AUTH_TOKEN 2>/dev/null || true)"
    if [ -z "$token" ]; then
      echo "no CACHIX_AUTH_TOKEN configured; skipping cache push (build still substitutes from public caches)"
      exit 0
    fi
    secretspec run -- cachix push "''${CACHIX_CACHE:-oikos}" "$built_path"
  '';
}
