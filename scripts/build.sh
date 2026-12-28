#!/bin/zsh
# Builds Paperwall.app with the MCP server inside.
#   --install      copy it to /Applications
#   --dmg          make the installer, build/Paperwall-<version>.dmg
#   --debug PATH   make a debug copy with its own identifier at PATH, for testing beside the real app
# Set SIGN_ID to a "Developer ID Application" identity to sign for other Macs.
set -euo pipefail
cd "${0:A:h}/.."
VERSION=1.3; BUILD=7
APP=build/Paperwall.app; CONFIG=release; ID=local.paperwall; INSTALL=0; DMG=0
while (( $# )); do
  case $1 in
    --install) INSTALL=1;;
    --dmg) DMG=1;;
    --debug) CONFIG=debug; ID=local.paperwalltest; APP=$2; shift;;
    *) echo "Unknown option $1"; exit 1;;
  esac; shift
done
# Compilers write the source folder into the programs, and with it the name of whoever built them.
FLAGS=(); [[ $CONFIG == release ]] && FLAGS=(-Xswiftc -file-prefix-map -Xswiftc "$PWD=." -Xcc "-ffile-prefix-map=$PWD=.")
swift build -c $CONFIG $FLAGS --product Paperwall
swift build -c $CONFIG $FLAGS --product paperwall-mcp
BIN=$(swift build -c $CONFIG --show-bin-path)
rm -rf "$APP"
RES="$APP/Contents/Resources"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$RES/Licenses"
cp "$BIN/Paperwall" "$APP/Contents/MacOS/"
cp "$BIN/paperwall-mcp" "$APP/Contents/Helpers/"
if [[ $CONFIG == release ]]; then
  strip -S -x "$APP/Contents/MacOS/Paperwall" "$APP/Contents/Helpers/paperwall-mcp" 2>/dev/null
  for file in "$APP/Contents/MacOS/Paperwall" "$APP/Contents/Helpers/paperwall-mcp"; do
    if strings -a "$file" | grep -qF "$HOME"; then echo "$file still contains $HOME"; exit 1; fi
  done
fi
for table in Localizable InfoPlist; do xcrun xcstringstool compile "Localization/$table.xcstrings" --output-directory "$RES"; done
for checkout in .build/checkouts/*(/); do
  for file in "$checkout"/(LICENSE|NOTICE)*(N.); do cp "$file" "$RES/Licenses/${checkout:t}-${file:t}"; done
done
cp Localization/Credits.html "$RES/"
mkdir -p build
if [[ ! -f build/AppIcon.icns || scripts/icon.swift -nt build/AppIcon.icns ]]; then
  SET=build/AppIcon.iconset; mkdir -p "$SET"
  swift scripts/icon.swift build/icon.png
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon.png --out "$SET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) build/icon.png --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$SET" -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$RES/"
USAGE="Paperwall shows the web pages, images and videos in this folder on your wall."
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>Paperwall</string>
<key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>Paperwall</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>$ID</string><key>CFBundleURLSchemes</key><array><string>${${ID#local.}}</string></array></dict></array>
<key>NSHighResolutionCapable</key><true/>
<key>NSDownloadsFolderUsageDescription</key><string>$USAGE</string>
<key>NSDocumentsFolderUsageDescription</key><string>$USAGE</string>
<key>NSDesktopFolderUsageDescription</key><string>$USAGE</string>
<key>NSRemovableVolumesUsageDescription</key><string>$USAGE</string>
<key>NSNetworkVolumesUsageDescription</key><string>$USAGE</string>
<key>NSLocalNetworkUsageDescription</key><string>Paperwall finds nearby Macs so you can send them cards, or receive theirs.</string>
<key>NSBonjourServices</key><array><string>_paperwall._tcp</string></array>
</dict></plist>
P
plutil -lint -s "$APP/Contents/Info.plist"
SIGN=(codesign --force --sign "${SIGN_ID:--}")
[[ -n "${SIGN_ID:-}" ]] && SIGN+=(--options runtime --timestamp)
$SIGN "$APP/Contents/Helpers/paperwall-mcp" 2>/dev/null
$SIGN "$APP" 2>/dev/null
codesign --verify --deep --strict "$APP"
if (( DMG )); then
  STAGE=$(mktemp -d); trap 'rm -rf "$STAGE"' EXIT
  ditto "$APP" "$STAGE/Paperwall.app"
  ln -s /Applications "$STAGE/Applications"
  rm -f "build/Paperwall-$VERSION.dmg"
  hdiutil create -quiet -volname Paperwall -srcfolder "$STAGE" -format UDZO "build/Paperwall-$VERSION.dmg"
  echo "Made build/Paperwall-$VERSION.dmg"
fi
if (( INSTALL )); then
  # Replace the whole bundle so files from older builds don't linger and break the signature.
  [[ -d /Applications/Paperwall.app ]] && rm -rf /Applications/Paperwall.app
  ditto "$APP" /Applications/Paperwall.app
  echo "Installed /Applications/Paperwall.app"
fi
