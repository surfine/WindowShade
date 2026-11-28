#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
TEST_NAME="${1:-SettingsNavigationTests}"
case "$TEST_NAME" in
  all|SettingsNavigationTests|ClassicStripTests|WindowFoldEffectsTests|GlanceLifecycleTests|CarryControllerTests|NotchActivityViewTests|NotchAuthenticationTests|NotchLeaseHostTests|CountdownTimerCardTests|NowPlayingCardViewTests|CalendarCardTests|MenuBarObstructionTests|InterfaceLanguageSwitchTests|FileShelfCardViewTests) ;;
  *) echo "Unknown AppKit test: $TEST_NAME" >&2; exit 2 ;;
esac
mkdir -p .build/appkit-tests
WORK="$(mktemp -d "$(pwd)/.build/appkit-tests.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
# 第七份起进程通道走原生 C 监督端口：先编成对象，Swift 侧才能 import WS2ProcessNative。
NATIVE_DIR="$WORK/native"
mkdir -p "$NATIVE_DIR"
cp prototype/Native/WS2Child.c prototype/Native/WS2Child.h prototype/Native/module.modulemap "$NATIVE_DIR/"
cc -std=c11 -O2 -Wall -Wextra -Werror -mmacosx-version-min=14.0 -c "$NATIVE_DIR/WS2Child.c" -o "$NATIVE_DIR/WS2Child.o"
# Compile the production AppKit views with a separate test entry point.
SOURCES=()
while IFS= read -r source; do
  mkdir -p "$WORK/$(dirname "$source")"
  cp "$source" "$WORK/$source"
  SOURCES+=("$WORK/$source")
done < <(rg --files prototype -g '*.swift' -g '!main.swift' -g '!*.app/**' | sort)
TEST_SOURCE=()
if [ "$TEST_NAME" = all ]; then
  TESTS=(SettingsNavigationTests ClassicStripTests WindowFoldEffectsTests GlanceLifecycleTests CarryControllerTests NotchActivityViewTests NotchAuthenticationTests NotchLeaseHostTests CountdownTimerCardTests NowPlayingCardViewTests CalendarCardTests MenuBarObstructionTests InterfaceLanguageSwitchTests FileShelfCardViewTests)
else
  TESTS=("$TEST_NAME")
fi
for name in "${TESTS[@]}"; do
  if [ "$TEST_NAME" = all ]; then
    # Share compilation, not process state: the dispatcher below runs one suite
    # per invocation. Keep the test bodies identical to their standalone entry.
    sed 's/@main//' "tests/$name.swift" > "$WORK/$name.swift"
  else
    cp "tests/$name.swift" "$WORK/$name.swift"
  fi
  case "$name" in
    WindowFoldEffectsTests) cat "$WORK/$name.swift" >> "$WORK/prototype/Effects/WindowFoldEffects.swift" ;;
    CarryControllerTests) cat "$WORK/$name.swift" >> "$WORK/prototype/App/Carry.swift" ;;
    GlanceLifecycleTests) cat "$WORK/$name.swift" >> "$WORK/prototype/App/Glance.swift" ;;
    NotchAuthenticationTests) cat "$WORK/$name.swift" >> "$WORK/prototype/App/NotchAuthentication.swift" ;;
    *) TEST_SOURCE+=("$WORK/$name.swift") ;;
  esac
done
if [ "$TEST_NAME" = all ]; then
  cat > "$WORK/AppKitTestRunner.swift" <<'SWIFT'
