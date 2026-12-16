#!/bin/bash
# tools/build_deps.sh - eigene Builds der Laufzeit-Bibliotheken (SDL3, sdl2-compat, freetype,
# SDL2_ttf, ffmpeg) fuer den Installer / andere Macs.
#
#   tools/build_deps.sh            # alles bauen (idempotent: fertige Schritte werden uebersprungen)
#   tools/build_deps.sh clean      # build/deps/{build,prefix,stamp} loeschen (src bleibt)
#
# Quellen: nur offizielle Server, fest gepinnt, sha256-geprueft -> build/deps/src
# Ergebnis: build/deps/prefix  (dylibs, arm64, minos 14.0; einzige .a: libSDL2main/libSDL2_test,
#   Link-Hilfen aus sdl2.pc, werden nicht ausgeliefert)
#   Nutzung: make DEPS=build/deps/prefix ...    /    DEPS=build/deps/prefix tools/bundle_libs.sh App.app
#
# ffmpeg: strikt LGPL (--disable-gpl --disable-nonfree, keine externen Bibliotheken), alle
# nativen Decoder/Demuxer/Parser, Encoder nur aac/png/mjpeg, VideoToolbox/AudioToolbox an,
# dazu die CLI (prefix/bin/ffmpeg) fuer die Asset-Konvertierung.
# Benoetigt aus Homebrew/System: cmake, ninja (oder make), pkg-config, Xcode-CLT (cmake/ninja auch per DEPS_TOOLS=<ordner>). Kein nasm
# (arm64). Installiert nichts, ruft kein brew/sudo auf.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$(pwd)
D=$ROOT/build/deps
SRC=$D/src; BLD=$D/build; PREFIX=$D/prefix; STAMP=$D/stamp

# ---- Pins ------------------------------------------------------------------
SDL3_VER=3.4.20
SDL3_URL=https://github.com/libsdl-org/SDL/releases/download/release-$SDL3_VER/SDL3-$SDL3_VER.tar.gz
SDL3_SHA=f3bb06f55bed9557227a700af2ea62e49497ebdf58037732a731a5fb3ef8581f

COMPAT_VER=2.32.74
COMPAT_URL=https://github.com/libsdl-org/sdl2-compat/releases/download/release-$COMPAT_VER/sdl2-compat-$COMPAT_VER.tar.gz
COMPAT_SHA=ec68abde77e2e459c8abc4f9587b8976b5d2a657b2bfda2fb3a079b0f8924588

TTF_VER=2.24.0
TTF_URL=https://github.com/libsdl-org/SDL_ttf/releases/download/release-$TTF_VER/SDL2_ttf-$TTF_VER.tar.gz
TTF_SHA=0b2bf1e7b6568adbdbc9bb924643f79d9dedafe061fa1ed687d1d9ac4e453bfd

FT_VER=2.14.3
FT_URL=https://download.savannah.gnu.org/releases/freetype/freetype-$FT_VER.tar.xz
FT_SHA=36bc4f1cc413335368ee656c42afca65c5a3987e8768cc28cf11ba775e785a5f

FF_VER=8.1.2
FF_URL=https://ffmpeg.org/releases/ffmpeg-$FF_VER.tar.xz
FF_SHA=464beb5e7bf0c311e68b45ae2f04e9cc2af88851abb4082231742a74d97b524c
# Fallback, falls ffmpeg.org nicht erreichbar ist: offizielles FFmpeg-Repo auf GitHub, Tag n$FF_VER
FF_ALT_URL=https://github.com/FFmpeg/FFmpeg/archive/refs/tags/n$FF_VER.tar.gz
FF_ALT_SHA=9fd092511605bbebafe095ea6d38d9e40f34d12f7386e1258372df8be0576eb7

# ---- Umgebung --------------------------------------------------------------
export MACOSX_DEPLOYMENT_TARGET=14.0
ARCH=arm64
JOBS=$(sysctl -n hw.ncpu)
# Homebrew darf nicht mitziehen: eigene pkg-config-Suchpfade, kein CPATH/LIBRARY_PATH
unset CPATH LIBRARY_PATH CFLAGS CXXFLAGS LDFLAGS CPPFLAGS PKG_CONFIG_PATH
export PKG_CONFIG_LIBDIR=$PREFIX/lib/pkgconfig
# DEPS_TOOLS=<ordner>: cmake/ninja von woanders (z. B. pip-venv, CI-Runner), steht vor Homebrew
export PATH=$PREFIX/bin${DEPS_TOOLS:+:$DEPS_TOOLS}:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin
SDKROOT=$(xcrun --show-sdk-path); export SDKROOT

