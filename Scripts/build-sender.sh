#!/bin/bash
# Compila e empacota o MonitorLink Sender.app.
# Os fontes são copiados para o disco interno e compilados lá: em discos exFAT o macOS
# grava arquivos "._*", que o compilador lê como cabeçalho e que invalidam a assinatura.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
OUT="${MONITORLINK_BUILD:-$HOME/Library/Caches/MonitorLink-build}"
CONFIG="${1:-release}"
SRC="$OUT/src"
mkdir -p "$SRC"
rsync -rt --delete --exclude '._*' --exclude .DS_Store Package.swift Shared Sender Receiver Tests "$SRC/"
cd "$SRC"
[ "$CONFIG" = release ] && ONLY=(--product MonitorLinkSender) || ONLY=()
swift build -c "$CONFIG" --scratch-path "$OUT/sender" ${ONLY[@]+"${ONLY[@]}"}
BIN="$(swift build -c "$CONFIG" --scratch-path "$OUT/sender" --show-bin-path)"
APP="$OUT/MonitorLink Sender.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp -X "$ROOT/Brand/MonitorLink.icns" "$APP/Contents/Resources/"
cp -X Sender/Info.plist "$APP/Contents/Info.plist"
cp -X "$BIN/MonitorLinkSender" "$APP/Contents/MacOS/"
strip -Sx "$APP/Contents/MacOS/MonitorLinkSender" # sem caminhos deste computador
chmod -R u=rwX,go=rX "$APP"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
mkdir -p "$ROOT/dist"
ditto -c -k --norsrc --keepParent "$APP" "$ROOT/dist/MonitorLink-Sender.zip"
echo "Zip:   $ROOT/dist/MonitorLink-Sender.zip"
echo "App:   $APP"
echo "Testes: $BIN/{SharedSelfTest,VirtualDisplaySelfTest,StreamSelfTest}"
