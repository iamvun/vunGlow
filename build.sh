#!/bin/bash
# Собирает vunGlow.app, кладёт его в /Applications и запускает.
# ./build.sh          — собрать и установить
# ./build.sh --no-install — только собрать (в build/vunGlow.app)
set -e
cd "$(dirname "$0")"

if ! xcode-select -p >/dev/null 2>&1; then
  echo "Нужны Command Line Tools. Сейчас откроется установщик — после установки запусти build.sh ещё раз."
  xcode-select --install
  exit 1
fi

APP="build/vunGlow.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "Компилирую…"
swiftc -O -swift-version 5 Sources/main.swift -o "$APP/Contents/MacOS/vunGlow" \
  -framework AppKit -framework SwiftUI -framework IOKit -framework CoreAudio -framework ServiceManagement -framework Metal -framework QuartzCore \
  || { echo "Сборка не удалась."; exit 1; }
[ -x "$APP/Contents/MacOS/vunGlow" ] || { echo "Сборка не удалась."; exit 1; }

cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
xattr -cr "$APP"
codesign --force --sign - "$APP"

[ "$1" = "--no-install" ] && { echo "Собрано: $APP"; exit 0; }

# старая версия под прежним названием
pkill -x EdgeGlow 2>/dev/null || true
rm -rf /Applications/EdgeGlow.app

pkill -x vunGlow 2>/dev/null || true
rm -rf /Applications/vunGlow.app
cp -R "$APP" /Applications/
open /Applications/vunGlow.app
echo "Готово. Иконка в строке меню → «Показать анимацию»."
