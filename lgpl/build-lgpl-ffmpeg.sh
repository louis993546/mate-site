#!/usr/bin/env bash
# Reproducible LGPL-2.1 FFmpeg cross-compile script for Android (NDK).
#
# Builds decoder-only shared libraries (libavutil, libavcodec, libswresample)
# for arm64-v8a, armeabi-v7a, x86, and x86_64 with 16 KB ELF page alignment.
#
# LICENSING & PATENT NOTES:
#   - Configured strictly as LGPL-2.1 (--disable-gpl --disable-nonfree
#     --disable-version3 --enable-shared --disable-static).
#   - EXCLUDED decoders (patent risk without Dolby/DTS licenses, or redundant
#     with platform decoders on API 26+):
#       eac3, truehd, mlp, ac4, aac
#   - STRIPPED extensions inside `dca` (Core DTS):
#       DTS-HD MA lossless (XLL / dca_xll.o) and DTS Express (LBR / dca_lbr.o)
#       are patched out before building so only Core DTS (`dca_core.o`) is
#       compiled into libavcodec.so. In addition, ffmpeg_jni.cc sets
#       core_only=1 at runtime so DTS-HD HRA (XBR/XXCH/X96) is disabled too.
#       DTS-HD streams with a Core substream fall back to Core DTS 5.1;
#       coreless XLL/LBR streams return AVERROR_PATCHWELCOME.
#       Still confirm final patent/licensing posture with IP counsel before
#       commercial Play Store launch.
#
# Usage:
#   scripts/native/build-lgpl-ffmpeg.sh
#
# Optional environment overrides:
#   ANDROID_NDK_HOME   Path to Android NDK (defaults to NDK 30.0.16248370 or $ANDROID_NDK_ROOT)
#   WORK_DIR           Scratch dir for source download & builds
#   OUT_DIR            Output dir receiving <abi>/*.so files
#   API_LEVEL          Android API level (default: 26)
#   ABIS               Space-separated ABI list (default: "arm64-v8a armeabi-v7a x86 x86_64")
#   JOBS               Parallel make jobs (default: host CPU count)

set -euo pipefail

FFMPEG_VERSION="7.1.6"
FFMPEG_TARBALL="ffmpeg-${FFMPEG_VERSION}.tar.xz"
FFMPEG_URL="https://ffmpeg.org/releases/${FFMPEG_TARBALL}"
FFMPEG_SHA256="d1406dea139dba8b99409d78222272fe25fe30cc5dad7e11c70874f45e4ed17f"

TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"

API_LEVEL="${API_LEVEL:-26}"
ABIS="${ABIS:-arm64-v8a armeabi-v7a x86 x86_64}"
WORK_DIR="${WORK_DIR:-$TMP_BASE/mate-lgpl-ffmpeg-build}"
OUT_DIR="${OUT_DIR:-$TMP_BASE/mate-lgpl-ffmpeg-out}"

DEFAULT_SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
DEFAULT_NDK="${DEFAULT_SDK:+$DEFAULT_SDK/ndk/30.0.16248370}"
ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-$DEFAULT_NDK}}"

if [[ ! -d "$ANDROID_NDK_HOME" ]]; then
  echo "ERROR: Android NDK not found at: $ANDROID_NDK_HOME" >&2
  exit 1
fi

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

# Approved royalty-free / expired-patent audio decoders ONLY.
# Explicitly EXCLUDED: eac3, truehd, mlp, ac4, aac.
# `dca` is patched below to strip XLL (DTS-HD MA lossless) and LBR (DTS Express)
# so only Core DTS is compiled into libavcodec.so.
ENABLED_DECODERS=(
  ac3
  dca
  flac
  opus
  vorbis
  alac
  mp3
  pcm_s16le
  pcm_s24le
  pcm_s32le
  pcm_f32le
  pcm_u8
  pcm_alaw
  pcm_mulaw
  adpcm_ima_wav
  adpcm_ms
)

DECODER_FLAGS=()
for dec in "${ENABLED_DECODERS[@]}"; do
  DECODER_FLAGS+=("--enable-decoder=${dec}")
done

mkdir -p "$WORK_DIR" "$OUT_DIR"

TARBALL_PATH="$WORK_DIR/$FFMPEG_TARBALL"
SRC_DIR="$WORK_DIR/ffmpeg-${FFMPEG_VERSION}"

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

