{ pkgs }:
pkgs.writeShellApplication {
  name = "oikos-new-account";
  runtimeInputs = with pkgs; [ coreutils ];
  text = ''
    set -euo pipefail
    account="''${1:?usage: oikos-new-account <account> [--rotate]}"
    case "$account" in
      ''|*[!a-z0-9_-]*) echo "invalid account name: $account" >&2; exit 2 ;;
    esac
    dir="/var/lib/oikos/accounts"
    target="''${dir}/''${account}.json"
    mkdir -p "$dir"
    chmod 0700 "$dir"
    if [ -e "$target" ]; then
      if [ "''${2:-}" != "--rotate" ]; then
        echo "account already exists: $target (use --rotate to replace it)" >&2
        exit 1
      fi
      mv "$target" "''${target}.bak.$(date +%Y%m%d%H%M%S)"
    fi
    printf '{"account":"%s","created":"%s","credentials":{}}\n' \
      "$account" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$target"
    chmod 0600 "$target"
    echo "created $target (mode 600); fill in credentials, then restart tasks for this account"
  '';
}
