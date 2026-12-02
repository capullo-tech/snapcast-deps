#!/usr/bin/env bash
set -euo pipefail

# Build all compiled Android native dependencies for a single ABI.
# Usage: ./scripts/build_abi.sh <armeabi-v7a|arm64-v8a|x86|x86_64>

if [ "$#" -ne 1 ]; then
  echo "Usage: $0 <armeabi-v7a|arm64-v8a|x86|x86_64>" >&2
  exit 1
fi

ABI="$1"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../versions.env
source "${REPO_ROOT}/versions.env"

case "${ABI}" in
  armeabi-v7a)
    OPENSSL_TARGET="android-arm"
    ;;
  arm64-v8a)
    OPENSSL_TARGET="android-arm64"
    ;;
  x86)
    OPENSSL_TARGET="android-x86"
    ;;
  x86_64)
    OPENSSL_TARGET="android-x86_64"
    ;;
  *)
    echo "Unsupported ABI: ${ABI}" >&2
    exit 1
    ;;
esac

if [ -z "${ANDROID_NDK_HOME:-}" ]; then
  if [ -n "${ANDROID_HOME:-}" ] && [ -d "${ANDROID_HOME}/ndk/${NDK_VERSION}" ]; then
    ANDROID_NDK_HOME="${ANDROID_HOME}/ndk/${NDK_VERSION}"
  elif [ -n "${ANDROID_SDK_ROOT:-}" ] && [ -d "${ANDROID_SDK_ROOT}/ndk/${NDK_VERSION}" ]; then
    ANDROID_NDK_HOME="${ANDROID_SDK_ROOT}/ndk/${NDK_VERSION}"
  else
    echo "ANDROID_NDK_HOME is not set and NDK ${NDK_VERSION} was not found under ANDROID_HOME/ANDROID_SDK_ROOT" >&2
    exit 1
  fi
fi

TOOLCHAIN_FILE="${ANDROID_NDK_HOME}/build/cmake/android.toolchain.cmake"
TOOLCHAIN_BIN="${ANDROID_NDK_HOME}/toolchains/llvm/prebuilt/linux-x86_64/bin"
if [ ! -f "${TOOLCHAIN_FILE}" ] || [ ! -d "${TOOLCHAIN_BIN}" ]; then
  echo "Invalid ANDROID_NDK_HOME: ${ANDROID_NDK_HOME}" >&2
  exit 1
fi

JOBS="$(nproc 2>/dev/null || echo 4)"
DOWNLOAD_DIR="${REPO_ROOT}/downloads"
WORK_DIR="${REPO_ROOT}/build/work/${ABI}"
STAGE_PREFIX="${REPO_ROOT}/build/stage/${ABI}/usr/local"

mkdir -p "${DOWNLOAD_DIR}" "${WORK_DIR}" "${STAGE_PREFIX}/lib" "${STAGE_PREFIX}/include"

COMMON_FLAGS="-Os -ffunction-sections -fdata-sections -fPIC -DNDEBUG"
CMAKE_COMMON_ARGS=(
  -GNinja
  -DCMAKE_TOOLCHAIN_FILE="${TOOLCHAIN_FILE}"
  -DANDROID_ABI="${ABI}"
  -DANDROID_PLATFORM="android-${ANDROID_API}"
  -DANDROID_STL="${ANDROID_STL}"
  -DCMAKE_BUILD_TYPE=Release
  -DBUILD_SHARED_LIBS=OFF
  -DCMAKE_INSTALL_PREFIX="${STAGE_PREFIX}"
  -DCMAKE_PREFIX_PATH="${STAGE_PREFIX}"
  -DCMAKE_FIND_ROOT_PATH="${STAGE_PREFIX}"
  -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=BOTH
  -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH
  -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH
  -DCMAKE_C_FLAGS="${COMMON_FLAGS}"
  -DCMAKE_CXX_FLAGS="${COMMON_FLAGS}"
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5
)

fetch_and_extract() {
  local name="$1"
  local url="$2"
  local filename="$3"
  local archive="${DOWNLOAD_DIR}/${filename}"
  local srcdir="${WORK_DIR}/${name}-src"

  if [ ! -f "${archive}" ]; then
    echo ">>> Downloading ${filename}"
    curl -fsSL --retry 5 --retry-delay 2 -o "${archive}.part" "${url}"
    mv "${archive}.part" "${archive}"
  fi

  rm -rf "${srcdir}"
  mkdir -p "${srcdir}"
  tar -xf "${archive}" --strip-components=1 -C "${srcdir}"
}

