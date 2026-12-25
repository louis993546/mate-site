#!/usr/bin/env bash
# Reproducible LGPL/commercial-safe libass subtitle stack cross-compile script
# for Android (NDK).
#
# Builds shared libraries (libfribidi.so, libass.so) for arm64-v8a,
# armeabi-v7a, x86, and x86_64 with 16 KB ELF page alignment.
#
# LICENSING NOTES:
#   - libass    (ISC)      — built as shared library libass.so
#   - HarfBuzz  (MIT)      — built as static PIC archive linked into libass.so
#   - FreeType  (FTL)      — built as static PIC archive linked into libass.so
#   - FriBidi   (LGPL-2.1) — MUST remain dynamically linked as libfribidi.so
#                            (NOT statically linked into libass.so)
#
#   Static archive symbols from FreeType and HarfBuzz are excluded from
#   libass.so's dynamic symbol table via
#   -Wl,--exclude-libs,libfreetype.a -Wl,--exclude-libs,libharfbuzz.a while
#   libass.so keeps an explicit DT_NEEDED entry for libfribidi.so.
#
# Usage:
#   scripts/native/build-libass.sh
#
# Optional environment overrides:
#   ANDROID_NDK_HOME   Path to Android NDK (defaults to NDK 30.0.16248370 or $ANDROID_NDK_ROOT)
#   WORK_DIR           Scratch dir for source download & builds
#   OUT_DIR            Output dir receiving <abi>/*.so files
#   API_LEVEL          Android API level (default: 26)
#   ABIS               Space-separated ABI list (default: "arm64-v8a armeabi-v7a x86 x86_64")
#   JOBS               Parallel ninja jobs (default: host CPU count)

set -euo pipefail

FRIBIDI_VERSION="1.0.18"
FRIBIDI_TARBALL="fribidi-${FRIBIDI_VERSION}.tar.xz"
FRIBIDI_URL="https://github.com/fribidi/fribidi/releases/download/v${FRIBIDI_VERSION}/${FRIBIDI_TARBALL}"
FRIBIDI_SHA256="1de5e8073d035388b71d0b2d452b1da1f8caeea8a7702997b401fe1b6250727f"

FREETYPE_VERSION="2.15.0"
FREETYPE_TARBALL="freetype-${FREETYPE_VERSION}.tar.xz"
FREETYPE_URL="https://download.savannah.gnu.org/releases/freetype/${FREETYPE_TARBALL}"
FREETYPE_SHA256="93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5"

HARFBUZZ_VERSION="15.2.0"
HARFBUZZ_TARBALL="harfbuzz-${HARFBUZZ_VERSION}.tar.xz"
HARFBUZZ_URL="https://github.com/harfbuzz/harfbuzz/releases/download/${HARFBUZZ_VERSION}/${HARFBUZZ_TARBALL}"
HARFBUZZ_SHA256="e2ec49090744383cdbe7df808c1cedaafba06a97be8dc4211fe546ba585f12cb"

LIBASS_VERSION="0.17.5"
LIBASS_TARBALL="libass-${LIBASS_VERSION}.tar.xz"
LIBASS_URL="https://github.com/libass/libass/releases/download/${LIBASS_VERSION}/${LIBASS_TARBALL}"
LIBASS_SHA256="2dca25c0e0c837ddf00b52011b3f82cac1e4ddd3ad018227806b0c2288864acc"

TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"

API_LEVEL="${API_LEVEL:-26}"
ABIS="${ABIS:-arm64-v8a armeabi-v7a x86 x86_64}"
WORK_DIR="${WORK_DIR:-$TMP_BASE/mate-libass-build}"
OUT_DIR="${OUT_DIR:-$TMP_BASE/mate-libass-out}"

DEFAULT_SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
DEFAULT_NDK="${DEFAULT_SDK:+$DEFAULT_SDK/ndk/30.0.16248370}"
ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-$DEFAULT_NDK}}"

if [[ ! -d "$ANDROID_NDK_HOME" ]]; then
  echo "ERROR: Android NDK not found at: $ANDROID_NDK_HOME" >&2
  exit 1
fi

for tool in meson ninja pkg-config curl tar; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "ERROR: Required host tool not found: $tool" >&2
    exit 1
  fi
done
PKG_CONFIG="$(command -v pkg-config)"

HOST_OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
case "$HOST_OS" in
  darwin) HOST_TAG="darwin-x86_64" ;;
  linux)  HOST_TAG="linux-x86_64" ;;
  *)
    echo "ERROR: Unsupported host OS: $HOST_OS" >&2
    exit 1
    ;;
