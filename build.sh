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
# Минимальная macOS — как LSMinimumSystemVersion в Info.plist. Без -target swiftc ставит версию этого Mac
# (например, 26.0) — и на macOS 13–15 приложение не запустится. Две архитектуры: Apple Silicon и Intel.
MINOS=$(/usr/libexec/PlistBuddy -c "Print LSMinimumSystemVersion" Info.plist)
for ARCH in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$ARCH-apple-macos$MINOS" Sources/main.swift -o "build/vunGlow-$ARCH" \
    -framework AppKit -framework SwiftUI -framework IOKit -framework CoreAudio -framework ServiceManagement -framework Metal -framework QuartzCore \
    || { echo "Сборка не удалась ($ARCH)."; exit 1; }
done
lipo -create build/vunGlow-arm64 build/vunGlow-x86_64 -output "$APP/Contents/MacOS/vunGlow"
rm -f build/vunGlow-arm64 build/vunGlow-x86_64
[ -x "$APP/Contents/MacOS/vunGlow" ] || { echo "Сборка не удалась."; exit 1; }

cp Info.plist "$APP/Contents/Info.plist"
chmod 644 "$APP/Contents/Info.plist"   # в репозитории файл 600 — другим пользователям этого Mac он был бы нечитаем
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
