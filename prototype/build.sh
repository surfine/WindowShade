#!/bin/bash
# 编译 WindowShade 并原地替换现有 app bundle 里的 Mach-O，用稳定开发者证书签名。
#
# 用法：
#   ./build.sh            构建 + 签名（需要签名身份，见下）
#   ./build.sh --check    隔离优化编译与链接验证，不签名、不修改 app bundle
#   ./build.sh --stage    隔离构建到 .build/duo-validation/，写入更新清单地址 SUFeedURL；用开发证书签，给探针与发布关验证
#   ./build.sh --release  和 --stage 同样的发布前检查，但构建到 .build/release/、用 Developer ID 证书签并带 Apple 时间戳；
#                         发布包从这里打，再用 scripts/notarize.sh 公证（见 docs/DEVELOPMENT.md 的发布流程）
#   ./build.sh --local-parallel  本地全模块优化，使用四个后端线程；发布仍用 --stage
#   WINDOWSHADE_ARCH=x86_64 ./build.sh <上面任一种>  出 Intel 实验版：SUFeedURL 指向 appcast-intel.xml，
#                         --stage/--release 产物在 .build/duo-validation-intel/ 和 .build/release-intel/
#
# 应用内更新（docs/update.md）：主程序链接 prototype/Vendor/Sparkle.framework（2.10.0，已删 XPCServices），
# 包里另有 Contents/Helpers/WindowShadeUpdateGuard.app（看护，源码在 Watchdog/）。嵌套代码从里往外逐个签，
# 全部用同一个身份，不用 --deep。--check 与应用一样编译并链接 Sparkle；
# 缺少该依赖时检查失败，不能把条件编译跳过接口误写成完整链接通过。
# 日常 ./build.sh 出来的开发版不写 SUFeedURL，更新器不启动，不会被线上版本换掉。
#
# 签名身份（二选一）：
#   1. 环境变量：WINDOWSHADE_CODESIGN_IDENTITY="Apple Development: Your Name (TEAMID)"
#   2. 本机未跟踪配置文件 prototype/local-codesign.env（不入 Git）：
#        WINDOWSHADE_CODESIGN_IDENTITY="Apple Development: Your Name (TEAMID)"
#   默认拒绝 ad-hoc 签名：项目希望保持 TCC 权限身份，换签名身份会重置
#   辅助功能 / 屏幕录制授权。
set -euo pipefail
cd "$(dirname "$0")"

# 认不出的参数直接拒绝：以前拼错（比如 --chekc）会落到不带参数的那一路，做完整构建、签名并替换正在跑的 app。
case "${1:-}" in
  ""|--check|--stage|--release|--local-parallel) ;;
  *) echo "build.sh: 未知参数 ${1}（可用：--check、--stage、--release、--local-parallel，或不带参数）" >&2; exit 2 ;;
esac

stage_only=0
release=0
if [ "${1:-}" = "--stage" ]; then stage_only=1; fi
# --release 是带 Developer ID 签名的 --stage：同样的检查，换输出目录、换证书、加时间戳。
if [ "${1:-}" = "--release" ]; then stage_only=1; release=1; fi
OPTIMIZATION_FLAGS=(-O -whole-module-optimization)
# --release 另加 -g：只多写调试信息（DWARF），不改优化。信息进 dSYM，主程序随后 strip（见下面「剥符号」）。
# Toolchain version is not the language mode. Keep all four Swift builds identical.
SWIFT_LANGUAGE_FLAGS=(-swift-version 6 -strict-concurrency=complete -warnings-as-errors)
if [ "$release" = "1" ]; then OPTIMIZATION_FLAGS+=(-g); fi
if [ "${1:-}" = "--local-parallel" ]; then OPTIMIZATION_FLAGS+=(-num-threads 4); fi
APP="WindowShade.app"
# 目标架构：默认本机架构；WINDOWSHADE_ARCH=x86_64 出 Intel 实验版（从 1.0.21 起另发一个 zip，见 docs/DEVELOPMENT.md「Intel 实验版」）。
ARCH="${WINDOWSHADE_ARCH:-$(uname -m)}"
# Intel 的 --stage/--release 产物放在带 -intel 的目录，不覆盖同一台机器上刚出的 arm64 包。
ARCH_DIR_SUFFIX=""
if [ "$ARCH" = "x86_64" ]; then ARCH_DIR_SUFFIX="-intel"; fi
STAGE_DIR="$(cd .. && pwd)/.build/duo-validation${ARCH_DIR_SUFFIX}"
# 发布构建放在单独的目录：Developer ID 签出来的 DR 和开发证书不同，放进 duo-validation 会让探针丢掉本机已给的授权。
if [ "$release" = "1" ]; then STAGE_DIR="$(cd .. && pwd)/.build/release${ARCH_DIR_SUFFIX}"; fi
if [ "$stage_only" = "1" ]; then
  APP="$STAGE_DIR/WindowShade.app"
fi
BIN="$APP/Contents/MacOS/WindowShade"
TMP_BIN="windowshade"
if [ "$stage_only" = "1" ]; then TMP_BIN="$STAGE_DIR/windowshade"; fi
MODULE_CACHE="$(cd .. && pwd)/.build/module-cache"
# 更新清单地址与 EdDSA 公钥：只由 --stage 写进发布包；公钥必须和仓库 Info.plist 里的一致。
# Sparkle 的 hardwareRequirements 只认 arm64，所以 Intel 版另用一份清单：arm64 清单和它的条目不动，Intel 版永远读不到 arm64 的 zip。
FEED_URL="https://windowshade.aaronlau.me/appcast.xml"
if [ "$ARCH" = "x86_64" ]; then FEED_URL="https://windowshade.aaronlau.me/appcast-intel.xml"; fi
EXPECTED_ED_KEY="D/MZytH+oxawqKQsskoXBdwbvoPentrqfaj7Tj2pnkw="
SPARKLE_FRAMEWORK="$(pwd)/Vendor/Sparkle.framework"
# macOS 自带 bash 3.2：`set -u` 下展开空数组会直接致命，而且有 EXIT trap 时还会以 0 退出，
# 让 --check 在缺少 Vendor/Sparkle.framework 时「什么都不编也返回成功」。下面一律用 + 展开形式。
SPARKLE_FLAGS=()
if [ -d "$SPARKLE_FRAMEWORK" ]; then SPARKLE_FLAGS=(-F "$(pwd)/Vendor"); fi

