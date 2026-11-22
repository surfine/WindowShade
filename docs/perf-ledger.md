# 卡顿账

`scripts/perf-report.sh` 每跑一次 `--hitch` 追加一行（只报不挡：数字对照 Apple 卡顿预算，不过线也不拦发布）。完整数据在 `.build/perf/<日期时间>-<build>.json`（kind、n、ratio、worst、p95、刷新率、档位）。

- 预算：真机 ratio < 5 ms/s 且 worst < 100 ms；虚拟机图形是半虚拟化的，只看 worst < 500 ms，ratio 仅供参考。
- 末列每类写作 `类 ratio(ms/s)/worst(ms)`；类有 fold、unfold、browser-open、browser-close、glance-show、glance-hide。
- 跑法：主机 `scripts/perf-report.sh --host`（先 `cd prototype && ./build.sh --stage`，本机闲置 20 秒以上）；虚拟机 `scripts/perf-report.sh --vm lume@<ip>`。
- `scripts/release-gate.sh` 会打印候选包 build 号对应的最近一行（INFO）。

| 日期 | 版本 (build) 提交 | 机器 | 刷新率 | 对照预算 | 各类 ratio/worst |
| --- | --- | --- | --- | --- | --- |
| 2026-10-18 | 1.0.18 (build 18) 752769708 | VM wsqa-manual · macOS 26.6.2 · 2 vCPU | 60 Hz | 超预算：browser-open（虚拟机仅 worst 判） | fold 402.3/326; unfold 606.1/350; browser-open 187.6/539; browser-close 87.9/204; glance-show 4.3/51; glance-hide 0.0/17 |
| 2026-11-22 | 1.0.22.1 (build 20261116.01) 05e2024f3 | MacBook10,1 · Intel Core m3-7Y32 · macOS 26.7.3 (OCLP) · x86_64 build | 60 Hz | 超预算：fold、unfold、browser-open、browser-close、glance-show | fold 293.3/245; unfold 243.9/74; browser-open 698.8/459; browser-close 72.3/61; glance-show 61.5/72; glance-hide 0.6/17 |
| 2026-11-22 | 1.0.22.1 (build 20261116.01) 05e2024f3 | MacBook10,1 · Intel Core m3-7Y32 · macOS 26.7.3 (OCLP) · x86_64 build | 60 Hz | 超预算：fold、unfold、browser-open、browser-close、glance-show | fold 280.6/166; unfold 237.8/117; browser-open 669.4/664; browser-close 38.4/50; glance-show 62.2/59; glance-hide 1.5/33 |
| 2026-11-23 | 1.0.22.1 (build 20261116.01) 05e2024f3 | Mac17,4 · Apple M5 · macOS 27.2.1 | 60 Hz | 超预算：fold、unfold、browser-open、browser-close、glance-show | fold 75.4/96; unfold 43.9/80; browser-open 195.7/136; browser-close 43.5/33; glance-show 27.8/54; glance-hide 0.6/33 |
| 2026-11-23 | 1.0.22.1 (build 20261116.01) 05e2024f3 | Mac17,4 · Apple M5 · macOS 27.2.1 | 60 Hz | 超预算：fold、unfold、browser-open、browser-close、glance-show | fold 70.0/88; unfold 41.4/58; browser-open 226.4/133; browser-close 43.7/35; glance-show 24.9/36; glance-hide 0.0/17 |
