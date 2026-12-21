#!/usr/bin/env bash
set -euo pipefail
if ! command -v nix >/dev/null 2>&1; then
  case "$(uname -s)" in
    Linux)
      arch="$(uname -m)"
      case "$arch" in
        x86_64) asset="nix-portable-x86_64" ;;
        aarch64) asset="nix-portable-aarch64" ;;
        *) echo "unsupported arch: $arch" >&2; exit 1 ;;
      esac
      mkdir -p "$HOME/.local/bin"
      curl -fsSL -o "$HOME/.local/bin/nix-portable" \
        "https://github.com/DavHau/nix-portable/releases/download/v012/$asset"
      chmod +x "$HOME/.local/bin/nix-portable"
      for link in nix nix-build nix-instantiate nix-store nix-shell nix-env; do
        ln -sf nix-portable "$HOME/.local/bin/$link"
      done
      export PATH="$HOME/.local/bin:$PATH"
      ;;
    Darwin)
      curl -fsSL https://install.determinate.systems/nix | sh -s -- install --no-confirm
      . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh 2>/dev/null || true
      export PATH="$HOME/.nix-profile/bin:$PATH"
      ;;
    *)
      echo "unsupported OS: $(uname -s)" >&2
      exit 1
      ;;
  esac
fi
nix --version
mkdir -p "$HOME/.config/nix"
conf="$HOME/.config/nix/nix.conf"
for setting in "max-substitution-jobs = 128" "http-connections = 128" "download-buffer-size = 268435456" "http3 = true"; do
  grep -qxF "$setting" "$conf" 2>/dev/null || echo "$setting" >> "$conf"
done
echo "next: nix-build -A homes.<host> --argstr homeDirectory \"\$HOME\" -o result && ./result/activate"