echo "================================================================"
echo "Building Snapcast Android dependencies for ABI=${ABI} (API ${ANDROID_API})"
echo "NDK: ${ANDROID_NDK_HOME}"
echo "================================================================"

# 1. libogg
echo ">>> [1/7] Building ogg ${OGG_VERSION} (${ABI})"
fetch_and_extract ogg "${OGG_URL}" "libogg-${OGG_VERSION}.tar.xz"
cmake -S "${WORK_DIR}/ogg-src" -B "${WORK_DIR}/ogg-build" \
  "${CMAKE_COMMON_ARGS[@]}" \
  -DINSTALL_DOCS=OFF \
  -DINSTALL_PKG_CONFIG_MODULE=OFF \
  -DINSTALL_CMAKE_PACKAGE_MODULE=ON \
  -DBUILD_TESTING=OFF
cmake --build "${WORK_DIR}/ogg-build" --parallel "${JOBS}"
cmake --install "${WORK_DIR}/ogg-build"

# 2. libvorbis (libvorbis decoder only; matches Snapcast Android vorbis::vorbis)
echo ">>> [2/7] Building vorbis ${VORBIS_VERSION} (${ABI})"
fetch_and_extract vorbis "${VORBIS_URL}" "libvorbis-${VORBIS_VERSION}.tar.xz"
cmake -S "${WORK_DIR}/vorbis-src" -B "${WORK_DIR}/vorbis-build" \
  "${CMAKE_COMMON_ARGS[@]}" \
  -DOGG_INCLUDE_DIR="${STAGE_PREFIX}/include" \
  -DOGG_LIBRARY="${STAGE_PREFIX}/lib/libogg.a"
cmake --build "${WORK_DIR}/vorbis-build" --parallel "${JOBS}"
cmake --install "${WORK_DIR}/vorbis-build"

# 3. libFLAC (installed as libFLAC.a, packaged as libflac.a in Prefab)
echo ">>> [3/7] Building flac ${FLAC_VERSION} (${ABI})"
fetch_and_extract flac "${FLAC_URL}" "flac-${FLAC_VERSION}.tar.xz"
cmake -S "${WORK_DIR}/flac-src" -B "${WORK_DIR}/flac-build" \
  "${CMAKE_COMMON_ARGS[@]}" \
  -DWITH_OGG=ON \
  -DOGG_INCLUDE_DIR="${STAGE_PREFIX}/include" \
  -DOGG_LIBRARY="${STAGE_PREFIX}/lib/libogg.a" \
  -DBUILD_CXXLIBS=OFF \
  -DBUILD_PROGRAMS=OFF \
  -DBUILD_EXAMPLES=OFF \
  -DBUILD_TESTING=OFF \
  -DBUILD_DOCS=OFF \
  -DINSTALL_MANPAGES=OFF \
  -DINSTALL_PKGCONFIG_MODULES=OFF \
  -DINSTALL_CMAKE_CONFIG_MODULE=OFF \
  -DENABLE_MULTITHREADING=OFF
cmake --build "${WORK_DIR}/flac-build" --parallel "${JOBS}"
cmake --install "${WORK_DIR}/flac-build"

# 4. libopus
echo ">>> [4/7] Building opus ${OPUS_VERSION} (${ABI})"
fetch_and_extract opus "${OPUS_URL}" "opus-${OPUS_VERSION}.tar.gz"
cmake -S "${WORK_DIR}/opus-src" -B "${WORK_DIR}/opus-build" \
  "${CMAKE_COMMON_ARGS[@]}" \
  -DOPUS_BUILD_SHARED_LIBRARY=OFF \
  -DOPUS_BUILD_TESTING=OFF \
  -DOPUS_BUILD_PROGRAMS=OFF \
  -DOPUS_INSTALL_PKG_CONFIG_MODULE=OFF \
  -DOPUS_INSTALL_CMAKE_CONFIG_MODULE=OFF \
  -DBUILD_TESTING=OFF
cmake --build "${WORK_DIR}/opus-build" --parallel "${JOBS}"
cmake --install "${WORK_DIR}/opus-build"

