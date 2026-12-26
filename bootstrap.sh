#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
t0=$SECONDS

pointer_mode=0
if [ -n "${OIKOS_POINTER_URL:-}" ]; then
  pointer_mode=1
fi

NIX_PORTABLE_VERSION="v012"
NIX_PORTABLE_X86_64_SHA256="b409c55904c909ac3aeda3fb1253319f86a89ddd1ba31a5dec33d4a06414c72a"
NIX_PORTABLE_AARCH64_SHA256="af41d8defdb9fa17ee361220ee05a0c758d3e6231384a3f969a314f9133744ea"
DETERMINATE_VERSION="v3.25.0"
DETERMINATE_AARCH64_DARWIN_SHA256="275c0a23ecad306d7a27628c6668b9470d6db1d22220180d1b39cbfb0d8231ab"
OIKOS_REPO_COMMIT="${OIKOS_REPO_COMMIT:-3f197d3071f1ff9c71cb9e75f6a0f87b7d7146c7}"

verify_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    actual="$(sha256sum "$1" | cut -d' ' -f1)"
  else
    actual="$(shasum -a 256 "$1" | cut -d' ' -f1)"
  fi
  if [ "$actual" != "$2" ]; then
    echo "SHA256 驗證失敗（$3）：期望 $2，實際 $actual；中止。" >&2
    exit 1
  fi
  echo "SHA256 驗證通過（$3）：$actual"
}

ensure_nix() {
  if ! command -v nix >/dev/null 2>&1; then
    case "$(uname -s)" in
      Linux)
        arch="$(uname -m)"
        case "$arch" in
          x86_64) asset="nix-portable-x86_64"; expected_sha="$NIX_PORTABLE_X86_64_SHA256" ;;
          aarch64) asset="nix-portable-aarch64"; expected_sha="$NIX_PORTABLE_AARCH64_SHA256" ;;
          *) echo "unsupported arch: $arch" >&2; exit 1 ;;
        esac
        mkdir -p "$HOME/.local/bin"
        tmp_bin="$(mktemp)"
        curl -fsSL -o "$tmp_bin" \
          "https://github.com/DavHau/nix-portable/releases/download/$NIX_PORTABLE_VERSION/$asset"
        verify_sha256 "$tmp_bin" "$expected_sha" "nix-portable $asset $NIX_PORTABLE_VERSION"
        cp "$tmp_bin" "$HOME/.local/bin/nix-portable"
        rm -f "$tmp_bin"
        chmod +x "$HOME/.local/bin/nix-portable"
        for link in nix nix-build nix-instantiate nix-store nix-shell nix-env; do
          ln -sf nix-portable "$HOME/.local/bin/$link"
        done
        export PATH="$HOME/.local/bin:$PATH"
        ;;
      Darwin)
        echo "the macOS installer may ask for your password once"
        case "$(uname -m)" in
          arm64|aarch64)
            det_asset="nix-installer-aarch64-darwin"
            det_sha="$DETERMINATE_AARCH64_DARWIN_SHA256"
            ;;
          *)
            echo "未釘選路徑：Determinate $DETERMINATE_VERSION 未發行 $(uname -m)-darwin 資產的官方 digest（GitHub Release API 無此資產），本腳本拒絕執行未驗證安裝程式；請使用 Apple Silicon 機器，或先依上方 API 手動核對雜湊後再安裝。" >&2
            exit 1
            ;;
        esac
        tmp_bin="$(mktemp)"
        curl -fsSL -o "$tmp_bin" \
          "https://github.com/DeterminateSystems/nix-installer/releases/download/$DETERMINATE_VERSION/$det_asset"
        verify_sha256 "$tmp_bin" "$det_sha" "Determinate $det_asset $DETERMINATE_VERSION"
        chmod +x "$tmp_bin"
        "$tmp_bin" install --no-confirm
        rm -f "$tmp_bin"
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
}

NIX_OPTS=(
  --option max-substitution-jobs 128
  --option http-connections 128
  --option download-buffer-size 268435456
  --option http3 true
)

