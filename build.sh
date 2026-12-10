#!/bin/zsh
cd "${0:A:h}"
# Machine-specific settings (signing team, Xcode location) live in local.env, which is not in git.
[[ -f local.env ]] && source local.env
[[ -n "$DEVELOPER_DIR" ]] && export DEVELOPER_DIR
SIGNING=()
[[ -n "$DEVELOPMENT_TEAM" ]] && SIGNING=(DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM")
xcodegen generate -q
xcodebuild -project ToolKit.xcodeproj -scheme ToolKit -configuration ${CONFIG:-Debug} -derivedDataPath "${DERIVED:-build/DerivedData}" -allowProvisioningUpdates "${SIGNING[@]}" build 2>&1
