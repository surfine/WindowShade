// FoldVerifier 的读数改成回调之后（性能计划 1B）：生产路径在后台读 AX、回到主线程才交结果。
// 这里钉住三件事：读数延后到来时，判定与当场读完全相同；读数到来时验证链已过期，不出结果、只交给 onExpired；
// 补救之后的延后读数照样按 0.35 s／迟到观察的顺序走。DuoCoreTests 里同步版的用例在门禁之外（Metal），
// 所以这一组单独成脚本进 L1。
import Foundation

@main
@MainActor
struct FoldVerifierTests {
  final class Clock {
    var time = 0.0
    var tasks: [(Double, () -> Void)] = []
    func schedule(_ delay: Double, _ action: @escaping () -> Void) { tasks.append((time + delay, action)) }
    func advance(_ delta: Double) {
      let end = time + delta
      while let next = tasks.enumerated().min(by: { $0.element.0 < $1.element.0 }), next.element.0 <= end {
        tasks.remove(at: next.offset)
        time = next.element.0
        next.element.1()
      }
      time = end
    }
  }
  typealias V = FoldVerifier
  static var failures = 0
  static func expect(_ ok: Bool, _ name: String) {
    print(ok ? "ok   \(name)" : "FAIL \(name)")
    if !ok { failures += 1 }
  }

  /// 读数要过 `lag` 秒才回来（模拟后台读 AX 再回主线程）。lag = nil 表示当场同步回调。
  final class Scenario {
    let clock = Clock()
    var fresh = true
    var reading: V.Observation
    var salvaged: V.Observation
    var reads = 0, salvages = 0, expired = 0
    var results: [V.Observation] = []
    var resultTimes: [Double] = []
    let lag: Double?
    var late: Double = 0
    init(reading: V.Observation, salvaged: V.Observation, lag: Double?, late: Double = 0) {
      self.reading = reading; self.salvaged = salvaged; self.lag = lag; self.late = late
    }
    func deliver(_ value: @escaping () -> V.Observation, _ done: @escaping (V.Observation) -> Void) {
      if let lag { clock.schedule(lag) { done(value()) } } else { done(value()) }
    }
    lazy var verifier: V = {
      if lag == nil {
        return V(schedule: clock.schedule, isCurrent: { [unowned self] in fresh },
                 observation: { [unowned self] in reads += 1; return reading },
                 salvage: { [unowned self] in salvages += 1; return true },
                 salvagedObservation: { [unowned self] in reads += 1; return salvaged },
                 lateObservationWindow: late,
                 onExpired: { [unowned self] in expired += 1 },
                 result: { [unowned self] in results.append($0); resultTimes.append(clock.time) })
      }
      return V(schedule: clock.schedule, isCurrent: { [unowned self] in fresh },
               asyncObservation: { [unowned self] done in reads += 1; deliver({ self.reading }, done) },
               salvage: { [unowned self] in salvages += 1; return true },
               asyncSalvagedObservation: { [unowned self] done in reads += 1; deliver({ self.salvaged }, done) },
               lateObservationWindow: late,
               onExpired: { [unowned self] in expired += 1 },
               result: { [unowned self] in results.append($0); resultTimes.append(clock.time) })
    }()
  }

