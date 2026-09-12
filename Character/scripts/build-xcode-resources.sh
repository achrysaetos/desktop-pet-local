#!/bin/bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: build-xcode-resources.sh RESOURCES_DIRECTORY" >&2
  exit 64
fi

SCRIPT_DIRECTORY="$(cd -P "$(dirname "$0")" && pwd -P)"
CHARACTER_DIRECTORY="$(cd -P "$SCRIPT_DIRECTORY/.." && pwd -P)"
EMBEDDED_DIRECTORY="$CHARACTER_DIRECTORY/Embedded"
PUBLIC_DIRECTORY="$CHARACTER_DIRECTORY/public"
MANIFEST_PATH="$CHARACTER_DIRECTORY/asset-manifest.json"
CATALOG_ASSETS_PATH="$CHARACTER_DIRECTORY/generated/catalog-assets.sh"
RESOURCES_DIRECTORY="$1"

if [[ "$RESOURCES_DIRECTORY" != /* || "${RESOURCES_DIRECTORY##*/}" != "Character" || "$RESOURCES_DIRECTORY" == "/Character" ]]; then
  echo "Refusing unsafe Character resource destination: $RESOURCES_DIRECTORY" >&2
  exit 64
fi
if [[ -L "$RESOURCES_DIRECTORY" ]]; then
  echo "Refusing symlinked Character resource destination: $RESOURCES_DIRECTORY" >&2
  exit 1
fi
RESOURCES_PARENT_DIRECTORY="${RESOURCES_DIRECTORY%/*}"
if ! RESOURCES_PARENT_DIRECTORY="$(cd -P "$RESOURCES_PARENT_DIRECTORY" 2>/dev/null && pwd -P)"; then
  echo "Refusing unsafe Character resource destination: $RESOURCES_DIRECTORY" >&2
  exit 64
fi
RESOURCES_DIRECTORY="$RESOURCES_PARENT_DIRECTORY/Character"
if [[ "$RESOURCES_DIRECTORY" == "$CHARACTER_DIRECTORY" ||
      "$RESOURCES_DIRECTORY" == "$CHARACTER_DIRECTORY/"* ||
      "$CHARACTER_DIRECTORY" == "$RESOURCES_DIRECTORY/"* ]]; then
  echo "Refusing unsafe Character resource destination: $RESOURCES_DIRECTORY" >&2
  exit 64
fi

embedded_files=(
  "production.html"
  "assets/character.js"
  "assets/production.css"
)

for required_file in "$MANIFEST_PATH" "$CATALOG_ASSETS_PATH"; do
  if [[ -L "$required_file" || ! -f "$required_file" ]]; then
    echo "Invalid Character catalog metadata: $required_file" >&2
    exit 1
  fi
done

source "$CATALOG_ASSETS_PATH"
actual_manifest_hash="$(/usr/bin/shasum -a 256 "$MANIFEST_PATH")"
actual_manifest_hash="${actual_manifest_hash%% *}"
if [[ "$actual_manifest_hash" != "$manifest_sha256" ]]; then
  echo "Character catalog manifest hash mismatch. Run: cd Character && npm run sync:assets" >&2
  exit 1
fi

expected_files=("${embedded_files[@]}" "${catalog_files[@]}")

for relative_path in "${embedded_files[@]}"; do
  if [[ -L "$EMBEDDED_DIRECTORY/$relative_path" || ! -f "$EMBEDDED_DIRECTORY/$relative_path" ]]; then
    echo "Invalid embedded Character resource: $relative_path. Run: cd Character && npm run sync:embedded" >&2
    exit 1
  fi
done
for relative_path in "${catalog_files[@]}"; do
  if [[ -L "$PUBLIC_DIRECTORY/$relative_path" || ! -f "$PUBLIC_DIRECTORY/$relative_path" ]]; then
    echo "Missing Character catalog asset: $relative_path" >&2
    exit 1
  fi
done

rm -rf "$RESOURCES_DIRECTORY"
expected_directories=("assets")
for relative_path in "${catalog_files[@]}"; do
  directory="${relative_path%/*}"
  if [[ "$directory" == "$relative_path" ]]; then
    continue
  fi
  already_expected=false
  for expected_directory in "${expected_directories[@]}"; do
    if [[ "$directory" == "$expected_directory" ]]; then
      already_expected=true
      break
    fi
  done
  if [[ "$already_expected" == false ]]; then
    expected_directories+=("$directory")
  fi
done
for relative_path in "${expected_directories[@]}"; do
  mkdir -p "$RESOURCES_DIRECTORY/$relative_path"
done

for relative_path in "${embedded_files[@]}"; do
  cp "$EMBEDDED_DIRECTORY/$relative_path" "$RESOURCES_DIRECTORY/$relative_path"
  if ! cmp -s "$EMBEDDED_DIRECTORY/$relative_path" "$RESOURCES_DIRECTORY/$relative_path"; then
    echo "Embedded Character resource copy mismatch: $relative_path" >&2
    exit 1
  fi
done
for relative_path in "${catalog_files[@]}"; do
  cp "$PUBLIC_DIRECTORY/$relative_path" "$RESOURCES_DIRECTORY/$relative_path"
  if ! cmp -s "$PUBLIC_DIRECTORY/$relative_path" "$RESOURCES_DIRECTORY/$relative_path"; then
    echo "Character catalog resource copy mismatch: $relative_path" >&2
    exit 1
  fi
done

actual_inventory="$(
  cd "$RESOURCES_DIRECTORY"
  find . -mindepth 1 -print | sed 's#^\./##' | LC_ALL=C sort
)"
expected_inventory="$(
  printf '%s\n' "${expected_directories[@]}" "${expected_files[@]}" | LC_ALL=C sort
)"
if [[ "$actual_inventory" != "$expected_inventory" ]]; then
  echo "Unexpected character resource inventory." >&2
  diff <(printf '%s\n' "$expected_inventory") <(printf '%s\n' "$actual_inventory") >&2 || true
  exit 1
fi

for relative_path in "${expected_directories[@]}"; do
  if [[ -L "$RESOURCES_DIRECTORY/$relative_path" || ! -d "$RESOURCES_DIRECTORY/$relative_path" ]]; then
    echo "Invalid Character resource directory: $relative_path" >&2
    exit 1
  fi
done
for relative_path in "${expected_files[@]}"; do
  if [[ -L "$RESOURCES_DIRECTORY/$relative_path" || ! -f "$RESOURCES_DIRECTORY/$relative_path" ]]; then
    echo "Invalid Character resource file: $relative_path" >&2
    exit 1
  fi
done
