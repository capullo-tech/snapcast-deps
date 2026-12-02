#!/usr/bin/env bash
set -euo pipefail

# Package staged per-ABI static libraries + Boost headers into Android Prefab AARs.
# Usage: ./scripts/package_aars.sh [stage_root] [dist_dir]

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../versions.env
source "${REPO_ROOT}/versions.env"

STAGE_ROOT="$(realpath -m "${1:-${REPO_ROOT}/build/stage}")"
DIST_DIR="$(realpath -m "${2:-${REPO_ROOT}/dist}")"
DOWNLOAD_DIR="${REPO_ROOT}/downloads"
PKG_WORK="${REPO_ROOT}/build/package"

ABIS=(armeabi-v7a arm64-v8a x86 x86_64)
NDK_MAJOR="${NDK_VERSION%%.*}"

rm -rf "${PKG_WORK}" "${DIST_DIR}"
mkdir -p "${PKG_WORK}" "${DIST_DIR}" "${DOWNLOAD_DIR}"

for abi in "${ABIS[@]}"; do
  if [ ! -d "${STAGE_ROOT}/${abi}/usr/local/lib" ]; then
    echo "Missing staged output for ABI ${abi} at ${STAGE_ROOT}/${abi}/usr/local/lib" >&2
    exit 1
  fi
done

write_manifest() {
  local dest="$1"
  local pkg="$2"
  cat > "${dest}" <<EOF
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="tech.capullo.snapcast_deps.${pkg}"
    android:versionCode="1"
    android:versionName="1.0">
    <uses-sdk android:minSdkVersion="${ANDROID_API}" android:targetSdkVersion="35"/>
</manifest>
EOF
}

write_prefab_json() {
  local dest="$1"
  local name="$2"
  local version="$3"
  cat > "${dest}" <<EOF
{
  "schema_version": 1,
  "name": "${name}",
  "version": "${version}",
  "dependencies": []
}
EOF
}

write_module_json() {
  local dest="$1"
  cat > "${dest}" <<EOF
{
  "export_libraries": [],
  "library_name": null,
  "android": {
    "export_libraries": [],
    "library_name": null
  }
}
EOF
}

write_abi_json() {
  local dest="$1"
  local abi="$2"
  local stl="$3"
  cat > "${dest}" <<EOF
{"abi":"${abi}","api":${ANDROID_API},"ndk":${NDK_MAJOR},"stl":"${stl}"}
EOF
}

zip_aar() {
  local src_dir="$1"
  local out_aar="$2"
  (
    cd "${src_dir}"
    # Deterministic file ordering and max compression
    find . -mindepth 1 | sed 's|^\./||' | LC_ALL=C sort | zip -X -9 -q "${out_aar}" -@
  )
  echo "  -> $(basename "${out_aar}") ($(du -h "${out_aar}" | cut -f1))"
}

package_single_lib() {
  local name="$1"
  local version="$2"
  local src_lib="$3"
  local dst_lib="$4"
  local include_rel="$5"
  local stl="$6"

  echo ">>> Packaging ${name}-${version}.aar"
  local aar_dir="${PKG_WORK}/${name}"
  local mod_dir="${aar_dir}/prefab/modules/${name}"
  mkdir -p "${mod_dir}/include" "${mod_dir}/libs"

  write_manifest "${aar_dir}/AndroidManifest.xml" "${name}"
  write_prefab_json "${aar_dir}/prefab/prefab.json" "${name}" "${version}"
  write_module_json "${mod_dir}/module.json"

  local ref_include="${STAGE_ROOT}/arm64-v8a/usr/local/include/${include_rel}"
  if [ -d "${ref_include}" ]; then
    cp -R "${ref_include}" "${mod_dir}/include/"
  elif [ -f "${ref_include}" ]; then
    cp "${ref_include}" "${mod_dir}/include/"
  else
    echo "Missing include path ${ref_include}" >&2
    exit 1
  fi

  for abi in "${ABIS[@]}"; do
    local abi_dir="${mod_dir}/libs/android.${abi}"
    mkdir -p "${abi_dir}"
    cp "${STAGE_ROOT}/${abi}/usr/local/lib/${src_lib}" "${abi_dir}/${dst_lib}"
    write_abi_json "${abi_dir}/abi.json" "${abi}" "${stl}"
  done

  zip_aar "${aar_dir}" "${DIST_DIR}/${name}-${version}.aar"
}

