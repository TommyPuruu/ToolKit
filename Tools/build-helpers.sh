#!/bin/zsh
# Prepares the command-line components embedded in the app (Contents/Resources/Helpers), so people
# who download ToolKit never have to install anything else:
#   yt-dlp   official universal build (Unlicense)
#   ffmpeg   compact universal LGPL build: no GPL/nonfree parts; LAME (MP3) and Opus included
#   qjs      QuickJS (MIT), the JavaScript engine yt-dlp needs for YouTube
# Sources come from the official sites, pinned by version and SHA-256. Output: Helpers/ (not in git).
set -e
setopt pipefail
cd "${0:A:h:h}"
# The Command Line Tools are enough here, and their path has no spaces (libtool needs that).
export DEVELOPER_DIR=/Library/Developer/CommandLineTools
[[ -d "$DEVELOPER_DIR" ]] || { echo "Servono i Command Line Tools: xcode-select --install" >&2; exit 1; }

YTDLP_VERSION=2026.12.12
YTDLP_SHA=29148ce37b511c90c7df1972b0c42746b20eef22dfc307224a1364ca3b5e1991
FFMPEG_VERSION=9.1
FFMPEG_SHA=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
LAME_VERSION=4.1
LAME_SHA=9e429838b6f7d222c1c8b13aba22adf51a3dbb5e85ef835a1a9dc3d17967bb11
OPUS_VERSION=1.6.1
OPUS_SHA=6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1
QUICKJS_VERSION=2026-06-04
QUICKJS_SHA=b376e839b322978313d929fd20663b11ba58b75df5a46c126dd19ea2fa70ad2a

STAMP="yt-dlp $YTDLP_VERSION · ffmpeg $FFMPEG_VERSION · lame $LAME_VERSION · opus $OPUS_VERSION · quickjs $QUICKJS_VERSION"
OUT="$PWD/Helpers"
if [[ "$1" != "--force" && -f "$OUT/VERSIONS" && "$(cat "$OUT/VERSIONS")" == "$STAMP" ]]; then
  echo "Componenti già pronti: $STAMP"; exit 0
fi

# Autotools cannot cope with spaces in paths, so everything is built in a temporary folder.
WORK=$(mktemp -d /tmp/toolkit-helpers.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
LOG="$WORK/build.log"
JOBS=$(sysctl -n hw.ncpu)
export MACOSX_DEPLOYMENT_TARGET=15.0
ln -s "$(xcrun --sdk macosx --show-sdk-path)" "$WORK/sdk"   # the real path may contain spaces
SDK="$WORK/sdk"

fetch() { # url sha file
  echo "Scarico ${3}…"
  curl -fsSL --retry 3 -o "$WORK/$3" "$1"
  echo "$2  $WORK/$3" | shasum -a 256 -c - >/dev/null || { echo "Checksum errato: $3" >&2; exit 1; }
}
fetch "https://github.com/yt-dlp/yt-dlp/releases/download/$YTDLP_VERSION/yt-dlp_macos.zip" $YTDLP_SHA yt-dlp.zip
fetch "https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz" $FFMPEG_SHA ffmpeg.tar.xz
fetch "https://downloads.sourceforge.net/project/lame/lame/$LAME_VERSION/lame-$LAME_VERSION.tar.gz" $LAME_SHA lame.tar.gz
fetch "https://ftp.osuosl.org/pub/xiph/releases/opus/opus-$OPUS_VERSION.tar.gz" $OPUS_SHA opus.tar.gz
fetch "https://bellard.org/quickjs/quickjs-$QUICKJS_VERSION.tar.xz" $QUICKJS_SHA quickjs.tar.xz

for arch in arm64 x86_64; do
  echo "Compilo per ${arch}…"
  B="$WORK/$arch"; P="$B/prefix"; mkdir -p "$P"
  HOST=$([[ $arch == arm64 ]] && echo aarch64-apple-darwin || echo x86_64-apple-darwin)
  CCFLAGS="-arch $arch -isysroot $SDK -O2"
  for a in lame opus ffmpeg; do mkdir "$B/$a"; tar -xf "$WORK/$a".tar.* -C "$B/$a" --strip-components 1; done
  # A separate shell keeps `set -e` effective (it is ignored on the left of `||`).
  cat > "$B/build.sh" <<SH
    set -ex
    cd "$B/lame"
    ./configure --host=$HOST --prefix="$P" --disable-shared --enable-static --disable-frontend --disable-decoder CC="clang" CFLAGS="$CCFLAGS" LDFLAGS="-arch $arch"
    make -j$JOBS install
    cd "$B/opus"
    ./configure --host=$HOST --prefix="$P" --disable-shared --enable-static --disable-doc --disable-extra-programs CC="clang" CFLAGS="$CCFLAGS" LDFLAGS="-arch $arch"
    make -j$JOBS install
    cd "$B/ffmpeg"
    # A tiny pkg-config stand-in: only Opus is looked up that way.
    cat > "$B/pkg-config" <<'PC'
#!/bin/sh
case "\$*" in
  *--version*) echo 0.29;;
  *opus*--cflags*|*--cflags*opus*) echo "-I$P/include/opus -I$P/include";;
  *opus*--libs*|*--libs*opus*) echo "-L$P/lib -lopus";;
  *--exists*opus*) exit 0;;
  *) exit 1;;
