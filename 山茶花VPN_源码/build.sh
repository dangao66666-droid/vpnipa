#!/bin/bash
# 在 macOS 上打包山茶花 IPA
# 用法: ./build.sh [TEAM_ID]
set -e

TEAM_ID=${1:-}
cd "$(dirname "$0")"

echo "==> 生成 Xcode 工程"
which xcodegen >/dev/null 2>&1 || { echo "缺 xcodegen: brew install xcodegen"; exit 1; }
xcodegen generate

if [ -z "$TEAM_ID" ]; then
  echo "未传 TEAM_ID，用工程里已选的签名（Xcode 里手动选一次也可以）"
else
  echo "==> 写入 TEAM_ID=$TEAM_ID"
  /usr/libexec/PlistBuddy -c "Set :Attributes:TargetAttributes:山茶花:DevelopmentTeam $TEAM_ID" ShanChaHua.xcodeproj/project.pbxproj 2>/dev/null || true
fi

echo "==> archive"
xcodebuild -project ShanChaHua.xcodeproj -scheme 山茶花 \
  -configuration Release -sdk iphoneos -destination "generic/platform=iOS" \
  -archivePath build/ShanChaHua.xcarchive archive

echo "==> export ipa"
xcodebuild -exportArchive \
  -archivePath build/ShanChaHua.xcarchive \
  -exportOptionsPlist exportOptions.plist \
  -exportPath build/ipa

ls -l build/ipa
echo "IPA 在 build/ipa/"
