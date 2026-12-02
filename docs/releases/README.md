# 发布说明

本目录保存每个已发布版本的源码文本，GitHub release 正文由它生成：
`gh release edit TAG --notes-file docs/releases/TAG.md`。

**读者是下载或更新 App 的 Mac 使用者**（会进 GitHub Releases 与 Sparkle 更新框）。写每一版说明时遵循 `/no-slop` 与 [../copy-guide.md](../copy-guide.md)：只说使用者看得到的改动与真实限制，不写内部压测数据（`ms/s`）、测试脚本名、符号名、commit hash 或构建 UUID。

## 候选（未发布）

（暂无）

## 已发布

| Tag | 主题 |
| --- | --- |
| v1.0.23 | 修复窗口浏览滚动条裁行，并减少收起、展开、窗口浏览与「看一眼」卡顿（Intel 实验版首次真机调校）。见 [v1.0.23.md](v1.0.23.md) |
| v1.0.22 | 修复刘海边界、台前调度三处问题、标题栏目标与蓝牙授权；移除四个无效开关，新装带回快捷键；新增内屏遮罩实验。见 [v1.0.22.md](v1.0.22.md) |
| v1.0.21 | 首个 Intel 实验版，刘海动画对齐 macOS 27.3；自动更新先走测试频道。见 [v1.0.21.md](v1.0.21.md) |
| v1.0.20 | 功能页与 8 个真开关；窗口修复（macOS 26 双击缩放、收起闪屏、刘海尺寸、角落停车）；见 [v1.0.20.md](v1.0.20.md) |
| v1.0.19 | 手感与稳定：刘海照系统灵动岛重做、上推全收与整批撤销、代理跟手、整理撤销、收起动画默认开；见 [v1.0.19.md](v1.0.19.md) |
| v1.0.18 | 默认值翻开＋OOBE 三页＋八页讲解带＋设置搜索＋DMG 首次安装；见 [v1.0.18.md](v1.0.18.md)、[发布关](https://github.com/surfine/WindowShade/blob/026091e9/docs/archive/2026-11-11/releases/v1.0.18-release-gate.md)、[默认值总账](v1.0.18-defaults.md) |
| v1.0.17 | 第一个 Developer ID 公证版（macOS 15 起）：换证书要手动下载一次；高级 → 关于、7 个捷径动作；见 [v1.0.17.md](v1.0.17.md)、[发布关](https://github.com/surfine/WindowShade/blob/026091e9/docs/archive/2026-11-11/releases/v1.0.17-release-gate.md) |
| v1.0.16 | 看不见的窗口，都在刘海里；见 [v1.0.16.md](v1.0.16.md) |
| v1.0.15 | 看一眼、标题栏手势与排布；见 [v1.0.15.md](v1.0.15.md) |
| v1.0.14 | 与系统浑然一体：统一外观、可访问性；见 [v1.0.14.md](v1.0.14.md) |
| v1.0.13 | 窗口浏览的成熟版；见 [v1.0.13.md](v1.0.13.md) |
| v1.0.12 | 悬停 Dock 图标看窗口；见 [v1.0.12.md](v1.0.12.md) |
| v1.0.11 | 原生纸面界面、折叠改进与互动历史官网；见 [v1.0.11.md](v1.0.11.md) |
| v1.0.10 | 动态卷帘效果、设备倾斜与设置重做；见 [v1.0.10.md](v1.0.10.md) |
| v1.0.9 | 崩溃后能找回窗口，预览更省电、缓存更省内存；见 [v1.0.9.md](v1.0.9.md) |
| v1.0 | 首次发布；见 [v1.0.md](v1.0.md) |

已发布版本的一次性发布关文档、清单草稿和验收清单（v1.0.16–v1.0.21）归档在 [../archive/2026-11-11/releases/](https://github.com/surfine/WindowShade/tree/026091e9/docs/archive/2026-11-11/releases)；这里只留发布说明和仍作参考的 [v1.0.18-defaults.md](v1.0.18-defaults.md)。

更早的补丁版本（v1.0.1–v1.0.9）只在 tag 中保留，没有单独的 release 页面。
