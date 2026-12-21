{
  pkgs,
  repoRoot,
}:
pkgs.writeShellApplication {
  name = "oikos-install";
  runtimeInputs = with pkgs; [
    coreutils
    nix
  ];
  text = ''
    set -euo pipefail
    host_name="''${1:?usage: oikos-install <host> <root@target>}"
    target="''${2:?usage: oikos-install <host> <root@target>}"
    if [ -z "''${OIKOS_DISKO_SCRIPT:-}" ]; then
      echo "OIKOS_DISKO_SCRIPT not set: bare-metal install needs your disko script path" >&2
      echo "example: builds this host's diskoScript, then OIKOS_DISKO_SCRIPT=<path derived from it>" >&2
      exit 2
    fi
    cd "${repoRoot}"
    toplevel="$(nix-build --no-out-link -A "systems.''${host_name}")"
    nix run github:nix-community/nixos-anywhere -- \
      --store-paths "$OIKOS_DISKO_SCRIPT" "$toplevel" \
      --target-host "$target"
  '';
}
