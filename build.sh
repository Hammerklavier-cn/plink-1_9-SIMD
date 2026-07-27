#!/usr/bin/env bash
# ============================================================
# plink 1.9 — cross-platform build script
#
# Build host: Linux x86_64
# Targets:    linux-amd64, linux-arm64, linux-386,
#             windows-amd64, windows-386,
#             macos-amd64, macos-arm64, macos-universal
#
# Features:
#   - CPU microarchitecture selection (--arch)
#   - OpenBLAS built from source (statically linked)
#   - zlib built from source (statically linked)
#   - macOS uses Accelerate framework (no OpenBLAS needed)
# ============================================================
set -euo pipefail

OPENBLAS_VER="0.3.30"
ZLIB_VER="1.3.2"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
ARTIFACT_DIR="${ROOT_DIR}/build_artifacts"

# ---------- defaults ----------
TARGET="linux-amd64"
ARCH=""
JOBS="$(nproc)"
OPENBLAS_TARGET_OVERRIDE=""
NO_LAPACK=0
SKIP_OPENBLAS=0
SKIP_ZLIB=0

# ---------- usage ----------
usage() {
  cat <<'EOF'
Usage: build.sh [OPTIONS]

Options:
  --target PLATFORM       Target platform (default: linux-amd64)
                            linux-amd64      Linux x86_64  (native)
                            linux-arm64      Linux AArch64 (cross: aarch64-linux-gnu-*)
                            linux-386        Linux x86     (native, -m32)
                            windows-amd64    Windows x64   (cross: x86_64-w64-mingw32-*)
                            windows-386      Windows x86   (cross: i686-w64-mingw32-*)
                            macos-amd64      macOS x86_64  (requires macOS or osxcross)
                            macos-arm64      macOS ARM64   (requires macOS or osxcross)
                            macos-universal  macOS universal binary (amd64 + arm64)

  --arch ARCH             CPU microarchitecture (default: per-target, see below)
                            x86 targets:
                              native, generic, x86-64-v2, x86-64-v3, x86-64-v4,
                              nehalem, sandybridge, haswell, broadwell, skylake,
                              skylake-avx512, cascadelake, icelake-client,
                              icelake-server, alderlake, znver1, znver2, znver3, znver4
                            ARM targets:
                              generic, cortex-a53, cortex-a55, cortex-a57,
                              cortex-a72, cortex-a73, cortex-a75, cortex-a76,
                              neoverse-n1, neoverse-n2, neoverse-v1, apple-m1
                            Any other value is passed through as -march=<value>
                            (x86) or -mcpu=<value> (ARM).

  --jobs N                Parallel build jobs (default: nproc)
  --openblas-target T     Override OpenBLAS TARGET (e.g. HASWELL, ZEN, ARMV8)
  --no-lapack             Build without LAPACK/BLAS support
  --skip-openblas         Skip OpenBLAS build (use existing artifacts)
  --skip-zlib             Skip zlib build (use existing artifacts)
  -h, --help              Show this help

Examples:
  ./build.sh                                        # native Linux, -march=native
  ./build.sh --target linux-amd64 --arch haswell    # Linux x86_64, Haswell+
  ./build.sh --target windows-amd64 --arch x86-64-v3
  ./build.sh --target linux-arm64 --arch neoverse-n1
  ./build.sh --target macos-universal               # on macOS host
EOF
  exit 0
}

# ---------- parse arguments ----------
while [[ $# -gt 0 ]]; do
  case "$1" in
    --target)           TARGET="$2";                   shift 2 ;;
    --arch)             ARCH="$2";                     shift 2 ;;
    --jobs)             JOBS="$2";                     shift 2 ;;
    --openblas-target)  OPENBLAS_TARGET_OVERRIDE="$2"; shift 2 ;;
    --no-lapack)        NO_LAPACK=1;                   shift ;;
    --skip-openblas)    SKIP_OPENBLAS=1;               shift ;;
    --skip-zlib)        SKIP_ZLIB=1;                   shift ;;
    -h|--help)          usage ;;
    *) echo "Error: unknown option '$1'" >&2; usage ;;
  esac
done

# ============================================================
# 1. Toolchain setup
# ============================================================
CC="" CXX="" FC="" AR="" RANLIB="" STRIP=""
BINARY=64
IS_CROSS=0
IS_WINDOWS=0
IS_MACOS=0
IS_ARM=0
CROSS_PREFIX=""