if [ "${1:-}" = clean ]; then rm -rf "$BLD" "$PREFIX" "$STAMP"; echo "build/deps/{build,prefix,stamp} geloescht"; exit 0; fi

for t in cmake pkg-config curl shasum xcrun; do command -v $t >/dev/null || { echo "fehlt: $t" >&2; exit 1; }; done
GEN=(); command -v ninja >/dev/null && GEN=(-G Ninja)
mkdir -p "$SRC" "$BLD" "$PREFIX" "$STAMP"

# ---- Download + sha256 -----------------------------------------------------
sha_of() { shasum -a 256 "$1" | awk '{print $1}'; }
fetch() {   # url sha [dateiname]  (Rueckgabe 1 = Download fehlgeschlagen; falscher Hash = Abbruch)
    local f=$SRC/${3:-$(basename "$1")}
    if [ -f "$f" ] && [ "$(sha_of "$f")" = "$2" ]; then return 0; fi
    rm -f "$f"
    echo "== Download $1"
    curl -fsSL --retry 5 --retry-delay 5 --connect-timeout 30 -o "$f.part" "$1" || { rm -f "$f.part"; return 1; }
    local got; got=$(sha_of "$f.part")
    if [ "$got" != "$2" ]; then echo "sha256-FEHLER $(basename "$f"): $got != $2" >&2; rm -f "$f.part"; exit 1; fi
    mv "$f.part" "$f"
}
unpack() {  # url name [dateiname] -> $BLD/<name>/src (frisch entpackt, wenn noch nicht vorhanden)
    local f=$SRC/${3:-$(basename "$1")} dir=$BLD/$2
    if [ ! -d "$dir/src" ]; then
        rm -rf "$dir"; mkdir -p "$dir/src"
        tar -xf "$f" -C "$dir/src" --strip-components=1
    fi
}
step() { [ -f "$STAMP/$1" ] && { echo "== $1: fertig (uebersprungen)"; return 1; }; echo "== $1"; return 0; }
done_step() { touch "$STAMP/$1"; }


# Stempel enthaelt Version + Hash der Optionen, damit eine geaenderte Konfiguration neu baut
cm() {   # name srcdir extra-cmake-args...
    local name=$1 src=$2; shift 2
    cmake -S "$src" -B "$BLD/$name/b" "${GEN[@]}" \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" \
        -DCMAKE_OSX_ARCHITECTURES=$ARCH -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
        -DCMAKE_PREFIX_PATH="$PREFIX" -DCMAKE_FIND_ROOT_PATH="$PREFIX" \
        -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local" \
        -DCMAKE_INSTALL_NAME_DIR="$PREFIX/lib" -DCMAKE_BUILD_WITH_INSTALL_NAME_DIR=ON \
        -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=ON \
        "$@"
    cmake --build "$BLD/$name/b" -j"$JOBS"
    cmake --install "$BLD/$name/b"
}

# ---- SDL3 ------------------------------------------------------------------
S=sdl3-$SDL3_VER-1
if step $S; then
    fetch "$SDL3_URL" "$SDL3_SHA" || exit 1
    unpack "$SDL3_URL" sdl3
    cm sdl3 "$BLD/sdl3/src" -DSDL_SHARED=ON -DSDL_STATIC=OFF -DSDL_TESTS=OFF -DSDL_EXAMPLES=OFF \
        -DSDL_INSTALL_TESTS=OFF -DSDL_TEST_LIBRARY=OFF
    done_step $S
fi

# ---- sdl2-compat (liefert libSDL2 + sdl2.pc, laedt SDL3 per dlopen @loader_path/libSDL3.dylib) ----
S=sdl2compat-$COMPAT_VER-1
if step $S; then
    fetch "$COMPAT_URL" "$COMPAT_SHA" || exit 1
    unpack "$COMPAT_URL" sdl2compat
    cm sdl2compat "$BLD/sdl2compat/src" -DSDL2COMPAT_TESTS=OFF -DSDL2COMPAT_STATIC=OFF
    done_step $S
fi

# ---- freetype (ohne zlib/bzip2/png/brotli/harfbuzz) -------------------------
S=freetype-$FT_VER-1
if step $S; then
    fetch "$FT_URL" "$FT_SHA" || exit 1
    unpack "$FT_URL" freetype
    cm freetype "$BLD/freetype/src" -DFT_DISABLE_ZLIB=ON -DFT_DISABLE_BZIP2=ON -DFT_DISABLE_PNG=ON \
        -DFT_DISABLE_BROTLI=ON -DFT_DISABLE_HARFBUZZ=ON
    done_step $S
