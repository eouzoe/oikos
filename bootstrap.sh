#!/usr/bin/env bash
# One-command migration: install Nix if missing, scaffold this machine's
# host (agent layer only), build its home, and activate it.
# Usage: ./bootstrap.sh [hostname]     (default: $HOSTNAME or "myhost")
# Idempotent: re-running reuses an existing hosts/<name>/facts.nix.
set -euo pipefail
cd "$(dirname "$0")"
t0=$SECONDS

if [ ! -f default.nix ]; then
  repo_url="${OIKOS_REPO_URL:-https://github.com/eouzoe/oikos}"
  dest="${OIKOS_DIR:-$HOME/oikos}"
  echo "no repository found here; fetching $repo_url into $dest"
  mkdir -p "$dest"
  curl -fsSL "$repo_url/archive/refs/heads/master.tar.gz" | tar xz -C "$dest" --strip-components=1
  cd "$dest"
  exec ./bootstrap.sh "$@"
fi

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
      echo "the macOS installer may ask for your password once"
      curl -fsSL https://install.determinate.systems/nix | sh -s -- install --no-confirm
      . /nix/var/nix/profiles/default/etc/profile.d/nix-daemon.sh 2>/dev/null || true
      export PATH="$HOME/.nix-profile/bin:$PATH"
      ;;
    MINGW*|MSYS*|CYGWIN*)
      echo "native Windows is not supported; run this inside WSL2 (Ubuntu or any Linux distro):" >&2
      echo "  wsl --install -d Ubuntu   # then re-run this script inside WSL" >&2
      exit 1
      ;;
    *) echo "unsupported OS: $(uname -s)" >&2; exit 1 ;;
  esac
fi
nix --version
mkdir -p "$HOME/.config/nix"
conf="$HOME/.config/nix/nix.conf"
for setting in "max-substitution-jobs = 128" "http-connections = 128" "download-buffer-size = 268435456" "http3 = true"; do
  grep -qxF "$setting" "$conf" 2>/dev/null || echo "$setting" >> "$conf"
done

if [ -n "${OIKOS_POINTER_URL:-}" ] && [ ! -d hosts ]; then
  cache_url="${OIKOS_CACHE_URL:?set OIKOS_CACHE_URL to your binary cache}"
  cache_key="${OIKOS_CACHE_KEY:?set OIKOS_CACHE_KEY to your cache public key}"
  activation_path="$(curl -fsSL "$OIKOS_POINTER_URL" | tr -d '\r\n')"
  echo "zero-clone mode: substituting $activation_path from $cache_url"
  nix-store \
    --option substituters "$cache_url https://cache.nixos.org/" \
    --option trusted-public-keys "$cache_key cache.nixos.org-1-6N4dJd6kEh8Neo6rDhhpDBcBoGVsnzbwnyQw6ohBZXA=" \
    -r "$activation_path"
  "$activation_path/activate"
  echo "done in $((SECONDS - t0))s: agent environment active (zero-clone)"
  exit 0
fi

# --- scaffold hosts/<name>/facts.nix inline (no extra nix-build evaluation) ---
name="${1:-${HOSTNAME:-myhost}}"
name="$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9-')"
[ -n "$name" ] || name=myhost
dir="hosts/$name"
if [ -f "$dir/facts.nix" ]; then
  echo "host exists: $dir/facts.nix (reusing)"
else
  mkdir -p "$dir"
  ssh_key=""
  if command -v ssh-keygen >/dev/null 2>&1; then
    [ -f "$dir/id_ed25519" ] || ssh-keygen -q -t ed25519 -N "" -C "$name@oikos" -f "$dir/id_ed25519"
    ssh_key="$(cat "$dir/id_ed25519.pub")"
  fi
  cat > "$dir/facts.nix" <<EOF
{
  agentTools = [ ];
  binaryCacheKey = "";
  binaryCacheUrl = "";
  fsType = "ext4";
  homeUser = "$USER";
  hostName = "$name";
  rootDevice = "/dev/disk/by-id/REPLACE_ME";
  sandboxTasks = [ ];
  sshAuthorizedKey = "$ssh_key";
  systemLayer = "none";
}
EOF
  echo "scaffolded: $dir/facts.nix (add tools by name to agentTools to install more)"
fi

# --- build + activate in ONE nix evaluation (homeDirectory defaults to $HOME) ---
echo "building homes.$name ..."
nix-build -A "homes.$name" -o result
./result/activate
echo "done in $((SECONDS - t0))s: agent environment active for $USER (host: $name)"
echo "one-time per machine: log in to your coding agent (for example run: claude) and complete its sign-in"
echo "optional: tools -> agentTools in $dir/facts.nix, then re-run ./bootstrap.sh"
echo "optional NixOS layer: ./bootstrap.sh is agent-only; see README 'Verify the whole stack'"