case "${TARGET}" in
  linux-amd64)
    CC=gcc; CXX=g++; FC=gfortran
    AR=ar; RANLIB=ranlib; STRIP=strip
    BINARY=64
    ;;
  linux-arm64)
    CROSS_PREFIX="aarch64-linux-gnu-"
    CC="${CROSS_PREFIX}gcc"; CXX="${CROSS_PREFIX}g++"; FC="${CROSS_PREFIX}gfortran"
    AR="${CROSS_PREFIX}ar"; RANLIB="${CROSS_PREFIX}ranlib"; STRIP="${CROSS_PREFIX}strip"
    BINARY=64; IS_CROSS=1; IS_ARM=1
    ;;
  linux-386)
    CC="gcc -m32"; CXX="g++ -m32"; FC="gfortran -m32"
    AR=ar; RANLIB=ranlib; STRIP=strip
    BINARY=32
    ;;
  windows-amd64)
    CROSS_PREFIX="x86_64-w64-mingw32-"
    CC="${CROSS_PREFIX}gcc"; CXX="${CROSS_PREFIX}g++"; FC="${CROSS_PREFIX}gfortran"
    AR="${CROSS_PREFIX}ar"; RANLIB="${CROSS_PREFIX}ranlib"; STRIP="${CROSS_PREFIX}strip"
    BINARY=64; IS_CROSS=1; IS_WINDOWS=1
    ;;
  windows-386)
    CROSS_PREFIX="i686-w64-mingw32-"
    CC="${CROSS_PREFIX}gcc"; CXX="${CROSS_PREFIX}g++"; FC="${CROSS_PREFIX}gfortran"
    AR="${CROSS_PREFIX}ar"; RANLIB="${CROSS_PREFIX}ranlib"; STRIP="${CROSS_PREFIX}strip"
    BINARY=32; IS_CROSS=1; IS_WINDOWS=1
    ;;
  macos-amd64)
    CC="clang --target=x86_64-apple-macosx10.9"
    CXX="clang++ --target=x86_64-apple-macosx10.9"
    FC=""; AR=ar; RANLIB=ranlib; STRIP=strip
    BINARY=64; IS_MACOS=1
    ;;
  macos-arm64)
    CC="clang --target=arm64-apple-macos11"
    CXX="clang++ --target=arm64-apple-macos11"
    FC=""; AR=ar; RANLIB=ranlib; STRIP=strip
    BINARY=64; IS_MACOS=1; IS_ARM=1
    ;;
  macos-universal)
    CC="clang"; CXX="clang++"; FC=""
    AR=ar; RANLIB=ranlib; STRIP=strip
    BINARY=64; IS_MACOS=1
    ;;
  *)
    echo "Error: unsupported target '${TARGET}'" >&2
    echo "Run '$0 --help' for supported targets." >&2
    exit 1
    ;;
esac

# default arch per target
if [[ -z "${ARCH}" ]]; then
  case "${TARGET}" in
    linux-amd64)    ARCH="native" ;;
    linux-386)      ARCH="i686" ;;
    windows-amd64)  ARCH="x86-64" ;;
    windows-386)    ARCH="i686" ;;
    linux-arm64)    ARCH="generic" ;;
    macos-*)        ARCH="native" ;;
  esac
fi

# validate: -march=native only for native builds
if [[ "${ARCH}" == "native" && "${IS_CROSS}" -eq 1 ]]; then
  echo "Error: --arch native is not valid for cross-compilation target '${TARGET}'" >&2
  exit 1
fi

# check cross-compiler availability
if [[ "${IS_CROSS}" -eq 1 && "${IS_MACOS}" -eq 0 ]]; then
  _cc_bin="${CC%% *}"
  if ! command -v "${_cc_bin}" &>/dev/null; then
    echo "Error: cross-compiler '${_cc_bin}' not found in PATH." >&2
    echo "Install it with your package manager, e.g.:" >&2
    case "${TARGET}" in
      linux-arm64)   echo "  sudo apt install g++-aarch64-linux-gnu gfortran-aarch64-linux-gnu" >&2 ;;
      windows-amd64) echo "  sudo apt install g++-mingw-w64-x86-64 gfortran-mingw-w64-x86-64" >&2 ;;
      windows-386)   echo "  sudo apt install g++-mingw-w64-i686 gfortran-mingw-w64-i686" >&2 ;;
    esac
    exit 1
  fi
fi

echo "==> Target:  ${TARGET}"
echo "==> Arch:    ${ARCH}"
echo "==> Jobs:    ${JOBS}"

