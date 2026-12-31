#!/bin/bash
# 原地覆盖安装到 /Applications，保留通知 / 隐私授权
# 关键：不要先 rm -rf 整包再拷——macOS 会把删除整包识别为「卸载」，
# 清掉该 App 在 usernoted / TCC 里的授权条目，下次启动就重新弹权限框。
set -euo pipefail
cd "$(dirname "$0")"

APP="应用搭.app"

# 退出正在运行的实例（comm 为可执行名 UpdateRadar）
killall UpdateRadar 2>/dev/null || true

# ditto 合并覆盖，不删除旧包
ditto "$APP" "/Applications/$APP"

echo "✓ 已原地覆盖安装到 /Applications/$APP"
codesign --verify --deep --strict "/Applications/$APP" && echo "✓ 签名校验通过"
