#!/bin/zsh
set -eu
cd "${0:A:h}"
python3 check.py
temp=$(mktemp -d)
bundle="$temp/Languages.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources"
cp ProEnglish.json "$bundle/Resources/"
exe="$bundle/MacOS/Languages"
clang -fobjc-arc -framework Cocoa -I../src ../src/BCLanguage.m ../src/Shortcuts.m ../src/ControlSurface.m -framework CoreMIDI test.m -o "$exe"
"$exe" es -BCProInterfaceLanguage es
"$exe" en -BCProInterfaceLanguage en
"$exe" es -BCProInterfaceLanguage en --solo-dj
