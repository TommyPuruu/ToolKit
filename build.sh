#!/bin/zsh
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
xcodebuild -project ToolKit.xcodeproj -scheme ToolKit -configuration ${CONFIG:-Debug} -derivedDataPath "${DERIVED:-build.noindex/DerivedData}" -allowProvisioningUpdates "${SIGNING[@]}" build 2>&1
