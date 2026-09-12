#!/bin/sh
set -eu

repo_root=$(CDPATH= cd -P "$(dirname "$0")/.." && pwd)
version="${LLAMA_VERSION:-b10919}"
url="https://github.com/ggml-org/llama.cpp/releases/download/${version}/llama-${version}-bin-macos-arm64.tar.gz"
sha_file="$repo_root/scripts/llama-release.sha256"
vendor="$repo_root/Vendor/llama"
tmp="$repo_root/Vendor/.llama-download"

command -v curl >/dev/null 2>&1 || { echo "error: curl is required" >&2; exit 1; }
command -v tar >/dev/null 2>&1 || { echo "error: tar is required" >&2; exit 1; }

rm -rf "$tmp"
mkdir -p "$tmp"

echo "Downloading $url"
curl -fL --retry 3 --retry-delay 2 -o "$tmp/llama.tar.gz" "$url"

actual=$(shasum -a 256 "$tmp/llama.tar.gz" | awk '{print $1}')
if [ ! -f "$sha_file" ]; then
  echo "No recorded checksum in scripts/llama-release.sha256." >&2
  echo "Create that file with this exact line, then rerun:" >&2
  echo "$actual" >&2
  exit 1
fi
expected=$(tr -d '[:space:]' < "$sha_file")
if [ "$actual" != "$expected" ]; then
  echo "Checksum mismatch for $url" >&2
  echo "expected: $expected" >&2
  echo "actual:   $actual" >&2
  exit 1
fi

tar -xzf "$tmp/llama.tar.gz" -C "$tmp"

server=$(find "$tmp" -type f -name llama-server | head -n 1)
if [ -z "$server" ]; then
  echo "error: llama-server not found in archive" >&2
  exit 1
fi
source_dir=$(dirname "$server")

rm -rf "$vendor"
mkdir -p "$vendor"
cp -R "$source_dir/." "$vendor/"

if ! "$vendor/llama-server" --version >/dev/null 2>&1; then
  echo "error: vendored llama-server failed to execute" >&2
  echo "Inspect dylib references with: otool -L $vendor/llama-server" >&2
  echo "If paths are absolute build paths, fix them with install_name_tool" >&2
  echo "so every referenced dylib resolves next to the binary." >&2
  exit 1
fi

rm -rf "$tmp"
echo "llama.cpp $version staged at Vendor/llama"
