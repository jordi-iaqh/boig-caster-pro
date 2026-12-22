#!/bin/zsh
# Compila Boig Caster Pro.app usando la libobs oficial de OBS 33.0.3 (copia aislada en vendor/obs33).
set -e
ROOT="${0:A:h}"
V="$ROOT/../vendor"
python3 "$ROOT/i18n/check.py"
SRC="$V/src/obs-studio-33.0.3-sources"
OUT="${BC_APP_OUT:-$ROOT/build/Boig Caster Pro.app}"
MAIN="${1:-}"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
rm -rf "$OUT/Contents/Resources/VirtualSets" "$OUT/Contents/Resources/set-map.effect"   # sets virtuales retirados en la 0.5.18
if [[ ! -d "$OUT/Contents/Frameworks" ]]; then
  ditto "$V/obs33/Frameworks" "$OUT/Contents/Frameworks"
  ditto "$V/obs33/PlugIns" "$OUT/Contents/PlugIns"
fi
ditto "$ROOT/resources/Stingers" "$OUT/Contents/Resources/Stingers"
ditto "$ROOT/resources/LUTs" "$OUT/Contents/Resources/LUTs"
rm -rf "$OUT/Contents/Resources/Rotulos"; ditto "$ROOT/resources/Rotulos" "$OUT/Contents/Resources/Rotulos"
cp "$ROOT/resources/BoigCaster.icns" "$ROOT/resources/grade.effect" "$ROOT/resources/GuestHost.html" "$ROOT/resources/GuestFrames.js" "$ROOT/resources/ReturnHost.html" "$ROOT/resources/ReturnAudio.js" "$ROOT/resources/Web/"* "$OUT/Contents/Resources/"
cp "$ROOT/../../Skills/boig-caster-shorts/SKILL.md" "$OUT/Contents/Resources/Shorts.md"
cp "$ROOT/i18n/ProEnglish.json" "$OUT/Contents/Resources/"
for lang in es en; do
  mkdir -p "$OUT/Contents/Resources/$lang.lproj"
  cp "$ROOT/i18n/$lang.lproj/InfoPlist.strings" "$OUT/Contents/Resources/$lang.lproj/"
done
cp "$ROOT/resources/Info.plist" "$OUT/Contents/Info.plist"
# Limpieza de voz IA: modelo DeepFilterNet 3 (MIT/Apache).
cp "$ROOT/thirdparty/deepfilternet/DeepFilterNet3_onnx.tar.gz" "$OUT/Contents/Resources/"
# CEF (navegador/VDO.Ninja) busca sus procesos auxiliares con el nombre del ejecutable principal:
# "MesaRealizacion Helper (GPU).app", etc. Se crean a partir de los "OBS Helper" oficiales.
FW="$OUT/Contents/Frameworks"
for suf in "" " (GPU)" " (Plugin)" " (Renderer)"; do
  src="$FW/OBS Helper$suf.app"; dst="$FW/MesaRealizacion Helper$suf.app"
  if [[ -d "$src" && ! -d "$dst" ]]; then
    ditto "$src" "$dst"
    mv "$dst/Contents/MacOS/OBS Helper$suf" "$dst/Contents/MacOS/MesaRealizacion Helper$suf"
    /usr/libexec/PlistBuddy -c "Set :CFBundleExecutable MesaRealizacion Helper$suf" "$dst/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleName MesaRealizacion Helper$suf" "$dst/Contents/Info.plist" 2>/dev/null || true
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.iahoraquehago.mesa.helper$(echo "$suf" | tr -d ' ()' | tr 'A-Z' 'a-z' | sed 's/^./.&/')" "$dst/Contents/Info.plist"
  fi