echo "==> FFmpeg ${FFMPEG_VERSION} (LGPL-2.1 audio decoder-only)"
echo "    NDK:      ${ANDROID_NDK_HOME}"
echo "    API:      ${API_LEVEL}"
echo "    ABIs:     ${ABIS}"
echo "    WORK_DIR: ${WORK_DIR}"
echo "    OUT_DIR:  ${OUT_DIR}"
echo "    JOBS:     ${JOBS}"

if [[ ! -f "$TARBALL_PATH" ]]; then
  echo "==> Downloading ${FFMPEG_URL}"
  curl -fsSL -o "$TARBALL_PATH" "$FFMPEG_URL"
else
  echo "==> Using cached tarball ${TARBALL_PATH}"
fi
verify_sha256 "$TARBALL_PATH" "$FFMPEG_SHA256"
echo "==> SHA-256 verified: ${FFMPEG_SHA256}"

if [[ ! -d "$SRC_DIR" ]]; then
  echo "==> Extracting ${TARBALL_PATH}"
  tar -xf "$TARBALL_PATH" -C "$WORK_DIR"
fi

patch_disable_dca_extensions() {
  local dcadec="$SRC_DIR/libavcodec/dcadec.c"
  local makefile="$SRC_DIR/libavcodec/Makefile"

  if grep -q "MATE_DCA_XLL_DISABLED" "$dcadec" \
    && grep -q "MATE_DCA_LBR_DISABLED" "$dcadec" \
    && ! grep -qE "dca_(xll|lbr)\.o" "$makefile"; then
    echo "==> DTS-HD XLL and DTS Express LBR strip patch already applied (idempotent skip)"
    return 0
  fi

  echo "==> Applying minimal patch to strip DTS-HD MA lossless (dca_xll) and DTS Express (dca_lbr)"
  python3 - "$makefile" "$dcadec" <<'PY'
import sys

makefile_path, dcadec_path = sys.argv[1], sys.argv[2]

with open(makefile_path, "r", encoding="utf-8") as f:
    makefile = f.read()

target_mk = "                                          dca_core.o dca_exss.o \\\n"
old_mks = [
    "                                          dca_core.o dca_exss.o dca_xll.o dca_lbr.o \\\n",
    "                                          dca_core.o dca_exss.o dca_lbr.o \\\n",
]
if target_mk not in makefile:
    replaced = False
    for old_mk in old_mks:
        if old_mk in makefile:
            makefile = makefile.replace(old_mk, target_mk, 1)
            replaced = True
            break
    if not replaced:
        raise SystemExit(f"ERROR: unexpected libavcodec/Makefile layout around dca_xll.o/dca_lbr.o in {makefile_path}")
    with open(makefile_path, "w", encoding="utf-8") as f:
        f.write(makefile)

with open(dcadec_path, "r", encoding="utf-8") as f:
    dcadec = f.read()

changed = False

if "MATE_DCA_XLL_DISABLED" not in dcadec:
    old_parse = """        // Parse XLL component in EXSS
        if (asset && (asset->extension_mask & DCA_EXSS_XLL)) {
            if ((ret = ff_dca_xll_parse(&s->xll, input, asset)) < 0) {
                // Conceal XLL synchronization error
                if (ret == AVERROR(EAGAIN)) {
                    if ((prev_packet & DCA_PACKET_XLL) && (s->packet & DCA_PACKET_CORE))
                        s->packet |= DCA_PACKET_XLL | DCA_PACKET_RECOVERY;
                } else if (ret == AVERROR(ENOMEM) || (avctx->err_recognition & AV_EF_EXPLODE))
                    return ret;
            } else {
                s->packet |= DCA_PACKET_XLL;
            }
        }"""

    new_parse = """        // MATE_DCA_XLL_DISABLED: DTS-HD MA lossless (XLL) decoding is stripped.
        // Skip XLL cleanly so DTS-HD streams fall back to Core DTS; return
        // AVERROR_PATCHWELCOME if no Core substream is present.
        if (asset && (asset->extension_mask & DCA_EXSS_XLL)) {
            if (!(s->packet & DCA_PACKET_CORE)) {
                av_log(avctx, AV_LOG_WARNING,
                       "DTS-HD XLL lossless decoding is disabled in this build\\n");
                return AVERROR_PATCHWELCOME;
            }
        }"""

    if old_parse not in dcadec:
        raise SystemExit(f"ERROR: could not locate ff_dca_xll_parse block in {dcadec_path}")
    dcadec = dcadec.replace(old_parse, new_parse, 1)

    old_filter = """    } else if (s->packet & DCA_PACKET_XLL) {
        if (s->packet & DCA_PACKET_CORE) {
            int x96_synth = -1;

            // Enable X96 synthesis if needed
            if (s->xll.chset[0].freq == 96000 && s->core.sample_rate == 48000)
                x96_synth = 1;

            if ((ret = ff_dca_core_filter_fixed(&s->core, x96_synth)) < 0)
                return ret;

            // Force lossy downmixed output on the first core frame filtered.
            // This prevents audible clicks when seeking and is consistent with
            // what reference decoder does when there are multiple channel sets.
            if (!(prev_packet & DCA_PACKET_RESIDUAL) && s->xll.nreschsets > 0
                && s->xll.nchsets > 1) {
                av_log(avctx, AV_LOG_VERBOSE, "Forcing XLL recovery mode\\n");
                s->packet |= DCA_PACKET_RECOVERY;
            }

            // Set 'residual ok' flag for the next frame
            s->packet |= DCA_PACKET_RESIDUAL;
        }

        if ((ret = ff_dca_xll_filter_frame(&s->xll, frame)) < 0) {
            // Fall back to core unless hard error
            if (!(s->packet & DCA_PACKET_CORE))
                return ret;
            if (ret != AVERROR_INVALIDDATA || (avctx->err_recognition & AV_EF_EXPLODE))
                return ret;
            if ((ret = ff_dca_core_filter_frame(&s->core, frame)) < 0)
                return ret;
        }
    } else if (s->packet & DCA_PACKET_CORE) {"""

    new_filter = """    } else if (s->packet & DCA_PACKET_CORE) {"""

    if old_filter not in dcadec:
        raise SystemExit(f"ERROR: could not locate ff_dca_xll_filter_frame block in {dcadec_path}")
    dcadec = dcadec.replace(old_filter, new_filter, 1)

    old_flush = "    ff_dca_xll_flush(&s->xll);\n"
    if old_flush not in dcadec:
        raise SystemExit(f"ERROR: could not locate ff_dca_xll_flush call in {dcadec_path}")
    dcadec = dcadec.replace(old_flush, "", 1)

    old_close = "    ff_dca_xll_close(&s->xll);\n"
    if old_close not in dcadec:
        raise SystemExit(f"ERROR: could not locate ff_dca_xll_close call in {dcadec_path}")
    dcadec = dcadec.replace(old_close, "", 1)
    changed = True

if "MATE_DCA_LBR_DISABLED" not in dcadec:
    # Tighten the XLL core-only guard if it still referenced DCA_EXSS_LBR.
    old_xll_guard = "            if (!(s->packet & DCA_PACKET_CORE) && !(asset->extension_mask & DCA_EXSS_LBR)) {"
    new_xll_guard = "            if (!(s->packet & DCA_PACKET_CORE)) {"
    if old_xll_guard in dcadec:
        dcadec = dcadec.replace(old_xll_guard, new_xll_guard, 1)

    old_lbr_parse = """        // Parse LBR component in EXSS
        if (asset && (asset->extension_mask & DCA_EXSS_LBR)) {
            if ((ret = ff_dca_lbr_parse(&s->lbr, input, asset)) < 0) {
                if (ret == AVERROR(ENOMEM) || (avctx->err_recognition & AV_EF_EXPLODE))
                    return ret;
            } else {
                s->packet |= DCA_PACKET_LBR;
            }
        }"""

    new_lbr_parse = """        // MATE_DCA_LBR_DISABLED: DTS Express (LBR) decoding is stripped.
        if (asset && (asset->extension_mask & DCA_EXSS_LBR)) {
            if (!(s->packet & DCA_PACKET_CORE)) {
                av_log(avctx, AV_LOG_WARNING,
                       "DTS Express LBR decoding is disabled in this build\\n");
                return AVERROR_PATCHWELCOME;
            }
        }"""

    if old_lbr_parse not in dcadec:
        raise SystemExit(f"ERROR: could not locate ff_dca_lbr_parse block in {dcadec_path}")
    dcadec = dcadec.replace(old_lbr_parse, new_lbr_parse, 1)

    old_lbr_filter = """    if (s->packet & DCA_PACKET_LBR) {
        if ((ret = ff_dca_lbr_filter_frame(&s->lbr, frame)) < 0)
            return ret;
    } else if (s->packet & DCA_PACKET_CORE) {"""

    new_lbr_filter = """    if (s->packet & DCA_PACKET_CORE) {"""

    if old_lbr_filter not in dcadec:
        raise SystemExit(f"ERROR: could not locate ff_dca_lbr_filter_frame block in {dcadec_path}")
    dcadec = dcadec.replace(old_lbr_filter, new_lbr_filter, 1)

    for snippet in [
        "    ff_dca_lbr_flush(&s->lbr);\n",
        "    ff_dca_lbr_close(&s->lbr);\n",
        "    ff_dca_lbr_init_tables();\n",
        "    if (ff_dca_lbr_init(&s->lbr) < 0)\n        return AVERROR(ENOMEM);\n\n",
    ]:
        if snippet not in dcadec:
            raise SystemExit(f"ERROR: could not locate expected LBR snippet {snippet!r} in {dcadec_path}")
        dcadec = dcadec.replace(snippet, "", 1)
    changed = True

if changed:
    with open(dcadec_path, "w", encoding="utf-8") as f:
        f.write(dcadec)
PY
}