esac

TOOLCHAIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/$HOST_TAG"
if [[ ! -d "$TOOLCHAIN/bin" ]]; then
  echo "ERROR: NDK LLVM toolchain not found at: $TOOLCHAIN/bin" >&2
  exit 1
fi

LLVM_AR="$TOOLCHAIN/bin/llvm-ar"
LLVM_NM="$TOOLCHAIN/bin/llvm-nm"
LLVM_RANLIB="$TOOLCHAIN/bin/llvm-ranlib"
LLVM_STRIP="$TOOLCHAIN/bin/llvm-strip"
LLVM_READELF="$TOOLCHAIN/bin/llvm-readelf"

if [[ -z "${JOBS:-}" ]]; then
  if command -v nproc >/dev/null 2>&1; then
    JOBS="$(nproc)"
  elif command -v sysctl >/dev/null 2>&1; then
    JOBS="$(sysctl -n hw.ncpu)"
  else
    JOBS=4
  fi
fi

mkdir -p "$WORK_DIR" "$OUT_DIR"

verify_sha256() {
  local file="$1"
  local expected="$2"
  local actual
  if command -v sha256sum >/dev/null 2>&1; then
    actual="$(sha256sum "$file" | awk '{print $1}')"
  elif command -v shasum >/dev/null 2>&1; then
    actual="$(shasum -a 256 "$file" | awk '{print $1}')"
  else
    echo "ERROR: Neither sha256sum nor shasum found." >&2
    exit 1
  fi
  if [[ "$actual" != "$expected" ]]; then
    echo "ERROR: SHA-256 mismatch for $file" >&2
    echo "  expected: $expected" >&2
    echo "  actual:   $actual" >&2
    exit 1
  fi
}

fetch_and_extract() {
  local name="$1"
  local tarball="$2"
  local url="$3"
  local sha256="$4"
  local src_dir="$5"

  local tarball_path="$WORK_DIR/$tarball"
  if [[ ! -f "$tarball_path" ]]; then
    echo "==> Downloading ${name} from ${url}"
    curl -fsSL -o "$tarball_path" "$url"
  else
    echo "==> Using cached tarball ${tarball_path}"
  fi
  verify_sha256 "$tarball_path" "$sha256"
  echo "    [OK] SHA-256 verified: ${sha256}"

  if [[ ! -f "$src_dir/meson.build" ]]; then
    echo "==> Extracting ${tarball_path}"
    rm -rf "$src_dir"
    tar -xf "$tarball_path" -C "$WORK_DIR"
  fi
}

verify_elf_16k_alignment() {
  local abi="$1"
  local so_file="$2"
  local alignments
  alignments="$("$LLVM_READELF" -l "$so_file" | awk '/^[[:space:]]*LOAD[[:space:]]/ {
    val = $NF
    if (val ~ /^0x[0-9a-fA-F]+$/) print val
  }')"

  # On 64-bit readelf output, LOAD lines wrap onto 2 lines (Align is at end of line 2).
  if [[ -z "$alignments" ]]; then
    alignments="$("$LLVM_READELF" -l "$so_file" | awk '
      /^[[:space:]]*LOAD[[:space:]]/ { need_next=1; next }
      need_next { print $NF; need_next=0 }
    ')"
  fi

  if [[ -z "$alignments" ]]; then
    echo "ERROR [${abi}]: could not parse LOAD segment alignment for ${so_file}" >&2
    exit 1
  fi

  local align
  for align in $alignments; do
    local align_dec=$((align))
    if (( align_dec < 16384 || align_dec % 16384 != 0 )); then
      echo "ERROR [${abi}]: ${so_file} LOAD align ${align} is NOT 16 KB aligned (need >= 0x4000)" >&2
      exit 1
    fi
  done
  echo "    [OK] $(basename "$so_file") LOAD align: $(tr '\n' ' ' <<<"$alignments")"
}

verify_dt_needed() {
  local abi="$1"
  local so_file="$2"
  local expected_lib="$3"
  local needed
  needed="$("$LLVM_READELF" -d "$so_file" | awk '/\(NEEDED\)/ { gsub(/[\[\]]/, "", $NF); print $NF }')"

  echo "    [INFO] $(basename "$so_file") DT_NEEDED: $(tr '\n' ' ' <<<"$needed")"
  if ! grep -qxF "$expected_lib" <<<"$needed"; then
    echo "ERROR [${abi}]: $(basename "$so_file") is missing DT_NEEDED: ${expected_lib}" >&2
    exit 1
  fi
  echo "    [OK] $(basename "$so_file") dynamically links ${expected_lib}"
}

