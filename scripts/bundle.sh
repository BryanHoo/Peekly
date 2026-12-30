#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="Peekly"
SWIFT_PRODUCT="MSnip"
VERSION="0.6.1"
BUNDLE_ID="com.bryanhoo.Peekly"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
RES_DIR="$CONTENTS/Resources"

RELEASE=0
LOCAL_CERT=0
while [ $# -gt 0 ]; do
    case "$1" in
        --native)     shift ;;
        --arch)
            [ "${2:-}" = "arm64" ] || { echo "❌ --arch 仅支持 arm64" >&2; exit 1; }
            shift 2 ;;
        --release)    RELEASE=1; shift ;;
        --local-cert) LOCAL_CERT=1; shift ;;
        *)
            echo "❌ 未知参数: $1（支持 --native / --arch arm64 / --release / --local-cert）" >&2
            exit 1
            ;;
    esac
done
# 文案生成器和打包校验都在本机运行，使用原生 arm64 工具链。
if [ "$(uname -m)" != "arm64" ]; then
    echo "❌ 请在 Apple 芯片 Mac 的原生 arm64 环境中打包" >&2
    exit 1
fi
SIZE_LIMIT_KB=3686
MIN_MACOS="14.0"

# --release：用 Developer ID 证书签名并提交 Apple 公证（scripts/notarize.sh），证书或凭据缺失时在编译前就中断
if [ "$RELEASE" = "1" ]; then
    echo "==> 发版模式：检查 Developer ID 证书与公证凭据..."
    bash "$ROOT_DIR/scripts/notarize.sh" --check
fi

echo "==> [1/5] 运行单文件行数守门检查 (≤ 800 行)..."
OVER_LIMIT=0
while IFS= read -r file; do
    lines=$(wc -l < "$file" | tr -d ' ')
    if [ "$lines" -gt 800 ]; then
        echo "  ❌ 超出 800 行硬护栏: $file ($lines 行)"
        OVER_LIMIT=1
    fi
done < <(find Sources -name '*.swift')
if [ "$OVER_LIMIT" -ne 0 ]; then
    exit 1
fi
echo "  ✓ 所有 Swift 源文件均符合 ≤ 800 行护栏"

echo "==> [2/5] 构建 Release 二进制 (-Osize + 单单元 LLVM 优化 + 符号表裁剪)..."
# 生成的文案编号只在临时包内有效。
PACK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/msnip-package.XXXXXXXX")"
trap 'rm -rf "$PACK_DIR"' EXIT
swiftc -O -package-name MSnip -parse-as-library \
    scripts/pack-localizations.swift Sources/MSnipTests/LocalizationScanner.swift \
    Sources/MSnipCore/{Localization,CompactSort,IndexedStrings}.swift -o "$PACK_DIR/pack-localizations"
"$PACK_DIR/pack-localizations" "$PACK_DIR"
# 只在临时副本里合并应用和核心库，让发布构建能裁剪未使用的公开符号。
find "$PACK_DIR/Sources/MSnip" -name '*.swift' -exec sed -i '' '/^import MSnipCore$/d' {} +
cat Package.swift - > "$PACK_DIR/Package.swift" <<'SWIFT'
let app = package.targets.first { $0.name == "MSnip" }!
let core = package.targets.first { $0.name == "MSnipCore" }!
app.path = "Sources"
app.sources = ["MSnip", "MSnipCore"]
app.exclude = ["MSnipTests"]
app.dependencies = []
app.linkerSettings = (app.linkerSettings ?? []) + (core.linkerSettings ?? [])
package.products.removeAll { $0.name != "MSnip" }
package.targets = [app]
SWIFT
mkdir "$PACK_DIR/scripts"
cp -R scripts/longshot-replay "$PACK_DIR/scripts/"

