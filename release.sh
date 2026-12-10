#!/bin/bash
# Готовит файл для раздела Releases на GitHub: dist/vunGlow-<версия>.zip
set -e
cd "$(dirname "$0")"
./build.sh --no-install
VER=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
mkdir -p dist
ZIP="dist/vunGlow-$VER.zip"
rm -f "$ZIP"
ditto -c -k --norsrc --noextattr --keepParent build/vunGlow.app "$ZIP"
shasum -a 256 "$ZIP"
echo "Готово: $ZIP"
