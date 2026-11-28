# 发布自动化

2026-11-28 起，发布拆成两个 workflow：

| workflow | 触发 | 做什么 |
|---|---|---|
| `release-candidate.yml` | 推 `v*` tag，或手动 dispatch | 两个架构的 Developer ID 构建、公证、zip/DMG、候选 appcast、发布关；产物留在 run 的 artifact 里，不建 Release、不部署 |
| `release-publish.yml` | 手动 dispatch + `release` environment 审批 | 下载候选产物，建/更新 GitHub Release，写 appcast 与 README 状态行，部署 Cloudflare Pages，更新 Homebrew tap，核对线上 |

发布仍然不是“全自动无人值守”：台前调度门禁与 L3/L4 真机证据必须由人在本机跑，`release` environment 的审批是确认点。自动化省掉的是构建、签名、公证、打包、传包、清单、站点与 cask 的机械步骤。

## 一次性配置

### 1. `release` environment

GitHub → Settings → Environments → New environment `release`：

- Required reviewers 加 Aaron（自己触发、自己审批是允许的；**不要**开 Prevent self-review）。
- 不需要额外的 deployment branch 限制；workflow 只在 `workflow_dispatch` 时进入这个 environment。

### 2. Secrets

签名与公证的 secret 放在 **repository secrets**（`release-candidate` 没有 environment，也要用）：

| secret | 用途 |
|---|---|
| `DEVELOPER_ID_P12_BASE64` | Developer ID Application 证书 `.p12` 的 base64（导出时带证书链） |
| `DEVELOPER_ID_P12_PASSWORD` | `.p12` 的密码 |
| `NOTARY_APPLE_ID` | Apple ID；本仓库是 `xsurfine@gmail.com` |
| `NOTARY_PASSWORD` | 该 Apple ID 的 App 专用密码（不是登录密码） |
| `NOTARY_TEAM_ID` | Apple Developer Team ID；本仓库是 `DQ45KFVHJ8` |
| `SPARKLE_PRIVATE_KEY` | `generate_keys -x` 导出的 EdDSA 私钥文件内容 |

当前仓库使用 Apple ID + App 专用密码公证。三个 `NOTARY_APPLE_ID` / `NOTARY_PASSWORD` / `NOTARY_TEAM_ID` 必须同时存在；只设其中一两个，action 会在导入凭证时报错。**不要**同时设 `NOTARY_KEY_P8_BASE64`，因为 action 会优先走 API key 分支，而没有 Issuer ID 的 Team key 会 401。

Cloudflare 与 Homebrew 只有发布 job 用，放在 **environment secrets**（`release`）：

| secret | 用途 |
|---|---|
| `CLOUDFLARE_API_TOKEN` | Cloudflare Pages 部署 token |
| `CLOUDFLARE_ACCOUNT_ID` | Cloudflare account ID |
| `HOMEBREW_TAP_TOKEN` | `surfine/homebrew-tap` 的 fine-grained PAT（Contents: Read and write） |

App Store Connect API key 是可选替代路径：设 `NOTARY_KEY_P8_BASE64`、`NOTARY_KEY_ID`，Team key 再设 `NOTARY_ISSUER_ID`。当前仓库没有设置这三个，保持 Apple ID 路径即可。

### 3. 导出证书与私钥

Developer ID（在钥匙串里有证书的那台 Mac）：

```sh
# Keychain Access → 我的证书 → Developer ID Application: … → 导出…
# 导出格式 .p12，设一个密码（导出时带上证书链）
base64 -i DeveloperID.p12 > /tmp/developer-id.b64
gh secret set DEVELOPER_ID_P12_BASE64 < /tmp/developer-id.b64
gh secret set DEVELOPER_ID_P12_PASSWORD
rm /tmp/developer-id.b64 DeveloperID.p12
```

App Store Connect API key（可选；当前仓库未使用）：

```sh
# App Store Connect → 用户和访问 → 集成 → App Store Connect API → 团队密钥 → 生成
# 只给一次下载机会；Team key 的 Issuer ID 在同一页，Individual key 没有 issuer
base64 -i AuthKey_XXXXXXXXXX.p8 > /tmp/notary-key.b64
gh secret set NOTARY_KEY_P8_BASE64 < /tmp/notary-key.b64
gh secret set NOTARY_KEY_ID
# Team key 才需要；Individual key 跳过这一行
gh secret set NOTARY_ISSUER_ID
rm /tmp/notary-key.b64
```

要用这条路径，设置 `NOTARY_KEY_P8_BASE64` 与 `NOTARY_KEY_ID`（Team key 再加 `NOTARY_ISSUER_ID`）；action 会优先走 API key，Apple ID 三个 secret 可以保留作备用。

Sparkle 私钥（钥匙串里的账号是 `windowshade`，不是工具默认的 `ed25519`）：