verify_soname() {
  local abi="$1"
  local so_file="$2"
  local expected_soname="$3"
  local actual_soname
  actual_soname="$("$LLVM_READELF" -d "$so_file" | awk '/\(SONAME\)/ { gsub(/[\[\]]/, "", $NF); print $NF }')"
  if [[ "$actual_soname" != "$expected_soname" ]]; then
    echo "ERROR [${abi}]: $(basename "$so_file") SONAME mismatch: expected '${expected_soname}', got '${actual_soname}'" >&2
    exit 1
  fi
  echo "    [OK] $(basename "$so_file") SONAME: ${actual_soname}"
}

echo "==> libass subtitle stack (LGPL/commercial-safe)"
echo "    FriBidi:  ${FRIBIDI_VERSION} (LGPL-2.1, shared)"
echo "    FreeType: ${FREETYPE_VERSION} (FTL, static PIC)"
echo "    HarfBuzz: ${HARFBUZZ_VERSION} (MIT, static PIC)"
echo "    libass:   ${LIBASS_VERSION} (ISC, shared)"
echo "    NDK:      ${ANDROID_NDK_HOME}"
echo "    API:      ${API_LEVEL}"
echo "    ABIs:     ${ABIS}"
echo "    WORK_DIR: ${WORK_DIR}"
echo "    OUT_DIR:  ${OUT_DIR}"
echo "    JOBS:     ${JOBS}"

FRIBIDI_SRC="$WORK_DIR/fribidi-${FRIBIDI_VERSION}"
FREETYPE_SRC="$WORK_DIR/freetype-${FREETYPE_VERSION}"
HARFBUZZ_SRC="$WORK_DIR/harfbuzz-${HARFBUZZ_VERSION}"
LIBASS_SRC="$WORK_DIR/libass-${LIBASS_VERSION}"

fetch_and_extract "FriBidi ${FRIBIDI_VERSION}" "$FRIBIDI_TARBALL" "$FRIBIDI_URL" "$FRIBIDI_SHA256" "$FRIBIDI_SRC"
fetch_and_extract "FreeType ${FREETYPE_VERSION}" "$FREETYPE_TARBALL" "$FREETYPE_URL" "$FREETYPE_SHA256" "$FREETYPE_SRC"
fetch_and_extract "HarfBuzz ${HARFBUZZ_VERSION}" "$HARFBUZZ_TARBALL" "$HARFBUZZ_URL" "$HARFBUZZ_SHA256" "$HARFBUZZ_SRC"
fetch_and_extract "libass ${LIBASS_VERSION}" "$LIBASS_TARBALL" "$LIBASS_URL" "$LIBASS_SHA256" "$LIBASS_SRC"

write_cross_file() {
  local cross_file="$1"
  local cpu_family="$2"
  local cpu="$3"
  local cc="$4"
  local cxx="$5"
  local extra_cflags="$6"
  local prefix_dir="$7"

  cat > "$cross_file" <<EOF
[binaries]
c = '${cc}'
cpp = '${cxx}'
ar = '${LLVM_AR}'
strip = '${LLVM_STRIP}'
pkgconfig = '${PKG_CONFIG}'

[properties]
pkg_config_libdir = '${prefix_dir}/lib/pkgconfig'

[built-in options]
c_args = ['-O2', '-fPIC'${extra_cflags}]
cpp_args = ['-O2', '-fPIC'${extra_cflags}]
c_link_args = ['-Wl,-z,max-page-size=16384']
cpp_link_args = ['-Wl,-z,max-page-size=16384']

[host_machine]
system = 'android'
cpu_family = '${cpu_family}'
cpu = '${cpu}'
endian = 'little'
EOF
}