# ============================================================
# 2. Architecture flags & OpenBLAS TARGET mapping
# ============================================================
ARCH_FLAGS=""
OPENBLAS_TARGET=""

map_arch_x86() {
  local a="$1"
  case "${a}" in
    native)           ARCH_FLAGS="-march=native";         OPENBLAS_TARGET="" ;;
    generic|x86-64)   ARCH_FLAGS="-march=x86-64";         OPENBLAS_TARGET="GENERIC" ;;
    i686|i386)        ARCH_FLAGS="-march=i686";           OPENBLAS_TARGET="GENERIC" ;;
    x86-64-v2)        ARCH_FLAGS="-march=x86-64-v2";      OPENBLAS_TARGET="GENERIC" ;;
    x86-64-v3)        ARCH_FLAGS="-march=x86-64-v3";      OPENBLAS_TARGET="GENERIC" ;;
    x86-64-v4)        ARCH_FLAGS="-march=x86-64-v4";      OPENBLAS_TARGET="GENERIC" ;;
    core2)            ARCH_FLAGS="-march=core2";           OPENBLAS_TARGET="CORE2" ;;
    nehalem)          ARCH_FLAGS="-march=nehalem";         OPENBLAS_TARGET="NEHALEM" ;;
    westmere)         ARCH_FLAGS="-march=westmere";        OPENBLAS_TARGET="NEHALEM" ;;
    sandybridge)      ARCH_FLAGS="-march=sandybridge";     OPENBLAS_TARGET="SANDYBRIDGE" ;;
    ivybridge)        ARCH_FLAGS="-march=ivybridge";       OPENBLAS_TARGET="SANDYBRIDGE" ;;
    haswell)          ARCH_FLAGS="-march=haswell";         OPENBLAS_TARGET="HASWELL" ;;
    broadwell)        ARCH_FLAGS="-march=broadwell";       OPENBLAS_TARGET="HASWELL" ;;
    skylake)          ARCH_FLAGS="-march=skylake";         OPENBLAS_TARGET="SKYLAKEX" ;;
    skylake-avx512)   ARCH_FLAGS="-march=skylake-avx512";  OPENBLAS_TARGET="SKYLAKEX" ;;
    cascadelake)      ARCH_FLAGS="-march=cascadelake";     OPENBLAS_TARGET="SKYLAKEX" ;;
    icelake-client)   ARCH_FLAGS="-march=icelake-client";  OPENBLAS_TARGET="SKYLAKEX" ;;
    icelake-server)   ARCH_FLAGS="-march=icelake-server";  OPENBLAS_TARGET="SKYLAKEX" ;;
    alderlake)        ARCH_FLAGS="-march=alderlake";       OPENBLAS_TARGET="SAPPHIRERAPIDS" ;;
    sapphirerapids)   ARCH_FLAGS="-march=sapphirerapids";  OPENBLAS_TARGET="SAPPHIRERAPIDS" ;;
    znver1)           ARCH_FLAGS="-march=znver1";          OPENBLAS_TARGET="ZEN" ;;
    znver2)           ARCH_FLAGS="-march=znver2";          OPENBLAS_TARGET="ZEN" ;;
    znver3)           ARCH_FLAGS="-march=znver3";          OPENBLAS_TARGET="ZEN" ;;
    znver4)           ARCH_FLAGS="-march=znver4";          OPENBLAS_TARGET="ZEN" ;;
    znver5)           ARCH_FLAGS="-march=znver5";          OPENBLAS_TARGET="ZEN" ;;
    *)                ARCH_FLAGS="-march=${a}";            OPENBLAS_TARGET="GENERIC" ;;
  esac
}

