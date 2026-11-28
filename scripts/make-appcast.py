#!/usr/bin/env python3
"""给一份 appcast 加上新版本条目，用 Sparkle 的 sign_update 签整份清单。

为什么不用 generate_appcast：现有清单是手写条目（中文说明、link、informationalUpdate），
generate_appcast 会按目录里的 zip 重新生成，丢掉这些字段。这里只做三件事：
  1. 去掉旧签名块和旧警告；
  2. 在 <channel> 最前面插入/替换这一版的 <item>，保留最近三条；
  3. 用 Sparkle 2.10.0 的 sign_update 签整份清单，再验一次。

用法：
  WINDOWSHADE_SPARKLE_KEY="$(cat private-key)" scripts/make-appcast.py \
    --version 1.0.23 --build 20261201.01 \
    --zip prototype/dist/WindowShade-v1.0.23.zip \
    --feed site/public/appcast.xml \
    --notes docs/releases/v1.0.23.md \
    --out /tmp/appcast-1.0.23.xml

私钥从 WINDOWSHADE_SPARKLE_KEY 读（generate_keys -x 导出的文件内容）；
也可以用 --key-file 指向文件。工具目录默认 .build/sparkle/2.10.0，
先跑 scripts/fetch-sparkle.sh。
"""

from __future__ import annotations

import argparse
import base64
import email.utils
import os
import pathlib
import plistlib
import re
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from typing import NoReturn

ROOT = pathlib.Path(__file__).resolve().parent.parent
DEFAULT_SPARKLE = ROOT / ".build" / "sparkle" / "2.10.0"
GITHUB = "https://github.com/surfine/WindowShade"
SUMMARY_HEADINGS = ("一句话摘要（appcast 用）", "摘要（appcast 用）")
INTEL_SUMMARY_HEADINGS = ("Intel 摘要（appcast 用）", "Intel 版摘要（appcast 用）")
SIGNATURE = "<!-- sparkle-signatures:"
WARNING = "<!-- sparkle-sign-warning:"


def fail(message: str) -> NoReturn:
    print(f"ERROR: {message}", file=sys.stderr)
    raise SystemExit(1)


def read_key(path: str | None) -> bytes:
    if path and path != "-":
        try:
            return pathlib.Path(path).read_bytes()
        except OSError as error:
            fail(f"读不到私钥文件 {path}: {error}")
    value = os.environ.get("WINDOWSHADE_SPARKLE_KEY", "")
    if not value:
        fail(
            "没有 Sparkle 私钥。先在钥匙串所在 Mac 上运行 "
            "`<Sparkle 2.10.0>/bin/generate_keys -x private-key`，"
            "再把文件内容放进 WINDOWSHADE_SPARKLE_KEY（CI 里是 secret）。"
        )
    return value.encode()


