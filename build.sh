#!/bin/zsh
# Builds .build/Tern.app. Drag it to Applications to install it.
# It lives in the hidden build folder so Spotlight and Launchpad show only the installed copy.
set -euo pipefail
cd "${0:A:h}"

swift build -c release
binary="$(swift build -c release --show-bin-path)/Tern"

app=.build/Tern.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/Tern"
cp Support/Info.plist "$app/Contents/Info.plist"

if [[ ! -f Support/Tern.icns || Support/icon.swift -nt Support/Tern.icns ]]; then
    iconset="$(mktemp -d)/Tern.iconset"
    mkdir -p "$iconset"
    swift Support/icon.swift "$iconset"
    iconutil -c icns "$iconset" -o Support/Tern.icns
fi
cp Support/Tern.icns "$app/Contents/Resources/Tern.icns"

codesign --force --sign - "$app"
echo "Built $PWD/$app"