done
# El backend privado de Metal incluye la lectura diferida de superficies ISO.
METAL_SRC="$SRC/libobs-metal"
METAL_BUILD="$ROOT/build/metal-readback"
mkdir -p "$METAL_BUILD"
cp "$METAL_SRC"/*.swift "$METAL_SRC/libobs-metal-Bridging-Header.h" "$METAL_BUILD/"
patch -s -d "$METAL_BUILD" -p1 < "$ROOT/metal-readback.patch"
patch -s -d "$METAL_BUILD" -p1 < "$ROOT/metal-display-color.patch"
xcrun swiftc -O -whole-module-optimization -swift-version 6 -emit-library -module-name libobs_metal \
  -target arm64-apple-macos13.0 -import-objc-header "$METAL_BUILD/libobs-metal-Bridging-Header.h" \
  -Xcc "-I$ROOT/include" -Xcc "-I$SRC/libobs" -F"$V/obs33/Frameworks" -framework libobs \
  -Xlinker -install_name -Xlinker @rpath/libobs-metal.dylib \
  "$METAL_BUILD"/*.swift -o "$FW/libobs-metal.dylib"
# Módulos de OBS que requieren la UI Qt de OBS Studio -> módulos vacíos
for m in frontend-tools obs-websocket decklink-output-ui aja-output-ui decklink-captions; do
  clang -target arm64-apple-macos13.0 -bundle -O2 -DSTUB_NAME="\"$m\"" -I"$ROOT/include" -I"$SRC/libobs" -F"$V/obs33/Frameworks" -framework libobs \
    "$ROOT/stubs/stub-module.c" -o "$OUT/Contents/PlugIns/$m.plugin/Contents/MacOS/$m"
done
mkdir -p "$ROOT/build/native"
# Build the isolated file writer from the same source release as bundled libobs.
MUX_SRC="$SRC/plugins/obs-outputs"
MUX_BUILD="$ROOT/build/sequence-mux"
mkdir -p "$MUX_BUILD"
cp "$MUX_SRC/mp4-mux.c" "$MUX_SRC/mp4-output.c" "$MUX_BUILD/"
patch -s -d "$MUX_BUILD" -p1 < "$ROOT/sequence-mux.patch"
# App-private VideoToolbox module. Leave the vendor and system plugins intact.
cp "$SRC/plugins/mac-videotoolbox/encoder.c" "$MUX_BUILD/encoder.c"
patch -s -d "$MUX_BUILD" -p1 < "$ROOT/sequence-vt.patch"
clang -target arm64-apple-macos13.0 -bundle -O2 -DENABLE_HEVC -I"$ROOT/include" -I"$SRC/libobs" -F"$V/obs33/Frameworks" -framework libobs \
  -framework Cocoa -framework CoreMedia -framework CoreVideo -framework VideoToolbox -framework AVFoundation \
  "$MUX_BUILD/encoder.c" -o "$OUT/Contents/PlugIns/mac-videotoolbox.plugin/Contents/MacOS/mac-videotoolbox"
MUX_OBJECTS=()
for unit in "$MUX_BUILD/mp4-mux.c" "$MUX_BUILD/mp4-output.c" "$MUX_SRC/rtmp-hevc.c" "$MUX_SRC/rtmp-av1.c" \
  "$SRC/shared/opts-parser/opts-parser.c" "$SRC/shared/bpm/bpm.c" "$SRC/deps/libcaption/src/"{caption,cea708,eia608,eia608_charmap,eia608_from_utf8,mpeg,utf8,xds}.c; do
  object="$MUX_BUILD/${unit:t:r}.o"
  clang -target arm64-apple-macos13.0 -O2 -fvisibility=hidden -include limits.h -DENABLE_HEVC -Dobs_module_text=BCFileText \
    -I"$ROOT/include" -I"$SRC/libobs" -I"$MUX_SRC" -I"$SRC/shared/opts-parser" -I"$SRC/shared/bpm" \
    -I"$SRC/deps/libcaption" -I"$SRC/deps/libcaption/caption" -c "$unit" -o "$object"
  MUX_OBJECTS+=("$object")
done
# Licencia: comprobación de firmas Ed25519 con CryptoKit (Swift), enlazada de forma estática en el ejecutable.
xcrun swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macos13.0 -module-name BCLicenseCrypto \
  -emit-object "$ROOT/src/LicenseCrypto.swift" -o "$ROOT/build/native/LicenseCrypto.o"
SWIFT_LIBS=(-L"$(xcrun --show-sdk-path)/usr/lib/swift" -L"$(dirname "$(xcrun -f swiftc)")/../lib/swift/macosx" -Wl,-rpath,/usr/lib/swift)
# Developer ID de Apple (venta): si está en el llavero, se firma con él y el Team ID va al binario
# para que la comprobación de integridad de la licencia lo acepte (además del certificado local).
DEVID=$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application:/ {print $2; exit}')
DEVTEAM=$(echo "$DEVID" | sed -nE 's/.*\(([A-Z0-9]{10})\)$/\1/p')
# Local clip seeking. Build against the same FFmpeg major as the isolated OBS runtime.
CLIP_SRC="$SRC/shared/media-playback"
CLIP_BUILD="$ROOT/build/native/clip"
CLIP_FF="$SRC/plugins/obs-ffmpeg"
FF_INCLUDE="${BC_FFMPEG_INCLUDE:-/opt/homebrew/opt/ffmpeg@8/include}"
[[ -f "$FF_INCLUDE/libavformat/avformat.h" ]] || { echo 'Faltan las cabeceras de FFmpeg 8 (BC_FFMPEG_INCLUDE)' >&2; exit 1; }
mkdir -p "$CLIP_BUILD"
cp "$CLIP_SRC/media-playback/media.c" "$CLIP_FF/obs-ffmpeg-source.c" "$CLIP_BUILD"
(cd "$CLIP_BUILD" && patch -sf -p0 < "$ROOT/clip-seek.patch")
for unit in "$CLIP_BUILD/media.c" "$CLIP_BUILD/obs-ffmpeg-source.c" "$CLIP_SRC"/media-playback/{decode,cache,media-playback}.c; do
  object="$CLIP_BUILD/${unit:t:r}.o"
  clang -target arm64-apple-macos13.0 -O2 -fvisibility=hidden -Wno-deprecated-declarations \
    -I"$ROOT/include" -I"$SRC/libobs" -I"$CLIP_SRC" -I"$CLIP_SRC/media-playback" -I"$CLIP_FF" -I"$FF_INCLUDE" \
    -c "$unit" -o "$object"
  MUX_OBJECTS+=("$object")
done
MUX_OBJECTS+=(-L"$V/obs33/Frameworks" -lavformat -lavcodec -lavutil -lswscale -lavdevice)

if [[ -n "$DEVTEAM" && "${BC_CFLAGS:-}" == *BC_RELEASE* ]]; then BC_CFLAGS="${BC_CFLAGS} -DBC_TEAM_ID=\"$DEVTEAM\""; fi
clang -target arm64-apple-macos13.0 -Werror=unguarded-availability-new -fobjc-arc -O2 -g -Wall -Wno-deprecated-declarations -Wno-unused-function -Wno-missing-braces -Wno-gnu-folding-constant ${=BC_CFLAGS:-} \
  -I"$ROOT/include" -I"$SRC/libobs" \
  -F"$V/obs33/Frameworks" -framework libobs \
  -framework Cocoa -framework WebKit -framework Vision -framework MediaToolbox -framework AVKit -framework VideoToolbox -framework QuartzCore -framework AVFoundation -framework CoreMediaIO -framework CoreVideo -framework CoreMedia -framework CoreAudio -framework CoreMIDI -framework AudioToolbox -framework Security -framework Network -framework IOKit -framework UniformTypeIdentifiers -framework PDFKit -framework Speech -framework CryptoKit -framework SystemExtensions -lz "${SWIFT_LIBS[@]}" \
  -Wl,-rpath,@executable_path/../Frameworks \
  "$ROOT"/src/*.m "$ROOT/build/native/LicenseCrypto.o" "$ROOT/thirdparty/deepfilternet/libdf.a" -framework Accelerate "${MUX_OBJECTS[@]}" -o "$ROOT/build/native/MesaRealizacion"
mkdir -p "$OUT/Contents/Helpers"
# IA local (opcional): motores llama.cpp / whisper.cpp (MIT) dentro de la app; los modelos se descargan aparte.
for b in llama-server whisper-server; do install -m 755 "$ROOT/resources/bin/$b" "$OUT/Contents/Helpers/$b"; done
rm -rf "$OUT/Contents/Resources/Licencias"; ditto "$ROOT/resources/Licencias" "$OUT/Contents/Resources/Licencias"
clang -target arm64-apple-macos13.0 -fobjc-arc -O2 -framework Foundation -framework CoreAudio -framework AudioToolbox \
  -Wl,-sectcreate,__TEXT,__info_plist,"$ROOT/helpers/Master-Info.plist" "$ROOT/helpers/BoigMaster.m" -o "$OUT/Contents/Helpers/BoigMaster"
# Puente MCP (stdio) para asistentes de IA: Claude Desktop, Claude Code…
clang -target arm64-apple-macos13.0 -fobjc-arc -O2 -Wall -framework Foundation "$ROOT/helpers/BoigCasterMCP.m" -o "$OUT/Contents/Helpers/BoigCasterMCP"
install -m 755 "$ROOT/build/native/MesaRealizacion" "$OUT/Contents/MacOS/MesaRealizacion"
# The debug symbols belong beside the build, outside the distributable application.
if [[ -d "$OUT/Contents/MacOS/MesaRealizacion.dSYM" ]]; then
  rm -r "$OUT/Contents/MacOS/MesaRealizacion.dSYM"
fi
# Cámara virtual propia «Boig Caster Pro» (extensión de cámara): solo en la versión de venta con Developer ID,
# porque macOS exige el perfil de aprovisionamiento (permiso de extensiones del sistema) del Team.
CAMID=com.iahoraquehago.mesa.camara
CAMDIR="$OUT/Contents/Library/SystemExtensions/$CAMID.systemextension"
PROFILE="${BC_PROFILE:-$HOME/Library/Application Support/BoigFirmaApple/BoigCasterPro_DeveloperID.provisionprofile}"
rm -rf "$OUT/Contents/Library/SystemExtensions" "$OUT/Contents/embedded.provisionprofile"
[[ -d "$OUT/Contents/PlugIns/mac-virtualcam.plugin" ]] || ditto "$V/obs33/PlugIns/mac-virtualcam.plugin" "$OUT/Contents/PlugIns/mac-virtualcam.plugin"  # repara copias de prueba de la 0.5.86
# OJO: no borrar PlugIns/mac-virtualcam.plugin. libobs lo trata como módulo «core» y, si falta,
# deja de cargar los demás (navegador, ffmpeg, filtros, salidas…). La interfaz ya oculta la cámara de OBS.
CAM=0
if [[ -n "$DEVID" && "${BC_CFLAGS:-}" == *BC_RELEASE* && -f "$PROFILE" ]]; then
  mkdir -p "$CAMDIR/Contents/MacOS"
  clang -target arm64-apple-macos13.0 -fobjc-arc -O2 -Wall -framework Foundation -framework CoreMediaIO -framework CoreMedia -framework CoreVideo \
    -framework CoreGraphics -framework CoreText -framework Security "$ROOT/camara/BoigCamara.m" -o "$CAMDIR/Contents/MacOS/$CAMID"
  strip -x "$CAMDIR/Contents/MacOS/$CAMID"
  # Versión PROPIA de la cámara, no la de la app: si cambia, macOS sustituye la extensión y la cámara
  # desaparece hasta reiniciar el Mac. Súbela SOLO cuando cambie camara/BoigCamara.m.
  CAMVER=0.5.87
  CAMBLD=${BC_CAM_BUILD:-96}   # BC_CAM_BUILD: solo para pruebas
  sed -e "s/__VERSION__/$CAMVER/" -e "s/__BUILD__/$CAMBLD/" -e "s/__TEAM__/$DEVTEAM/" "$ROOT/camara/Info.plist" > "$CAMDIR/Contents/Info.plist"
  sed -e "s/__TEAM__/$DEVTEAM/" "$ROOT/camara/BoigCamara.entitlements" > "$ROOT/build/native/camara.entitlements"
  cp "$PROFILE" "$OUT/Contents/embedded.provisionprofile"
  # Permisos de la app: los de venta + instalar extensiones del sistema (autorizado por el perfil).
  APPENT="$ROOT/build/native/app-camara.entitlements"
  cp "$ROOT/resources/BoigCaster-venta.entitlements" "$APPENT"
  /usr/libexec/PlistBuddy -c "Add :com.apple.developer.system-extension.install bool true" \
    -c "Add :com.apple.application-identifier string $DEVTEAM.com.iahoraquehago.mesa" \
    -c "Add :com.apple.developer.team-identifier string $DEVTEAM" "$APPENT"
  CAM=1
fi
# Firma: con el certificado local "Mesa de Realizacion (local)" si existe (identidad estable:
# los permisos de macOS — cámara, micrófono, grabación de pantalla — sobreviven a cada compilación).
# Si no existe, firma ad hoc.
ID=$(security find-identity -p codesigning 2>/dev/null | awk '/"Mesa de Realizacion \(local\)"/ {print $2; exit}')
if [[ -n "$DEVID" && "${BC_CFLAGS:-}" == *BC_RELEASE* ]]; then
  # Versión de venta con Developer ID: Hardened Runtime + sello de tiempo (necesario para notarizar con notarize.sh).
  strip -x "$OUT/Contents/MacOS/MesaRealizacion"
  ENT="$ROOT/resources/BoigCaster-venta.entitlements"
  for b in "$OUT/Contents/Helpers/"*; do codesign --force --timestamp -o runtime --entitlements "$ENT" -s "$DEVID" "$b"; done
  codesign --force --deep --timestamp -o runtime --entitlements "$ENT" -s "$DEVID" "$OUT"
  if [[ $CAM == 1 ]]; then
    # --deep le ha puesto los permisos de la app a la extensión: se firma con los suyos y se vuelve a sellar la app (sin --deep).
    codesign --force --timestamp -o runtime --entitlements "$ROOT/build/native/camara.entitlements" -s "$DEVID" "$CAMDIR"
    codesign --force --timestamp -o runtime --entitlements "$APPENT" -s "$DEVID" "$OUT"
  fi
elif [[ -n "$ID" && "${BC_CFLAGS:-}" == *BC_RELEASE* ]]; then
  # Versión de venta: sin símbolos locales y con firma endurecida (Hardened Runtime) en todo el paquete.
  strip -x "$OUT/Contents/MacOS/MesaRealizacion"
  ENT="$ROOT/resources/BoigCaster-venta.entitlements"
  for b in "$OUT/Contents/Helpers/"*; do codesign --force -o runtime --entitlements "$ENT" -s "$ID" "$b"; done
  codesign --force --deep -o runtime --entitlements "$ENT" -s "$ID" "$OUT"
elif [[ -n "$ID" ]]; then
  for b in "$OUT/Contents/Helpers/"*; do codesign --force -s "$ID" "$b"; done
  codesign --force --deep -s "$ID" "$OUT"
else
  codesign --force --deep -s - "$OUT" >/dev/null 2>&1 || codesign --force -s - "$OUT/Contents/MacOS/MesaRealizacion"
fi
echo "OK -> $OUT"
