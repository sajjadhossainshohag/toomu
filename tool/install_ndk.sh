#!/usr/bin/env bash
# CI: installs the Android NDK version Flutter builds plugins with, before Gradle runs.
# The Android Gradle plugin downloads a missing NDK itself, but a broken download then fails the whole build
# ("Error reading Zip content ... Archive is not a ZIP archive"); here a failed download is removed and tried again.
set -euo pipefail

flutter_root="$(flutter --version --machine | python3 -c 'import json, sys; print(json.load(sys.stdin)["flutterRoot"])')"
extension="$flutter_root/packages/flutter_tools/gradle/src/main/kotlin/FlutterExtension.kt"
ndk="$(sed -n 's/.*val ndkVersion: String = "\([^"]*\)".*/\1/p' "$extension")"
if [ -z "$ndk" ]; then
  echo "::warning::No ndkVersion in $extension; Gradle will install the NDK itself."
  exit 0
fi

sdk="${ANDROID_SDK_ROOT:-${ANDROID_HOME:?ANDROID_HOME is not set}}"
if [ -f "$sdk/ndk/$ndk/source.properties" ]; then
  echo "NDK $ndk is already installed."
  exit 0
fi

sdkmanager="$sdk/cmdline-tools/latest/bin/sdkmanager"
for attempt in 1 2 3; do
  rm -rf "$sdk/ndk/$ndk"
  # (yes accepts the license; fed this way, its broken pipe doesn't count as a failure under pipefail.)
  if "$sdkmanager" --install "ndk;$ndk" > /dev/null < <(yes 2> /dev/null) && [ -f "$sdk/ndk/$ndk/source.properties" ]; then
    echo "NDK $ndk installed."
    exit 0
  fi
  echo "NDK $ndk download failed (attempt $attempt of 3)." >&2
  sleep $((attempt * 15))
done
exit 1
