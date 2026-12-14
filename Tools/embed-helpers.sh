#!/bin/zsh
# Xcode build phase: copies Helpers/ into the app and signs every binary with the app's identity.
set -e
SRC="$SRCROOT/Helpers"
DST="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/Helpers"
IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
[[ -f "$SRC/VERSIONS" ]] || { echo "error: componenti mancanti, esegui Tools/build-helpers.sh"; exit 1; }
MARK="$TARGET_TEMP_DIR/helpers.stamp"
WANT="$IDENTITY $(stat -f %m "$SRC/VERSIONS") $(cat "$SRC/VERSIONS")"
[[ -d "$DST" && -f "$MARK" && "$(cat "$MARK")" == "$WANT" ]] && exit 0
rm -rf "$DST"; mkdir -p "${DST:h}"
ditto "$SRC" "$DST"
# Mach-O files only (data files are sealed by the app's own signature).
typeset -a BINARIES
while IFS= read -r file; do
  [[ "$(head -c 4 "$file" | xxd -p)" == (cffaedfe|cafebabe|cafebabf) ]] && BINARIES+=("$file")
done < <(find "$DST" -type f)
# yt-dlp's archive flattens Python.framework's links, which codesign rejects as an ambiguous bundle:
# its binaries are signed as plain files, outside the folder, and put back.
typeset -a PLAIN
for file in "${BINARIES[@]}"; do
  if [[ "$file" == *.framework/* ]]; then
    cp -p "$file" "$TARGET_TEMP_DIR/helper.bin"
    codesign --force --timestamp=none --identifier org.python.python --sign "$IDENTITY" "$TARGET_TEMP_DIR/helper.bin"
    mv -f "$TARGET_TEMP_DIR/helper.bin" "$file"
  else
    PLAIN+=("$file")
  fi
done
codesign --force --timestamp=none --sign "$IDENTITY" "${PLAIN[@]}"
codesign --verify "$DST/yt-dlp/yt-dlp_macos" "$DST/ffmpeg" "$DST/ffprobe" "$DST/qjs"
echo "$WANT" > "$MARK"
echo "Componenti incorporati: ${#BINARIES} binari firmati"
