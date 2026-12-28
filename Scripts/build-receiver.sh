#!/bin/bash
# Compila os apps do iMac (Intel, macOS 10.15+). Ver build-sender.sh sobre a cópia dos fontes.
# Uso: build-receiver.sh [receiver|probe]
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
OUT="${MONITORLINK_BUILD:-$HOME/Library/Caches/MonitorLink-build}"
SRC="$OUT/src-receiver"
case "${1:-receiver}" in
  receiver) PRODUCT=MonitorLinkReceiver; NAME="MonitorLink Receiver"; FILES=App; ZIP=MonitorLink-Receiver-iMac.zip ;;
  probe) PRODUCT=MonitorLinkProbe; NAME="MonitorLink Teste"; FILES=Probe; ZIP=MonitorLink-Teste-iMac.zip ;;
  *) echo "uso: $0 [receiver|probe]" >&2; exit 2 ;;
esac
mkdir -p "$SRC" "$ROOT/dist"
rsync -rt --delete --exclude '._*' --exclude .DS_Store Shared Receiver "$SRC/"
cd "$SRC/Receiver"
BUILD=(swift build -c release --arch x86_64 --scratch-path "$OUT/receiver" --product "$PRODUCT")
"${BUILD[@]}"
BIN="$("${BUILD[@]}" --show-bin-path)"
if nm -um "$BIN/$PRODUCT" | grep -q isOSVersionAtLeastOrVariant; then
  echo "erro: dependência incompatível com o Catalina (ver CatalinaSupport.c)" >&2; exit 1
fi
if otool -L "$BIN/$PRODUCT" | grep -q '@rpath'; then
  echo "erro: depende de uma biblioteca que o Catalina não tem" >&2; exit 1
fi
APP="$OUT/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp -X "$FILES/Info.plist" "$APP/Contents/"
cp -X "$ROOT/Brand/MonitorLink.icns" "$APP/Contents/Resources/"
[ -d "$FILES/Resources" ] && cp -X "$FILES"/Resources/*.mp4 "$APP/Contents/Resources/"
cp -X "$BIN/$PRODUCT" "$APP/Contents/MacOS/"
chmod -R u=rwX,go=rX "$APP" # o exFAT não guarda permissões; todos os usuários do iMac precisam ler
strip -Sx "$APP/Contents/MacOS/$PRODUCT" # sem caminhos deste computador
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
ditto -c -k --norsrc --keepParent "$APP" "$ROOT/dist/$ZIP"
echo "App: $APP"
echo "Zip: $ROOT/dist/$ZIP"
