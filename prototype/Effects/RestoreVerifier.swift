import Foundation

enum RestoreObservation { case pending, visible, closed }

/// Separates restore acknowledgement from the platform mutation. Clock, observation and journal
/// acknowledgement are injected so timeouts, cancellation and retry use the same production logic.
final class RestoreVerifier {
  typealias Schedule = (TimeInterval, @escaping () -> Void) -> Void
  /// 一次读数，读完回调一次。性能计划 1C：生产路径在后台读 AX／CG、回主线程交结果，主线程不陪等。
  typealias AsyncObserve = (@escaping (RestoreObservation) -> Void) -> Void
  private let now: () -> TimeInterval
  private let schedule: Schedule
  private let isCurrent: () -> Bool
  private let observe: AsyncObserve
  private let acknowledge: () -> Void
  private let completion: (Bool) -> Void
  private var started = 0.0
  private var closedCount = 0
  private var finished = false

  /// 同步读数：当场读、当场回调，与改成回调之前逐字相同。
  convenience init(
    now: @escaping () -> TimeInterval, schedule: @escaping Schedule,
    isCurrent: @escaping () -> Bool, observe: @escaping () -> RestoreObservation,
    acknowledge: @escaping () -> Void, completion: @escaping (Bool) -> Void
  ) {
    self.init(now: now, schedule: schedule, isCurrent: isCurrent,
              asyncObserve: { done in done(observe()) },
              acknowledge: acknowledge, completion: completion)
  }

  init(
    now: @escaping () -> TimeInterval, schedule: @escaping Schedule,
    isCurrent: @escaping () -> Bool, asyncObserve observe: @escaping AsyncObserve,
    acknowledge: @escaping () -> Void, completion: @escaping (Bool) -> Void
  ) {
    self.now = now
    self.schedule = schedule
    self.isCurrent = isCurrent
    self.observe = observe
    self.acknowledge = acknowledge
    self.completion = completion
  }
  func start() {
    started = now()
    schedule(0) { self.check() }
  }
  private func check() {
    guard !finished, isCurrent() else {
      finished = true
      return
    }
    observe { result in self.checked(result) }
  }
  private func checked(_ result: RestoreObservation) {
    // 读数在途时被取消（展开被打断、又收起）：和同步版在读之前就发现一样，不确认、不回调。
    guard !finished, isCurrent() else {
      finished = true
      return
    }
    closedCount = result == .closed ? closedCount + 1 : 0
    if result == .visible || closedCount >= 2 {
      finished = true
      acknowledge()
      completion(result == .visible)
    } else if now() - started >= 1.5 {
      finished = true
      completion(false)
    } else {
      schedule(0.05) { self.check() }
    }
  }
}