import Cocoa
@main struct AppKitTestRunner {
  @MainActor static func main() async {
    switch CommandLine.arguments.dropFirst().first {
    case "SettingsNavigationTests": await SettingsNavigationTests.main()
    case "ClassicStripTests": ClassicStripTests.main()
    case "WindowFoldEffectsTests": await WindowFoldEffectsTests.main()
    case "GlanceLifecycleTests": GlanceLifecycleTests.main()
    case "CarryControllerTests": CarryControllerTests.main()
    case "NotchActivityViewTests": await NotchActivityViewTests.main()
    case "NotchAuthenticationTests": NotchAuthenticationTests.main()
    case "NotchLeaseHostTests": await NotchLeaseHostTests.main()
    case "CountdownTimerCardTests": await CountdownTimerCardTests.main()
    case "NowPlayingCardViewTests": await NowPlayingCardViewTests.main()
    case "CalendarCardTests": await CalendarCardTests.main()
    case "MenuBarObstructionTests": MenuBarObstructionTests.main()
    case "InterfaceLanguageSwitchTests": await InterfaceLanguageSwitchTests.main()
    case "FileShelfCardViewTests": await FileShelfCardViewTests.main()
    default: preconditionFailure("Choose an AppKit test suite")
    }
  }
}
SWIFT
  TEST_SOURCE+=("$WORK/AppKitTestRunner.swift")
fi
GLASS_DEFINE=()
if [ -f "$(xcrun --show-sdk-path --sdk macosx)/System/Library/Frameworks/AppKit.framework/Headers/NSGlassEffectView.h" ]; then
  GLASS_DEFINE=(-DWINDOWSHADE_SDK_HAS_GLASS)
fi
# 测试不需要发布级优化；-Onone 让 3 核 CI runner 编译快很多，也避开 WMO 在慢机器上
# 编译阶段卡住。发布参数的 WMO 由 build.sh --check 与发布关负责。
swiftc -module-cache-path "$(pwd)/.build/module-cache" -Onone -target "$(uname -m)-apple-macosx15.0" ${GLASS_DEFINE[@]+"${GLASS_DEFINE[@]}"} \
  -I "$NATIVE_DIR" "$NATIVE_DIR/WS2Child.o" \
  -I prototype/Vendor/PLCrashReporter/include prototype/Vendor/PLCrashReporter/libCrashReporter-MacOSX-Static.a -Xlinker -lc++ -Xlinker -lz \
  "${SOURCES[@]}" ${TEST_SOURCE[@]+"${TEST_SOURCE[@]}"} \
  -framework Cocoa -framework Carbon -framework ApplicationServices -framework LocalAuthentication -framework LocalAuthenticationEmbeddedUI \
  -framework ScreenCaptureKit -framework QuartzCore -framework CoreText \
  -framework AVFoundation -framework Vision -framework ServiceManagement -framework Metal \
  -framework CoreAudio -framework MapKit -framework MetalKit -framework IOKit -framework CoreImage -framework VideoToolbox \
  -o ".build/appkit-tests/$TEST_NAME"
# 界面语言切换套要真 en.lproj：先编目录表，跑的时候把 en.lproj 当参数传给它。
STRINGS="$(pwd)/.build/appkit-tests/strings"
if [ "$TEST_NAME" = InterfaceLanguageSwitchTests ] || [ "$TEST_NAME" = all ]; then
  rm -rf "$STRINGS"
  xcrun xcstringstool compile prototype/Resources/Localizable.xcstrings -o "$STRINGS"
fi
# 单个套件最多跑 10 分钟（WINDOWSHADE_APPKIT_SUITE_TIMEOUT 可改）。CI 上万一有套件挂住，
# 日志里能看到停在哪个名字，不用等 gate 的 30 分钟整段超时。
run_case() {
  local name="$1"; shift
  local seconds="${WINDOWSHADE_APPKIT_SUITE_TIMEOUT:-600}"
  echo "==> ${name}（上限 ${seconds}s）"
  perl -e 'alarm shift; exec @ARGV' "$seconds" "$@"
}
if [ "$TEST_NAME" = all ]; then
  for name in "${TESTS[@]}"; do
    if [ "$name" = InterfaceLanguageSwitchTests ]; then
      run_case "$name" ".build/appkit-tests/$TEST_NAME" "$name" "$STRINGS/en.lproj"
    else
      run_case "$name" ".build/appkit-tests/$TEST_NAME" "$name"
    fi
  done
elif [ "$TEST_NAME" = InterfaceLanguageSwitchTests ]; then
  run_case "$TEST_NAME" ".build/appkit-tests/$TEST_NAME" "$STRINGS/en.lproj"
else
  run_case "$TEST_NAME" ".build/appkit-tests/$TEST_NAME"
fi
