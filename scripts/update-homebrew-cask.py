#!/usr/bin/env python3
"""Update the WindowShade Homebrew cask version and per-architecture sha256.

用法：
  scripts/update-homebrew-cask.py --file /path/to/Casks/windowshade.rb \
    --version 1.0.23 \
    --arm-sha <zip 的 sha256> --intel-sha <-intel.zip 的 sha256>

只改 version 行与 on_arm / on_intel 里各自的第一个 sha256；url、livecheck、
依赖与 zap 清单原样保留。写回前校验两个哈希都是 64 位十六进制。
"""

from __future__ import annotations

import argparse
import os
import pathlib
import re
import sys
import tempfile
from typing import NoReturn


def fail(message: str) -> NoReturn:
    print(f"ERROR: {message}", file=sys.stderr)
    raise SystemExit(1)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--file", required=True, type=pathlib.Path)
    parser.add_argument("--version", required=True)
    parser.add_argument("--arm-sha", required=True)
    parser.add_argument("--intel-sha", required=True)
    args = parser.parse_args()

    for name, value in (("arm", args.arm_sha), ("intel", args.intel_sha)):
        if not re.fullmatch(r"[0-9a-f]{64}", value):
            fail(f"{name} sha256 不是 64 位小写十六进制：{value}")

    path = args.file
    if not path.is_file():
        fail(f"找不到 cask：{path}")
    text = path.read_text(encoding="utf-8")
    version = args.version.removeprefix("v")

    text, version_count = re.subn(
        r'(?m)^(\s*version\s+)"[^"]*"',
        rf'\1"{version}"',
        text,
        count=1,
    )
    if version_count != 1:
        fail("cask 里没有 version 行")

    for block, sha in (("on_arm", args.arm_sha), ("on_intel", args.intel_sha)):
        pattern = re.compile(
            rf'({re.escape(block)}\s+do\b.*?\bsha256\s+")[0-9a-f]{{64}}(")',
            re.S,
        )
        text, count = pattern.subn(rf"\g<1>{sha}\g<2>", text, count=1)
        if count != 1:
            fail(f"cask 里没有找到 {block} 的 sha256")

    fd, tmp = tempfile.mkstemp(prefix=path.name + ".", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)
    print(f"PASS cask: {path} version={version} arm={args.arm_sha[:8]}… intel={args.intel_sha[:8]}…")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