FRAMEWORKS=(
  -framework Cocoa
  -framework Carbon
  -framework ApplicationServices
  -framework ScreenCaptureKit
  -framework QuartzCore
  -framework CoreText
  -framework AVFoundation
  -framework Speech
  -framework Vision
  -framework ServiceManagement
  -framework Metal
  -framework MetalKit
  -framework IOKit
  -framework CoreImage
  -framework VideoToolbox
  -framework Security
  -framework CoreAudio
  -framework MapKit
  -framework LocalAuthentication
  -framework LocalAuthenticationEmbeddedUI
  -framework GameController
  -framework CoreML
)

# 自动收集源文件：只扫 prototype/ 与它的模块子目录，顺序稳定（按路径排序）。
# 用 -prune 排除 app bundle、dist、.build，避免把构建产物或其它仓库内容扫进来。
# Watchdog/ 是单独编译的看护小 App，Vendor/ 是第三方框架，都不进主程序的源文件清单。
# macOS 自带 Bash 3.2 可运行（只用 find + sort + grep）。
collect_sources() {
  find . \
    -path "./WindowShade.app" -prune -o \
    -path ./dist -prune -o \
    -path ./.build -prune -o \
    -path ./Watchdog -prune -o \
    -path ./Vendor -prune -o \
    -name '*.swift' -print \
    | sed 's|^\./||' \
    | sort
}

check_only=0
if [ "${1:-}" = "--check" ]; then
  check_only=1
fi

# --check 不执行本机签名配置；普通构建仍按环境变量、配置文件的顺序读取。
IDENTITY="${WINDOWSHADE_CODESIGN_IDENTITY:-}"
if [ "$check_only" != "1" ] && [ -z "$IDENTITY" ] && [ -f local-codesign.env ]; then
  # shellcheck disable=SC1091
  source local-codesign.env
  IDENTITY="${WINDOWSHADE_CODESIGN_IDENTITY:-}"
fi
# 发布构建用 Developer ID：WINDOWSHADE_RELEASE_IDENTITY 指定；没指定就取钥匙串里唯一一张 Developer ID Application。
# 签名都带 Apple 安全时间戳（公证要求；证书过期后已签的版本照样能跑也靠它）。开发构建不带，离线也能签。
TIMESTAMP_FLAGS=()
if [ "$release" = "1" ]; then
  IDENTITY="${WINDOWSHADE_RELEASE_IDENTITY:-}"
  if [ -z "$IDENTITY" ]; then
    DEVELOPER_IDS=$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | sort -u)
    if [ "$(printf '%s\n' "$DEVELOPER_IDS" | grep -c .)" != "1" ]; then
      echo "ERROR: --release 要一张 Developer ID Application 证书（钥匙串里找到：${DEVELOPER_IDS:-无}）。" >&2
      echo "       多于一张时用 WINDOWSHADE_RELEASE_IDENTITY 指定。" >&2
      exit 1
    fi
    IDENTITY="$DEVELOPER_IDS"
  fi
  TIMESTAMP_FLAGS=(--timestamp)
fi

SOURCES="main.swift $(collect_sources | grep -v '^main.swift$')"
echo "==> 源文件：$(collect_sources | wc -l | tr -d ' ') 个 Swift 文件"

# 编译条件探测：当前 SDK 是否带公开的 AppKit Liquid Glass API。
# 用真实头文件存在性判断，而不是猜 Swift 版本；旧 SDK 构建时玻璃分支不参与编译。
GLASS_DEFINE=""
if [ -f "$(xcrun --show-sdk-path --sdk macosx)/System/Library/Frameworks/AppKit.framework/Headers/NSGlassEffectView.h" ]; then
  GLASS_DEFINE="-DWINDOWSHADE_SDK_HAS_GLASS"
fi
# Compile one coherent source snapshot. Edits made while a long optimized build runs
# cannot invalidate Swift inputs or mix newer shaders into the signed bundle.
mkdir -p "$(cd .. && pwd)/.build"
WORK="$(mktemp -d "$(cd .. && pwd)/.build/duo-build.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
COMPILE_SOURCES=()
for source in $SOURCES; do
  mkdir -p "$WORK/$(dirname "$source")"
  cp "$source" "$WORK/$source"
  COMPILE_SOURCES+=("$WORK/$source")
done
cp Effects/Duo.metal "$WORK/Duo.metal"
# App Intents（规格 N1）：编译时让 swiftc 吐出这些协议的常量值，再用 Xcode 自带的 appintentsmetadataprocessor
# 生成 Metadata.appintents（Xcode 工程会自动做这两步；我们直接用 swiftc，就照它的做法手动接上）。
printf '%s\n' '["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutProviding","AppShortcutsProvider","AnyResolverProviding","AppIntentsPackage","DynamicOptionsProvider","_IntentValueRepresentable","IntentValueQuery","Resolver"]' > "$WORK/appintents-protocols.json"
INTENT_FLAGS=(-module-name windowshade -emit-const-values-path "$WORK/windowshade.swiftconstvalues"
  -Xfrontend -const-gather-protocols-file -Xfrontend "$WORK/appintents-protocols.json")
