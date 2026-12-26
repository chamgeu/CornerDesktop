#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (C) 2026 chamgeu
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
APP_BUNDLE="$DIR/CornerDesktop.app"

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$DIR/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

swiftc -O -target arm64-apple-macosx14.0 \
  -framework AppKit \
  -framework ApplicationServices \
  -framework ServiceManagement \
  "$DIR/main.swift" \
  -o "$APP_BUNDLE/Contents/MacOS/CornerDesktop-arm64"

swiftc -O -target x86_64-apple-macosx14.0 \
  -framework AppKit \
  -framework ApplicationServices \
  -framework ServiceManagement \
  "$DIR/main.swift" \
  -o "$APP_BUNDLE/Contents/MacOS/CornerDesktop-x86_64"

lipo -create \
  "$APP_BUNDLE/Contents/MacOS/CornerDesktop-arm64" \
  "$APP_BUNDLE/Contents/MacOS/CornerDesktop-x86_64" \
  -output "$APP_BUNDLE/Contents/MacOS/CornerDesktop"

rm -f "$APP_BUNDLE/Contents/MacOS/CornerDesktop-arm64" "$APP_BUNDLE/Contents/MacOS/CornerDesktop-x86_64"

codesign --force --deep --sign - "$APP_BUNDLE"
echo "Built $APP_BUNDLE successfully."