def verify_key(key: bytes, expected_public: str) -> None:
    """私钥必须与 App 里钉住的 SUPublicEDKey 成对；不然用户会拒绝整份清单。

    用 openssl 从 32 字节种子导出公钥，避免在 CI 里为 cryptography 装 Rust 轮子。
    """
    try:
        raw = base64.b64decode(b"".join(key.split()), validate=True)
    except Exception:
        fail("Sparkle 私钥不是 base64。")
    if len(raw) != 32:
        fail(f"Sparkle 私钥应是 32 字节种子的 base64，实际 {len(raw)} 字节。")
    # Ed25519 私钥的 PKCS#8 DER 前缀 + 32 字节种子；公钥 SPKI DER 的最后 32 字节是公钥。
    prefix = bytes.fromhex("302e020100300506032b657004220420")
    with tempfile.TemporaryDirectory() as work:
        der = pathlib.Path(work) / "sparkle-key.der"
        pub = pathlib.Path(work) / "sparkle-pub.der"
        der.write_bytes(prefix + raw)
        try:
            result = subprocess.run(
                ["openssl", "pkey", "-inform", "DER", "-in", str(der),
                 "-pubout", "-outform", "DER", "-out", str(pub)],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
        except OSError as error:
            fail(f"找不到 openssl 或无法执行：{error}")
        if result.returncode != 0:
            fail(
                "openssl 无法从 Sparkle 私钥导出公钥："
                f"{result.stderr.decode(errors='replace').strip()}；需要支持 Ed25519 的 OpenSSL 3+。"
            )
        spki = pub.read_bytes()
        if len(spki) != 44:
            fail(f"openssl 输出的 Ed25519 公钥长度不对：{len(spki)} 字节")
        public = spki[-32:]
    got = base64.b64encode(public).decode()
    if expected_public and got != expected_public:
        fail(
            f"Sparkle 私钥对应的公钥 {got} 与 Info.plist 的 SUPublicEDKey "
            f"{expected_public} 不匹配；已装的 App 会拒绝这份清单。"
        )


def find_sparkle(sparkle_dir: str | None) -> pathlib.Path:
    directory = pathlib.Path(sparkle_dir) if sparkle_dir else DEFAULT_SPARKLE
    sign = directory / "bin" / "sign_update"
    if not os.access(sign, os.X_OK):
        fail(f"找不到可执行的 {sign}；先跑 scripts/fetch-sparkle.sh")
    return sign


def plist_from_zip(zip_path: pathlib.Path) -> dict:
    with tempfile.TemporaryDirectory() as work:
        plist_path = pathlib.Path(work) / "Info.plist"
        with plist_path.open("wb") as out:
            result = subprocess.run(
                ["unzip", "-p", str(zip_path), "WindowShade.app/Contents/Info.plist"],
                stdout=out,
                stderr=subprocess.PIPE,
            )
        if result.returncode != 0:
            fail(f"读不出 {zip_path} 里的 Info.plist：{result.stderr.decode(errors='replace').strip()}")
        try:
            with plist_path.open("rb") as handle:
                return plistlib.load(handle)
        except Exception as error:
            fail(f"解析 {zip_path} 里的 Info.plist 失败：{error}")


def normalize_version(value: str) -> str:
    parts = value.split(".")
    while len(parts) < 3:
        parts.append("0")
    return ".".join(parts[:3])


def strip_markdown(text: str) -> str:
    text = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", text)
    text = re.sub(r"\*\*(.+?)\*\*", r"\1", text)
    text = text.replace("__", "").replace("`", "")
    return re.sub(r"\s+", " ", text).strip()


def section(text: str, headings: tuple[str, ...]) -> str | None:
    for heading in headings:
        match = re.search(rf"^###\s+{re.escape(heading)}\s*$", text, re.M)
        if not match:
            continue
        rest = text[match.end():]
        next_heading = re.search(r"^#{1,3}\s+", rest, re.M)
        body = rest[: next_heading.start()] if next_heading else rest
        body = strip_markdown(body)
        if body:
            return body
    return None


def summary_from_notes(notes_path: pathlib.Path, intel: bool, version: str) -> str:
    text = notes_path.read_text(encoding="utf-8")
    marker = re.search(
        r"<!--\s*appcast-summary:start\s*-->(.*?)<!--\s*appcast-summary:end\s*-->",
        text,
        re.S,
    )
    if marker:
        body = strip_markdown(marker.group(1))
        if body:
            return body
    if intel:
        own = section(text, INTEL_SUMMARY_HEADINGS)
        if own:
            return own
        base = section(text, SUMMARY_HEADINGS)
        if base:
            return f"Intel 实验版 {version}：{base}"
    else:
        base = section(text, SUMMARY_HEADINGS)
        if base:
            return base
    fail(
        f"{notes_path} 里没有 appcast 摘要。加一段 "
        "`### 一句话摘要（appcast 用）`，或用 "
        "<!-- appcast-summary:start -->…<!-- appcast-summary:end --> 标出。"
    )


def unsigned_feed(text: str) -> str:
    text = re.sub(r"\n?" + re.escape(SIGNATURE) + r".*\Z", "", text, flags=re.S).rstrip()
    text = re.sub(
        r"(<\?xml[^>]*\?>)\s*" + re.escape(WARNING) + r".*?-->",
        r"\1",
        text,
        flags=re.S,
    )
    return text


def sign_blob(sign_update: pathlib.Path, key: bytes, path: pathlib.Path) -> None:
    result = subprocess.run(
        [str(sign_update), "--ed-key-file", "-", str(path)],
        input=key,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if result.returncode != 0:
        fail(f"sign_update 签 {path} 失败：{result.stderr.decode(errors='replace').strip()}")
    verify = subprocess.run(
        [str(sign_update), "--ed-key-file", "-", "--verify", str(path)],
        input=key,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if verify.returncode != 0:
        fail(f"sign_update 验 {path} 失败：{verify.stderr.decode(errors='replace').strip()}")


def zip_signature(sign_update: pathlib.Path, key: bytes, zip_path: pathlib.Path) -> str:
    result = subprocess.run(
        [str(sign_update), "--ed-key-file", "-", "-p", str(zip_path)],
        input=key,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if result.returncode != 0:
        fail(f"sign_update 签 zip 失败：{result.stderr.decode(errors='replace').strip()}")
    signature = result.stdout.decode().strip()
    try:
        raw = base64.b64decode(signature, validate=True)
    except Exception:
        fail(f"sign_update 输出的签名不是 base64：{signature!r}")
    if len(raw) != 64:
        fail(f"EdDSA 签名应为 64 字节，实际 {len(raw)}")
    return signature


def item_block(
    version: str,
    build: str,
    pub_date: str,
    minimum: str,
    summary: str,
    url: str,
    length: int,
    signature: str,
    intel: bool,
    channel: str | None,
    phased: int | None,
    informational: bool,
) -> str:
    if "]]>" in summary:
        summary = summary.replace("]]>", "]]]]><![CDATA[>")
    lines = [
        "    <item>",
        f"      <title>{version}</title>",
        f"      <pubDate>{pub_date}</pubDate>",
        f"      <sparkle:version>{build}</sparkle:version>",
        f"      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>",
        f"      <sparkle:minimumSystemVersion>{minimum}</sparkle:minimumSystemVersion>",
    ]
    if not intel:
        lines.append("      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>")
    if channel:
        lines.append(f"      <sparkle:channel>{channel}</sparkle:channel>")
    if phased:
        lines.append(f"      <sparkle:phasedRolloutInterval>{phased}</sparkle:phasedRolloutInterval>")
    if informational:
        lines.extend(
            [
                "      <sparkle:informationalUpdate>",
                "        <sparkle:belowVersion>17</sparkle:belowVersion>",
                "      </sparkle:informationalUpdate>",
            ]
        )
    lines.extend(
        [
            f"      <link>{GITHUB}/releases/tag/v{version}</link>",
            f"      <description><![CDATA[{summary}]]></description>",
            f'      <enclosure url="{url}" length="{length}" '
            f'type="application/octet-stream" sparkle:edSignature="{signature}"></enclosure>',
            "    </item>",
        ]
    )
    return "\n".join(lines) + "\n"


def keep_latest_three(feed: str) -> str:
    item = re.compile(r"\n?    <item>.*?    </item>\n?", re.S)
    matches = list(item.finditer(feed))
    if len(matches) <= 3:
        return feed
    for match in reversed(matches[3:]):
        feed = feed[: match.start()] + feed[match.end() :]
    return feed


def main() -> int:
    parser = argparse.ArgumentParser(description="Insert and sign one WindowShade appcast item.")
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    parser.add_argument("--zip", required=True, type=pathlib.Path)
    parser.add_argument("--feed", required=True, type=pathlib.Path)
    parser.add_argument("--notes", required=True, type=pathlib.Path)
    parser.add_argument("--out", type=pathlib.Path)
    parser.add_argument("--intel", action="store_true")
    parser.add_argument("--channel", default=None)
    parser.add_argument("--phased", type=int, default=None)
    parser.add_argument("--no-informational", action="store_true")
    parser.add_argument("--key-file", default=None)
    parser.add_argument("--sparkle-dir", default=None)
    parser.add_argument("--pub-date", default=None, help=argparse.SUPPRESS)
    args = parser.parse_args()

    version = args.version.removeprefix("v")
    if not args.zip.is_file():
        fail(f"找不到 zip：{args.zip}")
    if not args.feed.is_file():
        fail(f"找不到 feed：{args.feed}")
    if not args.notes.is_file():
        fail(f"找不到发布说明：{args.notes}")
    if args.phased is not None and args.phased <= 0:
        fail("--phased 必须是正整数（秒）")

    plist = plist_from_zip(args.zip)
    got_version = str(plist.get("CFBundleShortVersionString", ""))
    got_build = str(plist.get("CFBundleVersion", ""))
    minimum = normalize_version(str(plist.get("LSMinimumSystemVersion", "15.0")))
    if got_version != version:
        fail(f"zip 的版本是 {got_version}，不是 {version}")
    if got_build != args.build:
        fail(f"zip 的 build 是 {got_build}，不是 {args.build}")

    summary = summary_from_notes(args.notes, args.intel, version)
    feed = unsigned_feed(args.feed.read_text(encoding="utf-8"))
    # 同一 build 重跑时沿用原条目的 pubDate，避免重试把清单和签名无谓地改一遍。
    existing = re.search(
        rf"(?s)<item>.*?<sparkle:version>{re.escape(args.build)}</sparkle:version>.*?</item>",
        feed,
    )
    existing_pub = None
    if existing:
        match = re.search(r"<pubDate>(.*?)</pubDate>", existing.group(0), re.S)
        if match:
            existing_pub = match.group(1).strip() or None
    pub_date = args.pub_date or existing_pub or email.utils.format_datetime(datetime.now(timezone.utc))
    url = f"{GITHUB}/releases/download/v{version}/WindowShade-v{version}"
    url += "-intel.zip" if args.intel else ".zip"

    sparkle = find_sparkle(args.sparkle_dir)
    key = read_key(args.key_file)
    verify_key(key, str(plist.get("SUPublicEDKey", "")))
    signature = zip_signature(sparkle, key, args.zip)
    item = item_block(
        version=version,
        build=args.build,
        pub_date=pub_date,
        minimum=minimum,
        summary=summary,
        url=url,
        length=args.zip.stat().st_size,
        signature=signature,
        intel=args.intel,
        channel=args.channel,
        phased=args.phased,
        informational=not args.no_informational,
    )
    # 同一 build 重跑时替换旧条目，避免重试产生重复项。
    feed = re.sub(
        r"\n?    <item>.*?    </item>\n?",
        lambda match: ""
        if f"<sparkle:version>{args.build}</sparkle:version>" in match.group(0)
        else match.group(0),
        feed,
        flags=re.S,
    )
    first = re.search(r"^    <item>", feed, re.M)
    if first:
        feed = feed[: first.start()] + item + "\n" + feed[first.start() :]
    else:
        close = feed.index("  </channel>")
        feed = feed[:close] + item + "\n" + feed[close:]
    feed = keep_latest_three(feed).rstrip() + "\n"

    out = args.out or args.feed
    out.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=out.name + ".", suffix=".xml", dir=str(out.parent))
    tmp = pathlib.Path(tmp_name)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(feed)
        sign_blob(sparkle, key, tmp)
        os.replace(tmp, out)
    finally:
        if tmp.exists():
            tmp.unlink()
    print(
        f"PASS appcast: {out}  version={version} build={args.build} "
        f"items={len(re.findall(r'^    <item>', out.read_text(encoding='utf-8'), re.M))} "
        f"bytes={out.stat().st_size}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
