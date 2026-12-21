#!/usr/bin/env bash
set -euo pipefail
if ! command -v nix >/dev/null 2>&1; then
  echo "installing Nix (Determinate Systems installer)..."
  curl -fsSL https://install.determinate.systems/nix | sh -s -- install --no-confirm
  . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh 2>/dev/null || true
  export PATH="$HOME/.nix-profile/bin:$PATH"
fi
nix --version
echo "next: nix-build -A homes.<host> --argstr homeDirectory \"\$HOME\" -o result && ./result/activate"
