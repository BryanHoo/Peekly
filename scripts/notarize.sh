#!/usr/bin/env bash
# 发版签名：用 Developer ID Application 证书签名（加固运行时 + 安全时间戳），提交 Apple 公证，
# 把公证票据盖章进 App，最后用 Gatekeeper 复核。由 bundle.sh --release 调用，也可单独运行。
#
# 用法：
#   bash scripts/notarize.sh <Peekly.app>   # 签名、公证、盖章、校验
#   bash scripts/notarize.sh --check       # 只检查证书与公证凭据是否就绪
#
# 证书：MSNIP_SIGN_IDENTITY（证书全名或 SHA-1；省略时用钥匙串里第一张 Developer ID Application 证书）
# 公证凭据（任选一组）：
#   MSNIP_NOTARY_PROFILE=<名称>                       本机用 xcrun notarytool store-credentials 存进钥匙串的凭据
#   APPLE_ID + APPLE_PASSWORD + APPLE_TEAM_ID         GitHub Actions 使用的 Apple 账户、App 专用密码、团队 ID
#   MSNIP_NOTARY_KEY=<AuthKey_XXX.p8 路径>            App Store Connect API Key
#     + MSNIP_NOTARY_KEY_ID=<Key ID> + MSNIP_NOTARY_ISSUER=<Issuer ID>
# 完整配置步骤见 docs/RELEASING.md。
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ENTITLEMENTS="$ROOT_DIR/Resources/MSnip.entitlements"

fail() {
    echo "  ❌ $*" >&2
    exit 1
}

resolve_identity() {
    local wanted="${MSNIP_SIGN_IDENTITY:-Developer ID Application:}"
    local line
    line="$(security find-identity -v -p codesigning 2>/dev/null | grep -F -- "$wanted" | head -n 1 || true)"
    [ -n "$line" ] || fail "钥匙串里找不到 Developer ID Application 证书${MSNIP_SIGN_IDENTITY:+（MSNIP_SIGN_IDENTITY=${MSNIP_SIGN_IDENTITY}）}"
    [[ "$line" == *'"Developer ID Application:'* ]] || fail "发版必须用 Developer ID Application 证书，当前匹配到的是：$(sed 's/.*"\(.*\)".*/\1/' <<<"$line")"
    # 用 SHA-1 指纹签名：钥匙串里有同名证书（例如续期后新旧两张）时不会报「ambiguous」
    awk '{print $2}' <<<"$line"
}

resolve_notary_args() {
    if [ -n "${MSNIP_NOTARY_PROFILE:-}" ]; then
        NOTARY_ARGS=(--keychain-profile "$MSNIP_NOTARY_PROFILE")
    elif [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_PASSWORD:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ]; then
        NOTARY_ARGS=(--apple-id "$APPLE_ID" --password "$APPLE_PASSWORD" --team-id "$APPLE_TEAM_ID")
    elif [ -n "${MSNIP_NOTARY_KEY:-}" ] && [ -n "${MSNIP_NOTARY_KEY_ID:-}" ] && [ -n "${MSNIP_NOTARY_ISSUER:-}" ]; then
        [ -f "$MSNIP_NOTARY_KEY" ] || fail "MSNIP_NOTARY_KEY 指向的 API Key 文件不存在"
        NOTARY_ARGS=(--key "$MSNIP_NOTARY_KEY" --key-id "$MSNIP_NOTARY_KEY_ID" --issuer "$MSNIP_NOTARY_ISSUER")
    else
        fail "缺少公证凭据：设置 MSNIP_NOTARY_PROFILE、Apple 账户凭据或 App Store Connect API Key"
    fi
}

check_tools() {
    xcrun --find notarytool >/dev/null 2>&1 || fail "找不到 notarytool（需要 Xcode 13+ 或对应版本的 Command Line Tools）"
    xcrun --find stapler >/dev/null 2>&1 || fail "找不到 stapler"
}

json_field() {
    plutil -extract "$1" raw -o - - <<<"$2" 2>/dev/null || true
}

