#!/bin/zsh
# Builds Tern.app in this folder. Drag it to Applications to install it.
set -euo pipefail
cd "${0:A:h}"

swift build -c release
binary="$(swift build -c release --show-bin-path)/Tern"

rm -rf Tern.app
mkdir -p Tern.app/Contents/MacOS Tern.app/Contents/Resources
cp "$binary" Tern.app/Contents/MacOS/Tern
cp Support/Info.plist Tern.app/Contents/Info.plist

if [[ ! -f Support/Tern.icns || Support/icon.swift -nt Support/Tern.icns ]]; then
    iconset="$(mktemp -d)/Tern.iconset"
    mkdir -p "$iconset"
    swift Support/icon.swift "$iconset"
    iconutil -c icns "$iconset" -o Support/Tern.icns
fi
cp Support/Tern.icns Tern.app/Contents/Resources/Tern.icns

codesign --force --sign - Tern.app
echo "Built $PWD/Tern.app"
