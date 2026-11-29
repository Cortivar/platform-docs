#!/bin/sh
# Per-user install from an immutable release catalog; no sudo, package manager,
# language toolchain or source checkout. Use --role launcher for the desk alone.
install_cortivar() (
  set -eu
  umask 077
  docs=https://raw.githubusercontent.com/Cortivar/platform-docs/main
  role=host
  version=latest
  offer_mcp=yes
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --version) version=${2:?missing version}; shift 2;;
      --role) role=${2:?missing role}; shift 2;;
      --skip-mcp) offer_mcp=no; shift;;
      *) echo 'Usage: install.sh [--version vX.Y.Z] [--role host|launcher] [--skip-mcp]' >&2; exit 2;;
    esac
  done
  case "$role" in host|launcher);; *) echo 'Unknown installation role.' >&2; exit 2;; esac
  case "$(uname -sm)" in
    'Darwin arm64') target=darwin-arm64;; 'Darwin x86_64') target=darwin-amd64;;
    'Linux x86_64') target=linux-amd64;; 'Linux aarch64'|'Linux arm64') target=linux-arm64;;
    *) echo 'Unsupported target. On Windows use install.ps1.' >&2; exit 1;;
  esac
  get() { curl --disable --fail --location --proto '=https' --proto-redir '=https' --silent --show-error --max-time 600 "$1" -o "$2"; }
  tmp=$(mktemp -d); staging=''
  trap 'rm -rf -- "$tmp"; [ -z "$staging" ] || rm -rf -- "$staging"' EXIT
  trap 'exit 1' HUP INT TERM
  if [ "$version" = latest ]; then
    get "$docs/channels/stable" "$tmp/stable"
    version=$(cat "$tmp/stable")
    case "$version" in
      unpublished) echo 'No stable release has been published yet. To install a published prerelease, specify its exact version.' >&2; exit 1;;
      *-*|[!v]*) echo 'Invalid stable release pointer.' >&2; exit 1;;
    esac
  else
    case "$version" in [0-9]*) version="v$version";; esac
  fi
  case "$version" in *[!a-z0-9.-]*|'') echo 'Invalid release version.' >&2; exit 2;; esac
  printf '%s\n' "$version" | LC_ALL=C grep -Eq '^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[a-z0-9]+([.-][a-z0-9]+)*)?$' || { echo 'Expected latest or an exact release version.' >&2; exit 2; }
  get "$docs/versions/$version/files.tsv" "$tmp/catalog" || { echo "Could not download the catalog for $version." >&2; exit 1; }
  asset_url() { awk -v k="$1" '$1==k{v=$3;n++}END{if(n!=1)exit 1;print v}' "$tmp/catalog"; }
  fetch_asset() {
    key=$1; dest=$2
    url=$(asset_url "$key") || { echo "No unique asset for $key." >&2; exit 1; }
    expected=$(awk -v k="$key" '$1==k{print $2}' "$tmp/catalog")
    case "$expected" in *[!0-9a-f]*) exit 1;; esac; [ "${#expected}" = 64 ] || exit 1
    case "$url" in https://*) ;; *) exit 1;; esac
    get "$url" "$dest"
    if command -v sha256sum >/dev/null; then actual=$(sha256sum <"$dest"); else actual=$(shasum -a 256 <"$dest"); fi
    [ "${actual%% *}" = "$expected" ] || { echo "Checksum failed: $key" >&2; exit 1; }
  }
  pkg=host.zip; sidecar=no
  if [ "$target" = linux-amd64 ]; then
    # Select by the immutable catalog, not by comparing version numbers.
    host_url=$(asset_url host-linux-amd64) || { echo 'Missing or ambiguous Linux x64 host catalog.' >&2; exit 1; }
    case "$host_url" in
      */install-tui.sh)
        for p in "$HOME/.local/share/cortivar/desktop/selected" "$HOME/.local/share/cortivar/desktop/workspace"; do
          if [ -e "$p" ] || [ -L "$p" ]; then echo 'Bundled Linux host left unchanged; use a separate account for the legacy Docker host.' >&2; exit 1; fi
        done
        pkg=install-tui.sh; sidecar=yes;;
      */cortivar-host-linux-amd64.zip) if [ "$role" = launcher ]; then sidecar=yes; fi;;
      *) echo 'Unknown Linux x64 host package.' >&2; exit 1;;
    esac
  fi
  fetch_asset "launcher-$target" "$tmp/launcher.gz"; digest=$expected
  gzip -dc "$tmp/launcher.gz" >"$tmp/cortivar"; chmod 700 "$tmp/cortivar"
  if [ "$target" = linux-amd64 ] && [ "$pkg" = host.zip ]; then "$tmp/cortivar" internal-check-bundled-install; fi
  if [ "$sidecar" = yes ]; then fetch_asset worker-linux-amd64 "$tmp/worker.gz"; gzip -dc "$tmp/worker.gz" >"$tmp/cortivar-host"; chmod 700 "$tmp/cortivar-host"; fi
  if [ "$role" = host ]; then
    fetch_asset "host-$target" "$tmp/$pkg"
  fi
  root="$HOME/.local/share/cortivar/launcher"; bin="$HOME/.local/bin"; link="$bin/cortivar"
  mkdir -p "$root/$digest" "$bin"
  if [ -e "$link" ] || [ -L "$link" ]; then
    current=$(readlink "$link") || { echo "Unmanaged $link left unchanged." >&2; exit 1; }
    id=${current#"$root"/}; id=${id%/cortivar}
    case "$id" in *[!0-9a-f]*) exit 1;; esac
    [ "${#id}" = 64 ] && [ "$current" = "$root/$id/cortivar" ] || { echo "Unmanaged $link left unchanged." >&2; exit 1; }
  fi
  staging=$(mktemp -d "$root/$digest/.staging-XXXXXXXX")
  cp "$tmp/cortivar" "$staging/cortivar"
  if [ "$sidecar" = yes ]; then cp "$tmp/cortivar-host" "$staging/cortivar-host"; mv -f "$staging/cortivar-host" "$root/$digest/"; fi
  # Validate and select the full package before changing the stable command.
  if [ "$role" = host ]; then "$staging/cortivar" install meltemia "$tmp/$pkg"; fi
  mv -f "$staging/cortivar" "$root/$digest/"
  ln -s "$root/$digest/cortivar" "$staging/link"; mv -f "$staging/link" "$link"
  echo "Installed $version. Run: \"$link\""
  # stdin may still be the script (curl | sh). Only read a human answer
  # from the controlling terminal, and only for a launcher with this menu.
  if [ "$offer_mcp" = yes ] && [ "$role" = host ] && [ -z "${CI:-}" ] &&
     [ -t 1 ] && [ -t 2 ] && [ "${TERM:-dumb}" != dumb ] &&
     ( : </dev/tty ) 2>/dev/null && "$link" --help 2>/dev/null | grep -q 'cortivar setup mcp '; then
    printf 'Register MCP tools for all projects in OpenCode, Codex or Claude Code now? [y/N] '
    if IFS= read -r reply </dev/tty; then
      case "$reply" in y|Y|yes|YES|Yes)
        "$link" setup mcp </dev/tty || echo "Cortivar is installed. To retry registration, run: \"$link\" setup mcp" >&2;;
      esac
    fi
  fi
)
install_cortivar "$@"
