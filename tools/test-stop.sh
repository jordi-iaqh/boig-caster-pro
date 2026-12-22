#!/bin/zsh
set -eu
cd "${0:A:h}/.."
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
bundle="$temp/StopTest.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources" "$temp/home"
cp i18n/ProEnglish.json "$bundle/Resources/"
exe="$bundle/MacOS/StopTest"
clang -fobjc-arc -framework Cocoa -Isrc -Iinclude -I../vendor/src/obs-studio-33.0.3-sources/libobs -F../vendor/obs33/Frameworks src/StopConfirmation.m src/BCLanguage.m src/Shortcuts.m src/ControlSurface.m -framework CoreMIDI tools/test-stop.m -o "$exe"
for lang in es en; do CFFIXED_USER_HOME="$temp/home" "$exe" -BCProInterfaceLanguage "$lang"; done