build_abi() {
  local abi="$1"
  local cpu_family=""
  local cpu=""
  local host_triple=""
  local cc=""
  local cxx=""
  local extra_cflags=""
  local extra_cflags_str=""

  case "$abi" in
    arm64-v8a)
      cpu_family="aarch64"
      cpu="armv8-a"
      host_triple="aarch64-linux-android"
      cc="$TOOLCHAIN/bin/aarch64-linux-android${API_LEVEL}-clang"
      cxx="$TOOLCHAIN/bin/aarch64-linux-android${API_LEVEL}-clang++"
      extra_cflags=""
      extra_cflags_str=""
      ;;
    armeabi-v7a)
      cpu_family="arm"
      cpu="armv7-a"
      host_triple="armv7a-linux-androideabi"
      cc="$TOOLCHAIN/bin/armv7a-linux-androideabi${API_LEVEL}-clang"
      cxx="$TOOLCHAIN/bin/armv7a-linux-androideabi${API_LEVEL}-clang++"
      extra_cflags=", '-march=armv7-a', '-mfloat-abi=softfp', '-mfpu=neon'"
      extra_cflags_str=" -march=armv7-a -mfloat-abi=softfp -mfpu=neon"
      ;;
    x86)
      cpu_family="x86"
      cpu="i686"
      host_triple="i686-linux-android"
      cc="$TOOLCHAIN/bin/i686-linux-android${API_LEVEL}-clang"
      cxx="$TOOLCHAIN/bin/i686-linux-android${API_LEVEL}-clang++"
      extra_cflags=""
      extra_cflags_str=""
      ;;
    x86_64)
      cpu_family="x86_64"
      cpu="x86_64"
      host_triple="x86_64-linux-android"
      cc="$TOOLCHAIN/bin/x86_64-linux-android${API_LEVEL}-clang"
      cxx="$TOOLCHAIN/bin/x86_64-linux-android${API_LEVEL}-clang++"
      extra_cflags=""
      extra_cflags_str=""
      ;;
    *)
      echo "ERROR: Unsupported ABI: $abi" >&2
      exit 1
      ;;
  esac

  local abi_build_root="$WORK_DIR/build-${abi}"
  local prefix_dir="$WORK_DIR/prefix-${abi}"
  local abi_out_dir="$OUT_DIR/${abi}"
  local cross_file="$abi_build_root/android-${abi}.cross"

  rm -rf "$abi_build_root" "$prefix_dir" "$abi_out_dir"
  mkdir -p "$abi_build_root" "$prefix_dir" "$abi_out_dir"

  write_cross_file "$cross_file" "$cpu_family" "$cpu" "$cc" "$cxx" "$extra_cflags" "$prefix_dir"

  # Ensure host pkg-config paths never leak into cross-compilation.
  export PKG_CONFIG_PATH=""
  export PKG_CONFIG_LIBDIR="$prefix_dir/lib/pkgconfig"

  # 1. FriBidi (LGPL-2.1, shared library: libfribidi.so)
  echo ""
  echo "==> [${abi}] Building FriBidi ${FRIBIDI_VERSION} (shared, LGPL-2.1)"
  # Strip soversion in a per-ABI copy so meson emits unversioned libfribidi.so
  # (Android packaging / System.loadLibrary requires unversioned DT_NEEDED).
  local fribidi_src_abi="$abi_build_root/fribidi-src"
  local fribidi_build="$abi_build_root/fribidi-build"
  cp -a "$FRIBIDI_SRC" "$fribidi_src_abi"
  python3 - "$fribidi_src_abi/lib/meson.build" <<'PY'
