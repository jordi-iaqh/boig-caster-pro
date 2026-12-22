#!/bin/zsh
set -eu
cd "${0:A:h}/.."
h=$(mktemp -d /private/tmp/bc-audit.XXXXXXXX)
clang -Isrc -DBC_CLIP_TEST -target arm64-apple-macos13.0 -fobjc-arc -O2 -Wno-deprecated-declarations tools/PerfAudit.m src/BCLanguage.m -framework Cocoa -framework AVFoundation -framework AVKit -framework Vision -framework MediaToolbox -framework QuartzCore -framework CoreMedia -framework UniformTypeIdentifiers -framework IOKit -o "$h/check"
rc=0
for n in 80 8;do
 HOME="$h" CFFIXED_USER_HOME="$h" "$h/check" "$n" || rc=1
done
exit "$rc"
