#!/usr/bin/env bash
# Install the helm-values-schema-json plugin (`helm schema`) used by
# `make schema` / `make check-schema`, from a pinned release asset whose
# sha256 is committed in scripts/helm-values-schema-json.sha256.
#
# Why not `helm plugin install <git url> --version X`: that runs the plugin's
# own install hook, which downloads the release binary with no checksum, and
# a git tag can be moved. Here the archive must match the committed hash
# before anything is unpacked into the Helm plugin directory.
#
# Usage: scripts/install-schema-plugin.sh [--reinstall]
#   --reinstall  uninstall an already-installed `schema` plugin first
#
# To bump the version: update VERSION, replace the .sha256 file with the
# unix lines of the release's helm-values-schema-json-checksum.sha, run
# `make schema` and commit the regenerated values.schema.json with it.
set -euo pipefail

VERSION="2.6.1"
PROJECT="helm-values-schema-json"
REPO="losisin/helm-values-schema-json"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SUMS="$REPO_ROOT/scripts/${PROJECT}.sha256"

reinstall=0
case "${1:-}" in
  --reinstall) reinstall=1 ;;
  "") ;;
  *) echo "usage: $0 [--reinstall]" >&2; exit 2 ;;
esac

installed="$(helm plugin list 2>/dev/null | awk '$1 == "schema" { print $2 }')"
if [[ -n "$installed" ]]; then
  if (( reinstall )); then
    : # uninstalled below, only after the new archive has been verified
  elif [[ "$installed" == "$VERSION" ]]; then
    echo "helm schema plugin $installed is already installed (use --reinstall to replace it with the verified $VERSION asset)"
    exit 0
  else
    echo "error: helm schema plugin $installed is installed; $VERSION is required. Re-run with --reinstall." >&2
    exit 1
  fi
fi

os="$(uname -s | tr '[:upper:]' '[:lower:]')"
case "$(uname -m)" in
  x86_64 | amd64) arch="amd64" ;;
  aarch64 | arm64) arch="arm64" ;;
  *) echo "error: unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac
asset="${PROJECT}_${VERSION}_${os}_${arch}.tgz"

expected="$(awk -v a="$asset" '$2 == a { print $1 }' "$SUMS")"
if [[ -z "$expected" ]]; then
  echo "error: no pinned sha256 for $asset in $SUMS" >&2
  exit 1
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

url="https://github.com/${REPO}/releases/download/v${VERSION}/${asset}"
echo "Downloading $url"
curl -fsSL --retry 3 -o "$tmp/$asset" "$url"

if command -v sha256sum >/dev/null 2>&1; then
  actual="$(sha256sum "$tmp/$asset" | awk '{ print $1 }')"
else
  actual="$(shasum -a 256 "$tmp/$asset" | awk '{ print $1 }')"
fi
if [[ "$actual" != "$expected" ]]; then
  echo "error: sha256 mismatch for $asset" >&2
  echo "  expected $expected" >&2
  echo "  actual   $actual" >&2
  exit 1
fi
echo "sha256 OK: $actual"

# The archive is a complete plugin directory (plugin.yaml + schema binary).
# Unpack it straight into the plugin directory: `helm plugin install <dir>`
# would run the plugin's install hook, which downloads the binary again.
if [[ -n "$installed" ]]; then
  helm plugin uninstall schema
fi
mkdir -p "$tmp/plugin"
tar -xzf "$tmp/$asset" -C "$tmp/plugin" plugin.yaml schema LICENSE
plugins_dir="$(helm env HELM_PLUGINS)"
dest="$plugins_dir/$PROJECT"
if [[ -e "$dest" ]]; then
  echo "error: $dest already exists but is not a registered plugin; remove it and re-run" >&2
  exit 1
fi
mkdir -p "$plugins_dir"
mv "$tmp/plugin" "$dest"

got="$(helm plugin list | awk '$1 == "schema" { print $2 }')"
if [[ "$got" != "$VERSION" ]]; then
  echo "error: plugin did not register (helm plugin list shows '${got}')" >&2
  exit 1
fi
helm schema --version