if [ "$pointer_mode" -eq 1 ]; then
  ensure_nix
  cache_url="${OIKOS_CACHE_URL:?set OIKOS_CACHE_URL to your binary cache}"
  cache_key="${OIKOS_CACHE_KEY:?set OIKOS_CACHE_KEY to your cache public key}"
  official_cache_key="cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
  tmp_pointer="$(mktemp)"
  curl -fsSL "$OIKOS_POINTER_URL" -o "$tmp_pointer"
  if [ -n "${OIKOS_POINTER_PUBKEY:-}" ]; then
    if ! command -v minisign >/dev/null 2>&1; then
      echo "已設定 OIKOS_POINTER_PUBKEY 但 PATH 找不到 minisign：拒絕未經驗證的 pointer，中止（請先安裝 minisign）。" >&2
      rm -f "$tmp_pointer"
      exit 1
    fi
    curl -fsSL "${OIKOS_POINTER_URL}.minisig" -o "${tmp_pointer}.minisig"
    if ! minisign -V -m "$tmp_pointer" -x "${tmp_pointer}.minisig" -P "$OIKOS_POINTER_PUBKEY"; then
      echo "pointer 的 minisign 簽章驗證失敗，中止。" >&2
      rm -f "$tmp_pointer" "${tmp_pointer}.minisig"
      exit 1
    fi
    rm -f "${tmp_pointer}.minisig"
    echo "pointer minisign 簽章驗證通過"
  else
    echo "警告：pointer 未驗證（OIKOS_POINTER_PUBKEY 未設定），pointer 內容未經驗證即使用。" >&2
  fi
  activation_path="$(tr -d '\r\n' < "$tmp_pointer")"
  rm -f "$tmp_pointer"
  echo "zero-clone mode: substituting $activation_path from $cache_url"
  nix-store "${NIX_OPTS[@]}" \
    --option substituters "$cache_url https://cache.nixos.org/" \
    --option trusted-public-keys "$cache_key $official_cache_key" \
    -r "$activation_path"
  "$activation_path/activate"
  echo "done in $((SECONDS - t0))s: agent environment active (zero-clone)"
  exit 0
fi

if [ ! -f devenv.nix ]; then
  repo_url="${OIKOS_REPO_URL:-https://github.com/eouzoe/oikos}"
  dest="${OIKOS_DIR:-$HOME/oikos}"
  echo "no repository found here; fetching $repo_url at commit $OIKOS_REPO_COMMIT into $dest"
  mkdir -p "$dest"
  curl -fsSL "$repo_url/archive/$OIKOS_REPO_COMMIT.tar.gz" | tar xz -C "$dest" --strip-components=1
  cd "$dest"
  exec ./bootstrap.sh "$@"
fi

ensure_nix

name="${1:-${HOSTNAME:-myhost}}"
name="$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]' | tr -cd 'a-z0-9-')"
[ -n "$name" ] || name=myhost
dir="hosts/$name"
if [ -f "$dir/facts.nix" ]; then
  echo "host exists: $dir/facts.nix (reusing)"
else
  mkdir -p "$dir"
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
  sshAuthorizedKey = "";
  systemLayer = "none";
}
EOF
  echo "scaffolded: $dir/facts.nix (add tools by name to agentTools to install more)"
  echo "sshAuthorizedKey left empty: this script generates no private key (the agent-only path needs no SSH key); if you need SSH access, generate your own keypair and paste the public key into $dir/facts.nix"
fi

echo "building homes.$name ..."
devenv_path="$(nix-build "${NIX_OPTS[@]}" --no-out-link -E '(import (import ./npins).nixpkgs {}).devenv')"
activation="$("$devenv_path/bin/devenv" build "outputs.homes-$name" | grep -A1 "\"outputs.homes-$name\"" | grep -oE '/nix/store/[^"]+')"
[ -n "$activation" ] || { echo "devenv build did not return an activation path" >&2; exit 1; }
ln -sfn "$activation" result
./result/activate
echo "done in $((SECONDS - t0))s: agent environment active for $USER (host: $name)"
echo "one-time per machine: log in to your coding agent (for example run: claude) and complete its sign-in"
echo "optional: tools -> agentTools in $dir/facts.nix, then re-run ./bootstrap.sh"
echo "optional NixOS layer: ./bootstrap.sh is agent-only; see README 'Verify the whole stack'"
