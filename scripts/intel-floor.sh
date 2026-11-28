#!/bin/bash
# Intel 最低标（性能计划第 0 阶段第 1 条）：在 2017 MacBook 这类真 Intel 机上跑卡顿表和静置能耗，结果记进卡顿账。
# 把 2026-11-22 那次手动做的步骤固定下来：
#   1. 本机编 x86_64 的 --stage 包和 x86_64 GlanceFixture（-target x86_64-apple-macos15.0）；
#   2. ditto 打包、scp 过去、远端 ditto 解开到 ~/wsqa-run，远端 codesign 验签；
#   3. 远端 caffeinate，先查屏幕没锁、load < 6 才开跑；
#   4. 经 tests/vm/run-in-guest.sh 跑 hitch N 轮（默认 2），再跑 energy-profile.sh；
#   5. 把每轮输出拉回 .build/perf/intel-floor/，交给 scripts/perf-report.sh --parse 记帐。
# 远端只用系统自带的命令（ditto、codesign、caffeinate、ioreg、sysctl、open、footprint）：
# 那台机器没有命令行开发者工具，调 python3／git 会弹安装窗口。
#
# 用法：scripts/intel-floor.sh user@host [--rounds N] [--hitch-rounds N] [--no-build] [--no-energy] [--no-ledger]
#   --rounds N        hitch 跑几遍（默认 2），每遍记一行帐
#   --hitch-rounds N  每遍里每类交互几次（默认 20）
#   --no-build        不重编，直接用现有的 .build/duo-validation-intel/WindowShade.app
#   --no-energy       不跑静置能耗
#   --no-ledger       只写 .build/perf/*.json，不改 docs/perf-ledger.md
# SSH 身份固定为 ~/.ssh/oclp_macbook（IdentitiesOnly），可用 INTEL_FLOOR_KEY 改。
set -euo pipefail
cd "$(dirname "$0")/.."

TARGET=""; ROUNDS=2; HITCH_ROUNDS=20; BUILD=1; ENERGY=1; LEDGER=1
while [ $# -gt 0 ]; do
  case "$1" in
    --rounds) ROUNDS="${2:?}"; shift 2 ;;
    --hitch-rounds) HITCH_ROUNDS="${2:?}"; shift 2 ;;
    --no-build) BUILD=0; shift ;;
    --no-energy) ENERGY=0; shift ;;
    --no-ledger) LEDGER=0; shift ;;
    -*) echo "unknown option $1" >&2; exit 2 ;;
    *) [ -z "$TARGET" ] || { echo "只能给一个远端地址" >&2; exit 2; }; TARGET="$1"; shift ;;
  esac
done
[ -n "$TARGET" ] || { echo "usage: intel-floor.sh user@host [--rounds N] [--hitch-rounds N] [--no-build] [--no-energy] [--no-ledger]" >&2; exit 2; }
[[ "$ROUNDS" =~ ^[0-9]+$ && "$HITCH_ROUNDS" =~ ^[0-9]+$ ]] || { echo "--rounds／--hitch-rounds 要是整数" >&2; exit 2; }
[[ "$TARGET" == *@* ]] || { echo "远端地址要写成 user@host" >&2; exit 2; }
HOST="${TARGET#*@}"
# 必须是明确的远端：拒绝本机的各种写法（探针会在那台机器屏幕上开窗、跑满主线程）。
case "$HOST" in
  localhost|127.*|::1|0.0.0.0|"$(hostname)"|"$(hostname -s)"|"$(scutil --get LocalHostName 2>/dev/null).local")
    echo "REFUSED: $HOST 是本机；intel-floor 只对另一台机器跑（本机用 scripts/perf-report.sh --host）" >&2; exit 3 ;;
esac
for ip in $(ifconfig 2>/dev/null | awk '/inet /{print $2}'); do
  [ "$HOST" != "$ip" ] || { echo "REFUSED: $HOST 是本机的地址" >&2; exit 3; }
done

KEY="${INTEL_FLOOR_KEY:-$HOME/.ssh/oclp_macbook}"
SSH_OPTS=(-i "$KEY" -o IdentitiesOnly=yes -o ConnectTimeout=10 -o ServerAliveInterval=30)
rsh() { ssh "${SSH_OPTS[@]}" "$TARGET" "$@"; }
rcp() { scp -q "${SSH_OPTS[@]}" "$@"; }

rsh true || { echo "NOT RUN: 连不上 ${TARGET}（机器睡了、或不在同一网段）" >&2; exit 78; }
arch=$(rsh uname -m)
[ "$arch" = x86_64 ] || { echo "REFUSED: ${TARGET} 是 ${arch}，不是 Intel" >&2; exit 3; }

APP=.build/duo-validation-intel/WindowShade.app
FIXDIR=.build/glance-tests-intel
FIX=$FIXDIR/GlanceFixture.app
if [ "$BUILD" = 1 ]; then
  echo "==> 编 x86_64 --stage"
  (cd prototype && WINDOWSHADE_ARCH=x86_64 ./build.sh --stage)
fi
[ -d "$APP" ] || { echo "找不到 ${APP}（去掉 --no-build 重跑）" >&2; exit 1; }
lipo -archs "$APP/Contents/MacOS/WindowShade" | grep -qx x86_64 || { echo "$APP 不是纯 x86_64" >&2; exit 1; }

