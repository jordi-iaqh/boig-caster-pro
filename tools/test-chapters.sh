#!/bin/zsh
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--qa-studio' "$exe"
root=$(mktemp -d /private/tmp/boig-chapters.XXXXXXXX)
echo "$root"
ffmpeg -v error -f lavfi -i 'color=size=320x180:rate=10' -t 60 -c:v libx264 -preset ultrafast "$root/input.mp4"
for lang in es en;do
 h="$root/$lang/isolated-qa"
 mkdir -p "$h/Test_PGM";touch "$h/QA_ONLY";cp "$root/input.mp4" "$h/Test_PGM/0001.mp4"
 a='El micrófono';b='La entrevista';other=en
 if [[ "$lang" == en ]];then a='The microphone';b='The interview';other=es;fi
 echo '{"files":[{"file":"Test_PGM/0001.mp4","start":5,"duration":60,"frames":600,"width":320,"height":180}],"markers":[{"type":"chapter","start":25,"end":25,"back":0,"note":"'"$a"'"},{"type":"chapter","start":45,"end":45,"back":0,"note":"'"$b"'"}]}' > "$h/report.json"
 HOME="$h" CFFIXED_USER_HOME="$h" QA_CHAPTERS=1 "$exe" --qa-studio -BCProInterfaceLanguage "$lang" >"$h/write.log" 2>&1 || { echo "error $?";cat "$h/write.log";exit 1; }
 cat "$h/write.log"
 HOME="$h" CFFIXED_USER_HOME="$h" QA_CHAPTERS=1 QA_REOPEN=1 "$exe" --qa-studio -BCProInterfaceLanguage "$other" >"$h/read.log" 2>&1 || { echo "error $?";cat "$h/read.log";exit 1; }
 cat "$h/read.log"
 cmp "$root/input.mp4" "$h/Test_PGM/0001.mp4"
done