esac
PC
    chmod +x "$B/pkg-config"
    ./configure --prefix="$P" --arch=$arch --target-os=darwin --enable-cross-compile --cc=clang --pkg-config="$B/pkg-config" \
      --extra-cflags="$CCFLAGS -I$P/include" --extra-ldflags="-arch $arch -isysroot $SDK -L$P/lib" \
      --disable-autodetect --enable-videotoolbox --enable-audiotoolbox --enable-zlib --enable-securetransport --enable-libmp3lame --enable-libopus \
      --disable-x86asm --disable-doc --disable-debug --disable-ffplay --disable-devices --disable-shared --enable-static
    make -j$JOBS ffmpeg ffprobe
SH
  /bin/zsh "$B/build.sh" >>"$LOG" 2>&1 || { tail -40 "$LOG" >&2; exit 1; }
done

echo "Compilo QuickJS…"   # both architectures at once: its build runs its own compiler
mkdir "$WORK/quickjs"; tar -xf "$WORK/quickjs.tar.xz" -C "$WORK/quickjs" --strip-components 1
printf '#!/bin/sh\nexec clang -arch arm64 -arch x86_64 -isysroot %s "$@"\n' "$SDK" > "$WORK/cc"; chmod +x "$WORK/cc"
make -C "$WORK/quickjs" -j$JOBS CONFIG_DARWIN=y CONFIG_LTO= CC="$WORK/cc" HOST_CC="$WORK/cc" qjs >>"$LOG" 2>&1 || { tail -40 "$LOG" >&2; exit 1; }

NEW="$WORK/Helpers"; mkdir -p "$NEW/yt-dlp" "$NEW/Licenze"
for tool in ffmpeg ffprobe; do
  lipo -create "$WORK/arm64/ffmpeg/$tool" "$WORK/x86_64/ffmpeg/$tool" -output "$NEW/$tool"
done
cp "$WORK/quickjs/qjs" "$NEW/qjs"; strip -x "$NEW/qjs" 2>/dev/null
ditto -xk "$WORK/yt-dlp.zip" "$NEW/yt-dlp"
cp "$WORK/arm64/ffmpeg/COPYING.LGPLv2.1" "$NEW/Licenze/FFmpeg (LGPL 2.1).txt"
cp "$WORK/arm64/lame/COPYING" "$NEW/Licenze/LAME (LGPL 2).txt"
cp "$WORK/arm64/opus/COPYING" "$NEW/Licenze/Opus (BSD).txt"
cp "$WORK/quickjs/LICENSE" "$NEW/Licenze/QuickJS (MIT).txt"
echo "yt-dlp $YTDLP_VERSION, pubblico dominio (Unlicense): https://github.com/yt-dlp/yt-dlp" > "$NEW/Licenze/yt-dlp (Unlicense).txt"
echo "$STAMP" > "$NEW/VERSIONS"
rm -rf "$OUT"; mv "$NEW" "$OUT"
echo "Componenti pronti: $STAMP"