map_arch_arm() {
  local a="$1"
  case "${a}" in
    generic|armv8-a|armv8)  ARCH_FLAGS="-march=armv8-a";    OPENBLAS_TARGET="ARMV8" ;;
    armv8.2-a)              ARCH_FLAGS="-march=armv8.2-a";  OPENBLAS_TARGET="ARMV8" ;;
    armv9-a)                ARCH_FLAGS="-march=armv9-a";    OPENBLAS_TARGET="ARMV9" ;;
    cortex-a53)             ARCH_FLAGS="-mcpu=cortex-a53";  OPENBLAS_TARGET="CORTEXA53" ;;
    cortex-a55)             ARCH_FLAGS="-mcpu=cortex-a55";  OPENBLAS_TARGET="CORTEXA55" ;;
    cortex-a57)             ARCH_FLAGS="-mcpu=cortex-a57";  OPENBLAS_TARGET="CORTEXA57" ;;
    cortex-a72)             ARCH_FLAGS="-mcpu=cortex-a72";  OPENBLAS_TARGET="CORTEXA72" ;;
    cortex-a73)             ARCH_FLAGS="-mcpu=cortex-a73";  OPENBLAS_TARGET="CORTEXA73" ;;
    cortex-a75)             ARCH_FLAGS="-mcpu=cortex-a75";  OPENBLAS_TARGET="CORTEXA75" ;;
    cortex-a76)             ARCH_FLAGS="-mcpu=cortex-a76";  OPENBLAS_TARGET="CORTEXA76" ;;
    neoverse-n1)            ARCH_FLAGS="-mcpu=neoverse-n1"; OPENBLAS_TARGET="NEOVERSEN1" ;;
    neoverse-n2)            ARCH_FLAGS="-mcpu=neoverse-n2"; OPENBLAS_TARGET="NEOVERSEN2" ;;
    neoverse-v1)            ARCH_FLAGS="-mcpu=neoverse-v1"; OPENBLAS_TARGET="NEOVERSEV1" ;;
    apple-m1|applem1)       ARCH_FLAGS="-mcpu=apple-m1";    OPENBLAS_TARGET="APPLEVORTEX" ;;
    *)                      ARCH_FLAGS="-mcpu=${a}";        OPENBLAS_TARGET="ARMV8" ;;
  esac
}

if [[ "${IS_ARM}" -eq 1 ]]; then
  map_arch_arm "${ARCH}"
else
  map_arch_x86 "${ARCH}"
fi

if [[ -n "${OPENBLAS_TARGET_OVERRIDE}" ]]; then
  OPENBLAS_TARGET="${OPENBLAS_TARGET_OVERRIDE}"
fi

echo "==> Flags:   ${ARCH_FLAGS}"
echo "==> OpenBLAS TARGET: ${OPENBLAS_TARGET:-<auto-detect>}"

# ============================================================
# 3. Build directories
# ============================================================
ZLIB_PREFIX="${ARTIFACT_DIR}/zlib-${ZLIB_VER}-${TARGET}"
OPENBLAS_PREFIX="${ARTIFACT_DIR}/openblas-${OPENBLAS_VER}-${TARGET}"
OUTPUT_DIR="${ARTIFACT_DIR}/output-${TARGET}"
mkdir -p "${ARTIFACT_DIR}" "${OUTPUT_DIR}"

# ============================================================
# 4. Build zlib (static)
# ============================================================
build_zlib() {
  if [[ "${SKIP_ZLIB}" -eq 1 ]]; then
    echo "==> Skipping zlib build (--skip-zlib)"
    return
  fi

  if [[ -f "${ZLIB_PREFIX}/lib/libz.a" ]]; then
    echo "==> zlib already built: ${ZLIB_PREFIX}/lib/libz.a"
    return
  fi

  echo "==> Building zlib ${ZLIB_VER} for ${TARGET} ..."
  cd "${ARTIFACT_DIR}" || (echo "Failed to cd to ${ARTIFACT_DIR}" && exit 1)

  if [[ ! -f "zlib-${ZLIB_VER}.tar.gz" ]]; then
    wget -q "https://zlib.net/fossils/zlib-${ZLIB_VER}.tar.gz" \
      || wget -q "https://github.com/madler/zlib/releases/download/v${ZLIB_VER}/zlib-${ZLIB_VER}.tar.gz" \
      || (echo "Failed to download zlib-${ZLIB_VER}.tar.gz" && exit 1)
  fi
  rm -rf "zlib-${ZLIB_VER}"
  tar xzf "zlib-${ZLIB_VER}.tar.gz"
  cd "zlib-${ZLIB_VER}"

  if [[ "${IS_WINDOWS}" -eq 1 ]]; then
    make -f win32/Makefile.gcc -j"${JOBS}" \
      CC="${CROSS_PREFIX}gcc" \
      AR="${CROSS_PREFIX}ar rc" \
      RANLIB="${CROSS_PREFIX}ranlib" \
      CFLAGS="-O3 ${ARCH_FLAGS}"
    mkdir -p "${ZLIB_PREFIX}/lib" "${ZLIB_PREFIX}/include"
    cp libz.a "${ZLIB_PREFIX}/lib/"
    cp zlib.h zconf.h "${ZLIB_PREFIX}/include/"
  else
    mkdir -p "${ZLIB_PREFIX}/lib" "${ZLIB_PREFIX}/include"
    CC="${CC}" CFLAGS="-O3 ${ARCH_FLAGS}" \
      ./configure --static --prefix="${ZLIB_PREFIX}"
    make -j"${JOBS}"
    make install
  fi

  echo "==> zlib installed to ${ZLIB_PREFIX}"
}