  /// RestoreVerifier 的读数改成回调之后（性能计划 1C）：延后读数与同步读数结果相同；
  /// 读数在途时被取消，不确认、不回调；连读两次「关了」才算关；1.5 s 还没看见就判失败。
  static func restoreVerifierTests() {
    final class Run {
      let clock = Clock()
      var current = true
      var readings: [RestoreObservation]
      var acks = 0
      var completions: [Bool] = []
      let lag: Double?
      init(_ readings: [RestoreObservation], lag: Double?) { self.readings = readings; self.lag = lag }
      func next() -> RestoreObservation { readings.count > 1 ? readings.removeFirst() : readings[0] }
      lazy var verifier: RestoreVerifier = {
        let now: () -> TimeInterval = { [unowned self] in clock.time }
        if lag == nil {
          return RestoreVerifier(now: now, schedule: clock.schedule, isCurrent: { [unowned self] in current },
                                 observe: { [unowned self] in next() },
                                 acknowledge: { [unowned self] in acks += 1 }, completion: { [unowned self] in completions.append($0) })
        }
        return RestoreVerifier(now: now, schedule: clock.schedule, isCurrent: { [unowned self] in current },
                               asyncObserve: { [unowned self] done in
                                 let value = next()
                                 clock.schedule(lag!) { done(value) }
                               },
                               acknowledge: { [unowned self] in acks += 1 }, completion: { [unowned self] in completions.append($0) })
      }()
    }
    let scripts: [[RestoreObservation]] = [[.visible], [.pending, .pending, .visible], [.closed, .closed], [.closed, .pending, .closed, .closed], [.pending]]
    for script in scripts {
      let sync = Run(script, lag: nil); sync.verifier.start(); sync.clock.advance(5)
      let async = Run(script, lag: 0.03); async.verifier.start(); async.clock.advance(5)
      expect(sync.completions == async.completions && sync.acks == async.acks && async.completions.count == 1,
             "restore \(script): async \(async.completions)/acks \(async.acks) == sync \(sync.completions)/acks \(sync.acks)")
    }
    do {
      let run = Run([.visible], lag: 0.03)
      run.verifier.start()
      run.clock.advance(0.01)  // 读数在途
      run.current = false
      run.clock.advance(1)
      expect(run.completions.isEmpty && run.acks == 0, "a restore cancelled while a read is in flight neither acknowledges nor completes")
    }
    do {
      let run = Run([.pending], lag: 0.03)
      run.verifier.start(); run.clock.advance(3)
      expect(run.completions == [false] && run.acks == 0, "never visible within 1.5 s: completes false, keeps the record")
    }
  }

  static func main() {
    // 1. 每种读数组合：延后 40 ms 回来，结果与同步完全相同，只是晚 40 ms／每次读。
    let cases: [(V.Observation, V.Observation)] = [(.hidden, .hidden), (.visible, .hidden), (.visible, .visible), (.unknown, .hidden), (.visible, .unknown)]
    for (reading, salvaged) in cases {
      let sync = Scenario(reading: reading, salvaged: salvaged, lag: nil)
      sync.verifier.start(); sync.clock.advance(5)
      let async = Scenario(reading: reading, salvaged: salvaged, lag: 0.04)
      async.verifier.start(); async.clock.advance(5)
      expect(sync.results == async.results && sync.salvages == async.salvages && sync.reads == async.reads && async.results.count == 1,
             "reading=\(reading) salvaged=\(salvaged): async result \(async.results) == sync \(sync.results), salvages \(async.salvages)")
      if let s = sync.resultTimes.first, let a = async.resultTimes.first {
        expect(a > s && a - s < 0.2, "reading=\(reading) salvaged=\(salvaged): async verdict lands only the read lag later (\(String(format: "%.2f", a - s)) s)")
      }
    }

    // 2. 读数回来之前验证链过期：不出结果、不补救，onExpired 恰好一次。
    for expireAfter in [0.16, 0.62, 1.0] {
      let s = Scenario(reading: .visible, salvaged: .hidden, lag: 0.04)
      s.verifier.start()
      s.clock.advance(expireAfter)
      s.fresh = false
      let salvagesBefore = s.salvages
      s.clock.advance(5)
      expect(s.results.isEmpty && s.expired == 1 && s.salvages == salvagesBefore,
             "expire at \(expireAfter) s with a read in flight: results=\(s.results) expired=\(s.expired)")
    }

    // 3. 补救之后的迟到观察（台前调度那种）：延后读数照样每 0.25 s 一读，读到 hidden 即结案。
    do {
      let s = Scenario(reading: .visible, salvaged: .visible, lag: 0.03, late: 1.0)
      s.verifier.start()
      s.clock.advance(1.2)
      s.salvaged = .hidden
      s.clock.advance(3)
      expect(s.results == [.hidden] && s.salvages == 1, "late observation with lagged reads ends hidden after one salvage: \(s.results)")
    }

    // 4. 一直读不准：结果是 unknown，从不补救（unknown 不许发起新的写入）。
    do {
      let s = Scenario(reading: .unknown, salvaged: .hidden, lag: 0.05)
      s.verifier.start(); s.clock.advance(5)
      expect(s.results == [.unknown] && s.salvages == 0, "unknown readings never license a salvage")
    }

    restoreVerifierTests()
    print(failures == 0 ? "PASS fold-verifier tests" : "FAIL fold-verifier tests: \(failures)")
    exit(failures == 0 ? 0 : 1)
  }
}
