#!/bin/zsh
# Builds CoreScope.app (app + embedded privileged helper) with xcodebuild and copies it to ./build.
# Usage: scripts/build.sh [Release|Debug]
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-Release}"
DERIVED="build/DerivedData"

echo "▸ xcodebuild ($CONFIG)"
xcodebuild -project CoreScope.xcodeproj -scheme CoreScope -configuration "$CONFIG" \
  -derivedDataPath "$DERIVED" -destination 'platform=macOS' -quiet build

rm -rf build/CoreScope.app
cp -R "$DERIVED/Build/Products/$CONFIG/CoreScope.app" build/
codesign --verify --deep --strict build/CoreScope.app
echo "✓ build/CoreScope.app"
