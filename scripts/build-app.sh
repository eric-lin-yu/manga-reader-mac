#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
build_dir="$(mktemp -d "${TMPDIR:-/tmp}/MangaReaderMac-build.XXXXXXXX")"
trap 'rm -rf "$build_dir"' EXIT

xcodebuild -project MangaReaderMac.xcodeproj \
  -scheme MangaReaderMac \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$build_dir" \
  CODE_SIGN_IDENTITY=- \
  build

app_name=MangaReaderMac.app
built_app="$build_dir/Build/Products/Release/$app_name"
/usr/bin/codesign --verify --strict "$built_app"
mkdir -p "./$app_name"
/usr/bin/rsync -a --delete "$built_app/" "./$app_name/"
# Finder can attach its own metadata to the installed app bundle.
/usr/bin/codesign --verify "./$app_name"
printf '可從 Finder 雙擊開啟：%s/%s\n' "$PWD" "$app_name"
