#!/usr/bin/env bash
set -euo pipefail

if [[ $(id -u) -eq 0 ]]; then
  echo "Run this script as your regular user, not root; sudo is used for pacman." >&2
  exit 1
fi
if ! command -v pacman >/dev/null || [[ $(uname -m) != x86_64 ]]; then
  echo "This installer requires an x86_64 Arch Linux-based system such as CachyOS." >&2
  exit 1
fi

repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
tools_dir="${IMMICH_BUILD_TOOLS_DIR:-$HOME/.local/share/immich-build}"
flutter_dir="$tools_dir/flutter-3.35.7"
android_home="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}"
if [[ -n ${ANDROID_HOME:-} && -n ${ANDROID_SDK_ROOT:-} && $ANDROID_HOME != "$ANDROID_SDK_ROOT" ]]; then
  echo "ANDROID_HOME and ANDROID_SDK_ROOT point to different directories." >&2
  exit 1
fi

echo "Installing system packages with pacman (a full upgrade avoids partial upgrades)."
sudo pacman -Syu --needed \
  ca-certificates curl docker docker-buildx docker-compose git jdk17-openjdk \
  make unzip xz zip

export JAVA_HOME=/usr/lib/jvm/java-17-openjdk
export ANDROID_HOME="$android_home"
export ANDROID_SDK_ROOT="$android_home"
export PATH="$JAVA_HOME/bin:$flutter_dir/flutter/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"

work_dir=$(mktemp -d)
trap 'rm -rf -- "$work_dir"' EXIT

if [[ ! -x $flutter_dir/flutter/bin/flutter ]]; then
  if [[ -e $flutter_dir ]]; then
    echo "Incomplete Flutter installation at $flutter_dir; move it aside and retry." >&2
    exit 1
  fi
  echo "Downloading Flutter 3.35.7."
  curl -fL --retry 3 -o "$work_dir/flutter.tar.xz" \
    https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_3.35.7-stable.tar.xz
  echo "146df531f9ac6a11a918013c1a70faafc053d4811c8cb69a413fd70748d51c3d  $work_dir/flutter.tar.xz" | sha256sum -c -
  mkdir -p "$tools_dir" "$work_dir/flutter"
  tar -xJf "$work_dir/flutter.tar.xz" -C "$work_dir/flutter"
  mv "$work_dir/flutter" "$flutter_dir"
fi

if [[ ! -x $ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager ]]; then
  if [[ -e $ANDROID_HOME/cmdline-tools/latest ]]; then
    echo "Incomplete Android command-line tools at $ANDROID_HOME/cmdline-tools/latest; move them aside and retry." >&2
    exit 1
  fi
  echo "Downloading Android SDK command-line tools."
  curl -fL --retry 3 -o "$work_dir/android-tools.zip" \
    https://dl.google.com/android/repository/commandlinetools-linux-13114758_latest.zip
  echo "5fdcc763663eefb86a5b8879697aa6088b041e70  $work_dir/android-tools.zip" | sha1sum -c -
  unzip -q "$work_dir/android-tools.zip" -d "$work_dir/android"
  mkdir -p "$ANDROID_HOME/cmdline-tools"
  mv "$work_dir/android/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest"
fi

echo "Review and accept the Android SDK licenses to continue."
sdkmanager --sdk_root="$ANDROID_HOME" --licenses
sdkmanager --sdk_root="$ANDROID_HOME" \
  "platform-tools" "platforms;android-35" "build-tools;35.0.0" \
  "ndk;28.2.13676358" "cmake;3.22.1"

flutter --version
flutter precache --android
(cd "$repo_root/mobile" && flutter pub get)

printf '\nTo use these tools in your current shell, run:\n'
printf 'export JAVA_HOME=%q\n' "$JAVA_HOME"
printf 'export ANDROID_HOME=%q\n' "$ANDROID_HOME"
printf 'export ANDROID_SDK_ROOT=%q\n' "$ANDROID_HOME"
printf 'export PATH=%q:$PATH\n' "$JAVA_HOME/bin:$flutter_dir/flutter/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools"
printf '\nStart Docker with sudo systemctl enable --now docker, and ensure your user can access it.\n'
printf 'Then follow the build instructions in README.md. Release APK signing is configured separately.\n'
