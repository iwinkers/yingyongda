#!/bin/bash
# 编译并打包 应用搭.app
set -euo pipefail
cd "$(dirname "$0")"

CONFIG="${1:-release}"
APP="应用搭.app"

echo "▸ 编译 ($CONFIG)…"
# --disable-sandbox：SPM 沙盒会拦截平台路径的 swift-plugin-server（exec 报 Operation not permitted，
# 导致 SwiftUI 的 @State 等宏找不到实现），关闭沙盒后宏插件在进程内正常加载。
swift build -c "$CONFIG" --product UpdateRadar --disable-sandbox

BIN_PATH="$(swift build -c "$CONFIG" --product UpdateRadar --show-bin-path --disable-sandbox)/UpdateRadar"
if [ ! -f "$BIN_PATH" ]; then
  echo "✗ 未找到编译产物：$BIN_PATH"
  exit 1
fi

echo "▸ 组装 App 包…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_PATH" "$APP/Contents/MacOS/UpdateRadar"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# 深浅色双外观图标：从 Resources/AppIcon.icon 重新编译（需要 Xcode 的 actool），失败则用已生成的 Assets.car
ACTOOL="/Applications/Xcode.app/Contents/Developer/usr/bin/actool"
if [ -x "$ACTOOL" ] && [ -d Resources/AppIcon.icon ]; then
  echo "▸ 编译图标资源（浅色 / 深色两套）…"
  rm -rf "$(pwd)/build/caricon" && mkdir -p "$(pwd)/build/caricon"
  if "$ACTOOL" --output-format human-readable-text --app-icon AppIcon \
      --output-partial-info-plist "$(pwd)/build/caricon/partial.plist" \
      --compile "$(pwd)/build/caricon" "$(pwd)/Resources/AppIcon.icon" \
      --platform macosx --minimum-deployment-target 14.0 >/dev/null 2>&1 \
     && [ -f "$(pwd)/build/caricon/Assets.car" ]; then
    cp "$(pwd)/build/caricon/Assets.car" "$APP/Contents/Resources/Assets.car"
    cp "$(pwd)/build/caricon/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
  else
    echo "  ! actool 编译失败，改用 Resources 里预生成的图标资源"
  fi
fi
if [ ! -f "$APP/Contents/Resources/Assets.car" ] && [ -f Resources/Assets.car ]; then
  cp Resources/Assets.car "$APP/Contents/Resources/Assets.car"
fi
if [ ! -f "$APP/Contents/Resources/AppIcon.icns" ] && [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi
# 名称旁的品牌图标：浅/深两套 PNG，随系统外观切换
if [ -f Resources/AppIcon.icon/Assets/icon-light.png ]; then
  cp Resources/AppIcon.icon/Assets/icon-light.png "$APP/Contents/Resources/AppIconLight.png"
fi
if [ -f Resources/AppIcon.icon/Assets/icon-dark.png ]; then
  cp Resources/AppIcon.icon/Assets/icon-dark.png "$APP/Contents/Resources/AppIconDark.png"
fi

printf 'APPL????' > "$APP/Contents/PkgInfo"

# 用固定的开发者证书签名：ad-hoc 签名的 cdhash 每次构建都变，macOS 会当成新 App，
# 文件夹（桌面 / 文稿 / 下载）等隐私授权每次更新后都要重新确认。
# 换成 Apple Development 证书后，TCC 认的是「标识 + 团队」，重装不再重复询问。
SIGN_ID="${RADAR_SIGN_ID:-Apple Development: iwinkers@icloud.com (6UDYWU594S)}"
if security find-identity -v -p codesigning 2>/dev/null | grep -qF "$SIGN_ID"; then
  echo "▸ 签名（${SIGN_ID}）…"
  codesign --force --deep --sign "$SIGN_ID" "$APP" 2>&1 | sed 's/^/  /'
else
  echo "▸ 签名（ad-hoc，未找到开发者证书）…"
  codesign --force --deep --sign - "$APP" 2>&1 | sed 's/^/  /'
fi

echo "✓ 打包完成：$(pwd)/$APP"
