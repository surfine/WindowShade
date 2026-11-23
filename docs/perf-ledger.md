# 卡顿账

`scripts/perf-report.sh` 每跑一次 `--hitch` 追加一行（只报不挡：数字对照 Apple 卡顿预算，不过线也不拦发布）。完整数据在 `.build/perf/<日期时间>-<build>.json`（kind、n、ratio、worst、p95、刷新率、档位）。

- 预算：真机 ratio < 5 ms/s 且 worst < 100 ms；虚拟机图形是半虚拟化的，只看 worst < 500 ms，ratio 仅供参考。
- 末列每类写作 `类 ratio(ms/s)/worst(ms)`；类有 fold、unfold、browser-open、browser-close、glance-show、glance-hide。
- 跑法：主机 `scripts/perf-report.sh --host`（先 `cd prototype && ./build.sh --stage`，本机闲置 20 秒以上）；虚拟机 `scripts/perf-report.sh --vm lume@<ip>`。
- `scripts/release-gate.sh` 会打印候选包 build 号对应的最近一行（INFO）。
- 从 2026-11-23（1254aa1f）起多记两类 `present-fold`、`present-unfold`：呈现侧，Metal drawable 真正上屏的间隔，同一预算。只算盖板看得见、动画在动的帧；盖板静止等藏窗／恢复确认的那段是起跑延迟，不算卡顿（探针另印 `start delay`）。主线程（不带 present-）照旧是显示链接量的。
- Intel 真机用 `scripts/intel-floor.sh user@host`（编 x86_64 包、传过去、跑两遍 hitch 和静置能耗，各记一行）。
- 2026-11-23 起的 MacBook10,1 行：那台机器开着「减少动态效果」（`com.apple.universalaccess reduceMotion = 1`），收起不播 Metal 卷帘、没有 present-* 两类；探针单窗口 fixture 第 1 轮之后都走最小化（focus handoff 判 stay-minimize）。和 11-22 那两行不是同一条路径，不能直接比。同一次的静置能耗：CPU 中位 0.07%、phys_footprint 29–31 MB。
- 2026-11-23 的 M5 browser-open 比 11-23 早先那两行高一倍（455–460 vs 196–226 ms/s）：同一台机器，原因未查证，可能是当时桌面上开着的 App 与窗口不同（新尺下 refreshPanel 每次打开 17 次）。比较时只和同一天、同一桌面状态的基线比。

