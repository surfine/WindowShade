import QuartzCore

/// 呈现侧的卡顿尺（性能计划第 0 阶段第 3 条）：`HitchRecorder` 的显示链接只看得到主线程有没有按时让出每一帧，
/// GPU 或窗口服务器那一侧掉的帧它看不到。这里记收起／展开期间 Metal 路径每个 drawable 真正上屏的时刻
/// （`MTLDrawable.presentedTime`），探针拿去用 `HitchMeter` 同一套算法算出 `HITCH-present` 一行。
/// 只有探针在量的那段时间 `isRecording` 为真；平时 `FoldRenderer` 只多一次布尔判断，不存任何东西。
@MainActor
enum PresentTimeline {
  private(set) static var isRecording = false
  private static var times: [CFTimeInterval] = []

  static func start() {
    times.removeAll(keepingCapacity: true)
    isRecording = true
  }

  /// 停止并交回这段时间里按上屏时刻排好序的时间戳（秒，和 `CACurrentMediaTime` 同一时基）。
  static func stop() -> [Double] {
    isRecording = false
    let out = times.sorted()
    times.removeAll()
    return out
  }

  /// `FoldRenderer` 的 presented handler 回到主线程后调用；同一时刻（几扇窗同帧上屏）只记一次。
  static func record(_ time: CFTimeInterval) {
    guard isRecording, time > 0, !times.contains(time) else { return }
    times.append(time)
  }
}