# ============================================================
# 5. Build OpenBLAS (static, from source)
# ============================================================
build_openblas() {
  if [[ "${NO_LAPACK}" -eq 1 ]]; then
    echo "==> Skipping OpenBLAS (--no-lapack)"
    return
  fi
  if [[ "${IS_MACOS}" -eq 1 ]]; then
    echo "==> Skipping OpenBLAS (macOS uses Accelerate framework)"
    return
  fi
  if [[ "${SKIP_OPENBLAS}" -eq 1 ]]; then
    echo "==> Skipping OpenBLAS build (--skip-openblas)"
    return
  fi

  if [[ -f "${OPENBLAS_PREFIX}/lib/libopenblas.a" ]]; then
    echo "==> OpenBLAS already built: ${OPENBLAS_PREFIX}/lib/libopenblas.a"
    return
  fi

  echo "==> Building OpenBLAS ${OPENBLAS_VER} for ${TARGET} (TARGET=${OPENBLAS_TARGET:-auto}) ..."
  cd "${ARTIFACT_DIR}"

  local ob_src="openblas-${OPENBLAS_VER}"
  if [[ ! -d "${ob_src}" ]]; then
    if [[ ! -f "OpenBLAS-${OPENBLAS_VER}.tar.gz" ]]; then
      wget -q "https://github.com/OpenMathLib/OpenBLAS/releases/download/v${OPENBLAS_VER}/OpenBLAS-${OPENBLAS_VER}.tar.gz"
    fi
    tar xzf "OpenBLAS-${OPENBLAS_VER}.tar.gz"
    if [[ -d "OpenBLAS-${OPENBLAS_VER}" ]]; then
      mv "OpenBLAS-${OPENBLAS_VER}" "${ob_src}"
    fi
  fi

  cd "${ob_src}"
  make clean 2>/dev/null || true

  local make_args=(
    -j"${JOBS}"
    "BINARY=${BINARY}"
    "NO_SHARED=1"
    "NO_LAPACK=0"
    "USE_OPENMP=1"
    "HOSTCC=gcc"
  )

  if [[ -n "${OPENBLAS_TARGET}" ]]; then
    make_args+=("TARGET=${OPENBLAS_TARGET}")
  fi

  if [[ "${IS_CROSS}" -eq 1 ]]; then
    make_args+=("CROSS=1")
    make_args+=("CC=${CROSS_PREFIX}gcc")
    make_args+=("FC=${CROSS_PREFIX}gfortran")
    make_args+=("CFLAGS=${ARCH_FLAGS}")
  else
    make_args+=("CC=${CC%% *}")
    make_args+=("FC=${FC%% *}")
    make_args+=("CFLAGS=${ARCH_FLAGS}")
  fi

  make "${make_args[@]}"
  make install PREFIX="${OPENBLAS_PREFIX}" NO_SHARED=1

  echo "==> OpenBLAS installed to ${OPENBLAS_PREFIX}"
}

# ============================================================
# 6. Build plink
# ============================================================
CSRC=(
  plink.c plink_assoc.c plink_calc.c plink_cluster.c plink_cnv.c
  plink_common.c plink_data.c plink_dosage.c plink_family.c
  plink_filter.c plink_glm.c plink_help.c plink_homozyg.c
  plink_lasso.c plink_ld.c plink_matrix.c plink_misc.c
  plink_perm.c plink_rserve.c plink_set.c plink_stats.c
  SFMT.c dcdflib.c pigz.c yarn.c hfile.c bgzf.c
)
CCSRC=(Rconnection.cc)

