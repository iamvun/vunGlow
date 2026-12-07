#!/bin/bash
# Рисует кадры свечения в build/render/*.png для проверки качества. Аргумент — тема (radiance, classic, aurora…).
set -e
cd "$(dirname "$0")/.."
mkdir -p build
swiftc -O -swift-version 5 -D GLOW_TEST Sources/main.swift tools/render_test.swift -o build/render_test \
  -framework AppKit -framework SwiftUI -framework IOKit -framework CoreAudio -framework ServiceManagement -framework Metal -framework QuartzCore
./build/render_test "${1:-radiance}"