patch_disable_dca_extensions

assert_config_value() {
  local abi="$1"
  local key="$2"
  local expected="$3"
  local build_dir="$4"
  local line=""

  if [[ -f "$build_dir/config_components.h" ]]; then
    line="$(grep -E "^#define ${key} [0-9]+$" "$build_dir/config_components.h" || true)"
  fi
  if [[ -z "$line" && -f "$build_dir/config.h" ]]; then
    line="$(grep -E "^#define ${key} [0-9]+$" "$build_dir/config.h" || true)"
  fi

  if [[ -z "$line" ]]; then
    echo "ERROR [${abi}]: config key ${key} not found in config.h or config_components.h" >&2
    exit 1
  fi

  local actual
  actual="$(awk '{print $3}' <<<"$line")"
  if [[ "$actual" != "$expected" ]]; then
    echo "ERROR [${abi}]: expected ${key}=${expected}, got ${actual}" >&2
    exit 1
  fi
  echo "    [OK] ${key}=${actual}"
}

assert_config_absent_or_zero() {
  local abi="$1"
  local key="$2"
  local build_dir="$3"
  local line=""

  if [[ -f "$build_dir/config_components.h" ]]; then
    line="$(grep -E "^#define ${key} [0-9]+$" "$build_dir/config_components.h" || true)"
  fi
  if [[ -z "$line" && -f "$build_dir/config.h" ]]; then
    line="$(grep -E "^#define ${key} [0-9]+$" "$build_dir/config.h" || true)"
  fi

  if [[ -z "$line" ]]; then
    echo "    [OK] ${key}=absent (not present in FFmpeg ${FFMPEG_VERSION})"
    return 0
  fi

  local actual
  actual="$(awk '{print $3}' <<<"$line")"
  if [[ "$actual" != "0" ]]; then
    echo "ERROR [${abi}]: expected ${key}=0 or absent, got ${actual}" >&2
    exit 1
  fi
  echo "    [OK] ${key}=0"
}

