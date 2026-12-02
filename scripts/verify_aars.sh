#!/usr/bin/env bash
set -euo pipefail

# Verify packaged Prefab AARs in dist/ for structure, -ffunction-sections, and OpenSSL trimming.
# Usage: ./scripts/verify_aars.sh [dist_dir]

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../versions.env
source "${REPO_ROOT}/versions.env"

DIST_DIR="$(realpath -m "${1:-${REPO_ROOT}/dist}")"
ABIS=(armeabi-v7a arm64-v8a x86 x86_64)

if [ -z "${ANDROID_NDK_HOME:-}" ]; then
  if [ -n "${ANDROID_HOME:-}" ] && [ -d "${ANDROID_HOME}/ndk/${NDK_VERSION}" ]; then
    ANDROID_NDK_HOME="${ANDROID_HOME}/ndk/${NDK_VERSION}"
  elif [ -n "${ANDROID_SDK_ROOT:-}" ] && [ -d "${ANDROID_SDK_ROOT}/ndk/${NDK_VERSION}" ]; then
    ANDROID_NDK_HOME="${ANDROID_SDK_ROOT}/ndk/${NDK_VERSION}"
  fi
fi

LLVM_READELF=""
LLVM_NM=""
if [ -n "${ANDROID_NDK_HOME:-}" ]; then
  TOOLCHAIN_BIN="${ANDROID_NDK_HOME}/toolchains/llvm/prebuilt/linux-x86_64/bin"
  [ -x "${TOOLCHAIN_BIN}/llvm-readelf" ] && LLVM_READELF="${TOOLCHAIN_BIN}/llvm-readelf"
  [ -x "${TOOLCHAIN_BIN}/llvm-nm" ] && LLVM_NM="${TOOLCHAIN_BIN}/llvm-nm"
fi
LLVM_READELF="${LLVM_READELF:-$(command -v llvm-readelf || command -v readelf || true)}"
LLVM_NM="${LLVM_NM:-$(command -v llvm-nm || command -v nm || true)}"

EXPECTED_AARS=(
  "boost-${BOOST_VERSION}.aar"
  "flac-${FLAC_VERSION}.aar"
  "oboe-${OBOE_VERSION}.aar"
  "ogg-${OGG_VERSION}.aar"
  "openssl-${OPENSSL_VERSION}.aar"
  "opus-${OPUS_VERSION}.aar"
  "soxr-${SOXR_VERSION}.aar"
  "vorbis-${VORBIS_VERSION}.aar"
)

echo ">>> Verifying checksums in ${DIST_DIR}/SHA256SUMS.txt"
(cd "${DIST_DIR}" && sha256sum -c SHA256SUMS.txt)

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

for aar in "${EXPECTED_AARS[@]}"; do
  aar_path="${DIST_DIR}/${aar}"
  if [ ! -f "${aar_path}" ]; then
    echo "FAIL: Missing ${aar_path}" >&2
    exit 1
  fi
  echo ">>> Checking ${aar}"
  extract="${TMP_DIR}/${aar%.aar}"
  mkdir -p "${extract}"
  unzip -q "${aar_path}" -d "${extract}"

  [ -f "${extract}/AndroidManifest.xml" ] || { echo "FAIL: Missing AndroidManifest.xml in ${aar}" >&2; exit 1; }
  [ -f "${extract}/prefab/prefab.json" ] || { echo "FAIL: Missing prefab/prefab.json in ${aar}" >&2; exit 1; }

  python3 - "${extract}" "${aar}" <<'PYEOF'
import json, os, sys
root, aar = sys.argv[1], sys.argv[2]
for dirpath, _, files in os.walk(os.path.join(root, "prefab")):
    for f in files:
        if f.endswith(".json"):
            with open(os.path.join(dirpath, f), "r", encoding="utf-8") as fh:
                json.load(fh)
PYEOF

  if [[ "${aar}" == boost-* ]]; then
    [ -f "${extract}/prefab/modules/boost/include/boost/asio.hpp" ] || {
      echo "FAIL: Missing boost/asio.hpp in ${aar}" >&2
      exit 1
    }
    continue
  fi

  for mod_dir in "${extract}"/prefab/modules/*; do
    mod="$(basename "${mod_dir}")"
    for abi in "${ABIS[@]}"; do
      lib_file="${mod_dir}/libs/android.${abi}/lib${mod}.a"
      abi_json="${mod_dir}/libs/android.${abi}/abi.json"
      [ -f "${lib_file}" ] || { echo "FAIL: Missing ${lib_file}" >&2; exit 1; }
      [ -f "${abi_json}" ] || { echo "FAIL: Missing ${abi_json}" >&2; exit 1; }
    done

    # Verify -ffunction-sections on arm64-v8a archive
    arm64_lib="${mod_dir}/libs/android.arm64-v8a/lib${mod}.a"
    if [ -n "${LLVM_READELF}" ]; then
      sec_count="$("${LLVM_READELF}" -SW "${arm64_lib}" 2>/dev/null | grep -c '\.text\.' || true)"
      echo "    ${mod} (arm64-v8a): $(stat -c%s "${arm64_lib}") bytes, .text.* sections=${sec_count}"
      if [ "${sec_count}" -eq 0 ]; then
        echo "FAIL: ${arm64_lib} appears to lack -ffunction-sections (.text.* sections=0)" >&2
        exit 1
      fi
    fi

    # Verify OpenSSL trimming via defined symbols
    if [[ "${aar}" == openssl-* ]] && [ -n "${LLVM_NM}" ]; then
      defined_syms="$("${LLVM_NM}" --defined-only "${arm64_lib}" 2>/dev/null || true)"
      for forbidden in OSSL_QUIC_client_method DTLS_method WHIRLPOOL_Init ossl_ml_kem_ ossl_ml_dsa_ ossl_slh_dsa_ Camellia_encrypt SEED_encrypt ossl_aria_; do
        if echo "${defined_syms}" | grep -q "${forbidden}"; then
          echo "FAIL: Forbidden OpenSSL symbol matching '${forbidden}' found in ${arm64_lib}" >&2
          exit 1
        fi
      done
    fi
  done
done

echo ">>> Verifying OpenSSL configuration.h 32/64-bit guard"
grep -q "defined(__LP64__)" "${TMP_DIR}/openssl-${OPENSSL_VERSION}/prefab/modules/crypto/include/openssl/configuration.h" || {
  echo "FAIL: OpenSSL configuration.h missing __LP64__ guard" >&2
  exit 1
}

echo ">>> All ${#EXPECTED_AARS[@]} Prefab AARs verified successfully!"
ls -lh "${DIST_DIR}"/*.aar