extract_app_intents() {
  local binary="$1"
  printf '%s\n' "${COMPILE_SOURCES[@]}" > "$WORK/appintents-sources.txt"
  printf '%s\n' "$WORK/windowshade.swiftconstvalues" > "$WORK/appintents-constvals.txt"
  local swiftc_path; swiftc_path=$(xcrun --find swiftc)
  xcrun appintentsmetadataprocessor --output "$WORK/appintents" \
    --toolchain-dir "$(dirname "$(dirname "$(dirname "$swiftc_path")")")" --module-name windowshade \
    --sdk-root "$(xcrun --show-sdk-path --sdk macosx)" --xcode-version "$(xcodebuild -version | awk '/Build version/ {print $3}')" \
    --platform-family macOS --deployment-target 15.0 --target-triple "$ARCH-apple-macos15.0" \
    --source-file-list "$WORK/appintents-sources.txt" --swift-const-vals-list "$WORK/appintents-constvals.txt" \
    --binary-file "$binary" --quiet-warnings > "$WORK/appintents.log" 2>&1 || { cat "$WORK/appintents.log" >&2; return 1; }
  [ -d "$WORK/appintents/Metadata.appintents" ] || { echo "ERROR: 没有生成 Metadata.appintents" >&2; cat "$WORK/appintents.log" >&2; return 1; }
}
# 刘海文案译文（R19）：先查键齐全、中文源句和代码一致（缺键就在这里失败），再用 xcstringstool 编成
# en.lproj / zh-Hans.lproj。--check、--stage 和普通构建都编；只有后两者把结果放进包。
# 隐私清单（规格 N5）与主程序 entitlements（规格 C3）：格式坏了就在这里失败，三种模式都查。
plutil -lint PrivacyInfo.xcprivacy WindowShade.entitlements >/dev/null || exit 1
echo "==> 本地化检查与编译"
python3 ../tests/check-localizable.py --repo .. || exit 1
xcrun xcstringstool compile Resources/Localizable.xcstrings -o "$WORK/Localization"
# 说话人模型（D11 声纹，决定 76/78/80）：权重不进仓库，放在 WindowShade-models（tools/speaker-model/README.md 说怎么来）。
# 目录里有 SpeakerEmbedding.mlpackage 就编成 .mlmodelc 随包带（三种模式都编，编不过就失败）；没有就跳过——
# 包里没有模型时验证器永远报用不了（失败即关），麦克风不开，行为跟没有这个功能一样。
SPEAKER_MODEL_DIR="${WINDOWSHADE_SPEAKER_MODEL_DIR:-$(cd .. && pwd)/../WindowShade-models/speaker}"
SPEAKER_MODEL_COMPILED=""
if [ "$ARCH" = "x86_64" ]; then
  echo "==> 说话人模型：Intel 版不带声纹（Core/PlatformSupport.swift），不编、不放进包"
elif [ -d "$SPEAKER_MODEL_DIR/SpeakerEmbedding.mlpackage" ]; then
  echo "==> 说话人模型：编译 $SPEAKER_MODEL_DIR/SpeakerEmbedding.mlpackage"
  mkdir -p "$WORK/SpeakerModel"
  xcrun coremlcompiler compile "$SPEAKER_MODEL_DIR/SpeakerEmbedding.mlpackage" "$WORK/SpeakerModel" >/dev/null || exit 1
  [ -d "$WORK/SpeakerModel/SpeakerEmbedding.mlmodelc" ] || { echo "ERROR: 没有生成 SpeakerEmbedding.mlmodelc" >&2; exit 1; }
  SPEAKER_MODEL_COMPILED="$WORK/SpeakerModel/SpeakerEmbedding.mlmodelc"
else
  # 全角标点紧跟变量名时，bash 3.2 在 UTF-8 locale 下会把标点的首字节算进变量名；必须用 ${...}。
  echo "==> 说话人模型：没找到 ${SPEAKER_MODEL_DIR}，跳过（声音比对保持不可用）"
