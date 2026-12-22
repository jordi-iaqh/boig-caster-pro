#!/bin/zsh
set -eu
umask 077
exe="${1:A}/Contents/MacOS/MesaRealizacion"
LC_ALL=C grep -aFq -- '--qa-studio' "$exe"
root=$(mktemp -d /private/tmp/boig-projects.XXXXXXXX)
echo "$root"
ffmpeg -v error -f lavfi -i 'testsrc2=size=640x360:rate=30' -f lavfi -i 'sine=frequency=440:sample_rate=48000' -t 4 -c:v libx264 -preset ultrafast -c:a aac "$root/input.mp4"
for lang in es en;do
 h="$root/$lang/isolated-qa"
 mkdir -p "$h/Test_PGM" "$h/Exports";touch "$h/QA_ONLY"
 src="$h/Test_PGM/0001.mp4";cp "$root/input.mp4" "$src"
 HOME="$h" CFFIXED_USER_HOME="$h" QA_PROJECT=write "$exe" --qa-studio -BCProInterfaceLanguage "$lang" >"$h/write.log" 2>&1 &
 pid=$!
 for i in {1..100};do
  grep -q '^SAVED ' "$h/write.log" && break
  kill -0 $pid 2>/dev/null || break
  sleep .1
 done
 cat "$h/write.log"
 grep -q '^SAVED ' "$h/write.log"
 kill -KILL $pid
 wait $pid 2>/dev/null || true
 other=en;[[ "$lang" == en ]] && other=es
 function checkProjectMode {
   HOME="$h" CFFIXED_USER_HOME="$h" QA_PROJECT="$1" "$exe" --qa-studio -BCProInterfaceLanguage "$other" >"$h/$1.log" 2>&1 || { echo "error $1 $?";tail -10 "$h/$1.log";exit 1; }
   echo "$1 $(head -1 "$h/$1.log")"
 }
 checkProjectMode read
 mv "$src" "$src.keep";checkProjectMode missing
 cp "$root/input.mp4" "$src";touch -t 200001010101 "$src";checkProjectMode changed
 mv -f "$src.keep" "$src"
 dir="$h/Library/Application Support/Boig Caster Pro/ClipProjects"
 files=("$dir"/*.bcproj)
 file=$files[1]
 cp "$file" "$file.good";echo broken >"$file";checkProjectMode backup
 mv -f "$file.good" "$file"
 checkProjectMode export
 checkProjectMode empty
 cmp "$root/input.mp4" "$src"
 out=("$h"/Exports/*.mp4);test ${#out} -eq 1
 ffmpeg -v error -xerror -i "$out[1]" -f null -
 ffprobe -v error -show_entries stream=codec_type,width,height,duration -of csv "$out[1]"
done
