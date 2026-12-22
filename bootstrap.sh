#!/usr/bin/env bash
# One-command migration: install Nix if missing, scaffold this machine's
# host (agent layer only), build its home, and activate it.
# Usage: ./bootstrap.sh [hostname]     (default: $HOSTNAME or "myhost")
# Idempotent: re-running reuses an existing hosts/<name>/facts.nix.
set -euo pipefail
cd "$(dirname "$0")"
t0=$SECONDS

# --- 程式碼與安裝程式釘選（pinning）；驗證來源誠實標示，不假裝上游驗證 ---
# nix-portable（Linux）：上游 DavHau/nix-portable v012 官方 release
#   https://github.com/DavHau/nix-portable/releases/tag/v012
#   資產僅 nix-portable-x86_64 / nix-portable-aarch64 兩檔；GitHub Release API
#   https://api.github.com/repos/DavHau/nix-portable/releases/tags/v012
#   該兩資產 digest 欄位為 null 且無 checksums 檔——上游未公佈 SHA256。
#   下方 SHA256 由維護者於 2026-12-22 自官方 release URL 下載資產計算後釘入：
#   驗證對象是「本檔已訂閱的釘值」（防下載途中竄改或資產被換），不是上游
#   簽章；信任根為本 repo（經 TLS 取得）＋釘定當下自官方 URL 取檔。
#   更新方法：改版號後必須重新下載該版資產、重算 SHA256 並同步改下方兩值，
#   禁止只改版號不改雜湊。
NIX_PORTABLE_VERSION="v012"
NIX_PORTABLE_X86_64_SHA256="b409c55904c909ac3aeda3fb1253319f86a89ddd1ba31a5dec33d4a06414c72a"
NIX_PORTABLE_AARCH64_SHA256="af41d8defdb9fa17ee361220ee05a0c758d3e6231384a3f969a314f9133744ea"
# Determinate（Darwin）：官方釘版方式為下載 URL 加 /tag/${VERSION}
#   （DeterminateSystems/nix-installer README〈Accessing other versions〉）：
#   https://install.determinate.systems/nix/tag/${VERSION}
# 本腳本不執行未經校驗的 `curl | sh` 串流（官方安裝腳本自身亦不校驗其下載
# 二進位；見 nix-installer issue #1054/#1768），改直接下載該版 GitHub Release
# 資產二進位並以 GitHub Release API 公佈的 digest 釘值驗證後執行——官方安裝
# 腳本頁首亦載明可直接執行二進位（離線安裝路徑）。digest 來源：
#   https://api.github.com/repos/DeterminateSystems/nix-installer/releases/tags/v3.25.0
#   資產 nix-installer-aarch64-darwin（sha256 欄位）供 Apple Silicon 使用；
#   上游 v3.25.0 未發行 x86_64-darwin 資產，Intel Mac 不在此釘選範圍：
#   執行到該路徑時明確 exit，絕不退回未驗證安裝（不假裝驗證）。
# 更新方法：同步改 DETERMINATE_VERSION 與雜湊（查上方 API 的 digest 欄位）。
DETERMINATE_VERSION="v3.25.0"
DETERMINATE_AARCH64_DARWIN_SHA256="275c0a23ecad306d7a27628c6668b9470d6db1d22220180d1b39cbfb0d8231ab"
# 本 repo tarball（無 repo 可用時的自舉路徑）：釘 commit 而非 master 浮動指標。
# 更新方法：合併後於 repo 執行 `git rev-parse HEAD` 取得新 commit 全雜湊，
#   更新下方 OIKOS_REPO_COMMIT 並重跑 ./bootstrap.sh 冒煙測試。
OIKOS_REPO_COMMIT="${OIKOS_REPO_COMMIT:-3f197d3071f1ff9c71cb9e75f6a0f87b7d7146c7}"

verify_sha256() {
  # $1=檔 $2=期望 SHA256(hex) $3=標籤；不符 exit 1，絕不繼續執行。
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

if [ ! -f default.nix ]; then
  repo_url="${OIKOS_REPO_URL:-https://github.com/eouzoe/oikos}"
  dest="${OIKOS_DIR:-$HOME/oikos}"
  echo "no repository found here; fetching $repo_url at commit $OIKOS_REPO_COMMIT into $dest"
  mkdir -p "$dest"
  curl -fsSL "$repo_url/archive/$OIKOS_REPO_COMMIT.tar.gz" | tar xz -C "$dest" --strip-components=1
  cd "$dest"
  exec ./bootstrap.sh "$@"
fi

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