# compile + link a single plink binary
#   $1 = extra CXXFLAGS   (e.g. macOS --target=...)
#   $2 = extra LDFLAGS
#   $3 = output path
#   $4 = BLAS link flags
#   $5 = zlib static lib
build_plink_single() {
  local extra_cxxflags="$1"
  local extra_ldflags="$2"
  local out_bin="$3"
  local blasflags="$4"
  local zlib_static="$5"

  local cxxflags="-Wall -O3 ${ARCH_FLAGS} -DSTABLE_BUILD -DDYNAMIC_ZLIB"
  cxxflags+=" -I${ROOT_DIR}/2.0/simde -I${ZLIB_PREFIX}/include -I${OPENBLAS_PREFIX}/include"
  cxxflags+=" ${extra_cxxflags}"

  if [[ "${IS_WINDOWS}" -eq 1 ]]; then
    cxxflags+=" -fno-exceptions"
  fi
  if [[ "${NO_LAPACK}" -eq 1 ]]; then
    cxxflags+=" -DNOLAPACK"
  fi

  echo "==> Compiling plink sources ..."
  local objs=()
  for src in "${CSRC[@]}"; do
    local obj="${OUTPUT_DIR}/${src%.c}.o"
    ${CXX} -x c++ -c ${cxxflags} "${SCRIPT_DIR}/${src}" -o "${obj}"
    objs+=("${obj}")
  done
  for src in "${CCSRC[@]}"; do
    local obj="${OUTPUT_DIR}/${src%.cc}.o"
    ${CXX} -x c++ -c ${cxxflags} "${SCRIPT_DIR}/${src}" -o "${obj}"
    objs+=("${obj}")
  done

  echo "==> Linking ${out_bin} ..."
  if [[ "${IS_WINDOWS}" -eq 1 ]]; then
    ${FC} -O2 "${objs[@]}" \
      ${blasflags} \
      -lm -static-libgcc \
      "${zlib_static}" \
      ${extra_ldflags} \
      -o "${out_bin}"
  elif [[ "${IS_MACOS}" -eq 1 ]]; then
    ${CXX} "${objs[@]}" \
      ${blasflags} \
      -ldl \
      "${zlib_static}" \
      ${extra_ldflags} \
      -o "${out_bin}"
  else
    ${CXX} "${objs[@]}" \
      ${blasflags} \
      -lm -lpthread -ldl \
      "${zlib_static}" \
      ${extra_ldflags} \
      -o "${out_bin}"
  fi

  rm -f "${objs[@]}"
  echo "==> Built: ${out_bin}"
}

build_plink() {
  echo "==> Building plink 1.9 for ${TARGET} ..."

  local blasflags=""
  local zlib_static="${ZLIB_PREFIX}/lib/libz.a"

  if [[ "${NO_LAPACK}" -eq 1 ]]; then
    blasflags=""
  elif [[ "${IS_MACOS}" -eq 1 ]]; then
    blasflags="-framework Accelerate"
  else
    blasflags="-Wl,-Bstatic ${OPENBLAS_PREFIX}/lib/libopenblas.a -Wl,-Bdynamic -lgfortran -lgomp"
  fi

  if [[ "${TARGET}" == "macos-universal" ]]; then
    echo "  -> macos-amd64 slice"
    build_plink_single \
      "--target=x86_64-apple-macosx10.9" \
      "-flto" \
      "${OUTPUT_DIR}/plink_amd64" \
      "${blasflags}" \
      "${zlib_static}"

    echo "  -> macos-arm64 slice"
    build_plink_single \
      "--target=arm64-apple-macos11" \
      "-flto" \
      "${OUTPUT_DIR}/plink_arm64" \
      "${blasflags}" \
      "${zlib_static}"

    lipo -create -output "${OUTPUT_DIR}/plink" \
      "${OUTPUT_DIR}/plink_amd64" "${OUTPUT_DIR}/plink_arm64"
    rm -f "${OUTPUT_DIR}/plink_amd64" "${OUTPUT_DIR}/plink_arm64"
    echo "==> Built universal binary: ${OUTPUT_DIR}/plink"
  else
    build_plink_single \
      "" \
      "" \
      "${OUTPUT_DIR}/plink" \
      "${blasflags}" \
      "${zlib_static}"
  fi

  "${STRIP%% *}" "${OUTPUT_DIR}/plink" 2>/dev/null || true
}

# ============================================================
# Main
# ============================================================
echo "============================================================"
echo " plink 1.9 build"
echo " target=${TARGET}  arch=${ARCH}  jobs=${JOBS}"
echo "============================================================"

build_zlib
build_openblas
build_plink

echo ""
echo "==> Done."
echo "    Binary: ${OUTPUT_DIR}/plink"
if [[ "${IS_WINDOWS}" -eq 1 ]]; then
  echo "    (Windows PE executable)"
fi