| 日期 | 版本 (build) 提交 | 机器 | 刷新率 | 对照预算 | 各类 ratio/worst |
| --- | --- | --- | --- | --- | --- |
| 2026-10-18 | 1.0.18 (build 18) 752769708 | VM wsqa-manual · macOS 26.6.2 · 2 vCPU | 60 Hz | 超预算：browser-open（虚拟机仅 worst 判） | fold 402.3/326; unfold 606.1/350; browser-open 187.6/539; browser-close 87.9/204; glance-show 4.3/51; glance-hide 0.0/17 |
| 2026-11-22 | 1.0.22.1 (build 20261116.01) 05e2024f3 | MacBook10,1 · Intel Core m3-7Y32 · macOS 26.7.3 (OCLP) · x86_64 build | 60 Hz | 超预算：fold、unfold、browser-open、browser-close、glance-show | fold 293.3/245; unfold 243.9/74; browser-open 698.8/459; browser-close 72.3/61; glance-show 61.5/72; glance-hide 0.6/17 |
| 2026-11-22 | 1.0.22.1 (build 20261116.01) 05e2024f3 | MacBook10,1 · Intel Core m3-7Y32 · macOS 26.7.3 (OCLP) · x86_64 build | 60 Hz | 超预算：fold、unfold、browser-open、browser-close、glance-show | fold 280.6/166; unfold 237.8/117; browser-open 669.4/664; browser-close 38.4/50; glance-show 62.2/59; glance-hide 1.5/33 |
| 2026-11-23 | 1.0.22.1 (build 20261116.01) 05e2024f3 | Mac17,4 · Apple M5 · macOS 27.2.1 | 60 Hz | 超预算：fold、unfold、browser-open、browser-close、glance-show | fold 75.4/96; unfold 43.9/80; browser-open 195.7/136; browser-close 43.5/33; glance-show 27.8/54; glance-hide 0.6/33 |
| 2026-11-23 | 1.0.22.1 (build 20261116.01) 05e2024f3 | Mac17,4 · Apple M5 · macOS 27.2.1 | 60 Hz | 超预算：fold、unfold、browser-open、browser-close、glance-show | fold 70.0/88; unfold 41.4/58; browser-open 226.4/133; browser-close 43.7/35; glance-show 24.9/36; glance-hide 0.0/17 |
| 2026-11-23 | 1.0.22.1 (build 20261116.01) 1254aa1f4 | Mac17,4 · Apple M5 · macOS 27.2.1 | 60 Hz | 超预算：fold、unfold、browser-open、browser-close、glance-show、present-unfold | fold 54.0/60; unfold 45.4/59; browser-open 460.5/241; browser-close 43.5/50; glance-show 59.2/60; glance-hide 0.0/17; present-fold 0.0/17; present-unfold 12.1/33 |
| 2026-11-23 | 1.0.22.1 (build 20261116.01) 1254aa1f4 | Mac17,4 · Apple M5 · macOS 27.2.1 | 60 Hz | 超预算：fold、unfold、browser-open、browser-close、glance-show | fold 56.2/74; unfold 40.8/54; browser-open 454.7/234; browser-close 45.6/50; glance-show 56.5/55; glance-hide 2.4/33; present-fold 0.0/17; present-unfold 4.1/33 |
| 2026-11-23 | 1.0.22.1 (build 20261116.01) edf691fdb | Mac17,4 · Apple M5 · macOS 27.2.1 | 60 Hz | 超预算：fold、unfold、browser-open、browser-close、glance-show | fold 49.8/64; unfold 40.9/67; browser-open 192.6/105; browser-close 58.9/50; glance-show 47.5/55; glance-hide 0.6/33; present-fold 0.0/17; present-unfold 3.3/33 |
| 2026-11-23 | 1.0.22.1 (build 20261116.01) edf691fdb | Mac17,4 · Apple M5 · macOS 27.2.1 | 60 Hz | 超预算：fold、unfold、browser-open、browser-close、glance-show、present-unfold | fold 60.5/67; unfold 40.1/67; browser-open 178.3/100; browser-close 45.6/38; glance-show 40.3/60; glance-hide 0.6/33; present-fold 0.0/17; present-unfold 8.1/33 |
| 2026-11-23 | 1.0.22.1 (build 20261116.01) da4b946c4 | MacBook10,1 · Intel Core m3-7Y32 · macOS 26.7.3 · x86_64 build · 减少动态效果开 | 60 Hz | 超预算：fold、unfold、browser-open、browser-close、glance-show、glance-hide | fold 514.3/382; unfold 597.6/292; browser-open 414.4/447; browser-close 21.3/47; glance-show 7.7/33; glance-hide 7.5/25 |
| 2026-11-23 | 1.0.22.1 (build 20261116.01) da4b946c4 | MacBook10,1 · Intel Core m3-7Y32 · macOS 26.7.3 · x86_64 build · 减少动态效果开 | 60 Hz | 超预算：fold、unfold、browser-open、browser-close、glance-show、glance-hide | fold 507.4/300; unfold 604.6/300; browser-open 412.5/412; browser-close 25.8/45; glance-show 11.5/33; glance-hide 6.8/24 |
| 2026-11-23 | 1.0.22.1 (build 20261116.01) 12fe1220b | MacBook10,1 · Intel Core m3-7Y32 · macOS 26.7.3 · x86_64 build · 减少动态效果开 | 60 Hz | 超预算：fold、unfold、browser-open、browser-close、glance-show、glance-hide | fold 505.8/296; unfold 592.8/292; browser-open 349.9/429; browser-close 34.7/47; glance-show 5.1/25; glance-hide 5.7/25 |
| 2026-11-23 | 1.0.22.1 (build 20261116.01) 12fe1220b | MacBook10,1 · Intel Core m3-7Y32 · macOS 26.7.3 · x86_64 build · 减少动态效果开 | 60 Hz | 超预算：fold、unfold、browser-open、browser-close、glance-show、glance-hide | fold 519.0/292; unfold 603.3/300; browser-open 355.6/413; browser-close 32.0/46; glance-show 5.4/25; glance-hide 5.4/24 |
