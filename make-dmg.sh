#!/bin/zsh
# Release build + DMG with an "Applicazioni" shortcut, saved next to the project folder.
set -e
cd "${0:A:h}"
# Machine-specific settings (signing team, Xcode location) live in local.env, which is not in git.
[[ -f local.env ]] && source local.env
[[ -n "$DEVELOPER_DIR" ]] && export DEVELOPER_DIR
SIGNING=()
[[ -n "$DEVELOPMENT_TEAM" ]] && SIGNING=(DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM")
xcodegen generate -q
xcodebuild -project ToolKit.xcodeproj -scheme ToolKit -configuration Release \
  -destination "generic/platform=macOS" -derivedDataPath build/Release -allowProvisioningUpdates "${SIGNING[@]}" build | grep -E "error:|BUILD" || true
APP=build/Release/Build/Products/Release/ToolKit.app
codesign --verify --deep --strict "$APP"
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applicazioni"
OUT="${0:A:h:h}/ToolKit.dmg"
rm -f "$OUT"
hdiutil create -volname ToolKit -srcfolder "$STAGE" -ov -format UDZO "$OUT" >/dev/null 2>&1
rm -rf "$STAGE"
echo "DMG: $OUT"