echo "==> 编 x86_64 GlanceFixture"
mkdir -p "$FIX/Contents/MacOS"
swiftc -O -target x86_64-apple-macos15.0 tests/fixtures/GlanceFixture.swift -o "$FIX/Contents/MacOS/GlanceFixture"
cat > "$FIX/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.windowshade.glance-fixture</string>
<key>CFBundleName</key><string>GlanceFixture</string>
<key>CFBundleExecutable</key><string>GlanceFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
</dict></plist>
PLIST
codesign --force -s - "$FIX" >/dev/null 2>&1 || true

echo "==> 传到 $TARGET:~/wsqa-run"
pack=$(mktemp -d -t intel-floor)
trap 'rm -rf "$pack"' EXIT
ditto -c -k --keepParent "$APP" "$pack/app.zip"
ditto -c -k --keepParent "$FIX" "$pack/fixture.zip"
rcp "$pack/app.zip" "$pack/fixture.zip" tests/vm/run-in-guest.sh scripts/energy-profile.sh "$TARGET:/tmp/"
# energy-profile.sh 会 cd 到脚本上一层；放进 ~/wsqa-run/scripts/，上一层就是 ~/wsqa-run。
rsh 'set -e; mkdir -p ~/wsqa-run/scripts
  pkill -x WindowShade 2>/dev/null || true; pkill -x GlanceFixture 2>/dev/null || true
  rm -rf ~/wsqa-run/WindowShade.app ~/wsqa-run/GlanceFixture.app
  ditto -x -k /tmp/app.zip ~/wsqa-run/ && ditto -x -k /tmp/fixture.zip ~/wsqa-run/
  mv /tmp/run-in-guest.sh ~/wsqa-run/run-in-guest.sh && mv /tmp/energy-profile.sh ~/wsqa-run/scripts/energy-profile.sh
  rm -f /tmp/app.zip /tmp/fixture.zip
  codesign --verify --strict ~/wsqa-run/WindowShade.app && echo "remote codesign: ok"'

echo "==> 远端准备：caffeinate、锁屏、负载"
rsh 'pkill -f "caffeinate -d -i -t 7200" 2>/dev/null; nohup caffeinate -d -i -t 7200 >/dev/null 2>&1 &' || true
locked=$(rsh 'ioreg -n Root -d1 | grep -c "CGSSessionScreenIsLocked\"=Yes"' || true)
[ "${locked:-0}" = 0 ] || { echo "NOT RUN: $TARGET 的屏幕锁着；先在那台机器上解锁（caffeinate 已开，不会再锁）" >&2; exit 78; }
wait_load() {
  local t0=$SECONDS load
  while :; do
    load=$(rsh 'sysctl -n vm.loadavg' | awk '{print $2}')
    awk -v l="$load" 'BEGIN{exit !(l < 6)}' && { echo "INFO load $load"; return 0; }
    (( SECONDS - t0 < 300 )) || { echo "NOT RUN: $TARGET 的 load $load 5 分钟都没降到 6 以下" >&2; return 1; }
    echo "INFO load $load ≥ 6，等 15 秒"; sleep 15
  done
}

MACHINE=$(rsh 'echo "$(sysctl -n hw.model) · $(sysctl -n machdep.cpu.brand_string | sed "s/(R)//g; s/(TM)//g; s/ CPU.*//; s/  */ /g") · macOS $(sw_vers -productVersion)"')
MACHINE="$MACHINE · x86_64 build"
# 「减少动态效果」开着时收起不播 Metal 卷帘（没有 present-* 两类），路径不同，记进机器描述里，比较时分开。
[ "$(rsh 'defaults read com.apple.universalaccess reduceMotion 2>/dev/null' || true)" != 1 ] || MACHINE="$MACHINE · 减少动态效果开"
OUT=.build/perf/intel-floor/$(date +%Y%m%d-%H%M%S)
mkdir -p "$OUT"
ledger_flag=(); [ "$LEDGER" = 1 ] || ledger_flag=(--no-ledger)
status=0
for r in $(seq 1 "$ROUNDS"); do
  wait_load || exit 78
  echo "==> hitch 第 ${r}／${ROUNDS} 遍（每类 ${HITCH_ROUNDS} 次）"
  # 真机比虚拟机快，但 m3 收起一次要 1–2 秒：每组总时限放到 30 分钟。
  rsh "WSQA_HITCH_ROUNDS=$HITCH_ROUNDS WSQA_TIMEOUT_SCALE=2 WSQA_SUITE_TIMEOUT=1800 bash ~/wsqa-run/run-in-guest.sh hitch" | tee "$OUT/summary-$r.txt" || status=$?
  rcp "$TARGET:wsqa-run/results/hitch.txt" "$OUT/hitch-$r.txt"
  scripts/perf-report.sh --parse "$OUT/hitch-$r.txt" --machine "$MACHINE" --app "$APP" ${ledger_flag[@]+"${ledger_flag[@]}"} || status=$?
done

if [ "$ENERGY" = 1 ]; then
  echo "==> 静置能耗（3 × 60 秒，别碰那台机器）"
  rsh 'bash ~/wsqa-run/scripts/energy-profile.sh ~/wsqa-run/WindowShade.app/Contents/MacOS/WindowShade' | tee "$OUT/energy.txt" || status=$?
fi
rsh 'pkill -f "caffeinate -d -i -t 7200"' 2>/dev/null || true
echo "intel-floor: 输出在 $OUT"
exit "$status"
