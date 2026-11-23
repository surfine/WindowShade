import Cocoa
import ApplicationServices

extension AppDelegate {
    func foldCallbackStamp(id: CGWindowID, state: ShadeState) -> WS2FoldCallbackStamp {
        let (boot, sessionEpoch) = MainActor.assumeIsolated {
            (AuthorizationService.shared.ledger.bootID, AuthorizationService.shared.ledger.sessionEpoch)
        }
        return WS2FoldCallbackStamp(window: id, pid: state.pid,
            transaction: state.foldTransactionID, hide: state.hide.rawValue,
            boot: boot, sessionEpoch: sessionEpoch,
            presentation: foldPresentationID, capturedAt: ProcessInfo.processInfo.systemUptime)
    }

    func foldWaiterDeliveryStamp(id: CGWindowID, transaction: UUID) -> WS2FoldCallbackStamp? {
        guard let state = shaded[id], state.foldTransactionID == transaction,
              state.lifecycleStage == .folded else { return nil }
        return foldCallbackStamp(id: id, state: state)
    }

    /// Revalidate after each asynchronous/read boundary. This is a stale-result fence,
    /// not a process-birth identity or proof that an external window mutation is atomic.
    func foldCallbackIsCurrent(_ expected: WS2FoldCallbackStamp,
                               maximumAge: TimeInterval = 2) -> Bool {
        guard let state = shaded[expected.window], state.sourceWindowID == expected.window,
              state.lifecycleStage == .folded else { return false }
        let current = foldCallbackStamp(id: expected.window, state: state)
        let unlocked = MainActor.assumeIsolated { AuthorizationService.shared.lockState() == .unlocked }
        return expected.accepts(current: current, now: ProcessInfo.processInfo.systemUptime,
            unlocked: unlocked, maximumAge: maximumAge)
    }

    /// 只问“还是不是同一次收起”，不看年龄与锁屏/呈现代次。给过期验证的收尾用（见 resolveExpiredFoldVerification）。
    func foldCallbackIsSameFold(_ expected: WS2FoldCallbackStamp) -> Bool {
        guard let state = shaded[expected.window], state.sourceWindowID == expected.window,
              state.lifecycleStage == .folded else { return false }
        return expected.sameFold(as: foldCallbackStamp(id: expected.window, state: state))
    }

