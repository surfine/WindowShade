import Cocoa

extension GlanceProbe {
  /// `--reveal-observer`（性能计划 1B 的回归探针）：收起临时窗口后，从外面把它揭开
  /// （整 App 隐藏的就 unhide 这个 App，最小化的就用 AX 取消最小化，和点程序坞一样），
  /// WindowShade 要靠收起时注册的「被别人揭开」通知自己展开：卷帘条撤掉、记录清掉、真窗口回到屏上。
  /// 注册改在后台队列发出之后，这条路一旦断了，窗口会回来、卷帘条却还挂着。跑 3 轮，每轮都要过。
  func revealObserver(element: AXUIElement, pid: pid_t) async throws {
    var passed = 0, skipped = 0
    for round in 1...3 {
      let registrationsBefore = owner.revealObserverRegistrations
      owner.shade(element, id)
      try await wait("reveal-observer fold \(round)", timeout: 10) {
        self.owner.shaded[self.id]?.overlay.map { $0.isVisible && $0.alphaValue > 0.5 } == true
          && self.owner.duoController.windowEffects.activeCount == 0
      }
      guard let state = owner.shaded[id] else { throw EffectError.unavailable("reveal-observer: not shaded after fold \(round)") }
      // 收起后 1 秒内的揭开通知按设计忽略（revealGrace），等过这段再从外面揭开。
      try await Task.sleep(for: .milliseconds(1500), clock: .suspending)
      // 1. 注册：后台发出的三个 AX 通知注册要有一次成功，观察者要挂在这次收起的状态上。
      let registered = owner.revealObserverRegistrations > registrationsBefore && owner.shaded[id]?.observer != nil
      let hide = state.hide
      let notifiedBefore = owner.revealNotificationUnfolds
      let receivedBefore = owner.foldAXNotificationsReceived
      // 2. 从外面揭开，窗口要回来、卷帘条要撤掉（通知或对账巡检，哪条先到都行）。
      switch hide {
      case .hidden:
        NSRunningApplication(processIdentifier: pid)?.unhide()
      case .minimized:
        AXUIElementSetAttributeValue(state.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
      default:
        print("INFO reveal-observer round \(round): hide=\(hide.rawValue) has no outside reveal; unfolding normally")
        _ = owner.unshade(id)
        skipped += 1
        try await wait("reveal-observer restore \(round)", timeout: 8) { self.onscreen(self.id) && self.owner.shaded[self.id] == nil }
        if !registered { print("FAIL reveal-observer round \(round): hide=\(hide.rawValue) the reveal observer was not registered") }
        continue
      }
      var unfolded = true
      do {
        try await wait("reveal-observer auto-unfold \(round)", timeout: 6) {
          self.owner.shaded[self.id] == nil && self.onscreen(self.id)
        }
      } catch {
        unfolded = false
        if owner.shaded[id] != nil { _ = owner.unshade(id) }
        try await wait("reveal-observer recover \(round)", timeout: 8) { self.onscreen(self.id) && self.owner.shaded[self.id] == nil }
      }
      try await Task.sleep(for: .milliseconds(300), clock: .suspending)
      let received = owner.foldAXNotificationsReceived.filter { $0.value > (receivedBefore[$0.key] ?? 0) }
        .map { "\($0.key)×\($0.value - (receivedBefore[$0.key] ?? 0))" }.sorted().joined(separator: " ")
      let path = owner.revealNotificationUnfolds > notifiedBefore ? "reveal notification" : "reconcile"
      print("INFO reveal-observer round \(round): hide=\(hide.rawValue) registered=\(registered) unfolded=\(unfolded) by=\(unfolded ? path : "-") AX notifications received: \(received.isEmpty ? "none" : received)")
      if registered && unfolded {
        passed += 1
        print("PASS reveal-observer round \(round): observer registered off the main thread, outside reveal unfolded the window")
      } else {
        print("FAIL reveal-observer round \(round): registered=\(registered) unfolded=\(unfolded) (\(hitchFoldState()))")
      }
      try await Task.sleep(for: .milliseconds(1500), clock: .suspending)
    }
    print("INFO reveal-observer: \(passed) passed, \(skipped) rounds without an outside reveal path")
  }
}