```sh
SPARKLE="$(scripts/fetch-sparkle.sh)"
"$SPARKLE/bin/generate_keys" --account windowshade -x /tmp/windowshade-sparkle.key
gh secret set SPARKLE_PRIVATE_KEY < /tmp/windowshade-sparkle.key
rm /tmp/windowshade-sparkle.key

# 必须和 App 里钉住的公钥成对；make-appcast.py 也会硬核对
"$SPARKLE/bin/generate_keys" --account windowshade -p
# 输出应等于 prototype/Info.plist 的 SUPublicEDKey
```

**不要把现有 Sparkle 私钥换成新生成的**：`SUPublicEDKey` 已经钉在已安装的 App 里，换钥匙会让所有老用户拒绝新清单。私钥丢了就只能在用户手动安装的版本里换公钥；先把私钥备份到密码管理器。

Cloudflare 与 Homebrew：

```sh
# My Profile → API Tokens → Create Token → Cloudflare Pages: Edit（账号范围）
gh secret set CLOUDFLARE_API_TOKEN --env release
gh secret set CLOUDFLARE_ACCOUNT_ID --env release
# fine-grained PAT：只给 surfine/homebrew-tap 的 Contents: Read and write
gh secret set HOMEBREW_TAP_TOKEN --env release
```

检查：

```sh
gh secret list
gh secret list --env release
```

### 4. 确认 tools

`release-candidate` 会跑 `scripts/fetch-sparkle.sh` 下载固定版本 2.10.0 并核对 SHA-256；`release-publish` 用同一个工具签 appcast。两个 workflow 都装 `jsonschema` 的门禁 venv；Sparkle 公钥核对用系统 `openssl`，不额外装 Python 包。

## 发布一版

### 1. Release PR

在 `main` 上开一个 PR，只做发布准备：

- 升 `prototype/Info.plist` 的 `CFBundleShortVersionString` 与 `CFBundleVersion`（日期制 `YYYYMMDD.NN`）。
- 新增 `docs/releases/v<版本>.md`。appcast 摘要必须有一节：

  ```markdown
  ### 一句话摘要（appcast 用）

  一到三段用户看得懂的话。
  ```

  Intel 版默认在这段前面加“Intel 实验版 X：”；要单独写就用 `### Intel 摘要（appcast 用）`。
- 更新 `CHANGELOG.md`、站点文案、README 里需要人工改的部分。
- DMG 的 Finder 排版模板 `assets/dmg/DS_Store` 不在仓库时，候选 DMG 仍可用，只是图标不排版；发版前在能开 Finder 的 Mac 上跑一次
  `bash scripts/make-dmg.sh --capture-template`，把 `assets/dmg/DS_Store` 提交（`.gitignore` 已留例外）。
- `bash scripts/check-release-version.sh` 必须 PASS。
- 跑 `scripts/local-gate.sh check`，以及这次改动相关的 unit/AppKit。

合进 `main`。

### 2. 人跑发布证据

在发版 Mac 上，对将要发的源码跑：

```sh
cd prototype && ./build.sh --stage
cd ..
bash scripts/stage-manager-gate.sh          # 外接屏 + 副屏至少两张桌面
bash tests/run-glance-probe.sh --fold-timing
bash tests/run-glance-probe.sh --restore-guard
# 改到窗口行为时再跑 gesture / native-tabs / window-frame
```

L4 虚拟机每周与发版前各跑一轮：`tests/vm/run-core-probes.sh lume@…`。把结果写进 Release PR。**这些证据不齐，不要进第 6 步的正式发布。**

### 3. 打 tag

```sh
git tag v1.0.23
git push origin v1.0.23
```

`release-candidate` 自动开始。tag 只能指向已经合入 `main` 的提交；workflow 会核对 tag、`Info.plist`、`docs/releases/v<版本>.md` 三者一致。

### 4. 看候选 run

```sh
gh run list --workflow=release-candidate.yml --limit 5
gh run watch <run-id>
```

成功的 run 有两个 artifact：

- `release-artifacts`：两个 zip、DMG、各自的 `.sha256`、候选 appcast、发布关日志、发布说明。
- `release-dsym`：两个架构的 dSYM zip（**不上传 Release**）。artifact 只保留 30 天，**发布后要下载到长期存档**（和 zip 一起）；GitHub artifact 不是永久存档，丢了就还原不了那一版的崩溃。

候选 job 会在需要时安装 Rosetta（`sudo softwareupdate --install-rosetta`），供 Intel 包的 `--self-check` 与发布关使用。

失败时先看 `release-artifacts` 里的 `release-gate-*.log`。基础设施问题可以用 `workflow_dispatch` 对同一个 tag 重跑；源码要改就升 build/版本、打新 tag，**不要移动旧 tag**。候选产物只保留 30 天，发布要在这个窗口内完成，否则重跑一次 candidate。

