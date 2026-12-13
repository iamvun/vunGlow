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
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$PWD/build/vunGlow.app" 2>/dev/null || true
rm -rf build/vunGlow.app      # чтобы Spotlight не показывал вторую копию
shasum -a 256 "$ZIP"
cp "$ZIP" dist/vunGlow.zip      # копия с постоянным именем: на неё ведёт кнопка «Скачать» в README
echo "Готово: $ZIP и dist/vunGlow.zip — в релиз нужно загрузить ОБА файла"
