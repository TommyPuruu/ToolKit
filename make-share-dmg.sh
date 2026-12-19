#!/bin/zsh
# Anonymous copy of the DMG, to give to other people. Run ./make-dmg.sh first.
# The normal DMG is signed with a personal certificate, which carries the developer's email and Team ID.
# Here the app gets a generic (ad-hoc) signature and loses its debug paths; the script refuses to write
# the DMG if anything personal is left.
set -e
cd "${0:A:h}"
[[ -f local.env ]] && source local.env
SRC=build.noindex/Release/Build/Products/Release/ToolKit.app
OUT="${0:A:h:h}/ToolKit-condivisibile.dmg"
[[ -d "$SRC" ]] || { echo "Esegui prima ./make-dmg.sh" >&2; exit 1; }
STAGE=$(mktemp -d); WORK=$(mktemp -d)
trap 'rm -rf "$STAGE" "$WORK"' EXIT
APP="$STAGE/ToolKit.app"
ditto --noextattr --noacl "$SRC" "$APP"

# Every Mach-O file inside the app, signed again without identity (framework files outside their folder).
while IFS= read -r file; do
  [[ "$(head -c 4 "$file" | xxd -p)" == (cffaedfe|cafebabe|cafebabf) ]] || continue
  [[ "$file" == "$APP/Contents/MacOS/ToolKit" ]] && continue
  cp -p "$file" "$WORK/bin"
  codesign --remove-signature "$WORK/bin"   # signing over it can leave pieces of the old certificate
  codesign --force --timestamp=none --identifier "toolkit.${file:t}" --sign - "$WORK/bin" 2>/dev/null
  mv -f "$WORK/bin" "$file"
done < <(find "$APP" -type f)
codesign --remove-signature "$APP/Contents/MacOS/ToolKit"
strip -S -x "$APP/Contents/MacOS/ToolKit" 2>/dev/null
codesign --force --timestamp=none --sign - "$APP"
codesign --verify --deep --strict "$APP"

# Nothing personal may be left: user name in paths, Team ID, email, certificate.
typeset -a WORDS
WORDS=("/Users/$USER" "Apple Development:")
[[ "$DEVELOPER_DIR" == /Volumes/* ]] && WORDS+=("${${DEVELOPER_DIR#/Volumes/}%%/*}")
[[ -n "$DEVELOPMENT_TEAM" ]] && WORDS+=("$DEVELOPMENT_TEAM")
CERTS=$(codesign -dvv "$SRC" 2>&1 | grep -oE "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+|\([A-Z0-9]{10}\)" | tr -d '()' || true)
for w in ${(f)CERTS}; do WORDS+=("$w"); done
for m in $(git config user.email || true) $(git config --global user.email || true); do WORDS+=("$m"); done
check() {
  local found=0 w
  for w in "${WORDS[@]}"; do
    if grep -rlaiF -- "$w" "$1" >"$WORK/hits"; then found=1; echo "Dato personale trovato in:" >&2; sed "s|$STAGE/||" "$WORK/hits" | head -5 >&2; fi
  done
  return $found
}
check "$APP" || { echo "DMG non creato." >&2; exit 1; }
ln -s /Applications "$STAGE/Applicazioni"
rm -f "$OUT"
hdiutil create -volname ToolKit -srcfolder "$STAGE" -ov -format UDZO "$OUT" >/dev/null 2>&1
check "$OUT" || { rm -f "$OUT"; exit 1; }
echo "DMG anonimo: $OUT"