fi
# 捷径动作（规格 N1）的标题单独一张表：系统在别的进程里按包根的 .lproj 读它（见 App/WindowShadeIntents.swift）。
xcrun xcstringstool compile Resources/AppIntents.xcstrings -o "$WORK/AppIntentsStrings"
# 看护：Watchdog/ 下的源码（入口和它自己的菜单栏图标）加上和 App 共用的更新代码（日志、判断、换回、文案），
# 单独成一个可执行文件。共用的只有 Core/Update*.swift、App/UpdaterSystem.swift、App/UpdaterCopy.swift，
# 它们只能依赖 Foundation/AppKit 和彼此；别的 App 文件不进看护，改它们不会让 --check 的第二次类型检查失败。
mkdir -p "$WORK/Watchdog"
cp Watchdog/*.swift "$WORK/Watchdog/"
GUARD_SOURCES=()
# WSL10n 与 InterfaceLanguage 也要进看护（第30批全量英文化）：UpdaterCopy 的文案按目录出，
# 看护按同一套规则解析语言（读产品的偏好域 + 系统首选语言），译文 Localization/en.lproj 一并拷进看护包。
# 两者都只依赖 Foundation、自包含，符合"看护共用文件只依赖 Foundation/AppKit 和彼此"的约束。
for source in Watchdog/main.swift Watchdog/GuardIcon.swift Core/UpdateVersion.swift Core/UpdateModels.swift \
  Core/UpdateDecisions.swift Core/WSL10n.swift Core/PrivacyPaneName.swift Core/InterfaceLanguage.swift App/UpdaterSystem.swift App/UpdaterCopy.swift; do
  GUARD_SOURCES+=("$WORK/$source")
done
GUARD_FRAMEWORKS=(-framework AppKit -framework Security -framework ServiceManagement)
# 编程会话的 hook（tools/ws2-hook）：Claude Code 每次事件起一个的小程序，只连本机 socket。
# 同一份快照、同一套 Swift 6 与告警参数；放在 Contents/Helpers/WindowShadeHook。配置只给用户拷贝，不写 ~/.claude。
mkdir -p "$WORK/ws2-hook"
cp ../tools/ws2-hook/main.swift "$WORK/ws2-hook/main.swift"
HOOK_SOURCES=("$WORK/Support/WS2AtomicConfiguration.swift" "$WORK/Support/WS2HookConfiguration.swift"
  "$WORK/Support/WS2UnixSocket.swift" "$WORK/Support/WS2BoundedInput.swift" "$WORK/Core/TerminalIdentity.swift" "$WORK/ws2-hook/main.swift")

# Original C process supervisor is compiled from the SAME isolated snapshot as Swift.
mkdir -p "$WORK/Native"
cp Native/WS2Child.c Native/WS2Child.h Native/module.modulemap "$WORK/Native/"
xcrun -sdk macosx clang -std=c11 -O2 -Wall -Wextra -Werror -target "$ARCH-apple-macosx15.0" \
  -c "$WORK/Native/WS2Child.c" -o "$WORK/WS2Child.o"
NATIVE_FLAGS=(-I "$WORK/Native" "$WORK/WS2Child.o")
# 崩溃报告（规格 R13）：PLCrashReporter 1.12.0 静态库直接链进主程序（不是框架，不进 Contents/Frameworks，随主程序一起签）。
# 见 Vendor/PLCrashReporter/UPSTREAM.md。
NATIVE_FLAGS+=(-I "$(pwd)/Vendor/PLCrashReporter/include" "$(pwd)/Vendor/PLCrashReporter/libCrashReporter-MacOSX-Static.a" -Xlinker -lc++ -Xlinker -lz)

# Shader checks and normal builds use the same source and deployment target.
METAL_BUILD="$(cd .. && pwd)/.build/duo-metal"
mkdir -p "$METAL_BUILD"
xcrun -sdk macosx metal -mmacosx-version-min=15.0 -fmodules-cache-path="$MODULE_CACHE" -c "$WORK/Duo.metal" -o "$WORK/Duo.air"
xcrun -sdk macosx metallib "$WORK/Duo.air" -o "$WORK/Duo.metallib"
cp "$WORK/Duo.metallib" "$METAL_BUILD/Duo.metallib"

if [ "$check_only" = "1" ]; then
  # 和发布构建用同一套编译参数（-O -whole-module-optimization），只把产物写到临时目录、不签名、
  # 不碰 app bundle。旧的 -typecheck 看不到整模块优化下才报的隔离/所有性问题（TrackpadGestures
  # 那次主线程命中测试就是 --check 通过、真构建失败），门禁要真挡住这类错误。
  echo "==> 编译验证（--check，和发布构建同样的优化参数；不签名、不修改 app bundle）"
  mkdir -p "$MODULE_CACHE"
  env CLANG_MODULE_CACHE_PATH="$MODULE_CACHE" \
    swiftc "${SWIFT_LANGUAGE_FLAGS[@]}" -module-cache-path "$MODULE_CACHE" -target "$ARCH-apple-macosx15.0" -O -whole-module-optimization ${GLASS_DEFINE} -o "$WORK/windowshade-check" \
      "${INTENT_FLAGS[@]}" "${COMPILE_SOURCES[@]}" "${NATIVE_FLAGS[@]}" "${FRAMEWORKS[@]}" \
      "${SPARKLE_FLAGS[@]+"${SPARKLE_FLAGS[@]}"}" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks
  extract_app_intents "$WORK/windowshade-check" || exit 1
  echo "==> 捷径动作的元数据已生成（Metadata.appintents）"
  env CLANG_MODULE_CACHE_PATH="$MODULE_CACHE" \
    swiftc "${SWIFT_LANGUAGE_FLAGS[@]}" -module-cache-path "$MODULE_CACHE" -target "$ARCH-apple-macosx15.0" -O -o "$WORK/WindowShadeUpdateGuard-check" \
      "${GUARD_SOURCES[@]}" "${GUARD_FRAMEWORKS[@]}"
  env CLANG_MODULE_CACHE_PATH="$MODULE_CACHE" \
    swiftc "${SWIFT_LANGUAGE_FLAGS[@]}" -module-cache-path "$MODULE_CACHE" -target "$ARCH-apple-macosx15.0" -O -parse-as-library \
      -o "$WORK/WindowShadeHook-check" "${HOOK_SOURCES[@]}"
  echo "==> 编译验证通过"
  # 隐私登记门禁：新增的读取点必须先登记，隐私页数据必须与登记表一致；任一失败即非零退出。
  # 第 23 行已经 cd 到 prototype/，仓库根就是上一级。
  PRIVACY_ROOT="$(cd .. && pwd)"
  echo "==> 隐私登记检查"
  python3 "$PRIVACY_ROOT/tools/privacy/check-registry.py" --repo "$PRIVACY_ROOT" || exit 1
  bash "$PRIVACY_ROOT/tests/run-privacy-page-sync.sh" || exit 1
  # 文案检查：禁词、内部代号、主句长度；失败非零退出（副标题超长只报告）。
  echo "==> 文案检查"
  bash "$PRIVACY_ROOT/tests/run-copy-lint.sh" --strict || exit 1
  exit 0
fi

if [ -z "$IDENTITY" ]; then
  echo "ERROR: 未提供签名身份。请设置 WINDOWSHADE_CODESIGN_IDENTITY，或创建" >&2
  echo "       prototype/local-codesign.env（该文件不提交进 Git）。拒绝 ad-hoc" >&2
  echo "       签名，避免重置 TCC 授权。" >&2
  exit 1
fi

if ! security find-identity -p codesigning 2>/dev/null | grep -qF "$IDENTITY"; then
  echo "ERROR: 未找到签名身份 ${IDENTITY}；拒绝 ad-hoc 签名，避免重置 TCC 授权。" >&2
  exit 1
fi

if [ ! -f "$SPARKLE_FRAMEWORK/Versions/B/Sparkle" ]; then
  echo "ERROR: 缺少 prototype/Vendor/Sparkle.framework（Sparkle 2.10.0，升级流程见 docs/DEVELOPMENT.md）。" >&2
  exit 1
fi

# 没有现成 bundle 时，用仓库里的 Info.plist + app icon bootstrap 一个最小 bundle。
# 全新 clone 没有旧 TCC 权限需要保护，所以不必要求先下载一份预编译 binary；
# 已有 bundle 则继续原地替换 Mach-O，保留 TCC 身份。
if [ ! -d "$APP/Contents/MacOS" ]; then
  echo "==> 未找到现有 ${APP}，从源码仓库资源 bootstrap 最小 bundle"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  cp Info.plist "$APP/Contents/Info.plist"
  if [ -f ../assets/app-icon/WindowShade.icns ]; then
    cp ../assets/app-icon/WindowShade.icns "$APP/Contents/Resources/WindowShade.icns"
  else
    echo "WARNING: assets/app-icon/WindowShade.icns 缺失，bundle 将没有 app icon" >&2
  fi
fi

echo "==> 编译"
mkdir -p "$MODULE_CACHE"
mkdir -p "$WORK/compiler-tmp"
env TMPDIR="$WORK/compiler-tmp" CLANG_MODULE_CACHE_PATH="$MODULE_CACHE" \
  swiftc "${SWIFT_LANGUAGE_FLAGS[@]}" -module-cache-path "$MODULE_CACHE" -target "$ARCH-apple-macosx15.0" "${OPTIMIZATION_FLAGS[@]}" ${GLASS_DEFINE} -o "$TMP_BIN" \
    "${INTENT_FLAGS[@]}" "${COMPILE_SOURCES[@]}" "${NATIVE_FLAGS[@]}" "${FRAMEWORKS[@]}" \
    "${SPARKLE_FLAGS[@]+"${SPARKLE_FLAGS[@]}"}" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks
extract_app_intents "$TMP_BIN" || exit 1
DSYM="$STAGE_DIR/WindowShade.app.dSYM"
if [ "$release" = "1" ]; then
  echo "==> 生成 dSYM（崩溃报告只存地址与 UUID，符号靠它还原；每个发布版要留一份）"
  rm -rf "$DSYM"
  # swiftc 带 -g 链接时通常会顺手生成 $TMP_BIN.dSYM；没有就自己跑 dsymutil（必须在 strip 之前）。
  if [ -d "$TMP_BIN.dSYM" ]; then mv "$TMP_BIN.dSYM" "$DSYM"; else dsymutil "$TMP_BIN" -o "$DSYM"; fi
  BIN_UUID=$(dwarfdump --uuid "$TMP_BIN" | awk '{print $2}' | head -1)
  DSYM_UUID=$(dwarfdump --uuid "$DSYM" | awk '{print $2}' | head -1)
  if [ -z "$BIN_UUID" ] || [ "$BIN_UUID" != "$DSYM_UUID" ]; then
    echo "ERROR: dSYM 的 UUID（${DSYM_UUID:-无}）和主程序（${BIN_UUID:-无}）对不上。" >&2
    exit 1
  fi
  echo "    UUID $BIN_UUID"
fi
echo "==> 编译看护（WindowShadeUpdateGuard）"
env CLANG_MODULE_CACHE_PATH="$MODULE_CACHE" \
  swiftc "${SWIFT_LANGUAGE_FLAGS[@]}" -module-cache-path "$MODULE_CACHE" -target "$ARCH-apple-macosx15.0" -O -o "$WORK/WindowShadeUpdateGuard" \
    "${GUARD_SOURCES[@]}" "${GUARD_FRAMEWORKS[@]}"
echo "==> 编译编程会话的 hook（WindowShadeHook）"
env CLANG_MODULE_CACHE_PATH="$MODULE_CACHE" \
  swiftc "${SWIFT_LANGUAGE_FLAGS[@]}" -module-cache-path "$MODULE_CACHE" -target "$ARCH-apple-macosx15.0" -O -parse-as-library \
    -o "$WORK/WindowShadeHook" "${HOOK_SOURCES[@]}"

if [ "$stage_only" != "1" ]; then
  echo "==> 停止这个 bundle 的 WindowShade（编译通过后才替换）"
  for task_pid in $(pgrep -x WindowShade 2>/dev/null || true); do
    task_executable=$(ps -p "$task_pid" -o comm= 2>/dev/null || true)
    if [ "$task_executable" = "$(pwd)/$BIN" ]; then kill -TERM "$task_pid" 2>/dev/null || true; fi
  done
fi
echo "==> 替换 Mach-O（保留 bundle、Info.plist、Resources）"
cp "$TMP_BIN" "$BIN"
if [ "$release" = "1" ]; then
  # 剥符号：-x 只去局部符号，保留导出符号与 Swift/ObjC 运行时、Sparkle、PLCrash 要用的元数据；必须在 codesign 之前。UUID 不变，dSYM 仍对得上。
  strip -x "$BIN"
  if [ "$(dwarfdump --uuid "$BIN" | awk '{print $2}' | head -1)" != "$BIN_UUID" ]; then
    echo "ERROR: strip 之后主程序 UUID 变了，dSYM 对不上。" >&2
    exit 1
  fi
  echo "==> 已剥符号：$(du -h "$BIN" | cut -f1)（dSYM：${DSYM}）"
fi
cp "$WORK/Duo.metallib" "$APP/Contents/Resources/Duo.metallib"
# 译文放在 Resources/Localization 下，不放 App 根目录的 .lproj，免得改变系统给这个 App 选的界面语言。
rm -rf "$APP/Contents/Resources/Localization"
mkdir -p "$APP/Contents/Resources/Localization"
cp -R "$WORK/Localization/." "$APP/Contents/Resources/Localization/"
# 捷径动作：元数据与标题译文放在包根的 Resources 下（系统按这里读）；只有 AppIntents.strings，不放 Localizable。
rm -rf "$APP/Contents/Resources/Metadata.appintents"
cp -R "$WORK/appintents/Metadata.appintents" "$APP/Contents/Resources/"
for lproj in "$WORK/AppIntentsStrings/"*.lproj; do
  mkdir -p "$APP/Contents/Resources/$(basename "$lproj")"
  cp "$lproj/AppIntents.strings" "$APP/Contents/Resources/$(basename "$lproj")/"
done
cp ../docs/third-party-lock-overlay.txt "$APP/Contents/Resources/LockOverlay-LICENSE.txt"
cp PrivacyInfo.xcprivacy "$APP/Contents/Resources/PrivacyInfo.xcprivacy"
# 第三方许可（规格 R38）：随包的三份许可合成一份，「关于」面板里的「第三方许可」打开它。
# 来源就是仓库里那三份文件，不另抄一份；清单见 docs/THIRD-PARTY-LICENSES.md。
{
  printf 'WindowShade bundles the following third-party software.\n\n'
  printf '== Sparkle 2.10.0 (Contents/Frameworks/Sparkle.framework) ==\n\n'; cat Vendor/Sparkle-LICENSE
  printf '\n\n== mediaremote-adapter (Contents/Frameworks/MediaRemoteAdapter.framework) ==\n\n'; cat Vendor/mediaremote-adapter/LICENSE
  printf '\n\n== PLCrashReporter 1.12.0 (statically linked into the main executable) ==\n\n'; cat Vendor/PLCrashReporter/LICENSE
  printf '\n\n== Lock-space recipe (Glance) ==\n\n'; cat ../docs/third-party-lock-overlay.txt
  if [ -n "$SPEAKER_MODEL_COMPILED" ]; then
    printf '\n\n== WeSpeaker speaker model (Contents/Resources/SpeakerEmbedding.mlmodelc) ==\n\n'
    cat Vendor/WeSpeaker/ATTRIBUTION.txt Vendor/WeSpeaker/LICENSE
  fi
} > "$APP/Contents/Resources/THIRD-PARTY-LICENSES.txt"
rm -rf "$APP/Contents/Resources/SpeakerEmbedding.mlmodelc"
if [ -n "$SPEAKER_MODEL_COMPILED" ]; then cp -R "$SPEAKER_MODEL_COMPILED" "$APP/Contents/Resources/SpeakerEmbedding.mlmodelc"; fi
rm -rf "$APP/Contents/Resources/ThirdParty"
# 以前发布包里带一份 Swift 并发运行库（从 WindowShade.app 模板拷来的 libswift_Concurrency.dylib）。
# 主程序链接的一直是系统的 /usr/lib/swift/libswift_Concurrency.dylib（1.0.16 也是），那一份从没被用到；
# 最低系统到 macOS 15 之后系统本来就有它。公证还会因为它没有 Developer ID 签名与时间戳而判 Invalid（2026-10-16 实测），
# 所以 --stage 与 --release 都不再拷它；包是原地更新的，旧构建留下的那一份也删掉。
rm -f "$APP/Contents/Frameworks/libswift_Concurrency.dylib"

# Sparkle：每次从 Vendor/ 重新放一份（ditto 保留符号链接），再按发布需要裁掉用不到的部分。
# 没开沙盒不需要 XPCServices；头文件和模块只给编译用；只留发布架构和 Base、zh_CN 两份本地化。
EMBED_FW="$APP/Contents/Frameworks/Sparkle.framework"
rm -rf "$EMBED_FW"
mkdir -p "$APP/Contents/Frameworks"
ditto "$SPARKLE_FRAMEWORK" "$EMBED_FW"
SPARKLE_KB_BEFORE=$(du -sk "$EMBED_FW" | cut -f1)
for part in XPCServices Headers PrivateHeaders Modules; do
  rm -rf "${EMBED_FW:?}/$part" "${EMBED_FW:?}/Versions/B/$part"
done
for slice in "$EMBED_FW/Versions/B/Sparkle" "$EMBED_FW/Versions/B/Autoupdate" \
  "$EMBED_FW/Versions/B/Updater.app/Contents/MacOS/Updater"; do
  if [ "$(lipo -archs "$slice" | wc -w | tr -d ' ')" -gt 1 ]; then
    lipo -thin "$ARCH" "$slice" -output "$slice.thin"
    mv "$slice.thin" "$slice"
  fi
done
for lproj in "$EMBED_FW/Versions/B/Resources/"*.lproj; do
  case "$(basename "$lproj")" in
    Base.lproj|en.lproj|zh_CN.lproj) ;;
    *) rm -rf "$lproj" ;;
  esac
done
echo "==> Sparkle.framework：${SPARKLE_KB_BEFORE} KB → $(du -sk "$EMBED_FW" | cut -f1) KB（写进发布说明草稿）"

# 正在播放推送流（计划 2-1，默认关）：vendored 的 mediaremote-adapter 编成框架放进 Frameworks，
# perl 脚本放进 Resources（见 Vendor/mediaremote-adapter/UPSTREAM.md）。编不出来不挡构建：
# App 找不到适配器就照旧问 Music / Spotify。
ADAPTER_FW="$APP/Contents/Frameworks/MediaRemoteAdapter.framework"
rm -rf "$ADAPTER_FW" "$APP/Contents/Resources/mediaremote-adapter.pl" "$APP/Contents/Resources/MediaRemoteAdapter-LICENSE.txt"
# 用 bash 调，不靠文件的可执行位：它在 git 里是 100644，直接执行会 Permission denied，
# 1.0.16 及以前的包因此都没带上适配器。
if bash Vendor/mediaremote-adapter/build-adapter.sh "$WORK/mediaremote-adapter" "$ARCH"; then
  ditto "$WORK/mediaremote-adapter/MediaRemoteAdapter.framework" "$ADAPTER_FW"
  cp "$WORK/mediaremote-adapter/mediaremote-adapter.pl" "$APP/Contents/Resources/mediaremote-adapter.pl"
  cp Vendor/mediaremote-adapter/LICENSE "$APP/Contents/Resources/MediaRemoteAdapter-LICENSE.txt"
else
  echo "WARNING: mediaremote-adapter 没编出来；正在播放推送流不可用，音乐退回问 Music / Spotify。" >&2
fi

# 看护：LSUIElement 小 App，放在 Contents/Helpers/（Apple 给辅助程序定的位置）。
GUARD_APP="$APP/Contents/Helpers/WindowShadeUpdateGuard.app"
rm -rf "$GUARD_APP"
mkdir -p "$GUARD_APP/Contents/MacOS"
cp "$WORK/WindowShadeUpdateGuard" "$GUARD_APP/Contents/MacOS/WindowShadeUpdateGuard"
# 看护也随语言：把编好的 Localization 放进看护包（WSL10n 从 Bundle.main 找 Localization/en.lproj）。
mkdir -p "$GUARD_APP/Contents/Resources/Localization"
cp -R "$WORK/Localization/en.lproj" "$GUARD_APP/Contents/Resources/Localization/"
GUARD_VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Info.plist)
GUARD_BUILD=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" Info.plist)
cat > "$GUARD_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>WindowShadeUpdateGuard</string>
	<key>CFBundleIdentifier</key>
	<string>com.windowshade.prototype.update-guard</string>
	<key>CFBundleName</key>
	<string>WindowShade</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>${GUARD_VERSION}</string>
	<key>CFBundleVersion</key>
	<string>${GUARD_BUILD}</string>
	<key>LSMinimumSystemVersion</key>
	<string>15.0</string>
	<key>LSUIElement</key>
	<true/>
</dict>
</plist>
PLIST

# 编程会话的 hook：单个可执行文件，和看护放在一起。
HOOK_BIN="$APP/Contents/Helpers/WindowShadeHook"
rm -f "$HOOK_BIN"
cp "$WORK/WindowShadeHook" "$HOOK_BIN"
chmod 755 "$HOOK_BIN"

# Info.plist in the source tree owns release versions; synchronize only these
# fields so existing bundle identity and local resources remain intact.
for version_key in CFBundleShortVersionString CFBundleVersion; do
  release_value=$(/usr/libexec/PlistBuddy -c "Print $version_key" Info.plist)
  /usr/libexec/PlistBuddy -c "Set :$version_key $release_value" "$APP/Contents/Info.plist"
done
# 更新器的设置同样以源码树为准（SUFeedURL 除外：只有 --stage 写，开发版不写就不启动更新器）。
# 用途说明（NS…UsageDescription）全部以源码树为准：以前只同步 Apple Events 那一条，
# 后来加进 Info.plist 的键进不了已经存在的 bundle，系统在请求权限时会直接结束进程。
for usage_key in $(/usr/libexec/PlistBuddy -c "Print" Info.plist | sed -n 's/^ *\(NS[A-Za-z]*UsageDescription\) = .*/\1/p'); do
  usage_value=$(plutil -extract "$usage_key" xml1 -o - Info.plist)
  plutil -replace "$usage_key" -xml "$usage_value" "$APP/Contents/Info.plist"
