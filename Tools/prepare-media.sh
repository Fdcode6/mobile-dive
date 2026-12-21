#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/SDK
archive=build/sdk.zip
if [[ ! -f $archive ]]; then
  curl --retry 3 -fsSL https://github.com/stasel/WebRTC/releases/download/159.0.0/WebRTC-M159.xcframework.zip -o "$archive"
fi
echo "34c3be7fbb40818e1f56215d58998811771692c8324d4583a1237ecc6fbaffa7  $archive" | shasum -a 256 -c -
if [[ ! -d build/SDK/WebRTC.xcframework ]]; then ditto -x -k "$archive" build/SDK; fi