if [ "${1:-}" = "--check" ]; then
    check_tools
    IDENTITY="$(resolve_identity)" || exit 1
    resolve_notary_args
    echo "  ✓ 发版签名就绪：Developer ID 证书 ${IDENTITY:0:8}…，公证凭据已配置"
    exit 0
fi

APP="${1:-}"
[ -n "$APP" ] && [ -d "$APP" ] || fail "用法：bash scripts/notarize.sh <Peekly.app> | --check"

BUNDLE_ID="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Contents/Info.plist")"
check_tools
IDENTITY="$(resolve_identity)" || exit 1
resolve_notary_args

echo "  ✓ Developer ID 签名（加固运行时 + 安全时间戳）"
[ -f "$ENTITLEMENTS" ] || fail "缺少签名权限声明文件：$ENTITLEMENTS"
# MSnip 只有一个可执行文件、不含内嵌框架，直接签整个 App 即可，不用 Apple 不推荐的 --deep。
# 加固运行时开启后，MP4 麦克风旁白必须声明 com.apple.security.device.audio-input，否则系统会静默拒绝麦克风授权请求。
codesign --force --options runtime --entitlements "$ENTITLEMENTS" --timestamp --identifier "$BUNDLE_ID" --sign "$IDENTITY" "$APP"
codesign --verify --strict --deep "$APP" || fail "签名校验失败"
SIGN_INFO="$(codesign -dvv "$APP" 2>&1)"
grep -q '^CodeDirectory .*flags=.*runtime' <<<"$SIGN_INFO" || fail "签名未启用加固运行时"
grep -q '^Timestamp=' <<<"$SIGN_INFO" || fail "签名缺少安全时间戳（需要能访问 Apple 时间戳服务器）"
grep -q '^Authority=Developer ID Application:' <<<"$SIGN_INFO" || fail "签名证书不是 Developer ID Application"
codesign -d --entitlements - --xml "$APP" 2>/dev/null | grep -q 'com.apple.security.device.audio-input' || fail "签名缺少麦克风 audio-input entitlement"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT
UPLOAD_ZIP="$WORK_DIR/notarize-upload.zip"
ditto -c -k --keepParent "$APP" "$UPLOAD_ZIP"

echo "  ⏳ 提交 Apple 公证并等待结果（通常 1–10 分钟）..."
RESULT="$(xcrun notarytool submit "$UPLOAD_ZIP" "${NOTARY_ARGS[@]}" --wait --output-format json 2>"$WORK_DIR/notarytool.err" || true)"
STATUS="$(json_field status "$RESULT")"
SUBMISSION_ID="$(json_field id "$RESULT")"
if [ "$STATUS" != "Accepted" ]; then
    echo "  ❌ 公证未通过：${STATUS:-提交失败}${SUBMISSION_ID:+（submission ${SUBMISSION_ID}）}" >&2
    if [ -n "$SUBMISSION_ID" ]; then
        echo "  ── Apple 公证日志 ──" >&2
        xcrun notarytool log "$SUBMISSION_ID" "${NOTARY_ARGS[@]}" >&2 || true
    else
        cat "$WORK_DIR/notarytool.err" >&2
        echo "$RESULT" >&2
    fi
    exit 1
fi
echo "  ✓ 公证通过（submission ${SUBMISSION_ID}）"

# 盖章把公证票据写进 App，用户离线首次打开也能通过 Gatekeeper
xcrun stapler staple -q "$APP" || fail "公证票据盖章失败"
xcrun stapler validate -q "$APP" || fail "公证票据校验失败"

GATEKEEPER="$(spctl --assess --type execute -vv "$APP" 2>&1 || true)"
if ! grep -q 'source=Notarized Developer ID' <<<"$GATEKEEPER"; then
    echo "$GATEKEEPER" >&2
    fail "Gatekeeper 复核未通过"
fi
echo "  ✓ 已盖章，Gatekeeper 复核通过（Notarized Developer ID）"
