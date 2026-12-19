#!/bin/zsh
# Release build + DMG with an "Applicazioni" shortcut, saved next to the project folder.
set -e
cd "${0:A:h}"
# Machine-specific settings (signing team, Xcode location) live in local.env, which is not in git.
[[ -f local.env ]] && source local.env
if [[ -n "$DEVELOPER_DIR" ]]; then
  if [[ ! -d "$DEVELOPER_DIR" ]]; then
    echo "Xcode non trovato in: $DEVELOPER_DIR" >&2
    echo "Collega il disco che contiene Xcode oppure correggi DEVELOPER_DIR in local.env." >&2
    exit 1
  fi
  export DEVELOPER_DIR
fi
SIGNING=()
[[ -n "$DEVELOPMENT_TEAM" ]] && SIGNING=(DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM")
Tools/build-helpers.sh || exit 1   # embedded components; does nothing when already built
xcodegen generate -q
APP=build.noindex/Release/Build/Products/Release/ToolKit.app
LOG=$(mktemp)
xcodebuild -project ToolKit.xcodeproj -scheme ToolKit -configuration Release \
  -destination "generic/platform=macOS" -derivedDataPath build.noindex/Release -allowProvisioningUpdates "${SIGNING[@]}" build > "$LOG" 2>&1 || { grep -E "error:|^\*\* BUILD" "$LOG"; exit 1; }
grep -E "^\*\* BUILD" "$LOG"; rm -f "$LOG"
touch "$APP"   # a new date, or macOS keeps showing the icon of the previous version from its cache
codesign --verify --deep --strict "$APP"
STAGE=$(mktemp -d)
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applicazioni"
OUT="${0:A:h:h}/ToolKit.dmg"
rm -f "$OUT"
hdiutil create -volname ToolKit -srcfolder "$STAGE" -ov -format UDZO "$OUT" >/dev/null 2>&1
rm -rf "$STAGE"
echo "DMG: $OUT"