verify_dca_extensions_stripped() {
  local abi="$1"
  local build_dir="$2"
  local dca_xll_obj="$build_dir/libavcodec/dca_xll.o"
  local dca_lbr_obj="$build_dir/libavcodec/dca_lbr.o"
  local dcadec_obj="$build_dir/libavcodec/dcadec.o"
  local unstripped_so="$build_dir/libavcodec/libavcodec.so"

  if [[ -e "$dca_xll_obj" ]]; then
    echo "ERROR [${abi}]: ${dca_xll_obj} was unexpectedly compiled" >&2
    exit 1
  fi
  echo "    [OK] dca_xll.o absent"

  if [[ -e "$dca_lbr_obj" ]]; then
    echo "ERROR [${abi}]: ${dca_lbr_obj} was unexpectedly compiled" >&2
    exit 1
  fi
  echo "    [OK] dca_lbr.o absent"

  local nm_dcadec
  nm_dcadec="$("$LLVM_NM" "$dcadec_obj")"
  if grep -qE "ff_dca_xll_(parse|filter_frame|flush|close)" <<<"$nm_dcadec"; then
    echo "ERROR [${abi}]: dcadec.o still references ff_dca_xll_* symbols" >&2
    exit 1
  fi
  echo "    [OK] dcadec.o has no ff_dca_xll_* references"

  if grep -qE "ff_dca_lbr_(init|init_tables|parse|filter_frame|flush|close)" <<<"$nm_dcadec"; then
    echo "ERROR [${abi}]: dcadec.o still references ff_dca_lbr_* symbols" >&2
    exit 1
  fi
  echo "    [OK] dcadec.o has no ff_dca_lbr_* references"

  local nm_so
  nm_so="$("$LLVM_NM" "$unstripped_so")"
  local sym
  for sym in ff_dca_xll_parse ff_dca_xll_filter_frame ff_dca_xll_flush ff_dca_xll_close \
             ff_dca_lbr_init ff_dca_lbr_init_tables ff_dca_lbr_parse ff_dca_lbr_filter_frame ff_dca_lbr_flush ff_dca_lbr_close; do
    if grep -qE "[[:space:]]${sym}$" <<<"$nm_so"; then
      echo "ERROR [${abi}]: unstripped libavcodec.so still contains ${sym}" >&2
      exit 1
    fi
  done
  echo "    [OK] libavcodec.so excludes ff_dca_xll_* and ff_dca_lbr_*"

  for sym in ff_dca_core_parse ff_dca_core_filter_frame ff_dca_decoder; do
    if ! grep -qE "[[:space:]]${sym}$" <<<"$nm_so"; then
      echo "ERROR [${abi}]: unstripped libavcodec.so is missing Core DTS symbol ${sym}" >&2
      exit 1
    fi
  done
  echo "    [OK] libavcodec.so retains Core DTS symbols (ff_dca_core_parse, ff_dca_core_filter_frame, ff_dca_decoder)"
}