package_openssl() {
  echo ">>> Packaging openssl-${OPENSSL_VERSION}.aar"
  local aar_dir="${PKG_WORK}/openssl"
  mkdir -p "${aar_dir}/prefab/modules"

  write_manifest "${aar_dir}/AndroidManifest.xml" "openssl"
  write_prefab_json "${aar_dir}/prefab/prefab.json" "openssl" "${OPENSSL_VERSION}"

  for mod in crypto ssl; do
    local mod_dir="${aar_dir}/prefab/modules/${mod}"
    mkdir -p "${mod_dir}/include" "${mod_dir}/libs"
    write_module_json "${mod_dir}/module.json"

    # Note: OpenSSL generates ABI-specific configuration.h (e.g., THIRTY_TWO_BIT vs SIXTY_FOUR_BIT).
    # Place ABI-specific headers inside libs/android.<abi>/include? No — Prefab schema v1 uses
    # module-level include/. Patch configuration.h with __LP64__ guard so one header works for all 4 ABIs!
    cp -R "${STAGE_ROOT}/arm64-v8a/usr/local/include/openssl" "${mod_dir}/include/"
    python3 - "${mod_dir}/include/openssl/configuration.h" <<'PYEOF'
import sys, re

path = sys.argv[1]
with open(path, "r", encoding="utf-8") as f:
    text = f.read()

# Replace 64-bit hardcoded BN/RC4 macros with architecture-portable guards
# so a single Prefab module include/ works for both 32-bit (armeabi-v7a, x86) and 64-bit (arm64-v8a, x86_64).
text = re.sub(
    r"#\s*define\s+SIXTY_FOUR_BIT_LONG\b",
    "# if defined(__LP64__)\n#  define SIXTY_FOUR_BIT_LONG\n# else\n#  define THIRTY_TWO_BIT\n# endif",
    text,
)
text = re.sub(
    r"#\s*undef\s+THIRTY_TWO_BIT\b",
    "/* THIRTY_TWO_BIT selected above for 32-bit ABIs */",
    text,
)
text = re.sub(
    r"#\s*define\s+OPENSSL_CONFIGURED_API\b",
    "# define OPENSSL_CONFIGURED_API",
    text,
)
with open(path, "w", encoding="utf-8") as f:
    f.write(text)
PYEOF

    for abi in "${ABIS[@]}"; do
      local abi_dir="${mod_dir}/libs/android.${abi}"
      mkdir -p "${abi_dir}"
      cp "${STAGE_ROOT}/${abi}/usr/local/lib/lib${mod}.a" "${abi_dir}/lib${mod}.a"
      write_abi_json "${abi_dir}/abi.json" "${abi}" "none"
    done
  done

  zip_aar "${aar_dir}" "${DIST_DIR}/openssl-${OPENSSL_VERSION}.aar"
}

package_boost() {
  echo ">>> Packaging boost-${BOOST_VERSION}.aar (header-only)"
  local archive="${DOWNLOAD_DIR}/boost-${BOOST_VERSION}-b2-nodocs.tar.xz"
  if [ ! -f "${archive}" ]; then
    echo ">>> Downloading Boost ${BOOST_VERSION}..."
    curl -fsSL --retry 5 --retry-delay 2 -o "${archive}.part" "${BOOST_URL}"
    mv "${archive}.part" "${archive}"
  fi

  local aar_dir="${PKG_WORK}/boost"
  local mod_dir="${aar_dir}/prefab/modules/boost"
  mkdir -p "${mod_dir}/include" "${mod_dir}/libs"

  write_manifest "${aar_dir}/AndroidManifest.xml" "boost"
  write_prefab_json "${aar_dir}/prefab/prefab.json" "boost" "${BOOST_VERSION}"
  write_module_json "${mod_dir}/module.json"

  tar -xf "${archive}" -C "${mod_dir}/include" --strip-components=1 "boost-${BOOST_VERSION}/boost"

  zip_aar "${aar_dir}" "${DIST_DIR}/boost-${BOOST_VERSION}.aar"
}

package_single_lib "ogg"    "${OGG_VERSION}"    "libogg.a"    "libogg.a"    "ogg"    "none"
package_single_lib "vorbis" "${VORBIS_VERSION}" "libvorbis.a" "libvorbis.a" "vorbis" "none"
package_single_lib "flac"   "${FLAC_VERSION}"   "libFLAC.a"   "libflac.a"   "FLAC"   "none"
package_single_lib "opus"   "${OPUS_VERSION}"   "libopus.a"   "libopus.a"   "opus"   "none"
package_single_lib "soxr"   "${SOXR_VERSION}"   "libsoxr.a"   "libsoxr.a"   "soxr.h" "none"
package_single_lib "oboe"   "${OBOE_VERSION}"   "liboboe.a"   "liboboe.a"   "oboe"   "${ANDROID_STL}"
package_openssl
package_boost

echo ">>> Generating SHA256SUMS.txt"
(
  cd "${DIST_DIR}"
  LC_ALL=C sha256sum *.aar > SHA256SUMS.txt
)
cat "${DIST_DIR}/SHA256SUMS.txt"
