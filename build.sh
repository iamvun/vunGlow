#!/bin/bash
# Собирает EdgeGlow.app и кладёт его в /Applications.
set -e
cd "$(dirname "$0")"

if ! xcode-select -p >/dev/null 2>&1; then
  echo "Нужны Command Line Tools. Сейчас откроется установщик — после установки запусти build.sh ещё раз."
  xcode-select --install
  exit 1
fi

# Собираем вне Documents: iCloud навешивает атрибуты, из-за которых падает codesign.
BUILD="${TMPDIR:-/tmp}/EdgeGlow-build"
APP="$BUILD/EdgeGlow.app"
rm -rf "$BUILD"
mkdir -p "$APP/Contents/MacOS"

echo "Компилирую…"
swiftc -O -swift-version 5 Sources/main.swift -o "$APP/Contents/MacOS/EdgeGlow" \
  -framework AppKit -framework SwiftUI -framework IOKit -framework IOBluetooth -framework ServiceManagement -framework ScreenCaptureKit

cp Info.plist "$APP/Contents/Info.plist"
xattr -cr "$APP"
codesign --force --sign - "$APP"

pkill -x EdgeGlow 2>/dev/null || true
rm -rf /Applications/EdgeGlow.app
cp -R "$APP" /Applications/
open /Applications/EdgeGlow.app
echo "Готово. Иконка в строке меню → «Показать анимацию»."
