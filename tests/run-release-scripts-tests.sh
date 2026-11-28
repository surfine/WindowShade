#!/bin/bash
# 发布辅助脚本的纯逻辑回归：appcast 摘要提取、旧签名清理、保留最近三条、cask 字段替换。
# 不下载 Sparkle、不签名、不联网。
set -euo pipefail
cd "$(dirname "$0")/.."

python3 -I - <<'PY'
import importlib.util
import pathlib
import re
import tempfile

root = pathlib.Path.cwd()
spec = importlib.util.spec_from_file_location("make_appcast", root / "scripts" / "make-appcast.py")
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

assert mod.normalize_version("15.0") == "15.0.0"
assert mod.normalize_version("15") == "15.0.0"
assert mod.normalize_version("15.1.2.3") == "15.1.2"

signed = (
    '<?xml version="1.0"?><!-- sparkle-sign-warning:\n'
    'IMPORTANT: signed.\n'
    '--><rss><channel><item><title>1</title></item></channel></rss>\n'
    '<!-- sparkle-signatures:\nedSignature: abc\nlength: 12\n-->\n'
)
clean = mod.unsigned_feed(signed)
assert "sparkle-signatures" not in clean
assert "sparkle-sign-warning" not in clean
assert clean.endswith("</rss>")

def notes(body: str) -> pathlib.Path:
    path = pathlib.Path(tempfile.mkstemp(suffix=".md")[1])
    path.write_text(body, encoding="utf-8")
    return path

try:
    arm = notes("# v1\n\n### 一句话摘要（appcast 用）\n\n**粗体** 和 `代码`。\n\n### 下一节\n")
    assert mod.summary_from_notes(arm, False, "1.0.0") == "粗体 和 代码。"
    intel = notes("# v1\n\n### 一句话摘要（appcast 用）\n\n共用摘要。\n")
    assert mod.summary_from_notes(intel, True, "1.0.0") == "Intel 实验版 1.0.0：共用摘要。"
    marked = notes("<!-- appcast-summary:start -->\n标记摘要\n<!-- appcast-summary:end -->\n")
    assert mod.summary_from_notes(marked, False, "1.0.0") == "标记摘要"
finally:
    for path in (arm, intel, marked):
        path.unlink(missing_ok=True)

items = "".join(f"    <item>\n      <title>{i}</title>\n    </item>\n" for i in range(5))
kept = mod.keep_latest_three(items)
assert len(re.findall(r"^    <item>", kept, re.M)) == 3
assert "<title>0</title>" in kept and "<title>2</title>" in kept
assert "<title>3</title>" not in kept

print("PASS appcast helpers")
PY

work="$(mktemp -d "${TMPDIR:-/tmp}/windowshade-cask.XXXXXX")"
trap 'rm -rf "$work"' EXIT
cat > "$work/windowshade.rb" <<'RUBY'
cask "windowshade" do
  version "1.0.22"

  on_arm do
    sha256 "1111111111111111111111111111111111111111111111111111111111111111"

    url "https://example.test/WindowShade-v#{version}.zip"
  end
  on_intel do
    sha256 "2222222222222222222222222222222222222222222222222222222222222222"

    url "https://example.test/WindowShade-v#{version}-intel.zip"
  end
end
RUBY
python3 -I scripts/update-homebrew-cask.py --file "$work/windowshade.rb" --version 1.0.23 \
  --arm-sha aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  --intel-sha bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
grep -q 'version "1.0.23"' "$work/windowshade.rb"
grep -q 'sha256 "aaaaaaaa' "$work/windowshade.rb"
grep -q 'sha256 "bbbbbbbb' "$work/windowshade.rb"
ruby -c "$work/windowshade.rb" >/dev/null
if python3 -I scripts/update-homebrew-cask.py --file "$work/windowshade.rb" --version 1.0.24 \
  --arm-sha nope --intel-sha bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb 2>/dev/null; then
  echo "FAIL: 非十六进制 sha256 应被拒绝" >&2
  exit 1
fi
echo "PASS release scripts"
