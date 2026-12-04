#!/bin/bash
# Build DropShelf.app into build/. With --install, also copy it to ~/Applications and open it.
set -euo pipefail
cd "$(dirname "$0")"

APP="build/DropShelf.app"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/"
swiftc -O main.swift -o "$APP/Contents/MacOS/DropShelf"
codesign --force -s - "$APP"
echo "Built $APP"

if [ "${1:-}" = "--install" ]; then
    pkill -f "DropShelf.app/Contents/MacOS/DropShelf" || true
    mkdir -p "$HOME/Applications"
    cp -R "$APP" "$HOME/Applications/"
    open "$HOME/Applications/DropShelf.app"
    echo "Installed to ~/Applications and opened"
fi
