#!/bin/zsh
set -eu
cd "${0:A:h}/.."
root=$(mktemp -d /private/tmp/boig-rescue.XXXXXX)
echo "$root"
a="$root/QA.app/Contents"
mkdir -p "$a/MacOS" "$a/Resources"
cp i18n/ProEnglish.json "$a/Resources/"
clang -fobjc-arc -Wno-deprecated-declarations -framework Cocoa -framework AVFoundation -framework CoreMedia tools/RescueQA.m src/BCLanguage.m -o "$a/MacOS/QA"
for lang in es en;do
 h="$root/$lang";mkdir -p "$h/out" "$h/disk"
 for f in "$@";do
  mkdir -p "$h/disk/${f:h:t}";cp "$f" "$h/disk/${f:h:t}/${f:t}"
 done
 originals=("$h"/disk/*/*)
 shasum -a 256 "${originals[@]}" >"$h/check"
 export QA_RESCUE_DIR="$h/ledger"
 runQA(){ HOME="$h" CFFIXED_USER_HOME="$h" "$a/MacOS/QA" "$h/out" "$1" "${originals[@]}" -BCProInterfaceLanguage "$lang"; }
 runQA begin
 mv "$h/disk" "$h/offline"
 runQA missing
 mv "$h/offline" "$h/disk"
 runQA restore
 shasum -a 256 -c "$h/check" >/dev/null
 for f in "$h"/out/*;do
  ffmpeg -v error -xerror -i "$f" -f null -
  ffprobe -v error -show_entries stream=codec_type,nb_frames,duration -of csv=p=0 "$f"
 done
done