# 原文压缩后直接放进只读段，省去 Base64 编码开销。主程序和宿主机验证包使用同一份数据。
L10N_LINK_FLAGS=(-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __msnip_l10n -Xlinker "$PACK_DIR/Source.lzma")
# 通过单 LLVM 单元合并、跨模块优化和仅导出 _main 缩小体积。
BUILD_FLAGS=(
    "${L10N_LINK_FLAGS[@]}"
    --package-path "$PACK_DIR"
    -c release --product "$SWIFT_PRODUCT"
    -Xswiftc -DMSNIP_INDEXED_LOCALIZATION
    -Xswiftc -Osize
    -Xswiftc -gnone
    # 只省略存储属性和枚举成员的反射名称，保留 SwiftUI 识别动态属性所需的字段信息。
    -Xswiftc -Xfrontend -Xswiftc -disable-reflection-names
    -Xswiftc -cross-module-optimization
    -Xswiftc -Xfrontend -Xswiftc -enable-single-module-llvm-emission
    # 把重复的 LLVM 指令序列与等价函数合并，并开启 Machine Outliner 二次扫描（arm64 可额外净减约 29 KB）。
    -Xswiftc -Xllvm -Xswiftc -ir-outliner
    -Xswiftc -Xllvm -Xswiftc -enable-linkonceodr-ir-outlining
    -Xswiftc -Xllvm -Xswiftc -enable-linkonceodr-outlining
    -Xswiftc -Xllvm -Xswiftc -enable-merge-functions
    -Xswiftc -Xllvm -Xswiftc -mergefunc-use-aliases
    -Xswiftc -Xllvm -Xswiftc -swiftmergefunc-threshold=1
    # 只在打包时禁用 LLVM 增量代码生成，避免沿用启用上述选项之前的目标文件。
    -Xswiftc -Xfrontend -Xswiftc -disable-incremental-llvm-codegen
    -Xswiftc -Xfrontend -Xswiftc -internalize-at-link
    -Xlinker -dead_strip
    -Xlinker -dead_strip_dylibs
    -Xlinker -x
    -Xlinker -exported_symbol -Xlinker _main
    # 不写函数起始表（LC_FUNCTION_STARTS，只供调试器与性能分析器在无符号时划分函数，运行时不读；
    # 崩溃符号化用 dSYM 不受影响），arm64 约省 33 KB
    -Xlinker -no_function_starts
    # ObjC 消息桩用精简版（每个 12 字节，默认快速版 32 字节；多一次取址，可忽略），arm64 约省 16 KB
    -Xlinker -objc_stubs_small
    # arm64 共用函数序言、尾声及 ObjC 类消息桩，合并相同的机器码。
    # 对长截图的逐帧核验，限制重复内联并合并分支中的公共计算。保留运行时检查。
    -Xswiftc -Xllvm -Xswiftc -homogeneous-prolog-epilog
    -Xswiftc -Xllvm -Xswiftc -enable-global-merge-func
    -Xswiftc -Xllvm -Xswiftc -enable-misched=false
    -Xswiftc -Xllvm -Xswiftc -enable-gvn-hoist
    -Xswiftc -Xllvm -Xswiftc -machine-outliner-reruns=2
    -Xswiftc -Xllvm -Xswiftc -tail-merge-size=1
    -Xswiftc -Xllvm -Xswiftc -inline-threshold=0
    -Xswiftc -Xllvm -Xswiftc -enable-gvn-sink
)
# 按当前工具链支持情况按需启用较新的 Swift 前端优化选项（兼容 Swift 6.2 CI 与 Swift 6.3 本机工具链）。
SWIFT_FRONTEND_HELP="$(swiftc -frontend -help-hidden 2>/dev/null || true)"
if [[ "$SWIFT_FRONTEND_HELP" == *"-enable-objc-msgsend-class-selector-stubs"* ]]; then
    BUILD_FLAGS+=(-Xswiftc -Xfrontend -Xswiftc -enable-objc-msgsend-class-selector-stubs)
fi
# 合并相同的运行时检查失败指令，保留越界、溢出等检查。
if [[ "$SWIFT_FRONTEND_HELP" == *"-mergeable-traps"* ]]; then
    BUILD_FLAGS+=(-Xswiftc -Xfrontend -Xswiftc -mergeable-traps)
fi
# 在 -Osize 下减少大型调用方的函数内联，避免把同一段机器码复制到多处。
if [[ "$SWIFT_FRONTEND_HELP" == *"-sil-inline-caller-benefit-reduction-factor"* ]]; then
    BUILD_FLAGS+=(-Xswiftc -Xfrontend -Xswiftc -sil-inline-caller-benefit-reduction-factor -Xswiftc -Xfrontend -Xswiftc 5)
fi
SDK_VER="$(xcrun --show-sdk-version 2>/dev/null || echo 15.0)"

