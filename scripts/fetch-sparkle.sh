#!/bin/bash
# 下载固定版本的 Sparkle 发布包，核对 SHA-256，解出 sign_update / generate_keys / generate_appcast。
# 用法：scripts/fetch-sparkle.sh
# 成功时把工具目录打到 stdout；调用方可写：SPARKLE_DIR="$(scripts/fetch-sparkle.sh)"。
# 包里已经有工具时不重复下载。下载的包只解压、不执行；执行的是 Sparkle 官方发布的签名工具。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="2.10.0"
# 2026-11-28 从 GitHub Release 下载后计算；换版本时同时换这一行。
SHA256="c2bf58aa8387266ac179357b1415d6f2635f044da8be41042af32425dae6da0c"
DEST="${WINDOWSHADE_SPARKLE_DIR:-$ROOT/.build/sparkle/$VERSION}"

if [ -x "$DEST/bin/sign_update" ] && [ -x "$DEST/bin/generate_keys" ] && [ -x "$DEST/bin/generate_appcast" ]; then
  printf '%s\n' "$DEST"
  exit 0
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/windowshade-sparkle.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
archive="$tmp/Sparkle-$VERSION.tar.xz"
curl -fL --retry 3 --retry-delay 2 -o "$archive" \
  "https://github.com/sparkle-project/Sparkle/releases/download/$VERSION/Sparkle-$VERSION.tar.xz"
actual="$(shasum -a 256 "$archive" | awk '{print $1}')"
if [ "$actual" != "$SHA256" ]; then
  echo "ERROR: Sparkle $VERSION 的 SHA-256 不符：期望 $SHA256，实际 $actual" >&2
  exit 1
fi
mkdir -p "$tmp/out"
tar -xJf "$archive" -C "$tmp/out"
for tool in sign_update generate_keys generate_appcast; do
  [ -x "$tmp/out/bin/$tool" ] || { echo "ERROR: Sparkle 包里没有 bin/$tool" >&2; exit 1; }
done
mkdir -p "$(dirname "$DEST")"
rm -rf "$DEST"
mv "$tmp/out" "$DEST"
printf '%s\n' "$DEST"
