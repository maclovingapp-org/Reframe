#!/bin/zsh
# Builds an LGPL-only FFmpeg (shared libraries) for Reframe, plus the BSD-licensed
# codec libraries it links statically (dav1d, libvpx, SVT-AV1, libogg, libtheora). Everything targets arm64 / macOS 26.0 so the
# bundled dylibs load on every supported Mac, not just the build machine.
# configure can't handle spaces: run it from a path without any (such as a copy of Vendor/), then copy ffmpeg/ back.
#
# Output: Vendor/ffmpeg/{include,lib,bin}
#   lib/  -> libavformat, libavcodec, libavutil, libswresample, libswscale (bundled in the app)
#   bin/  -> ffmpeg / ffprobe (development + test-media generation only, never bundled)
set -euo pipefail

FFMPEG_VERSION=8.1.4
DAV1D_VERSION=1.5.4
VPX_VERSION=1.17.0
SVTAV1_VERSION=4.2.0
OGG_VERSION=1.3.6
THEORA_VERSION=1.2.0
MIN_MACOS=26.0

ROOT="${0:A:h}"
SRC="$ROOT/src"
DEPS="$ROOT/deps"          # static third-party libraries
OUT="$ROOT/ffmpeg"         # final FFmpeg install
JOBS=${JOBS:-$(sysctl -n hw.ncpu)}
# Autotools-style configure scripts break on TMPDIR paths containing spaces.
export TMPDIR="$ROOT/.tmp"; mkdir -p "$TMPDIR"

export MACOSX_DEPLOYMENT_TARGET=$MIN_MACOS
export CFLAGS="-arch arm64 -mmacosx-version-min=$MIN_MACOS -O2"
export CXXFLAGS="$CFLAGS"
export LDFLAGS="-arch arm64 -mmacosx-version-min=$MIN_MACOS"
export PKG_CONFIG_PATH="$DEPS/lib/pkgconfig"
export PKG_CONFIG_LIBDIR="$DEPS/lib/pkgconfig"

mkdir -p "$SRC" "$DEPS"

fetch() { # url dir
  local url=$1 dir=$2
  if [[ ! -d "$SRC/$dir" ]]; then
    local archive="$SRC/${url:t}"
    [[ -f "$archive" ]] || curl -fL --retry 3 -o "$archive" "$url"
    mkdir -p "$SRC/$dir"
    tar -xf "$archive" -C "$SRC/$dir" --strip-components 1
  fi
}

# --- dav1d (BSD-2-Clause): fast AV1 software decoder -------------------------
if [[ ! -f "$DEPS/lib/libdav1d.a" ]]; then
  fetch "https://code.videolan.org/videolan/dav1d/-/archive/$DAV1D_VERSION/dav1d-$DAV1D_VERSION.tar.gz" dav1d
  rm -rf "$SRC/dav1d/build"
  meson setup "$SRC/dav1d/build" "$SRC/dav1d" --prefix="$DEPS" --libdir=lib \
    --buildtype=release --default-library=static -Denable_tools=false -Denable_tests=false
  ninja -C "$SRC/dav1d/build" install
fi

# --- libvpx (BSD-3-Clause): VP8/VP9 encoder -----------------------------------
if [[ ! -f "$DEPS/lib/libvpx.a" ]]; then
  fetch "https://github.com/webmproject/libvpx/archive/refs/tags/v$VPX_VERSION.tar.gz" libvpx
  pushd "$SRC/libvpx"
  ./configure --prefix="$DEPS" --target=arm64-darwin25-gcc --enable-static --disable-shared \
    --disable-examples --disable-tools --disable-docs --disable-unit-tests \
    --enable-vp9-highbitdepth --enable-pic --extra-cflags="$CFLAGS"
  make -j$JOBS && make install
  popd
fi

# --- SVT-AV1 (BSD-3-Clause-Clear + AOM patent license): AV1 encoder -----------
if [[ ! -f "$DEPS/lib/libSvtAv1Enc.a" ]]; then
  fetch "https://gitlab.com/AOMediaCodec/SVT-AV1/-/archive/v$SVTAV1_VERSION/SVT-AV1-v$SVTAV1_VERSION.tar.gz" svtav1
  cmake -S "$SRC/svtav1" -B "$SRC/svtav1/build-rf" -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$DEPS" -DCMAKE_INSTALL_LIBDIR=lib -DBUILD_SHARED_LIBS=OFF \
    -DBUILD_APPS=OFF -DBUILD_DEC=OFF -DBUILD_TESTING=OFF \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=$MIN_MACOS
  cmake --build "$SRC/svtav1/build-rf" --target install
fi

# --- libogg + libtheora (BSD-3-Clause): Theora encoder ------------------------
# FFmpeg decodes Theora natively; libtheora adds the encoder (used to author Theora
# test media and available to libavcodec).
if [[ ! -f "$DEPS/lib/libogg.a" ]]; then
  fetch "https://downloads.xiph.org/releases/ogg/libogg-$OGG_VERSION.tar.xz" libogg
  pushd "$SRC/libogg"
  ./configure --prefix="$DEPS" --host=aarch64-apple-darwin --enable-static --disable-shared
  make -j$JOBS && make install
  popd
fi
if [[ ! -f "$DEPS/lib/libtheoraenc.a" ]]; then
  fetch "https://downloads.xiph.org/releases/theora/libtheora-$THEORA_VERSION.tar.xz" libtheora
  pushd "$SRC/libtheora"
  ./configure --prefix="$DEPS" --host=aarch64-apple-darwin --enable-static --disable-shared \
    --with-ogg="$DEPS" --disable-examples --disable-spec --disable-doc --disable-oggtest --disable-vorbistest \
    --disable-sdltest
  make -j$JOBS && make install
  popd
fi

# --- FFmpeg (LGPL-2.1-or-later; GPL and nonfree components disabled) ----------
# One folder per version, or a version bump would rebuild the old source.
fetch "https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz" "ffmpeg-$FFMPEG_VERSION"
pushd "$SRC/ffmpeg-$FFMPEG_VERSION"
[[ -f ffbuild/config.mak ]] && make distclean >/dev/null 2>&1 || true
./configure \
  --prefix="$OUT" \
  --arch=arm64 --target-os=darwin --cc=clang \
  --extra-cflags="$CFLAGS -I$DEPS/include" \
  --extra-ldflags="$LDFLAGS -L$DEPS/lib" \
  --pkg-config-flags="--static" \
  --install-name-dir='@rpath' \
  --enable-shared --disable-static \
  --disable-gpl --disable-nonfree --disable-version3 \
  --disable-doc --disable-debug --disable-avdevice \
  --disable-network --disable-sdl2 --disable-xlib --disable-libxcb \
  --disable-lzma --disable-securetransport \
  --enable-videotoolbox --enable-audiotoolbox \
  --enable-libdav1d --enable-libvpx --enable-libsvtav1 --enable-libtheora
make -j$JOBS
make install
popd
for tool in ffmpeg ffprobe; do
  install_name_tool -add_rpath @executable_path/../lib "$OUT/bin/$tool" 2>/dev/null || true
  codesign --force --sign - "$OUT/bin/$tool"
done

# Record the exact configuration for licence compliance (LGPL source/relinking notice).
"$OUT/bin/ffmpeg" -hide_banner -buildconf > "$ROOT/FFMPEG_BUILD_CONFIG.txt"
"$OUT/bin/ffmpeg" -hide_banner -L | head -5 >> "$ROOT/FFMPEG_BUILD_CONFIG.txt"
echo "FFmpeg $FFMPEG_VERSION installed into $OUT"
