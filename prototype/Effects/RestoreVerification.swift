import Cocoa

/// No input/focus changes here: observation and journal acknowledgement only.
extension AppDelegate {
  /// 展开验证要的 AX／CG 读数（性能计划 1C）。按同步版的顺序读，前一项不成立就不再往下读。
  nonisolated static func readRestoredWindow(element original: AXUIElement, pid: pid_t,
                                             sourceWindowID: CGWindowID) -> RestoredWindowReading {
    var reading = RestoredWindowReading()
    let element = resolveWindowElement(original, pid: pid, sourceWindowID: sourceWindowID)
    guard let info = cgWindowInfo(sourceWindowID),
      (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid
    else {
      var role: CFTypeRef?
      reading.roleInvalid = AXUIElementCopyAttributeValue(original, kAXRoleAttribute as CFString, &role) == .invalidUIElement
      return reading
    }
    reading.hasInfo = true
    reading.onscreen = (info[kCGWindowIsOnscreen as String] as? Bool) == true
    reading.alphaPositive = ((info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0
    reading.bounds = cgWindowBounds(info)
    guard windowID(of: element) == sourceWindowID else { return reading }
    reading.windowMatches = true
    reading.minimized = axBoolAttribute(element, kAXMinimizedAttribute as String)
    guard !reading.minimized, reading.onscreen, reading.alphaPositive, reading.bounds != nil else { return reading }
    reading.size = axSize(element)
    if reading.size != nil { reading.position = axPosition(element) }
    return reading
  }

  /// 后台读、回主线程判定；判定逻辑与同步版相同（NSRunningApplication 与屏幕安全区照旧在主线程看）。
  func observeRestoredWindowOffMain(_ state: ShadeState, to pos: CGPoint,
                                    completion: @escaping (RestoreObservation) -> Void) {
    let element = state.element, pid = state.pid, source = state.sourceWindowID
    // 判定要用的状态（ShadeState）留在主线程这一侧：后台只带走 AX 元素与值，回来后在主线程判。
    let judge = MainQueueRestoreCallback { [weak self] reading in
      guard let self else { completion(.pending); return }
      completion(self.observeRestoredWindow(state, to: pos, reading: reading))
    }
    Self.restoreReadQueue.async {
      let reading = Self.readRestoredWindow(element: element, pid: pid, sourceWindowID: source)
      DispatchQueue.main.async { judge.call(reading) }
    }
  }

  static let restoreReadQueue = DispatchQueue(label: "WindowShade.restore-read", qos: .userInitiated)

  func observeRestoredWindow(_ state: ShadeState, to pos: CGPoint,
                             reading: RestoredWindowReading? = nil) -> RestoreObservation {
    guard let app = NSRunningApplication(processIdentifier: state.pid), !app.isTerminated else {
      return .closed
    }
    let r = reading ?? Self.readRestoredWindow(element: state.element, pid: state.pid,
                                               sourceWindowID: state.sourceWindowID)
    guard r.hasInfo else { return r.roleInvalid ? .closed : .pending }
    guard r.windowMatches,
      !app.isHidden, !r.minimized,
      r.onscreen,
      r.alphaPositive,
      let bounds = r.bounds, let size = r.size,
      let actual = r.position
    else { return .pending }
    let safe = safeRestorePosition(for: state, desired: pos)
    let expected = CGRect(origin: safe, size: state.originalSize)
    let ax = CGRect(origin: actual, size: size)
    let tolerates: (CGRect) -> Bool = { frame in
      abs(frame.minX - expected.minX) <= 2 && abs(frame.minY - expected.minY) <= 2
        && abs(frame.width - expected.width) <= 2 && abs(frame.height - expected.height) <= 2
    }
    return tolerates(ax) && tolerates(bounds) ? .visible : .pending
  }

  func verifyRestoredWindow(
    _ state: ShadeState, to position: CGPoint, completion: ((Bool) -> Void)?
  ) {
    let id = state.sourceWindowID
    let token = UUID()
    duoRestoreVerificationTokens[id] = token
    markShadeJournalStage(id: id, .restoring, reason: "awaiting-restore-verification")
    // Keep the last durable position current even when the strip was dragged.
    updateShadeJournal(id: id, reason: "restore-target") { entry in
      let safe = safeRestorePosition(for: state, desired: position)
      entry["originalX"] = Double(safe.x)
      entry["originalY"] = Double(safe.y)
    }
    RestoreVerifier(
      now: CACurrentMediaTime,
      schedule: { delay, action in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: action)
      }, isCurrent: { [weak self] in self?.duoRestoreVerificationTokens[id] == token },
      asyncObserve: { [weak self] done in
        guard let self else { done(.pending); return }
        self.observeRestoredWindowOffMain(state, to: position, completion: done)
      },
      acknowledge: { [weak self] in self?.clearShadeJournal(id: id) },
      completion: { [weak self] success in
        self?.duoRestoreVerificationTokens.removeValue(forKey: id)
        completion?(success)
        if !success {
          wlog(
            "duo: restoration not visible; recovery record retained unless closure confirmed id=\(id)"
          )
        }
      }
    ).start()
  }
}

/// observeRestoredWindow 要的读数。全是值，读完可以从后台线程交回主线程。
struct RestoredWindowReading: Sendable {
  var hasInfo = false
  var roleInvalid = false
  var onscreen = false
  var alphaPositive = false
  var bounds: CGRect?
  var windowMatches = false
  var minimized = false
  var size: CGSize?
  var position: CGPoint?
}

/// 展开验证的回调：主线程造好，经后台读数队列带过去，只在回到主队列后调用一次。
private struct MainQueueRestoreCallback: @unchecked Sendable {
  let call: (RestoredWindowReading) -> Void
}