### 5. dry-run

Actions → `release-publish` → Run workflow：

| 输入 | 第一次建议 |
|---|---|
| `tag` | `v1.0.23` |
| `candidate_run_id` | 留空（按 tag 自动找最近一次成功候选） |
| `channel` | `beta` |
| `phased` | `86400`（或留空） |
| `dry_run` | `true` |

在 `release` environment 上 approve。dry-run 会下载候选产物、核对 SHA、生成并签名 appcast、更新三份 README 状态行，然后上传 `publish-dry-run-<run-id>` artifact；**不建 Release、不推送、不部署**。下载 artifact 检查新条目、版本号、build、edSignature 与 README 状态行。dry-run 只要求 `SPARKLE_PRIVATE_KEY`；Cloudflare/Homebrew 的三个 secret 只在 `dry_run=false` 时检查。

### 6. beta

同一次 dispatch，把 `dry_run` 改成 `false`，`channel` 仍是 `beta`，approve。workflow 会：

1. 建/更新 GitHub Release，上传两个 zip、DMG、`.sha256`、`appcast-intel.xml`；
2. 把带 `<sparkle:channel>beta</sparkle:channel>` 的条目写进两份 appcast，提交并推送 `release: v<版本>`；
3. `npm ci && npm run deploy` 部署 Cloudflare Pages；
4. 更新 `surfine/homebrew-tap` 的 version 与两个 sha256，跑 `brew style` / `brew audit` 后提交；
5. `curl` 线上 appcast 和 Release 资产，逐个核对 SHA。

beta 用户装上看一天。确认没问题再走 stable。

### 7. stable

再 dispatch 一次：`channel=stable`，`phased=86400`（或留空），`dry_run=false`，approve。appcast 条目会去掉 channel 标记；其余步骤与 beta 相同，可重复执行（Release 资产 `--clobber`、同 build 的 appcast 条目替换、cask 已是最新就跳过）。

## 重试与撤回

- **候选失败**：基础设施（notary 超时、runner 掉线）用同一个 tag 重跑 candidate；源码或版本要改就升 build、打新 tag。
- **发布失败**：重新 dispatch 同一个 tag。每一步都是幂等的：Release 资产覆盖、appcast 同 build 替换、README 已最新就不提交、站点重部署、cask 已最新就跳过。
  `--clobber` 只重传**同一次候选产物**；它不重建包，所以和“不要换包重发同一版”不冲突。要换包必须升 build、打新 tag。
- **beta 后要停下**：不要再 dispatch stable；beta 条目留在清单里，只有 beta 频道用户会收到。要彻底撤回，按 [DEVELOPMENT.md](../DEVELOPMENT.md) 的手工流程从两份清单删掉条目、重新签整份清单、重新部署。
- **发布后发现严重问题**：发一个更高 build 的修复版；不要移动已发布的 tag。

## 安全边界

- `release-candidate` 只在 tag 或手动 dispatch 时跑，PR 不接触签名 secret。
- `release-publish` 进入 `release` environment，required reviewer 是人工确认点；它需要 `contents: write` 才能建 Release、推 appcast/README。
- 签名与 Sparkle 私钥是 repository secrets；Cloudflare/Homebrew 是 environment secrets，只有发布 job 拿得到。
- 不要把 `.p12`、`.p8`、Sparkle 私钥、Cloudflare token 写进仓库或日志。workflow 不打开 `set -x`。
- Actions 目前按主版本号引用；如果要更严的供应链控制，可以以后把 `actions/*` 钉到 commit SHA。

## 故障排查

| 现象 | 先看 |
|---|---|
| `security import` 或 codesign 找不到身份 | `.p12` 是否带证书链；`security find-identity -v -p codesigning` 的输出 |
| notarytool 认证失败 | 当前 Apple ID 路径看 `NOTARY_APPLE_ID` / `NOTARY_PASSWORD` / `NOTARY_TEAM_ID` 是否齐全、App 专用密码是否被撤销；改用 API key 时看 Key ID / Issuer ID 是否成对。`--keychain` 是否指向 build keychain |
| `make-appcast.py` 报 SUPublicEDKey 不匹配 | 导出的 Sparkle 私钥不是 App 里钉住的那把；不要换公钥，换回正确私钥 |
| release gate 第 3 步 DR 不同 | 证书换了；走“换证书的一版”流程（见 DEVELOPMENT.md） |
| 线上 appcast 还是旧 build | Cloudflare Pages 部署是否成功；`curl` 加 `-H 'Cache-Control: no-cache'` 再看 |
| Homebrew audit 失败 | 先看 `brew style` 与 `brew audit --cask --strict --online surfine/tap/windowshade` 的具体行；修好再重跑 publish |
| 候选 run 找不到 | tag 是否在 `main` 上；`release-candidate` 是否成功；必要时手动填 `candidate_run_id` |
