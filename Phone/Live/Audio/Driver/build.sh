#!/bin/sh
# Build a relocatable HAL bundle only. Installation is a separate user action.
set -eu
here=$(CDPATH='' cd "$(dirname "$0")" && pwd)
output="${1:?Usage: build.sh output-directory}"
bundle="$output/SkydiveMicrophone.driver"
mkdir -p "$bundle/Contents/MacOS"
cp "$here/Info.plist" "$bundle/Contents/Info.plist"
xcrun clang -std=c11 -O2 -Wall -Werror -mmacosx-version-min=26.0 \
  -arch arm64 -arch x86_64 -fvisibility=hidden -bundle \
  "$here/SkydiveMicrophone.c" -framework CoreAudio -framework CoreFoundation \
  -o "$bundle/Contents/MacOS/SkydiveMicrophone"
codesign --force --sign "${DRIVER_SIGN_IDENTITY:--}" --options runtime "$bundle"
codesign --verify --strict "$bundle"