# 5. libsoxr
echo ">>> [5/7] Building soxr ${SOXR_VERSION} (${ABI})"
fetch_and_extract soxr "${SOXR_URL}" "soxr-${SOXR_VERSION}.tar.gz"
cmake -S "${WORK_DIR}/soxr-src" -B "${WORK_DIR}/soxr-build" \
  "${CMAKE_COMMON_ARGS[@]}" \
  -DWITH_OPENMP=OFF \
  -DWITH_LSR_BINDINGS=OFF \
  -DWITH_AVFFT=OFF \
  -DBUILD_TESTS=OFF \
  -DBUILD_EXAMPLES=OFF
cmake --build "${WORK_DIR}/soxr-build" --parallel "${JOBS}"
cmake --install "${WORK_DIR}/soxr-build"

# 6. liboboe (C++ library using ANDROID_STL=c++_static)
echo ">>> [6/7] Building oboe ${OBOE_VERSION} (${ABI})"
fetch_and_extract oboe "${OBOE_URL}" "oboe-${OBOE_VERSION}.tar.gz"
cmake -S "${WORK_DIR}/oboe-src" -B "${WORK_DIR}/oboe-build" \
  "${CMAKE_COMMON_ARGS[@]}"
cmake --build "${WORK_DIR}/oboe-build" --parallel "${JOBS}" --target oboe
cp "${WORK_DIR}/oboe-build/liboboe.a" "${STAGE_PREFIX}/lib/liboboe.a"
rm -rf "${STAGE_PREFIX}/include/oboe"
cp -R "${WORK_DIR}/oboe-src/include/oboe" "${STAGE_PREFIX}/include/oboe"

# 7. OpenSSL 3.5 LTS (trimmed for TLS 1.2/1.3 + JWT RSA/ECDSA + -Os + function/data sections)
echo ">>> [7/7] Building openssl ${OPENSSL_VERSION} (${ABI} -> ${OPENSSL_TARGET})"
fetch_and_extract openssl "${OPENSSL_URL}" "openssl-${OPENSSL_VERSION}.tar.gz"
(
  cd "${WORK_DIR}/openssl-src"
  export ANDROID_NDK_ROOT="${ANDROID_NDK_HOME}"
  export PATH="${TOOLCHAIN_BIN}:${PATH}"

  ./Configure "${OPENSSL_TARGET}" \
    -D__ANDROID_API__="${ANDROID_API}" \
    --prefix="${STAGE_PREFIX}" \
    --openssldir="${STAGE_PREFIX}/ssl" \
    no-asm \
    no-shared \
    no-apps \
    no-docs \
    no-tests \
    no-unit-test \
    no-demos \
    no-autoload-config \
    no-module \
    no-dso \
    no-engine \
    no-dynamic-engine \
    no-static-engine \
    no-legacy \
    no-deprecated \
    no-quic \
    no-dtls \
    no-dtls1 \
    no-dtls1-method \
    no-dtls1_2 \
    no-dtls1_2-method \
    no-ssl3 \
    no-ssl3-method \
    no-tls1 \
    no-tls1-method \
    no-tls1_1 \
    no-tls1_1-method \
    no-weak-ssl-ciphers \
    no-tls-deprecated-ec \
    no-nextprotoneg \
    no-psk \
    no-srp \
    no-srtp \
    no-sctp \
    no-ktls \
    no-tfo \
    no-cmp \
    no-cms \
    no-comp \
    no-ct \
    no-http \
    no-ocsp \
    no-rfc3779 \
    no-ts \
    no-ui-console \
    no-async \
    no-trace \
    no-thread-pool \
    no-default-thread-pool \
    no-ml-dsa \
    no-ml-kem \
    no-slh-dsa \
    no-gost \
    no-aria \
    no-argon2 \
    no-bf \
    no-blake2 \
    no-camellia \
    no-cast \
    no-cmac \
    no-des \
    no-dh \
    no-dsa \
    no-ec2m \
    no-idea \
    no-md2 \
    no-md4 \
    no-mdc2 \
    no-ocb \
    no-rc2 \
    no-rc4 \
    no-rc5 \
    no-rmd160 \
    no-scrypt \
    no-seed \
    no-siphash \
    no-siv \
    no-sm2 \
    no-sm3 \
    no-sm4 \
    no-whirlpool \
    -Os -ffunction-sections -fdata-sections -fPIC

  make -j"${JOBS}" build_libs
  make install_dev
)

echo ">>> Stripping debug symbols from staged static archives (${ABI})"
"${TOOLCHAIN_BIN}/llvm-strip" --strip-debug "${STAGE_PREFIX}/lib/"*.a

echo ">>> Staged libraries for ${ABI}:"
ls -lh "${STAGE_PREFIX}/lib/"*.a
