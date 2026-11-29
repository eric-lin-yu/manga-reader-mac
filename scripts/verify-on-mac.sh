#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
echo "[Environment]"
sw_vers
xcodebuild -version
echo "[Architecture]"
uname -m
if [[ "$(uname -m)" != "x86_64" ]]; then
  echo "此 MVP 目前僅針對 Intel Mac (x86_64)，已停止驗證。" >&2
  exit 2
fi

echo "[Project settings]"
xcodebuild -project MangaReaderMac.xcodeproj -scheme MangaReaderMac -showBuildSettings | /usr/bin/grep -E ' (ARCHS|MACOSX_DEPLOYMENT_TARGET|SWIFT_VERSION) = '

echo "[Build]"
xcodebuild -project MangaReaderMac.xcodeproj \
  -scheme MangaReaderMac \
  -configuration Debug \
  -sdk macosx \
  -arch x86_64 \
  -derivedDataPath "${TMPDIR:-/tmp/}MangaReaderMacVerification" \
  CODE_SIGNING_ALLOWED=NO \
  build 2>&1 | /usr/bin/tee build-verification.log

echo "完成：編譯成功。請再由 Xcode 執行 GUI／資料夾／圖片驗收。"
