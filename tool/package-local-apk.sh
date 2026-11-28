#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
root="$PWD"
flutter_bin="$(tool/flutter-bin.sh)"
version_build="$(sed -nE 's/^version: ([0-9]+\.[0-9]+\.[0-9]+\+[0-9]+)$/\1/p' app/pubspec.yaml)"
if [[ -z "$version_build" ]]; then
  echo "Expected version: X.Y.Z+N in app/pubspec.yaml" >&2
  exit 1
fi

cd app
"$flutter_bin/flutter" build apk --release --target-platform android-arm,android-arm64 \
  --split-debug-info=build/symbols --android-project-arg=appIdSuffix=.local \
  --dart-define=HERDR_USE_UPSTREAM_HOST=true

dist="$root/local/builds/$version_build"
apk="herdr-mobile-${version_build%+*}.apk"
build_apk="build/app/outputs/flutter-apk/app-release.apk"
sdk="$(sed -n 's/^sdk\.dir=//p' android/local.properties)"
signers=("$sdk"/build-tools/*/apksigner)
signer="${signers[${#signers[@]}-1]}"
certificate="$("$signer" verify --print-certs "$build_apk" | sed -n 's/^Signer #1 certificate SHA-256 digest: //p')"
if [[ "$certificate" != "3b0d153ce3c6c80e03aebe2ab28e34ef416e3d9b4e85fff112188c5f7ae4f5de" ]]; then
  echo "The signer differs from the installed personal APK. Use its original keystore." >&2
  exit 1
fi
mkdir -p "$dist"
cp "$build_apk" "$dist/$apk"
cd "$dist"
shasum -a 256 "$apk" > SHA256SUMS
shasum -a 256 -c SHA256SUMS
printf '%s\n' "$dist/$apk" "$dist/SHA256SUMS"
