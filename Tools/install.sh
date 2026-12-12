#!/bin/zsh
# Builds AURALIS (Release) and installs it as /Applications/AURALIS.app,
# so it opens from Spotlight and Launchpad. Quits a running copy first.
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -project AURALIS.xcodeproj -scheme AURALIS -configuration Release \
    -derivedDataPath build/DerivedData build | grep -E "error|BUILD" || true
built=build/DerivedData/Build/Products/Release/AURALIS.app
[[ -d $built ]] || { echo "Build product missing: $built" >&2; exit 1; }
osascript -e 'tell application id "local.auralis.AURALIS" to quit' 2>/dev/null || true
rm -rf /Applications/AURALIS.app
ditto "$built" /Applications/AURALIS.app
echo "Installed /Applications/AURALIS.app"