import sys, pathlib
p = pathlib.Path(sys.argv[1])
text = p.read_text()
text = text.replace("  version: libversion,\n", "")
text = text.replace("  soversion: soversion,\n", "")
p.write_text(text)
PY
  meson setup "$fribidi_build" "$fribidi_src_abi" \
    --cross-file "$cross_file" \
    --prefix="$prefix_dir" \
    --libdir=lib \
    --buildtype=release \
    --default-library=shared \
    -Ddocs=false \
    -Dtests=false \
    -Dbin=false \
    -Ddeprecated=false
  ninja -C "$fribidi_build" -j"$JOBS" install

  # 2. FreeType (FTL, minimal static PIC archive)
  echo ""
  echo "==> [${abi}] Building FreeType ${FREETYPE_VERSION} (static PIC, minimal)"
  local freetype_build="$abi_build_root/freetype-build"
  meson setup "$freetype_build" "$FREETYPE_SRC" \
    --cross-file "$cross_file" \
    --prefix="$prefix_dir" \
    --libdir=lib \
    --buildtype=release \
    --default-library=static \
    -Dbrotli=disabled \
    -Dbzip2=disabled \
    -Dharfbuzz=disabled \
    -Dpng=disabled \
    -Dzlib=system \
    -Dtests=disabled \
    -Derror_strings=false
  ninja -C "$freetype_build" -j"$JOBS" install

  # 3. HarfBuzz (MIT, minimal static PIC archive with FreeType enabled)
  echo ""
  echo "==> [${abi}] Building HarfBuzz ${HARFBUZZ_VERSION} (static PIC, minimal)"
  local harfbuzz_build="$abi_build_root/harfbuzz-build"
  meson setup "$harfbuzz_build" "$HARFBUZZ_SRC" \
    --cross-file "$cross_file" \
    --prefix="$prefix_dir" \
    --libdir=lib \
    --buildtype=release \
    --default-library=static \
    -Dcpp_std=c++17 \
    -Dcpp_rtti=false \
    -Dfreetype=enabled \
    -Dglib=disabled \
    -Dgobject=disabled \
    -Dcairo=disabled \
    -Dicu=disabled \
    -Dgraphite2=disabled \
    -Dtests=disabled \
    -Ddocs=disabled \
    -Dutilities=disabled \
    -Dintrospection=disabled
  ninja -C "$harfbuzz_build" -j"$JOBS" install

  # 4. libass (ISC, shared library dynamically linked to libfribidi.so)
  # Uses autotools so the script does not require Meson >= 0.64.
  echo ""
  echo "==> [${abi}] Building libass ${LIBASS_VERSION} (shared, dynamically linked to libfribidi.so)"
  local libass_build="$abi_build_root/libass-build"
  mkdir -p "$libass_build"
  (
    cd "$libass_build"
    CC="$cc" \
    CXX="$cxx" \
    AR="$LLVM_AR" \
    NM="$LLVM_NM" \
    RANLIB="$LLVM_RANLIB" \
    STRIP="$LLVM_STRIP" \
    PKG_CONFIG="$PKG_CONFIG" \
    PKG_CONFIG_PATH="" \
    PKG_CONFIG_LIBDIR="$prefix_dir/lib/pkgconfig" \
    CFLAGS="-O2 -fPIC${extra_cflags_str}" \
    LDFLAGS="-Wl,-z,max-page-size=16384 -Wl,--exclude-libs,libfreetype.a -Wl,--exclude-libs,libharfbuzz.a -Wl,-soname,libass.so" \
    "$LIBASS_SRC/configure" \
      --host="$host_triple" \
      --prefix="$prefix_dir" \
      --libdir="$prefix_dir/lib" \
      --enable-shared \
      --disable-static \
      --disable-fontconfig \
      --disable-directwrite \
      --disable-coretext \
      --disable-require-system-font-provider \
      --disable-asm \
      --disable-libunibreak
  )
  make -C "$libass_build" -j"$JOBS"
  make -C "$libass_build" install

  # Copy only the two runtime shared libraries as regular files (no symlinks).
  # Retain .symtab so AGP ndk.debugSymbolLevel = "SYMBOL_TABLE" can upload symbols;
  # AGP strips APKs during packaging.
  cp -L "$prefix_dir/lib/libfribidi.so" "$abi_out_dir/libfribidi.so"
  cp -L "$prefix_dir/lib/libass.so" "$abi_out_dir/libass.so"

  echo ""
  echo "==> [${abi}] Verifying LGPL dynamic linking & 16 KB ELF LOAD alignment"
  verify_soname "$abi" "$abi_out_dir/libfribidi.so" "libfribidi.so"
  verify_soname "$abi" "$abi_out_dir/libass.so" "libass.so"
  verify_dt_needed "$abi" "$abi_out_dir/libass.so" "libfribidi.so"
  local ass_dynsyms
  ass_dynsyms="$("$LLVM_READELF" --dyn-syms "$abi_out_dir/libass.so")"
  if ! grep -qE '[[:space:]]ass_library_init$' <<<"$ass_dynsyms"; then
    echo "ERROR [${abi}]: libass.so does not export ass_library_init" >&2
    exit 1
  fi
  echo "    [OK] libass.so exports ass_library_init"
  verify_elf_16k_alignment "$abi" "$abi_out_dir/libfribidi.so"
  verify_elf_16k_alignment "$abi" "$abi_out_dir/libass.so"

  local needed_ass
  needed_ass="$("$LLVM_READELF" -d "$abi_out_dir/libass.so" | awk '/\(NEEDED\)/ { gsub(/[\[\]]/, "", $NF); print $NF }')"
  if grep -qxF "libc++_shared.so" <<<"$needed_ass"; then
    echo "    [WARN] libass.so depends on libc++_shared.so (must be packaged in APK or switched to c++_static)"
  fi
}

for abi in $ABIS; do
  build_abi "$abi"
done

echo ""
echo "==> Build complete! Produced shared libraries:"
for abi in $ABIS; do
  echo "  ${abi}:"
  ls -lh "$OUT_DIR/${abi}"/*.so
done
