import QuartzCore

/// 呈现侧的卡顿尺（性能计划第 0 阶段第 3 条）：`HitchRecorder` 的显示链接只看得到主线程有没有按时让出每一帧，
/// GPU 或窗口服务器那一侧掉的帧它看不到。这里记收起／展开期间 Metal 路径每个 drawable 真正上屏的时刻
/// （`MTLDrawable.presentedTime`），探针拿去用 `HitchMeter` 同一套算法算出 `HITCH-present` 一行。
/// 只有探针在量的那段时间 `isRecording` 为真；平时 `FoldRenderer` 只多一次布尔判断，不存任何东西。
///
/// 只算「动画在动」的帧：面板还透明（等 GPU 就绪）时的帧看不见，盖板停在静止画面上等藏窗／恢复确认时
/// 画面本来就不该变——这两段都不是掉帧。静止那段的长度另记成起跑延迟（首个可见帧到首个在动的帧）。
@MainActor
enum PresentTimeline {
  struct Recording {
    /// 动画在动的帧的上屏时刻，排好序（秒，和 `CACurrentMediaTime` 同一时基）。
    var moving: [Double]
    /// 第一个看得见的帧上屏的时刻；没有可见帧为 nil。
    var firstVisible: Double?
    /// 起跑延迟：首个可见帧到首个在动的帧，秒。
    var startDelay: Double? {
      guard let firstVisible, let first = moving.first, first >= firstVisible else { return nil }
      return first - firstVisible
    }
  }

  private(set) static var isRecording = false
  private static var times: [CFTimeInterval] = []
  private static var firstVisible: CFTimeInterval?

  static func start() {
    times.removeAll(keepingCapacity: true)
    firstVisible = nil
    isRecording = true
  }

  static func stop() -> Recording {
    isRecording = false
    let out = Recording(moving: times.sorted(), firstVisible: firstVisible)
    times.removeAll()
    firstVisible = nil
    return out
  }

  /// `FoldRenderer` 的 presented handler 回到主线程后调用，只给编码时面板已经看得见的帧；
  /// `moving` 表示这一帧的动画进度和上一帧不同。同一时刻（几扇窗同帧上屏）只记一次。
  static func record(_ time: CFTimeInterval, moving: Bool) {
    guard isRecording, time > 0 else { return }
    if firstVisible.map({ time < $0 }) ?? true { firstVisible = time }
    guard moving, !times.contains(time) else { return }
    times.append(time)
  }
}