verify_elf_16k_alignment() {
  local abi="$1"
  local so_file="$2"
  local alignments
  alignments="$("$LLVM_READELF" -l "$so_file" | awk '/^[[:space:]]*LOAD[[:space:]]/ {
    # Print the last field (Align), handling wrapped LOAD lines if any.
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

build_abi() {
  local abi="$1"
  local arch=""
  local cpu=""
  local cc=""
  local cxx=""
  local extra_cflags=""
  local extra_ldflags="-Wl,-z,max-page-size=16384"
  local extra_opts=()

  case "$abi" in
    arm64-v8a)
      arch="aarch64"
      cpu="armv8-a"
      cc="$TOOLCHAIN/bin/aarch64-linux-android${API_LEVEL}-clang"
      cxx="$TOOLCHAIN/bin/aarch64-linux-android${API_LEVEL}-clang++"
      extra_cflags="-O2 -fPIC"
      ;;
    armeabi-v7a)
      arch="arm"
      cpu="armv7-a"
      cc="$TOOLCHAIN/bin/armv7a-linux-androideabi${API_LEVEL}-clang"
      cxx="$TOOLCHAIN/bin/armv7a-linux-androideabi${API_LEVEL}-clang++"
      extra_cflags="-O2 -fPIC -march=armv7-a -mfloat-abi=softfp -mfpu=neon"
      extra_opts+=("--enable-neon")
      ;;
    x86)
      arch="x86"
      cpu="i686"
      cc="$TOOLCHAIN/bin/i686-linux-android${API_LEVEL}-clang"
      cxx="$TOOLCHAIN/bin/i686-linux-android${API_LEVEL}-clang++"
      extra_cflags="-O2 -fPIC"
      # Disable hand-written x86 asm on 32-bit Android to avoid DT_TEXTREL (rejected on API 23+).
      extra_opts+=("--disable-asm")
      ;;
    x86_64)
      arch="x86_64"
      cpu="x86-64"
      cc="$TOOLCHAIN/bin/x86_64-linux-android${API_LEVEL}-clang"
      cxx="$TOOLCHAIN/bin/x86_64-linux-android${API_LEVEL}-clang++"
      extra_cflags="-O2 -fPIC"
      if command -v nasm >/dev/null 2>&1; then
        extra_opts+=("--x86asmexe=$(command -v nasm)")
      else
        echo "ERROR: nasm is required to build x86_64 FFmpeg assembly. Install nasm (e.g., brew install nasm)." >&2
        exit 1
      fi
      ;;
    *)
      echo "ERROR: Unsupported ABI: $abi" >&2
      exit 1
      ;;
  esac

  local build_dir="$WORK_DIR/build-${abi}"
  local prefix_dir="$WORK_DIR/prefix-${abi}"
  local abi_out_dir="$OUT_DIR/${abi}"

  rm -rf "$build_dir" "$prefix_dir" "$abi_out_dir"
  mkdir -p "$build_dir" "$prefix_dir" "$abi_out_dir"

  echo ""
  echo "==> Configuring ${abi} (${arch} / ${cpu})"
  (
    cd "$build_dir"
    "$SRC_DIR/configure" \
      --prefix="$prefix_dir" \
      --enable-cross-compile \
      --target-os=android \
      --arch="$arch" \
      --cpu="$cpu" \
      --cc="$cc" \
      --cxx="$cxx" \
      --ar="$LLVM_AR" \
      --nm="$LLVM_NM" \
      --ranlib="$LLVM_RANLIB" \
      --strip="$LLVM_STRIP" \
      --sysroot="$TOOLCHAIN/sysroot" \
      --enable-pic \
      --enable-shared \
      --disable-static \
      --disable-gpl \
      --disable-nonfree \
      --disable-version3 \
      --disable-programs \
      --disable-doc \
      --disable-network \
      --disable-autodetect \
      --disable-everything \
      --disable-avdevice \
      --disable-avformat \
      --disable-avfilter \
      --disable-postproc \
      --disable-swscale \
      --enable-avutil \
      --enable-avcodec \
      --enable-swresample \
      --disable-symver \
      --disable-stripping \
      --extra-cflags="$extra_cflags" \
      --extra-ldflags="$extra_ldflags" \
      "${extra_opts[@]+"${extra_opts[@]}"}" \
      "${DECODER_FLAGS[@]}"
  )

  echo "==> Building ${abi}"
  make -C "$build_dir" -j"$JOBS"
  make -C "$build_dir" install

  # Copy version-resolved shared libraries without symlink indirection.
  # Override name to match DT_NEEDED entries when copying, and keep unversioned .so.
  local lib_dir="$prefix_dir/lib"
  cp -a "$lib_dir"/*.so* "$abi_out_dir/"

  # Also copy lib*.so targets strictly as regular files if needed for inspection.
  echo "==> Verifying LGPL-2.1 config & decoder allowlist for ${abi}"
  assert_config_value "$abi" "CONFIG_GPL" "0" "$build_dir"
  assert_config_value "$abi" "CONFIG_NONFREE" "0" "$build_dir"
  assert_config_value "$abi" "CONFIG_VERSION3" "0" "$build_dir"
  assert_config_value "$abi" "CONFIG_EAC3_DECODER" "0" "$build_dir"
  assert_config_value "$abi" "CONFIG_TRUEHD_DECODER" "0" "$build_dir"
  assert_config_value "$abi" "CONFIG_MLP_DECODER" "0" "$build_dir"
  assert_config_absent_or_zero "$abi" "CONFIG_AC4_DECODER" "$build_dir"
  assert_config_value "$abi" "CONFIG_AC3_DECODER" "1" "$build_dir"
  assert_config_value "$abi" "CONFIG_DCA_DECODER" "1" "$build_dir"
  assert_config_value "$abi" "CONFIG_FLAC_DECODER" "1" "$build_dir"
  assert_config_value "$abi" "CONFIG_OPUS_DECODER" "1" "$build_dir"
  assert_config_value "$abi" "CONFIG_VORBIS_DECODER" "1" "$build_dir"
  assert_config_value "$abi" "CONFIG_ALAC_DECODER" "1" "$build_dir"
  assert_config_value "$abi" "CONFIG_MP3_DECODER" "1" "$build_dir"
  assert_config_value "$abi" "CONFIG_AAC_DECODER" "0" "$build_dir"

  echo "==> Verifying DTS-HD XLL (dca_xll) and DTS Express LBR (dca_lbr) are stripped and Core DTS remains for ${abi}"
  verify_dca_extensions_stripped "$abi" "$build_dir"

  echo "==> Verifying 16 KB ELF LOAD alignment for ${abi}"
  local found_so=0
  local so
  for so in "$abi_out_dir"/lib*.so; do
    [[ -e "$so" ]] || continue
    found_so=1
    verify_elf_16k_alignment "$abi" "$so"
  done
  if (( found_so == 0 )); then
    echo "ERROR [${abi}]: no .so files produced in ${abi_out_dir}" >&2
    exit 1
  fi
}

for abi in $ABIS; do
  build_abi "$abi"
done

echo ""
echo "==> Build complete! Output libraries:"
for abi in $ABIS; do
  echo "  [$abi]"
  ls -lh "$OUT_DIR/$abi"/
done
