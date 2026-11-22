#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "Xcode не найден! Установите Xcode из Mac App Store."
  exit 1
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  if command -v brew >/dev/null 2>&1; then
    echo "Устанавливаю XcodeGen через Homebrew..."
    brew install xcodegen
  else
    echo "Не найден xcodegen. Установите Homebrew (https://brew.sh) и запустите: brew install xcodegen"
    exit 1
  fi
fi

echo "Генерирую проект GumimiCGM.xcodeproj..."
xcodegen generate

echo "Открываю проект в Xcode..."
open GumimiCGM.xcodeproj
echo ""
echo "Дальше в Xcode:"
echo "1. Слева выберите проект GumimiCGM -> для обеих целей (GumimiCGM и GumimiCGMWidget)"
echo "   откройте Signing & Capabilities -> Team: выберите свой Apple ID."
echo "2. Подключите iPhone по кабелю, выберите его вверху вместо симулятора и нажмите Play (Cmd+R)."