done
for su_key in SUPublicEDKey SUVerifyUpdateBeforeExtraction SURequireSignedFeed SUEnableAutomaticChecks \
  SUScheduledCheckInterval SUAllowsAutomaticUpdates SUAutomaticallyUpdate SUEnableSystemProfiling; do
  su_value=$(plutil -extract "$su_key" xml1 -o - Info.plist)
  plutil -replace "$su_key" -xml "$su_value" "$APP/Contents/Info.plist"
done
if [ "$stage_only" = "1" ]; then
  plutil -replace SUFeedURL -string "$FEED_URL" "$APP/Contents/Info.plist"
else
  plutil -remove SUFeedURL "$APP/Contents/Info.plist" 2>/dev/null || true
fi

if [ "$release" = "1" ]; then
  echo "==> 用 Developer ID 签名并加 Apple 时间戳：$IDENTITY"
else
  echo "==> 用 Apple Development 证书签名（TCC 授权可跨重编保留）"
fi
# 从里往外逐个签，全部同一个身份，不用 --deep：Sparkle 的安装器、Updater.app、看护都要和 App 同一个 Team，
# 否则安装器和 App 之间的连接校验不过，新版替换自己也会被“App 管理”拦下。
# 主程序也开 hardened runtime（规格 C3：公证的前提，且让验过的包就是要发的包），例外只开 WindowShade.entitlements
# 里那四项。标识符与证书不变，所以 DR 不变，已有的辅助功能/屏幕录制授权不受影响。
codesign --force -s "$IDENTITY" ${TIMESTAMP_FLAGS[@]+"${TIMESTAMP_FLAGS[@]}"} -o runtime "$EMBED_FW/Versions/B/Autoupdate"
codesign --force -s "$IDENTITY" ${TIMESTAMP_FLAGS[@]+"${TIMESTAMP_FLAGS[@]}"} -o runtime "$EMBED_FW/Versions/B/Updater.app"
codesign --force -s "$IDENTITY" ${TIMESTAMP_FLAGS[@]+"${TIMESTAMP_FLAGS[@]}"} -o runtime "$EMBED_FW"
codesign --force -s "$IDENTITY" ${TIMESTAMP_FLAGS[@]+"${TIMESTAMP_FLAGS[@]}"} -o runtime -i com.windowshade.prototype.update-guard "$GUARD_APP"
codesign --force -s "$IDENTITY" ${TIMESTAMP_FLAGS[@]+"${TIMESTAMP_FLAGS[@]}"} -o runtime -i com.windowshade.prototype.hook "$HOOK_BIN"
if [ -d "$ADAPTER_FW" ]; then codesign --force -s "$IDENTITY" ${TIMESTAMP_FLAGS[@]+"${TIMESTAMP_FLAGS[@]}"} -o runtime "$ADAPTER_FW"; fi
codesign --force -s "$IDENTITY" ${TIMESTAMP_FLAGS[@]+"${TIMESTAMP_FLAGS[@]}"} -o runtime --entitlements WindowShade.entitlements "$APP"
codesign --verify --deep --strict "$APP"