swift build "${BUILD_FLAGS[@]}"
BUILT_SRC="$(swift build "${BUILD_FLAGS[@]}" --show-bin-path)/$SWIFT_PRODUCT"
rm -rf "$DIST_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"
FINAL_BIN="$DIST_DIR/${APP_NAME}_bin"
cp "$BUILT_SRC" "$FINAL_BIN"
/usr/bin/vtool -set-build-version macos "$MIN_MACOS" "$SDK_VER" -replace -output "$FINAL_BIN" "$FINAL_BIN" 2>/dev/null || true
BUILT_ARCHS="$(lipo -archs "$FINAL_BIN")"
if [ "$BUILT_ARCHS" != "arm64" ]; then
    echo "  ❌ 架构校验失败：期望 arm64，实际 $BUILT_ARCHS" >&2
    exit 1
fi
echo "  ✓ 已生成 arm64 二进制（最低 macOS ${MIN_MACOS}，SDK ${SDK_VER}）"

strip "$FINAL_BIN" 2>/dev/null || strip -x "$FINAL_BIN"
# 链式修正已经记录导入绑定，可去掉普通 strip 留下的重复符号表。
# 签名前逐项核对导入、导出和加载信息，避免把链接异常带进发布包。
if otool -l "$FINAL_BIN" | awk '$1 == "cmd" && $2 == "LC_DYLD_CHAINED_FIXUPS" { found = 1 } END { exit !found }'; then
    xcrun dyld_info -imports -exports "$FINAL_BIN" > "$PACK_DIR/dyld-before"
    strip -N "$FINAL_BIN"
    xcrun dyld_info -validate_only "$FINAL_BIN" > /dev/null
    xcrun dyld_info -imports -exports "$FINAL_BIN" > "$PACK_DIR/dyld-after"
    if ! cmp -s "$PACK_DIR/dyld-before" "$PACK_DIR/dyld-after"; then
        echo "  ❌ 裁剪符号表改变了动态链接信息" >&2
        exit 1
    fi
    echo "  ✓ 裁剪后已核对 dyld 的导入、导出和可加载性"
fi
cp "$FINAL_BIN" "$MACOS_DIR/$APP_NAME"
rm -f "$FINAL_BIN"
chmod +x "$MACOS_DIR/$APP_NAME"

# 核对链接、vtool 和 strip 后的实际段内容。
SOURCE_SECTION="$(otool -l "$MACOS_DIR/$APP_NAME" | awk '
    $1 == "sectname" { found = ($2 == "__msnip_l10n") }
    found && $1 == "segname" { found = ($2 == "__TEXT") }
    found && $1 == "size" { bytes = $2 }
    found && $1 == "offset" { print bytes, $2; found = 0 }
')"
if [[ ! "$SOURCE_SECTION" =~ ^(0x[0-9a-fA-F]+)[[:space:]]+([0-9]+)$ ]] ||
   ! dd if="$MACOS_DIR/$APP_NAME" bs=1 skip="${BASH_REMATCH[2]}" count="$((BASH_REMATCH[1]))" 2>/dev/null | cmp -s - "$PACK_DIR/Source.lzma"; then
    echo "  ❌ 主程序未完整嵌入简中文案" >&2
    exit 1
fi

