#!/usr/bin/env bash
# Run with `just update-codex [version]` from the repo root.
set -euo pipefail

repo=openai/codex
target=x86_64-unknown-linux-musl
pin=pkgs/codex/release.json
version=${1:-latest}
if [[ $version == latest ]]; then
  version=$(curl -fsSL "https://api.github.com/repos/$repo/releases/latest" | jq -er .tag_name)
fi
version=${version#rust-v}
if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Expected a stable Codex version, got '$version'." >&2
  exit 1
fi

tag=rust-v$version
url="https://github.com/$repo/releases/download/$tag/codex-package-$target.tar.zst"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
echo "Downloading Codex $version..."
curl -fsSL "$url" -o "$tmp/codex.tar.zst"
curl -fsSL "$url.sigstore" -o "$tmp/codex.sigstore"

# Match the exact workflow and tag. Cosign also verifies the Rekor log entry.
# https://github.com/openai/codex/blob/rust-v0.177.4/.github/workflows/rust-release.yml#L467-L472
cosign verify-blob --bundle "$tmp/codex.sigstore" \
  --certificate-identity "https://github.com/$repo/.github/workflows/rust-release.yml@refs/tags/$tag" \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  "$tmp/codex.tar.zst"

# The same workflow signs multiple platforms and artifacts.
tar --zstd -xOf "$tmp/codex.tar.zst" codex-package.json |
  jq -e --arg version "$version" --arg target "$target" '
    .layoutVersion == 1 and .version == $version and .target == $target and
    .variant == "codex" and .entrypoint == "bin/codex" and
    .execServer == "bin/codex-exec-server" and
    .resourcesDir == "codex-resources" and .pathDir == "codex-path"
  ' >/dev/null || { echo "Unexpected Codex package for $version ($target)." >&2; exit 1; }

sha=$(sha256sum < "$tmp/codex.tar.zst")
candidate=$(mktemp "$pin.XXXXXX")
trap 'rm -rf "$tmp"; rm -f "$candidate"' EXIT
jq -n --arg version "$version" --arg hash "${sha%% *}" \
  '{version: $version, sha256: {"x86_64-linux": $hash}}' > "$candidate"
chmod 644 "$candidate"
mv "$candidate" "$pin"
echo "Verified Codex $version. Commit $pin, then run 'just switch' and 'just flowdora clanker-update' on Fedora."