    /// 后台读 AX、回主线程判定（性能计划 1B）：读目标 App 的 AX 属性要等它回话，正在最小化／隐藏的 App
    /// 常让这一读等几十毫秒（2017 MacBook 上每次收起约 74 ms）。读的内容、判定逻辑与同步版逐字相同；
    /// 不读 AX 的几种（自己的窗、Quick Look、无）和走私有 SkyLight 的两种照旧在主线程当场判。
    func observeFoldHideOffMain(_ hide: HideMethod, win: AXUIElement, pid: pid_t, id: CGWindowID,
                                completion: @escaping (FoldVerifier.Observation) -> Void) {
        switch hide {
        case .offscreen, .cornerParked, .hidden, .minimized:
            let callback = MainQueueObservationCallback(call: completion)
            Self.foldHideReadQueue.async { [weak self] in
                let reading = Self.readFoldHideAX(hide, win: win, pid: pid, id: id)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { callback.call(.unknown); return }
                    callback.call(self.observeFoldHide(hide, win: win, pid: pid, id: id, reading: reading))
                }
            }
        default:
            completion(observeFoldHide(hide, win: win, pid: pid, id: id))
        }
    }

    static let foldHideReadQueue = DispatchQueue(label: "WindowShade.fold-hide-read", qos: .userInitiated)

    /// 判定收起是否藏住要读的那几项 AX：按同步版的顺序读，前一项不对就不再往下读（窗口号不对、pid 不对即止）。
    nonisolated static func readFoldHideAX(_ hide: HideMethod, win: AXUIElement, pid: pid_t,
                                           id: CGWindowID) -> FoldHideAXReading {
        var reading = FoldHideAXReading()
        guard windowID(of: win) == id else { return reading }
        reading.windowMatches = true
        var actualPID: pid_t = 0
        guard AXUIElementGetPid(win, &actualPID) == .success, actualPID == pid else { return reading }
        reading.pidMatches = true
        switch hide {
        case .offscreen, .cornerParked:
            reading.position = axPosition(win)
            if reading.position != nil { reading.size = axSize(win) }
        case .minimized:
            reading.minimized = axObservedBoolAttribute(win, kAXMinimizedAttribute as String)
            if reading.minimized == false { reading.size = axSize(win) }
        default:
            break
        }
        return reading
    }

    func observeFoldHide(_ hide: HideMethod, win: AXUIElement, pid: pid_t,
                         id: CGWindowID, reading: FoldHideAXReading? = nil) -> FoldVerifier.Observation {
        guard MainActor.assumeIsolated({ AuthorizationService.shared.lockState() == .unlocked }) else { return .unknown }
        if hide == .ownWindowOrderedOut {
            guard pid == getpid(), let local = ownWindow(id: id) else { return .unknown }
            return local.isVisible ? .visible : .hidden
        }
        // Intentional close has a separate positive enumeration check. Merely being
        // absent from the on-screen list is never proof of closure or minimization.
        if hide == .quickLookClosed {
            guard let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
            else { return .unknown }
            return list.isEmpty ? .hidden : .unknown
        }
        guard hide != .none, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated
        else { return .unknown }
        let ax = reading ?? Self.readFoldHideAX(hide, win: win, pid: pid, id: id)
        guard ax.windowMatches, ax.pidMatches else { return .unknown }
        switch hide {
        case .offscreen:
            guard let pos = ax.position, let size = ax.size,
                  pos.x.isFinite, pos.y.isFinite, size.width.isFinite, size.height.isFinite,
                  size.width > 0, size.height > 0 else { return .unknown }
            return windowIsVisible(pos: pos, size: size) ? .visible : .hidden
        case .cornerParked:
            // 角落停放故意留 1 像素，1×1 的相交不算看得见。
            guard let pos = ax.position, let size = ax.size,
                  pos.x.isFinite, pos.y.isFinite, size.width.isFinite, size.height.isFinite,
                  size.width > 0, size.height > 0 else { return .unknown }
            return windowIsVisible(pos: pos, size: size,
                                   minimumVisible: minimumVisibleExtent) ? .visible : .hidden
        case .privateOffscreen:
            // 停车走私有 SkyLight，AX 属性不跟着更新：判据要和停车确认同一个传感器，
            // 否则会把自己的手笔当成用户唤回（见 FoldTransaction.privateOffscreenObservation）。
            return privateOffscreenObservation(id: id, win: win, fallbackSize: axSize(win) ?? .zero)
        case .hidden: return app.isHidden ? .hidden : .visible
        case .minimized:
            guard let value = ax.minimized else { return .unknown }
            if value { return .hidden }
            // 台前调度把“最小化”做成侧条卡片，AXMinimized 不变（规格 R19）。台前调度关着时这一支恒为 visible。
            if let size = ax.size, windowParkedInStageStrip(id: id, axSize: size) { return .hidden }
            return .visible
        case .privateAlpha:
            guard let alpha = PrivateSLSWindowMover.shared.windowAlpha(id: id),
                  alpha.isFinite, (0...1).contains(alpha) else { return .unknown }
            return alpha <= 0.05 ? .hidden : .visible
        case .none, .ownWindowOrderedOut, .quickLookClosed: return .unknown
        }
    }

    /// Preserve the existing recovery entry. Unknown is neither success nor permission
    /// to run a second strategy. The proxy is a manual recovery affordance, not proof.
    func retainUnconfirmedFold(id: CGWindowID, state: ShadeState) {
        guard shaded[id]?.foldTransactionID == state.foldTransactionID else { return }
        MainActor.assumeIsolated {
            settleFoldWaiters(id: id, transaction: state.foldTransactionID, success: false)
        }
        publishFoldObservation(id: id, state: state)
        guard shaded[id]?.foldTransactionID == state.foldTransactionID,
              MainActor.assumeIsolated({ AuthorizationService.shared.lockState() == .unlocked }) else { return }
        if let overlay = state.overlay,
           enforceOverlaySpaceInvariant(id: id, state: state, reason: "hide-unconfirmed") {
            overlay.contentView?.toolTip = WSL10n.text("fold.guard.tip", zh: "收起状态未确认，点击可尝试恢复窗口")
            revealPreparedOverlay(overlay)
        }
        quietNotice(WSL10n.text("notice.foldGuard.unconfirmed", zh: "收起状态未确认，已保留恢复入口"), kind: .problem, log: "shade: observation unknown id=\(id); recovery retained")
    }

    /// AX observers are installed on CFRunLoopGetMain. The C callback verifies that
    /// assumption; only Sendable route/stamp/string values cross the queued boundary.
    func receiveFoldAXNotification(routeID: UInt, notification: String) {
        foldAXNotificationsReceived[notification, default: 0] += 1
        guard let route = foldObserverRoutes[routeID], let state = shaded[route.window],
              state.foldTransactionID == route.transaction, state.pid == route.pid else { return }
        let stamp = foldCallbackStamp(id: route.window, state: state)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.foldObserverRoutes[routeID] == route,
                  self.foldCallbackIsCurrent(stamp) else { return }
            self.handleAXNotification(route.window, notification, expected: stamp)
        }
    }
}

func axObservedBoolAttribute(_ win: AXUIElement, _ attribute: String) -> Bool? {
    var raw: CFTypeRef?
    guard AXUIElementCopyAttributeValue(win, attribute as CFString, &raw) == .success else { return nil }
    return ws2ObservedBoolean(raw)
}

/// observeFoldHide 要的 AX 读数。全是值，读完可以从后台线程交回主线程。
struct FoldHideAXReading: Sendable {
    var windowMatches = false
    var pidMatches = false
    var position: CGPoint?
    var size: CGSize?
    var minimized: Bool?
}

/// 验证链的回调：在主线程造好，经后台读数队列带过去，只在回到主队列后调用一次，从不在别的线程调用。
private struct MainQueueObservationCallback: @unchecked Sendable {
    let call: (FoldVerifier.Observation) -> Void
}