fi

# ---- SDL2_ttf (freetype aus dem Prefix, kein harfbuzz) ----------------------
S=sdl2ttf-$TTF_VER-1
if step $S; then
    fetch "$TTF_URL" "$TTF_SHA" || exit 1
    unpack "$TTF_URL" sdl2ttf
    cm sdl2ttf "$BLD/sdl2ttf/src" -DSDL2TTF_VENDORED=OFF -DSDL2TTF_HARFBUZZ=OFF -DSDL2TTF_SAMPLES=OFF \
        -DSDL2TTF_INSTALL=ON -DSDL2_DIR="$PREFIX/lib/cmake/SDL2"
    done_step $S
fi

# ---- ffmpeg (LGPL, keine externen Bibliotheken) -----------------------------
FF_OPTS=(
    --prefix="$PREFIX" --arch=$ARCH --target-os=darwin --cc=clang
    --enable-shared --disable-static
    --disable-gpl --disable-nonfree --disable-version3
    --disable-autodetect
    --disable-doc --disable-network --disable-devices --disable-debug
    --disable-ffplay --disable-ffprobe --enable-ffmpeg
    --disable-encoders --enable-encoder=aac,png,mjpeg
    --enable-videotoolbox --enable-audiotoolbox
    --enable-zlib --enable-bzlib --enable-iconv --extra-libs=-liconv
    --extra-cflags="-mmacosx-version-min=14.0 -arch $ARCH"
    --extra-ldflags="-mmacosx-version-min=14.0 -arch $ARCH"
)
S=ffmpeg-$FF_VER-$(printf '%s' "${FF_OPTS[*]}" | shasum | cut -c1-8)
if step $S; then
    FF_FILE=$(basename "$FF_URL")
    if ! fetch "$FF_URL" "$FF_SHA"; then
        echo "!! ffmpeg.org nicht erreichbar - Fallback: $FF_ALT_URL" >&2
        FF_FILE=ffmpeg-n$FF_VER-github.tar.gz
        fetch "$FF_ALT_URL" "$FF_ALT_SHA" "$FF_FILE" || { echo "ffmpeg-Quelle nicht ladbar" >&2; exit 1; }
    fi
    unpack "$FF_URL" ffmpeg "$FF_FILE"
    rm -rf "$BLD/ffmpeg/b"; mkdir -p "$BLD/ffmpeg/b"
    ( cd "$BLD/ffmpeg/b" && "$BLD/ffmpeg/src/configure" "${FF_OPTS[@]}" )
    make -C "$BLD/ffmpeg/b" -j"$JOBS"
    make -C "$BLD/ffmpeg/b" install
    done_step $S
fi

# ---- Pruefung ---------------------------------------------------------------
echo; echo "== Pruefung (otool)"
bad=0
shopt -s nullglob
for f in "$PREFIX"/lib/*.dylib "$PREFIX"/bin/ffmpeg; do
    [ -L "$f" ] && continue
    mo=$(otool -l "$f" | awk '/LC_BUILD_VERSION/{b=1} b&&/minos/{print $2; exit}')
    ar=$(lipo -archs "$f")
    ext=$(otool -L "$f" | tail -n +2 | awk '{print $1}' | grep -E '^/(opt|usr/local)/' || true)
    st=ok; [ "$mo" = 14.0 ] && [ "$ar" = arm64 ] && [ -z "$ext" ] || { st=FEHLER; bad=1; }
    printf '%-8s %-32s minos=%s arch=%s %s\n' "$st" "$(basename "$f")" "$mo" "$ar" "$ext"
done
# keine Homebrew-Pfade irgendwo in den Mach-O-Dateien (Load-Commands)
if for f in "$PREFIX"/lib/*.dylib "$PREFIX"/bin/ffmpeg; do [ -L "$f" ] || otool -l "$f" | grep -E '/opt/homebrew' ; done | grep -q .; then
    echo "FEHLER: Verweise auf /opt/homebrew gefunden"; bad=1
else echo "ok: keine Verweise auf /opt/homebrew"; fi
# ffmpeg: Lizenz
"$PREFIX/bin/ffmpeg" -hide_banner -version | grep -E '^ffmpeg version|configuration' | cut -c1-200
"$PREFIX/bin/ffmpeg" -hide_banner -L | head -3
du -sh "$PREFIX/lib" | awk '{print "prefix/lib: " $1}'
exit $bad