if [ "$stage_only" = "1" ]; then
  echo "==> 发布前检查：Sparkle 已链接、嵌套代码同一个 Team、更新公钥没变"
  # 版本号纪律（规格 R34）：build 号已经发过时只警告，验证用的 --stage 照常跑；但这个包不能发布。
  if ! bash ../scripts/check-release-version.sh; then
    echo "WARNING: 这个 build 号已经发过，这个包不能发布；发布前先升 prototype/Info.plist 的 CFBundleVersion。" >&2
  fi
  if ! otool -L "$BIN" | grep -q "@rpath/Sparkle.framework"; then
    echo "ERROR: 主程序没有链接 Sparkle。" >&2
    exit 1
  fi
  team_of() { codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }
  MAIN_TEAM="$(team_of "$APP")"
  for nested in "$EMBED_FW/Versions/B/Autoupdate" "$EMBED_FW/Versions/B/Updater.app" "$EMBED_FW" "$GUARD_APP" "$HOOK_BIN"; do
    if [ -z "$MAIN_TEAM" ] || [ "$(team_of "$nested")" != "$MAIN_TEAM" ]; then
      echo "ERROR: ${nested#"$APP"/} 的 Team 和主程序不同（${MAIN_TEAM:-无}）。" >&2
      exit 1
    fi
  done
  if [ "$(plutil -extract SUPublicEDKey raw -o - "$APP/Contents/Info.plist")" != "$EXPECTED_ED_KEY" ]; then
    echo "ERROR: SUPublicEDKey 和记下的公钥不同；换密钥要单独发一版，见 docs/DEVELOPMENT.md。" >&2
    exit 1
  fi
  # 更新器的入口要由 main.swift / WindowShade.swift 接上（见 App/UpdaterLaunch.swift、App/Updater.swift 头部注释）。
  # 少接 --self-check：安装前的试跑会拉起一整个 WindowShade；少接 recordLaunch 或 start()：新版写不了 healthy，每次更新都被换回。
  # 没接齐时只警告、不跑二进制（别的验证也用 --stage）；这样的包不能发布，docs/DEVELOPMENT.md 的发布流程把它列为阻断项。
  UPDATER_WIRED=1
  for wiring in "main.swift:UpdateLaunch.handleEarlyArguments" "main.swift:UpdateLaunch.recordLaunch" \
    "WindowShade.swift:UpdaterController.shared.start()" "WindowShade.swift:UpdaterController.shared.applicationWillTerminate()" \
    "WindowShade.swift:ws2Runtime.applicationShouldTerminate()" \
    "App/WS2AppRuntime.swift:UpdaterController.shared.applicationShouldTerminate()" \
    "App/WS2AppRuntime.swift:UpdaterController.shared.terminationResponse="; do
    if ! grep -qF "${wiring#*:}" "${wiring%%:*}"; then
      echo "WARNING: ${wiring%%:*} 里没有 ${wiring#*:}：更新器没接齐，这个包不能发布。" >&2
      UPDATER_WIRED=0
    fi
  done
  if [ "$UPDATER_WIRED" = "1" ]; then
    # 试跑：5 秒内返回 0，输出里有这次的 build 号（安装前的关给 10 秒；这里留余量给高负载，正常不到 1 秒）。
    STAGE_BUILD=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$APP/Contents/Info.plist")
    # 在 Apple Silicon 上出 Intel 包时，第一次运行要等 Rosetta 翻译（高负载下 5 秒以上）；先不计时跑一次暖好，再按原规则计时。
    # 真 Intel 机器上是原生运行，没有这一步的开销。
    if [ "$ARCH" != "$(uname -m)" ]; then perl -e 'alarm 120; exec @ARGV' "$BIN" --self-check >/dev/null 2>&1 || true; fi
    if ! SELF_CHECK_OUT=$(perl -e 'alarm 5; exec @ARGV' "$BIN" --self-check 2>&1) \
      || ! printf '%s' "$SELF_CHECK_OUT" | grep -qF "build=$STAGE_BUILD"; then
      echo "ERROR: --self-check 没有在 5 秒内返回 0 并输出 build=${STAGE_BUILD}：${SELF_CHECK_OUT:-无输出}" >&2
      exit 1
    fi
    echo "==> --self-check 通过：$SELF_CHECK_OUT"
  fi
  # 性能预算（规格 R44）：常驻系统查询为零。不过就是退步，这个包不能发。
  # 发布构建不跑：它的 DR 是 Developer ID，本机没给过授权，跑起来可能弹系统询问；同一份源码已由 --stage 验过。
  if [ "$release" = "1" ]; then
    echo "==> 跳过 idle-budget：发布构建与 --stage 同源，预算由 --stage 把关"
  else
    bash ../scripts/check-idle-budget.sh "$BIN" || exit 1
  fi
fi
touch "$APP"

echo "==> 完成：$APP"
codesign -dv "$APP" 2>&1 | sed 's/^/    /'