echo "==> [3/5] 生成纯矢量调色板 PNG 应用图标 AppIcon.icns 并编译本地化文案..."
swift "$ROOT_DIR/scripts/generate-icon.swift" "$RES_DIR/AppIcon.icns"
# Resources/<语言>.lproj/*.strings 以 UTF-8 文本打包并去掉整行注释与空行：
# 二进制 plist 会把含「·」「…」等非 ASCII 字符的英文整串存成 UTF-16，反而比 UTF-8 文本大约 20%。
# 打包后再校验语法与条目数，与源文件不一致直接中断。
# 英文只装入与主程序配套的有序译文，繁体保留词组和整条译文，InfoPlist.strings 由系统读取。
for LPROJ in "$ROOT_DIR"/Resources/*.lproj; do
    LPROJ_DEST="$RES_DIR/$(basename "$LPROJ")"
    mkdir -p "$LPROJ_DEST"
    for STRINGS in "$LPROJ"/*.strings; do
        OUT="$LPROJ_DEST/$(basename "$STRINGS")"
        if [ "$STRINGS" = "$ROOT_DIR/Resources/en.lproj/Localizable.strings" ]; then
            cp "$PACK_DIR/Localizable.values.lzma" "$LPROJ_DEST/"
            continue
        fi
        sed -e '/^\/\*.*\*\/$/d' -e '/^[[:space:]]*$/d' "$STRINGS" > "$OUT"
        SRC_N="$(plutil -p "$STRINGS" 2>/dev/null | grep -c ' => ' || true)"
        OUT_N="$(plutil -p "$OUT" 2>/dev/null | grep -c ' => ' || true)"
        if ! plutil -lint -s "$OUT" || [ "$SRC_N" = "0" ] || [ "$SRC_N" != "$OUT_N" ]; then
            echo "  ❌ 本地化文件语法错误或条目丢失: $STRINGS ($SRC_N → $OUT_N)" >&2
            exit 1
        fi
        if [ "$(basename "$STRINGS")" = "Localizable.strings" ]; then
            compression_tool -encode -a lzma -i "$OUT" -o "$OUT.lzma"
            compression_tool -decode -a lzma -i "$OUT.lzma" -o "$OUT.check"
            if ! cmp -s "$OUT" "$OUT.check"; then
                echo "  ❌ 译文表 LZMA 压缩后无法还原: $STRINGS" >&2
                exit 1
            fi
            rm -f "$OUT" "$OUT.check"
        fi
    done
done
echo "  ✓ 已编译本地化资源: $(cd "$RES_DIR" && ls -d *.lproj | tr '\n' ' ')"

echo "==> [4/5] 写入 Info.plist 并签名..."
cat > "$CONTENTS/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
        <string>zh-Hant</string>
    </array>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleExecutable</key>
    <string>$APP_NAME</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>$MIN_MACOS</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <!-- 自定义中转的域名由用户在运行时填写，HTTP 不能只放行本机和局域网。 -->
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
        <!-- 列入此处的更新和公式资源域名不继承全局放行，继续使用默认 ATS 策略。 -->
        <key>NSExceptionDomains</key>
        <dict>
            <key>github.com</key>
            <dict>
                <key>NSIncludesSubdomains</key>
                <true/>
            </dict>
            <key>githubusercontent.com</key>
            <dict>
                <key>NSIncludesSubdomains</key>
                <true/>
            </dict>
            <key>cdn.jsdelivr.net</key>
            <dict/>
        </dict>
    </dict>
    <key>CFBundleURLTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>CFBundleURLName</key>
            <string>$BUNDLE_ID</string>
            <key>CFBundleURLSchemes</key>
            <array>
                <string>peekly</string>
                <string>msnip</string>
            </array>
        </dict>
    </array>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Peekly 需要屏幕录制权限以捕捉并冻结当前屏幕区域供你圈记和贴图。</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Peekly 仅在你主动开启「麦克风旁白」录屏时使用麦克风录制人声。</string>
</dict>
</plist>
EOF

# 在临时验证包中运行宿主机版本，不启动主应用，也不需要运行交叉编译出的可执行文件。
CHECK_CONTENTS="$PACK_DIR/Check.app/Contents"
mkdir -p "$CHECK_CONTENTS/MacOS"
cp "$CONTENTS/Info.plist" "$CHECK_CONTENTS/"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID.localization-check" "$CHECK_CONTENTS/Info.plist"
cp -R "$RES_DIR" "$CHECK_CONTENTS/Resources"
swiftc -Osize -package-name MSnip -parse-as-library -DMSNIP_INDEXED_LOCALIZATION \
    scripts/verify-localizations.swift "$PACK_DIR"/Sources/MSnipCore/{Localization,CompactSort,IndexedStrings,BundledLocalization}.swift \
    "${L10N_LINK_FLAGS[@]}" -o "$CHECK_CONTENTS/MacOS/$APP_NAME"
for LANGUAGE in zh-Hans zh-Hant en; do
    "$CHECK_CONTENTS/MacOS/$APP_NAME" "$LANGUAGE" -AppleLanguages "(\"$LANGUAGE\")"
done

ENTITLEMENTS="$ROOT_DIR/Resources/MSnip.entitlements"
if [ ! -f "$ENTITLEMENTS" ]; then
    echo "  ❌ 缺少签名权限声明文件: $ENTITLEMENTS" >&2
    exit 1
fi

if [ "$RELEASE" = "1" ]; then
    bash "$ROOT_DIR/scripts/notarize.sh" "$APP_BUNDLE"
elif [ "$LOCAL_CERT" = "1" ]; then
    SIGN_ID="${MSNIP_SIGN_IDENTITY:-}"
    if [ -z "$SIGN_ID" ]; then
        DETECTED_CERT="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Peekly Local Signer|MSnip Local Signer|Apple Development/ && !s {print $2; s=1}')"
        SIGN_ID="${DETECTED_CERT:--}"
    fi
    if [ "$SIGN_ID" != "-" ]; then
        echo "  ✓ 使用本机开发固定证书签名 ($SIGN_ID) — 仅限本机自用，升级免重授权限"
        codesign --force --options runtime --entitlements "$ENTITLEMENTS" --identifier "$BUNDLE_ID" --sign "$SIGN_ID" "$APP_BUNDLE"
    else
        echo "  ✓ 未找到本机开发证书，回退 ad-hoc 签名"
        codesign --force --options runtime --entitlements "$ENTITLEMENTS" --identifier "$BUNDLE_ID" --sign - "$APP_BUNDLE"
    fi
else
    # 公开发布（非 --release 公证）默认强制使用 ad-hoc 签名：严禁把仅本机信任的自签名证书 Peekly / MSnip Local Signer 签进分发包，
    # 否则其他 Mac 的 macOS TCC 校验不受信任根证书会永远失败，导致用户陷入「反复提示授权」死循环。
    echo "  ✓ 使用通用 ad-hoc 签名（可跨机器正常授权；本机开发免重授权限请走 scripts/install.sh --rebuild）"
    codesign --force --options runtime --entitlements "$ENTITLEMENTS" --identifier "$BUNDLE_ID" --sign - "$APP_BUNDLE"
    if codesign -dvvv "$APP_BUNDLE" 2>&1 | grep -Eq "Authority=(Peekly|MSnip) Local Signer"; then
        echo "  ❌ 守门拦截：公开发布包误含本机自签名证书 Peekly / MSnip Local Signer" >&2
        exit 1
    fi
fi

if ! codesign -d --entitlements - --xml "$APP_BUNDLE" 2>/dev/null | grep -q "com.apple.security.device.audio-input"; then
    echo "  ❌ 守门拦截：加固运行时缺少 com.apple.security.device.audio-input 权限声明，会导致无法申请麦克风权限" >&2
    exit 1
fi

# macOS 会在存在任一细分开关时忽略 NSAllowsArbitraryLoads，即使该开关设为 false。
if [ "$(plutil -extract NSAppTransportSecurity.NSAllowsArbitraryLoads raw -expect bool "$CONTENTS/Info.plist")" != true ] ||
   plutil -extract NSAppTransportSecurity raw "$CONTENTS/Info.plist" | grep -Eq '^NSAllows(LocalNetworking|ArbitraryLoadsForMedia|ArbitraryLoadsInWebContent)$'; then
    echo "  ❌ 打包后的应用会拦截用户配置的 HTTP 中转地址" >&2
    exit 1
fi

echo "==> [5/5] 校验体积红线并生成分发产物..."
APP_KB="$(du -sk "$APP_BUNDLE" | awk '{print $1}')"
if [ "$APP_KB" -gt "$SIZE_LIMIT_KB" ]; then
    echo "  ❌ App 体积超标: ${APP_KB} KB > ${SIZE_LIMIT_KB} KB" >&2
    du -sk "$CONTENTS"/* "$RES_DIR"/* 2>/dev/null | sort -n >&2 || true
    size -l -m "$MACOS_DIR/$APP_NAME" 2>/dev/null | grep -E "^Segment |total" >&2 || true
    exit 1
fi

ZIP_PATH=""
if [ "$LOCAL_CERT" = "0" ]; then
    ZIP_PATH="$DIST_DIR/${APP_NAME}-v${VERSION}-macOS-arm64.zip"
    ditto -c -k --keepParent "$APP_BUNDLE" "$ZIP_PATH"
fi

echo ""
echo "=========================================="
echo "✅ 打包完成！"
echo "  App 路径: $APP_BUNDLE"
echo "  二进制架构: $(file "$MACOS_DIR/$APP_NAME" | sed 's/.*: //')"
echo "  图标大小: $(du -sh "$RES_DIR/AppIcon.icns" | awk '{print $1}')"
echo "  App 总大小: $(du -sh "$APP_BUNDLE" | awk '{print $1}') (${APP_KB} KB ≤ ${SIZE_LIMIT_KB} KB)"
if [ -n "$ZIP_PATH" ]; then
    echo "  Zip 包大小: $(du -sh "$ZIP_PATH" | awk '{print $1}') ($(basename "$ZIP_PATH"))"
    echo "  Zip SHA256: $(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
else
    echo "  本机自用模式（--local-cert）：已跳过生成公开分发 Zip，防止本机自签名证书外泄"
fi
echo "=========================================="
if [ "$RELEASE" = "1" ]; then
    echo "  已用 Developer ID 签名并完成 Apple 公证与盖章"
fi
