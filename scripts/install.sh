#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="Peekly"
BUNDLE_ID="com.bryanhoo.Peekly"
SRC_APP="$ROOT_DIR/dist/$APP_NAME.app"
DEST_APP="/Applications/$APP_NAME.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# 改名之前的应用可能还在录屏，避免强制中断或让新旧实例同时写入历史。
if pgrep -x MSnip >/dev/null; then
    echo "请先退出旧版 MSnip 后重新安装。" >&2
    exit 1
fi
if [ "${1:-}" = "--rebuild" ] || [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$SRC_APP/Contents/Info.plist" 2>/dev/null || true)" != "$BUNDLE_ID" ]; then
    echo "==> 构建最新本机 Release 应用包..."
    bash "$ROOT_DIR/scripts/bundle.sh" --local-cert
fi

OLD_CDHASH=""
if [ -d "$DEST_APP" ]; then
    OLD_CDHASH="$(codesign -dvvv "$DEST_APP" 2>&1 | awk -F= '/^CDHash=/ && !s {print $2; s=1}')"
fi
NEW_SIG_INFO="$(codesign -dvvv "$SRC_APP" 2>&1 || true)"
NEW_CDHASH="$(echo "$NEW_SIG_INFO" | awk -F= '/^CDHash=/ && !s {print $2; s=1}')"
IS_ADHOC="$(echo "$NEW_SIG_INFO" | grep -c '^Signature=adhoc' || true)"

echo "==> 停止正在运行的旧 $APP_NAME 实例..."
pkill -x "$APP_NAME" 2>/dev/null || true
sleep 0.3

# 若使用临时 adhoc 签名且二进制哈希已变更，自动清理失效的僵尸 TCC 记录，避免系统设置残留假开启开关导致无法拖入
if [ "$IS_ADHOC" -gt 0 ] && [ -n "$OLD_CDHASH" ] && [ "$OLD_CDHASH" != "$NEW_CDHASH" ]; then
    echo "==> 检测到临时签名二进制更新，正在清理旧版失效的僵尸权限缓存..."
    tccutil reset ScreenCapture "$BUNDLE_ID" 2>/dev/null || true
    tccutil reset Accessibility "$BUNDLE_ID" 2>/dev/null || true
    tccutil reset Microphone "$BUNDLE_ID" 2>/dev/null || true
fi

echo "==> 安装至 ${DEST_APP} 并清理构建目录重复副本..."
rm -rf "$DEST_APP"
ditto "$SRC_APP" "$DEST_APP"
xattr -cr "$DEST_APP" 2>/dev/null || true

# 移除 dist/Peekly.app 防止 LaunchServices / 系统设置将权限绑定到编译临时目录
"$LSREGISTER" -u "$SRC_APP" 2>/dev/null || true
rm -rf "$SRC_APP"
touch "$DEST_APP"
"$LSREGISTER" -f "$DEST_APP" 2>/dev/null || true

echo "==> 启动 ${DEST_APP} ..."
open "$DEST_APP"

echo "✅ 已安装并启动：${DEST_APP}"
if [ "$IS_ADHOC" -gt 0 ]; then
    echo "💡 提示：日常使用或重启电脑不会掉权限；若后续你经常重新编译源码，可运行一次 'bash scripts/setup-cert.sh' 生成本机固定证书，此后重编升级也永久免重授权限。"
fi
