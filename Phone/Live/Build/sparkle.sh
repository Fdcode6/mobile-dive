#!/bin/sh
# Pin the SDK and its signing tools to the official release archive.
set -eu
version=2.11.0
digest=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
cache="$PWD/build/dependencies"
mkdir -p "$cache"
sdk="$cache/Sparkle-$version"
if [ ! -d "$sdk" ]; then
  temp=$(mktemp -d "$cache/.sparkle.XXXXXXXX")
  trap 'rm -rf "$temp"' EXIT
  curl -fsSL --retry 3 "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" -o "$temp/archive"
  echo "$digest  $temp/archive" | shasum -a 256 -c - >&2
  mkdir "$temp/sdk"
  tar -xf "$temp/archive" -C "$temp/sdk"
  mv "$temp/sdk" "$sdk"
fi
cmp "$sdk/LICENSE" Phone/Live/Build/Sparkle-LICENSE.txt >&2
codesign --verify --deep --strict "$sdk/Sparkle.framework"
echo "$sdk"
