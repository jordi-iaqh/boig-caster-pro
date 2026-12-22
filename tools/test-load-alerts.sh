#!/bin/zsh
set -eu
cd "${0:A:h}/.."
root=$(mktemp -d)
a="$root/Alerts.app/Contents"
mkdir -p "$a/MacOS" "$a/Resources"
cp i18n/ProEnglish.json "$a/Resources/"
clang -fobjc-arc -framework Cocoa -Isrc src/BCLanguage.m src/LoadAlerts.m tools/LoadAlertsQA.m -o "$a/MacOS/Check"
for lang in es en;do
 HOME="$root" CFFIXED_USER_HOME="$root" "$a/MacOS/Check" "$lang" -BCProInterfaceLanguage "$lang"
done
