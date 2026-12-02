# snapcast-deps

Reproducible Android [Prefab](https://google.github.io/prefab/) native dependency `.aar` builds for [`capullo-tech/lib-snapcast-android`](https://github.com/capullo-tech/lib-snapcast-android).

## What this builds

All 8 native dependencies are compiled from upstream release tarballs in GitHub Actions across all 4 Android ABIs (`armeabi-v7a`, `arm64-v8a`, `x86`, `x86_64`) using pinned versions in [`versions.env`](versions.env):

- **NDK:** `25.1.8937393` (`ANDROID_API=23`, `ANDROID_STL=c++_static`)
- **Flags:** `-Os -ffunction-sections -fdata-sections -fPIC` (enabling `--gc-sections` and `--icf=all` dead-code elimination when linked into `libsnapcast_jni.so`)
- **OpenSSL 3.5 LTS (`3.5.10`):** Trimmed for TLS 1.2/1.3 + JWT signing/verification (excludes QUIC, DTLS, SSLv3/TLS 1.0/1.1, legacy/deprecated APIs, PQC algorithms, CMS/OCSP/CMP/TS/SRP/CT/Engine, and legacy ciphers).
- **Audio & Core libraries:** `boost` (header-only), `flac`, `ogg`, `vorbis`, `opus`, `soxr`, `oboe`.

## Publishing a new release

1. Update pinned versions in `versions.env`.
2. Push to `main` to run CI verification across all 4 ABIs.
3. Tag and push a release (`git tag v1.0.0 && git push origin v1.0.0`) to automatically attach all 8 `.aar` files and `SHA256SUMS.txt` to a public GitHub Release.

## Local build

```bash
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/25.1.8937393"
for abi in armeabi-v7a arm64-v8a x86 x86_64; do
  ./scripts/build_abi.sh "$abi"
done
./scripts/package_aars.sh
./scripts/verify_aars.sh
```

## License

The build and packaging scripts in this repository are licensed under the MIT License (see [`LICENSE`](LICENSE)). Each packaged upstream library remains subject to its own upstream license.
