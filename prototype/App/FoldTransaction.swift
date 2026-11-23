// 折叠事务：真实窗口隐藏/恢复、焦点交接、折叠验证与回滚、
// 交通灯转发、AX 观察器与会话生命周期通知。作为 AppDelegate 扩展实现。

import Cocoa

extension AppDelegate {
    func parkFocusForInactiveCapture() {
        if focusParkingWindow == nil {
            let w = OverlayWindow(contentRect: NSRect(x: -10000, y: -10000, width: 1, height: 1),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.alphaValue = 0
            w.ignoresMouseEvents = true
            w.collectionBehavior = [.managed]
            focusParkingWindow = w
        }
        NSApp.activate()
        focusParkingWindow?.makeKeyAndOrderFront(nil)
    }

    func releaseFocusParking(reactivate pid: pid_t?) {
        focusParkingWindow?.orderOut(nil)
        if let pid = pid { activateApp(pid: pid) }
    }

    // MARK: 折叠事务：焦点交接
    //
    // 病灶：对焦点所在的 app/窗口执行 app-hide/minimize 时，macOS 自行挑选焦点
    // 继承人，其"下一个 app"逻辑遵循全局最近使用顺序、不限当前 Space——继承人在
    // 别的 Space 就跳 Space，继承人是同 app 其他窗口就"激活兄弟窗口"。而隐藏
    // 非前台 app/窗口没有任何焦点级联。所以隐藏之前由我们显式把焦点交给当前
    // Space 上的继承人：同 app 同 Space 其他窗口（菜单栏不变）→ 当前 Space
    // 最顶层其他 regular app 窗口（与系统自身最小化行为一致）→ Finder。
    // 返回值 = app-hide 是否安全（会不会触发系统的前台 app 重新选举）。
    // 隐藏整个 app 时，若它是前台 app，macOS 按全局最近使用顺序选举继任者，
    // 继任者的窗口在别的 Space 就会跳过去——这个选举我们无法干预。
    // 只有当焦点已交接到当前 Space 的其他窗口（或目标 app 本就不在前台）时，
    // app-hide 才不会触发选举。
    @discardableResult
    func handOffFocusBeforeHiding(win: AXUIElement, pid: pid_t, id: CGWindowID) -> Bool {
        let selfPid = ProcessInfo.processInfo.processIdentifier
        let frontmostPid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // 交接后撤掉截图期的焦点停靠（成功路径此前从不释放）。
        defer { focusParkingWindow?.orderOut(nil) }
        guard frontmostPid == pid || frontmostPid == selfPid else {
            return true   // 目标 app 本就不在前台，隐藏它不会触发焦点级联
        }

        let onScreenIDs = currentOnScreenWindowIDs()

        // 1) 同 app 在当前 Space 的另一个窗口：焦点交给它，app 保持前台，菜单栏不变。
        for candidate in appWindows(pid: pid) {
            guard !CFEqual(candidate, win),
                  !axBoolAttribute(candidate, kAXMinimizedAttribute as String),
                  let cid = windowID(of: candidate), cid != id,
                  onScreenIDs.contains(cid) else { continue }
            focusAXWindow(candidate, pid: pid)
            wlog("focus: handoff strategy=same-app heir=\(cid) id=\(id)")
            return true
        }

        // 2) 当前 Space 最顶层的其他 regular app 窗口。
        let windows = WindowListCache.shared.onScreenWindows()
        for info in windows {
            guard let owner = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  owner != pid, owner != selfPid,
                  ((info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1) == 0,
                  ((info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
                  let number = info[kCGWindowNumber as String] as? NSNumber,
                  !overlayIDs.contains(CGWindowID(number.uint32Value)),
                  let bounds = cgWindowBounds(info), bounds.width > 1, bounds.height > 1,
                  let heirApp = NSRunningApplication(processIdentifier: owner),
                  heirApp.activationPolicy == .regular else { continue }
            heirApp.activate(options: [])
            var best: (win: AXUIElement, delta: CGFloat)?
            for heirWin in appWindows(pid: owner) {
                guard let p = axPosition(heirWin), let s = axSize(heirWin) else { continue }
                let delta = frameDistance(CGRect(origin: p, size: s), bounds)
                if delta <= 96, best == nil || delta < best!.delta {
                    best = (heirWin, delta)
                }
            }
            if let heirWin = best?.win {
                focusAXWindow(heirWin, pid: owner)
            }
            wlog("focus: handoff strategy=top-window heir=\(heirApp.localizedName ?? String(owner)) id=\(id)")
            return true
        }

        // 3) 当前 Space 没有任何其他窗口：无处交接。
        //    实测教训（13:37/13:49）：激活 Finder 会被 Mission Control 拉去它有
        //    窗口的 Space；焦点停靠 + app-hide 也躲不过系统的前台选举跳变；
        //    补偿式跳回受限于"新 Space 值在动画提交前读不到"，永远慢一拍。
        //    根治 = 不交接、返回 app-hide 不安全：调用方将禁用 app-hide 改走
        //    minimize——最小化不触发前台选举（app 保持前台，菜单栏不变），
        //    这是 macOS 的稳定语义（⌘M 从不切 Space）。
        wlog("focus: handoff strategy=stay-minimize id=\(id)")
        return false
    }

    // Compatibility Bool now reports only a positive observation, never an AX read failure.
    func hideTookEffect(_ hide: HideMethod, win: AXUIElement, pid: pid_t,
                       id: CGWindowID, size: CGSize) -> Bool {
        observeFoldHide(hide, win: win, pid: pid, id: id) == .hidden
    }

    func scheduleFoldVerification(id: CGWindowID) {
        guard let installed = shaded[id] else { return }
        let expected = foldCallbackStamp(id: id, state: installed)
        // 规格 R19：台前调度下最小化可能晚于原判定点才生效，补救后多看一段（只读）。
        // 台前调度关着、或不是最小化时 late=0、maxAge=2，与原来完全相同；只有最小化才去读那个偏好。
        let late = installed.hide == .minimized
            ? FoldVerifier.lateObservationWindow(hideIsMinimize: true, stageManager: stageManagerGloballyEnabled())
            : 0
        let maxAge: TimeInterval = 2 + late
        if late > 0 {
            wlog("shade: stage manager on; minimize verification window +\(late)s id=\(id)")
        }
        FoldVerifier(
            schedule: { delay, action in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: action) },
            isCurrent: { [weak self] in self?.foldCallbackIsCurrent(expected, maximumAge: maxAge) == true },
            asyncObservation: { [weak self] done in
                guard let self, self.foldCallbackIsCurrent(expected, maximumAge: maxAge), let state = self.shaded[id] else { done(.unknown); return }
                self.observeFoldHideOffMain(state.hide, win: state.element, pid: state.pid, id: id, completion: done)
            },
            salvage: { [weak self] in
                guard let self, self.foldCallbackIsCurrent(expected, maximumAge: maxAge), let state = self.shaded[id],
                      state.hide == .minimized, windowID(of: state.element) == id else { return false }
                var pid: pid_t = 0
                guard AXUIElementGetPid(state.element, &pid) == .success, pid == state.pid,
                      self.foldCallbackIsCurrent(expected, maximumAge: maxAge) else { return false }
                // Retry only the SAME strategy. Crossing from hidden/offscreen/alpha to
                // minimized would need a restore record for both attempted mutations.
                setAXMinimized(state.element, true)
                return true
            },
            asyncSalvagedObservation: { [weak self] done in
                guard let self, self.foldCallbackIsCurrent(expected, maximumAge: maxAge), let state = self.shaded[id] else { done(.unknown); return }
                self.observeFoldHideOffMain(.minimized, win: state.element, pid: state.pid, id: id, completion: done)
            },
            lateObservationWindow: late,
            onExpired: { [weak self] in
                self?.resolveExpiredFoldVerification(id: id, expected: expected, maximumAge: maxAge)
            },
            result: { [weak self] result in
                guard let self, self.foldCallbackIsCurrent(expected, maximumAge: maxAge), let state = self.shaded[id] else { return }
                switch result {
                case .hidden:
                    self.revealOverlayAfterVerification(id: id, state: state)
                case .unknown:
                    self.retainUnconfirmedFold(id: id, state: state)
                case .visible:
                    if late > 0 {
                        wlog("shade: stage manager minimize never observed id=\(id) onscreen=\(cgWindowIsCurrentlyOnScreen(id)) frontmost=\(NSWorkspace.shared.frontmostApplication?.processIdentifier == state.pid)")
                    }
                    self.rollbackFoldTransaction(id: id, expectedTransaction: expected.transaction)
                }
            }
        ).start()
    }

    /// 验证链过期后的收尾（VM 重负载下实测：安装阶段 9.5 s，0.15 s 的第一次验证轮到时戳已超过 maxAge，
    /// 被静默丢掉——窗口最小化了，卷帘条没亮，既没记未确认也没回滚）。这里不再看年龄：
    /// 只要还是同一次收起（事务号相同），就重新读一次真实状态，照实收尾；换了事务就不碰。
    /// 读到隐藏 → 与验证通过同一个出口；读到可见 → 与 visible 同一个回滚；读不准 → 保留恢复入口；
    /// 锁屏 → 不读不写，每秒再看一次。这里从不发起新的隐藏写入（不补救），只认已经发生的事。
    func resolveExpiredFoldVerification(id: CGWindowID, expected: WS2FoldCallbackStamp,
                                        maximumAge: TimeInterval, unlockRechecks: Int = 0) {
        let sameAtStart = foldCallbackIsSameFold(expected)
        let unlocked = MainActor.assumeIsolated { AuthorizationService.shared.lockState() == .unlocked }
        var seen = FoldVerifier.Observation.unknown
        if sameAtStart, unlocked, let state = shaded[id] {
            seen = observeFoldHide(state.hide, win: state.element, pid: state.pid, id: id)
        }
        // 这次读可能又等了一个忙 App：动手前再对一次事务号。
        let same = sameAtStart && foldCallbackIsSameFold(expected)
        let verdict = FoldVerifier.expiredVerdict(sameFold: same, unlocked: unlocked, observation: seen,
                                                  unlockRechecks: unlockRechecks)
        if verdict != .waitForUnlock || unlockRechecks == 0 {
            let age = Int((ProcessInfo.processInfo.systemUptime - expected.capturedAt) * 1000)
            wlog("shade: verification expired id=\(id) ageMs=\(age) maxAgeMs=\(Int(maximumAge * 1000)) sameFold=\(same) unlocked=\(unlocked) observed=\(seen) verdict=\(verdict) rechecks=\(unlockRechecks)")
        }
        switch verdict {
        case .ignore:
            return
        case .complete:
            guard let state = shaded[id] else { return }
            revealOverlayAfterVerification(id: id, state: state)
        case .rollback:
            rollbackFoldTransaction(id: id, expectedTransaction: expected.transaction)
        case .retainUnconfirmed:
            guard let state = shaded[id] else { return }
            retainUnconfirmedFold(id: id, state: state)
        case .waitForUnlock:
            DispatchQueue.main.asyncAfter(deadline: .now() + FoldVerifier.expiredUnlockRecheckInterval) { [weak self] in
                self?.resolveExpiredFoldVerification(id: id, expected: expected, maximumAge: maximumAge,
                                                     unlockRechecks: unlockRechecks + 1)
            }
        }
    }

    /// 台前调度（com.apple.WindowManager GloballyEnabled，只读）是否开着。先同步一次那个域，
    /// 运行中切换台前调度也读得到新值。只在“最小化收起”的验证、展开与对账里、且 AXMinimized 读到 false 时调用。
    func stageManagerGloballyEnabled() -> Bool {
        let domain = "com.apple.WindowManager" as CFString
        CFPreferencesAppSynchronize(domain)
        return (CFPreferencesCopyAppValue("GloballyEnabled" as CFString, domain) as? Bool) == true
    }

    /// 台前调度开着、且这扇窗被缩成了侧条卡片（规格 R19；判据见 StageStrip）。
    /// 台前调度关着时恒为 false，也不去问窗口服务器。只在 AXMinimized 读到 false 的那一支调用。
    func windowParkedInStageStrip(id: CGWindowID, axSize: CGSize) -> Bool {
        guard stageManagerGloballyEnabled(),
              let info = cgWindowInfo(id), let bounds = cgWindowBounds(info) else { return false }
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return false }
        return StageStrip.looksParked(windowServerBounds: bounds, axSize: axSize,
                                      displays: displays.prefix(Int(count)).map(CGDisplayBounds))
    }

    /// 展开或回滚之后，把停在台前调度侧条里的窗口请回舞台（规格 R19）。解除最小化在这里是空操作：
    /// 窗口本来就没“最小化”。按 StageStrip.restoreCheckDelays 看几档，还在侧条就 raise/聚焦，
    /// 第二档起先激活自己再激活它（同一个 App 已在前台时单独 activate 不起作用）。窗口又被收起就停手。
    /// 台前调度关着、或不是最小化收起的，什么都不做。
    func bringOutOfStageStripIfNeeded(_ state: ShadeState, reason: String) {
        guard state.hide == .minimized, stageManagerGloballyEnabled() else { return }
        let id = state.sourceWindowID
        let delays = StageStrip.restoreCheckDelays
        func check(_ attempt: Int) {
            guard shaded[id] == nil, !shadeOperationIDs.contains(id) else { return }
            let win = resolvedWindowElement(for: state)
            let parked = axSize(win).map { windowParkedInStageStrip(id: id, axSize: $0) } ?? false
            let step = StageStrip.restoreStep(parked: parked, attempt: attempt, attempts: delays.count)
            switch step {
            case .done:
                if attempt > 0 { wlog("stage-strip: id=\(id) back on stage after \(attempt) nudges reason=\(reason)") }
                return
            case .giveUp:
                wlog("stage-strip: id=\(id) still in strip after \(attempt) nudges; leave to restore verification reason=\(reason)")
                return
            case .nudge(let escalated):
                wlog("stage-strip: id=\(id) in strip; nudge attempt=\(attempt) escalated=\(escalated) reason=\(reason)")
                let pid = state.pid
                let bringBack = {
                    AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
                    raiseAXWindow(win)
                    focusAXWindow(win, pid: pid)
                }
                if escalated {
                    // 先让自己成为前台、再交回给它：它本来就在前台时，单独 activate 不会让台前调度换舞台。
                    NSApp.activate()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                        guard let self, self.shaded[id] == nil else { return }
                        runningApp(pid: pid)?.activate(options: [])
                        bringBack()
                    }
                } else {
                    bringBack()
                }
            }
            let next = attempt + 1
            guard next < delays.count else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + (delays[next] - delays[attempt])) { [weak self] in
                guard self != nil else { return }
                check(next)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delays[0]) { [weak self] in
            guard self != nil else { return }
            check(0)
        }
    }

    func revealOverlayAfterVerification(id: CGWindowID, state: ShadeState) {
        guard shaded[id]?.foldTransactionID == state.foldTransactionID else { return }
        publishFoldObservation(id: id, state: state)
        guard shaded[id]?.foldTransactionID == state.foldTransactionID,
              MainActor.assumeIsolated({ AuthorizationService.shared.lockState() == .unlocked }) else { return }
        if let overlay = state.overlay,
           enforceOverlaySpaceInvariant(id: id, state: state, reason: "hide-verified") {
            overlay.contentView?.toolTip = nil
            revealPreparedOverlay(overlay)
            duoController.windowEffects.didVerifyFold(id: id, state: state)
        }
        // 窗口在别的桌面时，上面会把卷帘条藏起来（这张桌面不该冒出一条），返回 false。
        // 收起仍然算做成了：正是这种时候要说一句它去了哪，否则当前桌面像没反应。
        announceFoldOnAnotherDesktopIfNeeded(id: id, state: shaded[id] ?? state)
        // The exact transaction settles even when its proxy is on another Space.
        MainActor.assumeIsolated {
            settleFoldWaiters(id: id, transaction: state.foldTransactionID, success: true)
        }
    }

    // 回滚折叠事务：按已尝试的隐藏方式逐项逆操作（此前的回滚漏了这步，
    // 曾把实际已 app-hide 的 Safari 留在隐藏态、无卷帘条），再恢复几何、
    // 撤 overlay/状态/journal。
    func rollbackFoldTransaction(id: CGWindowID, expectedTransaction: UUID? = nil) {
        if let expectedTransaction, shaded[id]?.foldTransactionID != expectedTransaction { return }
        duoController.windowEffects.cancel(id)
        guard let state = shaded[id] else { return }
        if let expectedTransaction, state.foldTransactionID != expectedTransaction { return }
        switch state.hide {
        case .hidden:
            if NSRunningApplication(processIdentifier: state.pid)?.unhide() != true {
                _ = setAXAppHidden(pid: state.pid, false)
            }
        case .minimized:
            setAXMinimized(resolvedWindowElement(for: state), false)
            bringOutOfStageStripIfNeeded(state, reason: "rollback")
        case .privateAlpha:
            let alpha = privateAlphaOriginalValues.removeValue(forKey: id) ?? 1
            _ = PrivateSLSWindowMover.shared.setAlpha(id: id, alpha: alpha)
        case .none, .offscreen, .privateOffscreen, .cornerParked, .ownWindowOrderedOut, .quickLookClosed:
            break
        }
        _ = applyRestoredGeometry(state, to: state.originalPosition, label: "rollback", reason: "restore")
        forceCleanup(id, preserveRecovery: true)
        verifyRestoredWindow(state, to: state.originalPosition, completion: nil)
        quietNotice(WSL10n.text("notice.fold.notYet", zh: "这个窗口暂时收不起来"), kind: .problem,
                    log: "shade: transaction rolled back id=\(id) app=\(state.appName)")
    }

    func activateApp(pid: pid_t) {
        guard let app = runningApp(pid: pid) else { return }
        app.unhide()
        app.activate(options: [])
    }

    func bringRestoredWindowToFront(_ win: AXUIElement, pid: pid_t, reason: String) {
        let id=windowID(of:win),token=UUID()
        if let id { restoreFocusTokens[id]=token }
        func attempt(_ label: String) {
            if let id { guard restoreFocusTokens[id] == token,shaded[id] == nil,!shadeOperationIDs.contains(id) else { return } }
            // 只在 app 尚未前台时 activate：250ms 内连发 activate 会反复重启
            // 菜单栏的交叉淡入，赶上时机就把两套菜单叠印留在屏幕上（系统级
            // 渲染残影，实测截图 2026-07）。激活已生效的重试只做 AX raise/focus
            // （不触碰菜单栏）；unhide 保留（.hidden 恢复路径依赖，且幂等）。
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
                activateApp(pid: pid)
            } else {
                runningApp(pid: pid)?.unhide()
            }
            // 性能计划 1C：raise／focus 是发给目标 App 的同步 AX 调用，它正从最小化／隐藏里出来时要等它回话
            // （2017 MacBook 上每次展开约 144 ms 卡在 raise）。放到串行的 AX 队列发出，发出的时刻与顺序不变；
            // 做完再回主线程把兄弟窗的藏法再套一次、记日志，和原来「raise → focus → 再藏」的先后相同。
            Self.restoreFrontQueue.async { [weak self] in
                raiseAXWindow(win)
                focusAXWindow(win, pid: pid)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    // unhide / activate 会把同一 App 里仍收着的窗一起摆回屏幕。记录不动，只把藏法再套一次。
                    self.reapplySiblingHides(pid: pid)
                    wlog("front: \(reason) \(label)")
                }
            }
        }

        attempt("immediate")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { attempt("after-80ms") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { attempt("after-250ms") }
        // 有的 App 要等前台落定后才把窗口摆出来。这一拍只再藏，不再 activate，免得菜单栏交叉淡入重来。
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.reapplySiblingHides(pid: pid)
        }
        DispatchQueue.main.asyncAfter(deadline: .now()+0.3) { [weak self] in
            if let id,self?.restoreFocusTokens[id] == token { self?.restoreFocusTokens.removeValue(forKey:id) }
        }
    }

    /// 展开后把窗口带到前台的 raise／focus 走这条串行队列：几次重试（立即、80 ms、250 ms）按原顺序发出。
    static let restoreFrontQueue = DispatchQueue(label: "WindowShade.restore-front-ax", qos: .userInitiated)

    /// 展开一扇窗之后，同一个 App 里其余仍在 `shaded` 的窗再藏一次。不改它们的记录。
    func reapplySiblingHides(pid: pid_t) {
        for state in shaded.values where state.pid == pid && state.lifecycleStage == .folded {
            reapplyShadeHide(state)
        }
    }

    func reapplyShadeHide(_ state: ShadeState) {
        let win = resolvedWindowElement(for: state)
        switch state.hide {
        case .minimized:
            // 台前调度开着时，侧条卡片的 AXMinimized 仍是 false。已经缩在侧条里就不要再最小化，
            // 再最小化会把卡片拉回舞台。只有回到舞台上的兄弟窗才重新最小化。
            let stageOn = stageManagerGloballyEnabled()
            let parked = stageOn
                ? axSize(win).map { windowParkedInStageStrip(id: state.sourceWindowID, axSize: $0) } ?? false
                : false
            guard StageStrip.shouldMinimizeAgain(stageManagerOn: stageOn,
                                                 parked: parked,
                                                 axMinimized: axObservedBoolAttribute(win, kAXMinimizedAttribute as String) == true) else { return }
            setAXMinimized(win, true)
            wlog("restore: re-hide sibling id=\(state.sourceWindowID) hide=minimized")
        case .cornerParked:
            guard windowIsOnScreenNow(state.sourceWindowID)
                    || cgWindowIsVisible(id: state.sourceWindowID, fallbackSize: state.originalSize) == true,
                  let spot = cornerParkingTarget(for: state.originalPosition, size: state.originalSize) else { return }
            setAXPosition(win, spot)
            wlog("restore: re-hide sibling id=\(state.sourceWindowID) hide=cornerParked")
        case .offscreen:
            guard windowIsOnScreenNow(state.sourceWindowID)
                    || cgWindowIsVisible(id: state.sourceWindowID, fallbackSize: state.originalSize) == true else { return }
            setAXPosition(win, offscreen)
            wlog("restore: re-hide sibling id=\(state.sourceWindowID) hide=offscreen")
        case .privateOffscreen:
            // 私有停车不更新 kCGWindowIsOnscreen。只看窗口服务器的外框还在不在屏上。
            guard cgWindowIsVisible(id: state.sourceWindowID, fallbackSize: state.originalSize) == true else { return }
            if PrivateSLSWindowMover.shared.moveWindow(id: state.sourceWindowID, to: offscreen) {
                wlog("restore: re-hide sibling id=\(state.sourceWindowID) hide=privateOffscreen")
            }
        case .privateAlpha:
            let alpha = PrivateSLSWindowMover.shared.windowAlpha(id: state.sourceWindowID)
            guard alpha == nil || (alpha ?? 1) > 0.05 else { return }
            if PrivateSLSWindowMover.shared.setAlpha(id: state.sourceWindowID, alpha: 0) {
                wlog("restore: re-hide sibling id=\(state.sourceWindowID) hide=privateAlpha")
            }
        case .none, .hidden, .ownWindowOrderedOut, .quickLookClosed:
            break
        }
    }

    func prepareForwardedTrafficAction(_ win: AXUIElement, pid: pid_t, reason: String) {
        activateApp(pid: pid)
        raiseAXWindow(win)
        focusAXWindow(win, pid: pid)
        wlog("front: \(reason) immediate-only")
    }

    func restoredWindowIsGeometryReady(_ win: AXUIElement) -> Bool {
        guard let pos = axPosition(win), let size = axSize(win) else { return false }
        return pos.x.isFinite && pos.y.isFinite && size.width > 1 && size.height > 1
    }

    func buttonIsReady(_ win: AXUIElement, _ attr: String) -> Bool {
        guard let button = axButtonElement(win, attr),
              let pos = axPosition(button),
              let size = axSize(button),
              size.width > 1,
              size.height > 1,
              pos.x.isFinite,
              pos.y.isFinite else { return false }
        var ref: CFTypeRef?
        if AXUIElementCopyAttributeValue(button, kAXEnabledAttribute as CFString, &ref) == .success,
           let value = ref {
            return cfBooleanValue(value) ?? true
        }
        return true
    }

    func forwardedTrafficActionSucceeded(state: ShadeState, id: CGWindowID,
                                                 win: AXUIElement,
                                                 action: TrafficAction) -> Bool {
        switch action {
        case .minimize:
            return axBoolAttribute(win, kAXMinimizedAttribute as String)
        case .close:
            guard runningApp(pid: state.pid) != nil else { return true }
            let windows = appWindows(pid: state.pid)
            guard !windows.isEmpty else { return true }
            let sameWindowExists = windows.contains { window in
                if let currentID = windowID(of: window), currentID == id { return true }
                let expectedTitle = cleanDisplayTitle(state.title)
                return !expectedTitle.isEmpty && cleanDisplayTitle(axTitle(window)) == expectedTitle
            }
            guard sameWindowExists else { return true }
            guard let pos = axPosition(win), let size = axSize(win) else { return true }
            return !windowIsVisible(pos: pos, size: size)
        case .zoom, .fullScreen:
            return true
        }
    }

    func performForwardedTrafficAction(state: ShadeState, pos: CGPoint,
                                               id: CGWindowID, action: TrafficAction) {
        let attrs: [String]
        switch action {
        case .close:
            attrs = [kAXCloseButtonAttribute as String]
        case .minimize:
            attrs = [kAXMinimizeButtonAttribute as String]
        case .zoom:
            attrs = [kAXFullScreenButtonAttribute as String, kAXZoomButtonAttribute as String]
        case .fullScreen:
            attrs = [kAXFullScreenButtonAttribute as String]
        }

        func retryOrFallback(_ index: Int, note: String) {
            if action == .minimize, index >= forwardedTrafficRetryDelays.count - 1 {
                let win = resolvedWindowElement(for: state)
                setAXMinimized(win, true)
                wlog("traffic: minimize fallback AXMinimized id=\(id) note=\(note)")
                return
            }
            if action == .zoom, index >= forwardedTrafficRetryDelays.count - 1 {
                pressFullScreenShortcut()
                wlog("traffic: zoom fallback ctrl-cmd-f id=\(id) note=\(note)")
                return
            }
            if action == .fullScreen, index >= forwardedTrafficRetryDelays.count - 1 {
                pressFullScreenShortcut()
                wlog("traffic: fullscreen fallback ctrl-cmd-f id=\(id) note=\(note)")
                return
            }
            if action == .close, index >= forwardedTrafficRetryDelays.count - 1 {
                wlog("traffic: close failed id=\(id) note=\(note)")
                return
            }
            schedule(index + 1, note: note)
        }

        func verifyAfterAXPress(_ win: AXUIElement, index: Int, attr: String) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                let latest = self.resolvedWindowElement(for: state)
                if self.forwardedTrafficActionSucceeded(state: state, id: id,
                                                        win: latest, action: action) {
                    wlog("traffic: \(action) AXPress verified id=\(id) attr=\(attr) attempt=\(index)")
                    if action == .close { self.quitAfterForwardedCloseIfNeeded(pid: state.pid, id: id) }
                    return
                }
                retryOrFallback(index, note: "axpress-no-effect")
            }
        }

        func verifyAfterPointerClick(_ win: AXUIElement, index: Int, attr: String) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                let latest = self.resolvedWindowElement(for: state)
                if self.forwardedTrafficActionSucceeded(state: state, id: id,
                                                        win: latest, action: action) {
                    wlog("traffic: \(action) pointer-click verified id=\(id) attr=\(attr) attempt=\(index)")
                    if action == .close { self.quitAfterForwardedCloseIfNeeded(pid: state.pid, id: id) }
                    return
                }
                if pressAXButton(latest, attr) {
                    wlog("traffic: \(action) AXPress fallback id=\(id) attr=\(attr) attempt=\(index)")
                    verifyAfterAXPress(latest, index: index, attr: attr)
                    return
                }
                retryOrFallback(index, note: "click-no-effect")
            }
        }

        func attempt(_ index: Int) {
            let win = applyRestoredGeometry(state, to: pos,
                                            label: "traffic-\(index)",
                                            reason: "traffic \(action) id=\(id)")
            prepareForwardedTrafficAction(win, pid: state.pid,
                                          reason: "traffic-\(action) id=\(id) attempt=\(index)")
            guard restoredWindowIsGeometryReady(win) else {
                schedule(index + 1, note: "geometry-not-ready")
                return
            }

            if let attr = attrs.first(where: { buttonIsReady(win, $0) }) {
                // Forward as a real pointer click at the real traffic-light
                // center. Nonstandard apps such as WeChat may ignore AXPress
                // here, but they still honor the native mouse path.
                if clickAXButton(win, attr) {
                    wlog("traffic: \(action) pointer-click forwarded id=\(id) attr=\(attr) attempt=\(index)")
                    if action == .zoom || action == .fullScreen { return }
                    verifyAfterPointerClick(win, index: index, attr: attr)
                    return
                }
                if pressAXButton(win, attr) {
                    wlog("traffic: \(action) AXPress forwarded id=\(id) attr=\(attr) attempt=\(index)")
                    verifyAfterAXPress(win, index: index, attr: attr)
                    return
                }
            }

            retryOrFallback(index, note: "button-not-ready")
        }

        func schedule(_ index: Int, note: String) {
            guard index < forwardedTrafficRetryDelays.count else {
                wlog("traffic: \(action) failed id=\(id) note=\(note)")
                return
            }
            let delay = forwardedTrafficRetryDelays[index]
            wlog("traffic: \(action) retry id=\(id) attempt=\(index) delay=\(String(format: "%.2f", delay)) note=\(note)")
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                attempt(index)
            }
        }

        attempt(0)
    }

    // 规格 R21：单窗口工具（计算器、App Store）的窗口关掉后若再无用户窗口，就请它正常退出。
    // terminate() 会让 App 自己决定要不要问保存，不强杀；聊天类与其余 App 不会走到这里。
    func quitAfterForwardedCloseIfNeeded(pid: pid_t, id: CGWindowID) {
        let bundle = appBundleID(pid: pid)
        guard CloseQuitPolicy.action(bundleID: bundle) == .quitApp else { return }
        // 同一个 App 还有别的窗口被我们收着（在屏外、最小化或整 App 隐藏）：不算没窗口。
        guard !shaded.contains(where: { $0.key != id && $0.value.pid == pid }) else { return }
        // 不按“在屏上”过滤地数：最小化、在别的桌面、全屏的窗口也算。两个来源都说没有才退出，
        // 辅助功能读空（失败或超时）时窗口服务器那边还在，就不会误退。
        let axRemaining = appWindows(pid: pid).filter { windowID(of: $0) != id }.count
        let serverRemaining = ((CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]) ?? []).filter { info in
            (info[kCGWindowOwnerPID as String] as? Int).map(pid_t.init) == pid
                && (info[kCGWindowLayer as String] as? Int) == 0
                && (info[kCGWindowNumber as String] as? Int).map(CGWindowID.init) != id
                && ((info[kCGWindowBounds as String] as? [String: CGFloat]).map { ($0["Width"] ?? 0) > 40 && ($0["Height"] ?? 0) > 40 } ?? false)
        }.count
        let remaining = max(axRemaining, serverRemaining)
        guard CloseQuitPolicy.shouldQuit(bundleID: bundle, remainingUserWindows: remaining) else {
            wlog("traffic: close kept app bundle=\(bundle) id=\(id) ax=\(axRemaining) server=\(serverRemaining)")
            return
        }
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        wlog("traffic: close quit app bundle=\(bundle) id=\(id) remaining=\(remaining)")
        app.terminate()
    }

    func showRealWindowManagementPopover(_ id: CGWindowID) {
        guard let state = shaded[id], let overlay = state.overlay else { return }
        guard state.hide != .quickLookClosed else {
            wlog("proxy wm: skip QuickLook proxy id=\(id)")
            return
        }
        let pos = axPosition(fromCocoaFrame: restoreReferenceFrame(id: id, overlay: overlay))
        removeProxyForForwardedAction(id, state: state)
        let immediate = restoreWindow(state, to: pos)
        prepareForwardedTrafficAction(immediate, pid: state.pid,
                                      reason: "wm-popover id=\(id) immediate")

        let delays: [TimeInterval] = [0.05, 0.12, 0.22, 0.38, 0.60]
        func attempt(_ index: Int) {
            let win = applyRestoredGeometry(state, to: pos,
                                            label: "wm-\(index)",
                                            reason: "wm-popover id=\(id)")
            prepareForwardedTrafficAction(win, pid: state.pid,
                                          reason: "wm-popover id=\(id) attempt=\(index)")
            let attrs = [kAXFullScreenButtonAttribute as String, kAXZoomButtonAttribute as String]
            if let attr = attrs.first(where: { buttonIsReady(win, $0) }),
               hoverAXButtonForWindowManagement(win, attr) {
                wlog("proxy wm: forwarded hover to real green button id=\(id) attr=\(attr) attempt=\(index)")
                return
            }
            if index + 1 < delays.count {
                wlog("proxy wm: retry hover id=\(id) attempt=\(index + 1)")
                DispatchQueue.main.asyncAfter(deadline: .now() + delays[index + 1]) {
                    attempt(index + 1)
                }
            } else {
                wlog("proxy wm: cannot find real green button id=\(id)")
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + delays[0]) {
            attempt(0)
        }
    }


    // MARK: 展开

    func windowIsParkedOffscreen(id: CGWindowID, win: AXUIElement, size: CGSize) -> Bool {
        if let cgVisible = cgWindowIsVisible(id: id, fallbackSize: size) {
            return !cgVisible
        }
        guard let pos = axPosition(win) else { return false }
        return !windowIsVisible(pos: pos, size: size)
    }

    /// privateOffscreen 的收起验证。停车是私有 SkyLight 做的，确认停车用的也是窗口服务器的
    /// 外框（见 windowIsParkedOffscreen）；验证必须用同一个传感器。那一次移动既不更新 AX
    /// 属性、也不落 kCGWindowIsOnscreen：AX 还报着屏上坐标时会把刚停好的窗口判成「可见」，
    /// 整支收起跟着回滚（真机踩过，见 round2 F7）。窗口服务器的外框读不到才退回 AX。
    func privateOffscreenObservation(id: CGWindowID, win: AXUIElement,
                                     fallbackSize: CGSize) -> FoldVerifier.Observation {
        if let cgVisible = cgWindowIsVisible(id: id, fallbackSize: fallbackSize) {
            return cgVisible ? .visible : .hidden
        }
        guard let axPos = axPosition(win), let observed = axSize(win),
              axPos.x.isFinite, axPos.y.isFinite,
              observed.width.isFinite, observed.height.isFinite,
              observed.width > 0, observed.height > 0 else { return .unknown }
        return windowIsVisible(pos: axPos, size: observed) ? .visible : .hidden
    }

    func privateSLSOffscreenHide(_ win: AXUIElement, id: CGWindowID,
                                         originalPosition pos: CGPoint,
                                         size: CGSize,
                                         pid: pid_t,
                                         reason: String) -> HideMethod? {
        let mover = PrivateSLSWindowMover.shared
        guard mover.isAvailable else {
            wlog("    private SLS offscreen unavailable（pid=\(pid), reason=\(reason)）")
            return nil
        }

        let spots = [
            offscreen,
            CGPoint(x: -12000, y: pos.y),
            CGPoint(x: pos.x, y: -12000),
            CGPoint(x: -12000, y: -12000)
        ]
        for spot in spots {
            guard mover.moveWindow(id: id, to: spot) else {
                wlog("    private SLS move failed id=\(id) target=(\(Int(spot.x)),\(Int(spot.y))) reason=\(reason)")
                continue
            }

            if windowIsParkedOffscreen(id: id, win: win, size: size) {
                wlog("    private SLS offscreen → parked id=\(id) pid=\(pid) target=(\(Int(spot.x)),\(Int(spot.y))) reason=\(reason)")
                return .privateOffscreen
            }
        }

        if !windowIsParkedOffscreen(id: id, win: win, size: size) {
            _ = mover.moveWindow(id: id, to: pos)
        }
        wlog("    private SLS offscreen did not park id=\(id) pid=\(pid) reason=\(reason)")
        return nil
    }

    func privateSLSAlphaHide(id: CGWindowID, pid: pid_t, reason: String) -> HideMethod? {
        // SIP 开启的系统上，跨进程的 SkyLight 窗口改动会被静默忽略：调用返回成功，
        // 回读却发现 alpha 没变（实测本机 15 次尝试全部如此）。第一次确认无效之后
        // 就不再重试，免得批量折叠时每个窗口都白付一次写入 + 一次回读。
        guard !privateAlphaKnownIneffective else { return nil }
        let mover = PrivateSLSWindowMover.shared
        guard mover.canSetAlpha else {
            wlog("    private SLS alpha unavailable（pid=\(pid), reason=\(reason)）")
            return nil
        }

        let originalAlpha = mover.windowAlpha(id: id) ?? Float((cgWindowInfo(id)?[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1)
        guard mover.setAlpha(id: id, alpha: 0) else {
            wlog("    private SLS alpha failed id=\(id) pid=\(pid) reason=\(reason)")
            return nil
        }

        let currentAlpha = mover.windowAlpha(id: id)
            ?? Float((cgWindowInfo(id)?[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1)
        guard currentAlpha <= 0.05 else {
            _ = mover.setAlpha(id: id, alpha: originalAlpha)
            wlog("    private SLS alpha did not apply id=\(id) pid=\(pid) current=\(String(format: "%.2f", currentAlpha)) reason=\(reason)")
            privateAlphaKnownIneffective = true
            wlog("    private SLS alpha 在本机无效（很可能是 SIP 限制），本会话不再尝试")
            return nil
        }

        privateAlphaOriginalValues[id] = max(0.05, min(originalAlpha, 1.0))
        wlog("    private SLS alpha → hidden id=\(id) pid=\(pid) original=\(String(format: "%.2f", originalAlpha)) reason=\(reason)")
        return .privateAlpha
    }

    func axOffscreenHide(_ win: AXUIElement,
                                 originalPosition pos: CGPoint,
                                 size: CGSize,
                                 pid: pid_t,
                                 reason: String) -> HideMethod? {
        let spots = [
            offscreen,
            CGPoint(x: -12000, y: pos.y),
            CGPoint(x: pos.x, y: -12000),
            CGPoint(x: -12000, y: -12000)
        ]
        for spot in spots {
            setAXPosition(win, spot)
            guard let p2 = axPosition(win) else { continue }
            if !windowIsVisible(pos: p2, size: size) {
                wlog("    AX offscreen → parked（pid=\(pid), pos=(\(Int(p2.x)),\(Int(p2.y))), reason=\(reason)）")
                return .offscreen
            }
            wlog("    AX offscreen clamped（pid=\(pid), target=(\(Int(spot.x)),\(Int(spot.y))), actual=(\(Int(p2.x)),\(Int(p2.y))), reason=\(reason)）")
        }
        setAXPosition(win, pos)
        return nil
    }

    func ownWindow(id: CGWindowID?) -> NSWindow? {
        guard let id else { return nil }
        return NSApp.windows.first { window in
            cgWindowID(for: window) == id
        }
    }

    func orderOutOwnWindowIfNeeded(id: CGWindowID?, pid: pid_t, reason: String) -> HideMethod? {
        guard pid == getpid(), let window = ownWindow(id: id) else { return nil }
        window.orderOut(nil)
        guard !window.isVisible else {
            wlog("    own window orderOut failed id=\(id ?? 0) reason=\(reason)")
            return nil
        }
        wlog("    own window → orderedOut id=\(id ?? 0) reason=\(reason)")
        return .ownWindowOrderedOut
    }

    func hideWindow(_ win: AXUIElement, pid: pid_t, originalPosition pos: CGPoint,
                            size: CGSize, policy: ShadePolicy,
                            appHideSafe: Bool = true) -> HideMethod {
        let id = windowID(of: win)
        if let hide = orderOutOwnWindowIfNeeded(id: id, pid: pid, reason: "shade") {
            return hide
        }
        switch policy {
        case .closeQuickLookPreview:
            if pressAXButton(win, kAXCloseButtonAttribute as String) {
                wlog("    quicklook → closed via AX close（pid=\(pid)）")
                return .quickLookClosed
            }
            wlog("    quicklook close rejected; fallback offscreen（pid=\(pid)）")
            return fallbackHide(win, pid: pid, id: id, originalPosition: pos,
                                size: size, allowAppHide: false)
        case .hiddenIfSingleWindowElseMinimized(let allowAppHide):
            return fallbackHide(win, pid: pid, id: id, originalPosition: pos,
                                size: size, allowAppHide: allowAppHide && appHideSafe)
        case .offscreenForLivePreview:
            let livePreviewParkingSpots = [
                offscreen,
                CGPoint(x: -12000, y: pos.y),
                CGPoint(x: pos.x, y: -12000),
                CGPoint(x: -12000, y: -12000)
            ]
            for spot in livePreviewParkingSpots {
                setAXPosition(win, spot)
                if let p2 = axPosition(win), !windowIsVisible(pos: p2, size: size) {
                    wlog("    live preview parking → offscreen（pid=\(pid), pos=(\(Int(p2.x)),\(Int(p2.y))))")
                    return .offscreen
                }
            }
            setAXPosition(win, pos)
            wlog("    live preview parking failed; fallback to app-hide when single-window（pid=\(pid)）")
            return fallbackHide(win, pid: pid, id: id, originalPosition: pos,
                                size: size, allowAppHide: appHideSafe)
        case .offscreenThenFallback(let allowAppHide):
            let bundleID = appBundleID(pid: pid)
            if allowAppHide && appHideSafe && appCurrentUserWindowCount(pid) <= 1 {
                wlog("    single-window app → prefer hide fallback（pid=\(pid), bundle=\(bundleID)）")
                return fallbackHide(win, pid: pid, id: id, originalPosition: pos,
                                    size: size, allowAppHide: true)
            }
            if let hide = axOffscreenHide(win, originalPosition: pos, size: size,
                                          pid: pid, reason: "shade") {
                return hide
            } else {
                // 被钳制回可见区。不记成“这个应用挪不出去”：能否挪出屏幕取决于窗口大小、
                // 位置与显示器布局，下次仍先试挪屏外——它比最小化更接近“收起”。
                let hide = fallbackHide(win, pid: pid, id: id, originalPosition: pos,
                                        size: size, allowAppHide: allowAppHide && appHideSafe)
                wlog("    挪屏外被钳制 → \(hide)（pid=\(pid), bundle=\(bundleID), allowAppHide=\(allowAppHide && appHideSafe)）")
                return hide
            }
        }
    }

    // 挪不出屏的 app：可安全整体隐藏时用 ⌘H 式隐藏；否则只最小化当前窗口。
    // 注意：app hide 只是现代 macOS 限制下的实现 fallback。产品语义仍然是
    // “折叠这个窗口”，所以只有当前 app 没有其它可见用户窗口时才允许整体隐藏。
    /// 收起前的判断：这扇窗是不是一定藏不住（见 shade() 开头的说明）。只看会落到 fallbackHide 的两种策略；
    /// 便笺走原生收起、快速查看与实时预览各有自己的路，不在此列。
    func foldCannotHideWindow(_ win: AXUIElement, pid: pid_t) -> Bool {
        guard SystemIntegrity.fullyEnabled, !isStickies(pid: pid) else { return false }
        switch shadePolicy(for: pid) {
        case .hiddenIfSingleWindowElseMinimized, .offscreenThenFallback:
            break
        default:
            return false
        }
        guard !isAXButtonEnabled(win, kAXMinimizeButtonAttribute as String) else { return false }
        return appCurrentUserWindowCount(pid) > 1
    }

    /// 角落停放必须让窗口服务器不再把它算在屏上。只留 1 像素时 `kCGWindowIsOnscreen` 仍为真。
    func cornerParkLeavesTheScreen(id: CGWindowID?, pos: CGPoint, size: CGSize) -> Bool {
        guard !windowIsVisible(pos: pos, size: size, minimumVisible: minimumVisibleExtent) else { return false }
        guard let id else {
            return !windowIsVisible(pos: pos, size: size, minimumVisible: 1)
        }
        if windowIsOnScreenNow(id) { return false }
        return cgWindowIsVisible(id: id, fallbackSize: size) == false
    }

    func fallbackHide(_ win: AXUIElement, pid: pid_t, id: CGWindowID?,
                              originalPosition pos: CGPoint, size: CGSize,
                              allowAppHide: Bool) -> HideMethod {
        let currentWindowCount = appCurrentUserWindowCount(pid)
        let totalWindowCount = appWindowCount(pid)
        if allowAppHide && currentWindowCount <= 1 {
            if setAXAppHidden(pid: pid, true) {
                wlog("    fallback → hidden via AX（pid=\(pid), currentWindows=\(currentWindowCount), windows=\(totalWindowCount)）")
                return .hidden
            }
            if NSRunningApplication(processIdentifier: pid)?.hide() == true {
                wlog("    fallback → hidden via NSRunningApplication（pid=\(pid), currentWindows=\(currentWindowCount), windows=\(totalWindowCount)）")
                return .hidden
            }
            wlog("    fallback hidden rejected（pid=\(pid), currentWindows=\(currentWindowCount), windows=\(totalWindowCount)）")
        }
        if let id,
           let hide = privateSLSOffscreenHide(win, id: id, originalPosition: pos,
                                              size: size, pid: pid, reason: "fallback") {
            return hide
        }
        if let id,
           let hide = privateSLSAlphaHide(id: id, pid: pid, reason: "fallback") {
            return hide
        }
        // 最小化是最后手段：它会带出 Dock 缩进动画。先把窗口停到屏幕下角外，只留 1 像素。
        // 1 像素对我们自己的 8 点标准不算看得见，但窗口服务器仍把它标成在屏上，
        // 看一眼和「只展开一扇」都会当成真窗口冒回来。停放后仍在屏上，就退回最小化。
        if let spot = cornerParkingTarget(for: pos, size: size) {
            setAXPosition(win, spot)
            if let p2 = axPosition(win), cornerParkLeavesTheScreen(id: id, pos: p2, size: size) {
                wlog("    fallback → corner parked（pid=\(pid), pos=(\(Int(p2.x)),\(Int(p2.y)))）")
                return .cornerParked
            }
            setAXPosition(win, pos)
        }
        setAXMinimized(win, true)
        wlog("    fallback → minimized（pid=\(pid), allowAppHide=\(allowAppHide), currentWindows=\(currentWindowCount), windows=\(totalWindowCount)）")
        return .minimized
    }

    /// 角落停放的 AX 目标点。屏幕按辅助功能坐标换算，和窗口位置同一套坐标。
    func cornerParkingTarget(for pos: CGPoint, size: CGSize) -> CGPoint? {
        let screens = NSScreen.screens.map { screen -> CGRect in
            CGRect(origin: axPosition(fromCocoaFrame: screen.frame), size: screen.frame.size)
        }
        return cornerParkingSpot(windowFrame: CGRect(origin: pos, size: size), screens: screens)
    }

    func safeRestorePosition(for state: ShadeState, desired pos: CGPoint) -> CGPoint {
        guard !windowIsVisible(pos: pos, size: state.originalSize) else { return pos }
        let frame = cocoaFrame(fromAXPosition: pos, size: state.originalSize)
        let clamped = clampedFrame(frame, margin: 16, preferredDisplayID: state.sourceDisplayID)
        return axPosition(fromCocoaFrame: clamped)
    }

    // trustFallback：调用方已经在别处确认过这个元素可用（专注模式在预热阶段
    // 并发读过它的位置和尺寸），这里直接用，一次 IPC 都不发。
    //
    // 这里曾经再做一次存活探测，代价被严重低估：单个 AX 属性读只有在目标 App
    // 空闲时才是 0.1ms，而级联折叠时它正忙着隐藏自己，实测一次 axPosition 要
    // 19ms，20 个窗口就是 375ms。而且这次探测是多余的——预热阶段已经验证过。
    // 元素万一在预热之后失效，shade() 开头的 axPosition/axSize 会读不到而干净地
    // 中止这一个窗口的折叠，不会造成错误状态。
    //
    // 不做 id 比对：传进来的 id 来自 windowID(of:)，那个函数优先用几何+标题匹配，
    // 和 _AXUIElementGetWindow 对某些 App 给出的值并不一致，比对会系统性失配，
    // 结果每个窗口先付一次失败比对再付一次完整枚举。
    func refreshedWindowElement(id: CGWindowID, fallback: AXUIElement,
                                trustFallback: Bool = false) -> AXUIElement {
        if trustFallback { return fallback }
        if let info=cgWindowInfo(id),let pid=(info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
           let current=appWindows(pid:pid).first(where:{windowID(of:$0) == id}) { return current }
        return fallback
    }

    func resolvedWindowElement(for state: ShadeState) -> AXUIElement {
        // 存活即可信。这里同样不能拿 id 做精确比对：state.sourceWindowID 来自
        // windowID(of:)，那是几何+标题匹配的结果，和 _AXUIElementGetWindow 对某些
        // App 并不一致，比对会系统性失配，于是每次几何校正都先付一次失败比对再付
        // 一次整 App 枚举。而这里本来就不需要精确校验：元素死了写入会失败，
        // applyRestoredGeometry 会重新解析后重写。
        Self.resolveWindowElement(state.element, pid: state.pid, sourceWindowID: state.sourceWindowID)
    }

    /// resolvedWindowElement 的本体：只用 AX，可在任意线程调用（展开验证在后台读时用同一份）。
    nonisolated static func resolveWindowElement(_ element: AXUIElement, pid: pid_t,
                                                 sourceWindowID: CGWindowID) -> AXUIElement {
        if axPosition(element) != nil { return element }

        let windows = appWindows(pid: pid)
        guard !windows.isEmpty else { return element }

        if let match = windows.first(where: { windowID(of: $0) == sourceWindowID }) {
            return match
        }
        // A surviving sibling (even the sole remaining window) is not the source.
        // Keep the original element on failure; AX then fails safely instead of moving another window.
        return element
    }

    // verify=false 时跳过回读。回读的两次 AX 往返只用来拼日志里的 actual=（不参与
    // 任何判断），而重试阶梯的中间几档每个窗口都要付一次——批量恢复 15 个窗口时
    // 就是上百次纯日志用途的 IPC。首档与末档仍然回读，"App 自己把窗口挪回去了"
    // 这类问题照样看得见；AX 报错时无条件回读。
    // element 非空时直接复用上一档解析好的元素：同一个窗口在阶梯的四档之间不会
    // 变，而重新解析要么是一次整 App 枚举、要么是四次 AX 读。元素真的失效了
    // （App 在 unhide 后重建了 AX 元素，正是这条阶梯存在的理由）写入会失败，
    // 那时再解析一次重写，结果与每档都重新解析一致。
    @discardableResult
    func applyRestoredGeometry(_ state: ShadeState, to pos: CGPoint,
                                       label: String, reason: String,
                                       verify: Bool = true,
                                       element: AXUIElement? = nil) -> AXUIElement {
        let safePos = safeRestorePosition(for: state, desired: pos)
        let result = Self.applyRestoredGeometryAX(
            element: element, original: state.element, pid: state.pid, sourceWindowID: state.sourceWindowID,
            size: state.originalSize, position: safePos, verify: verify)
        logRestoredGeometry(result, state: state, desired: pos, safePos: safePos, label: label, reason: reason)
        return result.window
    }

    /// applyRestoredGeometry 的 AX 部分：只用 AX，可在任意线程调用（展开后的几次校正在串行 AX 队列上做）。
    nonisolated static func applyRestoredGeometryAX(
        element: AXUIElement?, original: AXUIElement, pid: pid_t, sourceWindowID: CGWindowID,
        size: CGSize, position safePos: CGPoint, verify: Bool
    ) -> RestoredGeometryResult {
        var win = element ?? resolveWindowElement(original, pid: pid, sourceWindowID: sourceWindowID)
        var sizeErr = setAXSize(win, size)
        var posErr = setAXPositionReturningError(win, safePos)
        if element != nil, sizeErr != .success || posErr != .success {
            win = resolveWindowElement(original, pid: pid, sourceWindowID: sourceWindowID)
            sizeErr = setAXSize(win, size)
            posErr = setAXPositionReturningError(win, safePos)
        }
        let failed = sizeErr != .success || posErr != .success
        let actual: String
        if verify || failed {
            let actualPos = axPosition(win)
            let actualSize = axSize(win)
            actual = actualPos.flatMap { p in
                actualSize.map { s in " actual=(\(Int(p.x)),\(Int(p.y)) \(Int(s.width))x\(Int(s.height)))" }
            } ?? " actual=<unavailable>"
        } else {
            actual = ""
        }
        return RestoredGeometryResult(window: win, sizeError: sizeErr, positionError: posErr, actual: actual)
    }

    func logRestoredGeometry(_ result: RestoredGeometryResult, state: ShadeState, desired pos: CGPoint,
                             safePos: CGPoint, label: String, reason: String) {
        wlog("geometry: \(reason) \(label) target=(\(Int(safePos.x)),\(Int(safePos.y)) \(Int(state.originalSize.width))x\(Int(state.originalSize.height))) err=(size:\(result.sizeError),pos:\(result.positionError))\(result.actual)")
        if safePos != pos {
            wlog("restore: clamped invisible target app=\(state.appName) pos=(\(Int(safePos.x)),\(Int(safePos.y)))")
        }
    }

    // 按隐藏方式把真窗口恢复可见，并放到指定位置
    @discardableResult
    func restoreWindow(_ state: ShadeState, to pos: CGPoint) -> AXUIElement {
        switch state.hide {
        case .none:      break
        case .offscreen: break
        case .cornerParked: break
        case .privateOffscreen:
            if PrivateSLSWindowMover.shared.moveWindow(id: state.sourceWindowID, to: pos) {
                wlog("restore: private SLS move back id=\(state.sourceWindowID) target=(\(Int(pos.x)),\(Int(pos.y)))")
            } else {
                wlog("restore: private SLS move back unavailable id=\(state.sourceWindowID)")
            }
        case .privateAlpha:
            let alpha = privateAlphaOriginalValues.removeValue(forKey: state.sourceWindowID) ?? 1
            if PrivateSLSWindowMover.shared.setAlpha(id: state.sourceWindowID, alpha: alpha) {
                wlog("restore: private SLS alpha back id=\(state.sourceWindowID) alpha=\(String(format: "%.2f", alpha))")
            } else {
                wlog("restore: private SLS alpha restore unavailable id=\(state.sourceWindowID)")
            }
        case .hidden:
            if NSRunningApplication(processIdentifier: state.pid)?.unhide() != true {
                _ = setAXAppHidden(pid: state.pid, false)
            }
        case .minimized:
            // hide/minimize 周期后原 AX 元素可能失效（Safari 常见），先重新解析，
            // 否则解除的是无效元素或错误窗口，表现为"恢复失败/几何漂移"。
            setAXMinimized(resolvedWindowElement(for: state), false)
            bringOutOfStageStripIfNeeded(state, reason: "restore")
        case .ownWindowOrderedOut:
            if let window = ownWindow(id: state.sourceWindowID) {
                let safePos = safeRestorePosition(for: state, desired: pos)
                window.setFrame(cocoaFrame(fromAXPosition: safePos, size: state.originalSize), display: true)
                window.makeKeyAndOrderFront(nil)
                NSApp.activate()
                wlog("restore: own window ordered front id=\(state.sourceWindowID) target=(\(Int(safePos.x)),\(Int(safePos.y)))")
            } else {
                wlog("restore: own window unavailable id=\(state.sourceWindowID)")
            }
        case .quickLookClosed: break
        }
        return applyRestoredGeometry(state, to: pos, label: "immediate", reason: "restore")
    }

    func cancelRestorePin(for id: CGWindowID) {
        restorePinTokens[id] = UUID()
    }

    func pinRestoredWindow(_ state: ShadeState, to pos: CGPoint, reason: String) {
        let id = state.sourceWindowID
        let token = UUID()
        restorePinTokens[id] = token

        // 前几次尝试只校正几何，最后一次才 raise+focus：旧实现每次尝试都重新
        // 激活/聚焦，restoreAll 批量展开时会造成焦点连环跳（每次 3~4 次 focus）。
        // 性能计划第二轮：这几次校正的 AX 写入（尺寸、位置、raise、focus）是发给刚恢复的目标 App 的同步 IPC，
        // 慢机上它还在忙，每次展开约 100 ms 压在主线程（2017 MacBook sample）。时刻与次数不变，
        // 改在串行的 AX 队列上按原顺序发出（和带到前台的 raise／focus 同一条队列，先后不乱）；
        // 屏幕安全区照旧在主线程算，日志与解析出的元素回主线程记。
        let pinBox = PinElementBox()
        func attempt(_ label: String, focus: Bool, verify: Bool = true) {
            guard restorePinTokens[id] == token else { return }
            let safePos = safeRestorePosition(for: state, desired: pos)
            let original = state.element, pid = state.pid, source = state.sourceWindowID, size = state.originalSize
            let element = pinBox.element
            let report = MainQueueGeometryReport { [weak self] result in
                pinBox.element = result.window
                self?.logRestoredGeometry(result, state: state, desired: pos, safePos: safePos, label: label, reason: reason)
            }
            Self.restoreFrontQueue.async {
                let result = Self.applyRestoredGeometryAX(
                    element: element, original: original, pid: pid, sourceWindowID: source,
                    size: size, position: safePos, verify: verify)
                if focus {
                    raiseAXWindow(result.window)
                    focusAXWindow(result.window, pid: pid)
                }
                DispatchQueue.main.async { report.call(result) }
            }
        }

        // Safari 等 app 从 unhide/unminimize 自恢复窗口帧可晚于 550ms（"大窗口
        // 恢复成小窗口"的窗口期），只对这两种 hide 方式追加一次晚校验。
        let needsLatePin = state.hide == .hidden || state.hide == .minimized
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { attempt("after-80ms", focus: true) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            attempt("after-250ms", focus: false, verify: false)
        }
        if needsLatePin {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                attempt("after-550ms", focus: false, verify: false)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.10) {
                // 这时还原动画早已走完：窗口又是最小化的，是人（或 App）刚把它收回去了，不再拉出来、不抢焦点。
                if let win = pinBox.element, axBoolAttribute(win, kAXMinimizedAttribute as String) {
                    self.restorePinTokens[id] = UUID()
                    wlog("restore: id=\(id) minimized again after restore; late pin skipped")
                    return
                }
                attempt("after-1100ms", focus: true)
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { attempt("after-550ms", focus: true) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (needsLatePin ? 1.25 : 0.70)) { [weak self] in
            if self?.restorePinTokens[id] == token {
                self?.restorePinTokens.removeValue(forKey: id)
            }
        }
    }

    func resizeShadedWindowFromProxy(_ id: CGWindowID, proxyFrame: NSRect) {
        guard var state = shaded[id], state.appearanceMode == .proxyTitleBar else { return }
        guard (state.overlay as? NativeProxyOverlayWindow)?.allowsHorizontalResize != false else { return }
        if let overlay = state.overlay as? NativeProxyOverlayWindow,
           abs(proxyFrame.height - overlay.fixedTitlebarHeight) > 0.5 {
            var corrected = proxyFrame
            corrected.origin.y += proxyFrame.height - overlay.fixedTitlebarHeight
            corrected.size.height = overlay.fixedTitlebarHeight
            overlay.setFrame(corrected, display: true)
        }
        let oldSize = state.originalSize
        guard oldSize.width > 1, oldSize.height > 1 else { return }
        let minWidth = (state.overlay as? NativeProxyOverlayWindow)?.minimumReadableWidth ?? 260
        let newWidth = max(minWidth, proxyFrame.width)
        let aspect = oldSize.height / oldSize.width
        let newHeight = max(proxyTitleBarHeight, newWidth * aspect)
        let newSize = CGSize(width: newWidth, height: newHeight)
        if abs(newSize.width - oldSize.width) < 0.5 && abs(newSize.height - oldSize.height) < 0.5 {
            return
        }
        state.originalSize = newSize
        shaded[id] = state
        if focusPulledOutOverlayIDs.contains(id) {
            if shouldReturnPulledOutOverlayToStack(id: id, frame: proxyFrame) {
                _ = restorePulledOutOverlayToStack(id: id)
                return
            }
            focusPulledOutRestoreFrames[id] = focusRestoreFrame(fromOverlayFrame: proxyFrame,
                                                                 restoredSize: newSize)
        }
        if !focusPulledOutOverlayIDs.contains(id) {
            arrangedOverlayFrames.removeValue(forKey: id)
        }
        syncRestoreJournal(id: id, fromOverlayFrame: state.overlay?.frame ?? proxyFrame, restoredSize: newSize, reason: "proxy-resize")
        wlog("resize: proxy id=\(id) width=\(Int(newWidth)) restoredSize=(\(Int(newSize.width))x\(Int(newSize.height)))")
    }

    // 监听窗口被外部唤回：app 显示(⌘Tab 取消隐藏) / 取消最小化(点 Dock)。
    // app activated 只说明应用拿到焦点，不代表真实窗口已经回到用户可见位置；不能据此展开。
    func makeRevealObserver(pid: pid_t, win: AXUIElement, id: CGWindowID, transaction: UUID) -> AXObserver? {
        guard shaded[id]?.foldTransactionID == transaction, foldObserverSerial < UInt(Int.max) else { return nil }
        var observer: AXObserver?
        guard AXObserverCreate(pid, axWindowCallback, &observer) == .success, let obs = observer else { return nil }
        foldObserverSerial += 1
        let serial = foldObserverSerial
        let route = WS2FoldObserverRoute(window: id, pid: pid, transaction: transaction)
        foldObserverRoutes[serial] = route
        let registration = RevealObserverRegistration(
            observer: obs, app: AXUIElementCreateApplication(pid), window: win, serial: serial)
        // 回调照旧走主线程的 runloop source；先挂上，注册一生效就能收到。
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        // 性能计划 1B：AXObserverAddNotification 是发给目标 App 的同步 IPC，目标正忙着最小化／隐藏时
        // 要等它回话（2017 MacBook 上每次收起约 96 ms，全压在主线程）。注册何时生效取决于目标 App
        // 何时处理这条消息，放到后台串行队列发出，生效时刻不变，主线程不再陪等。
        // 三个都失败（原来返回 nil 的那种）就在主线程撤掉路由和 source，和原来一样不留观察者。
        Self.revealObserverQueue.async { [weak self] in
            let succeeded = registration.register()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard !succeeded else {
                    self.revealObserverRegistrations += 1
                    return
                }
                self.foldObserverRoutes.removeValue(forKey: registration.serial)
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(registration.observer), .defaultMode)
                if let current = self.shaded[id]?.observer, CFEqual(current, registration.observer) {
                    self.shaded[id]?.observer = nil
                }
            }
        }
        return obs
    }

    /// 收起时注册「被别人揭开」通知的后台串行队列：顺序和原来在主线程上逐个注册一致。
    static let revealObserverQueue = DispatchQueue(label: "WindowShade.fold-reveal-observer", qos: .userInitiated)

    func removeObserver(_ state: ShadeState) {
        // Withdraw routes before removing a source. Old queued notifications remain harmless.
        for (serial, route) in foldObserverRoutes where route.transaction == state.foldTransactionID {
            foldObserverRoutes.removeValue(forKey: serial)
        }
        if let obs = state.observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        }
    }

    func handleAXNotification(_ id: CGWindowID, _ notification: String, expected: WS2FoldCallbackStamp) {
        guard foldCallbackIsCurrent(expected), let state = shaded[id] else { return }
        if notification == (kAXUIElementDestroyedNotification as String) {
            if state.hide == .quickLookClosed {
                wlog("quicklook: ignore expected destroyed notification id=\(id)")
                return
            }
            // A delayed destruction notification is a hint, not permission to act on
            // a reused ID. Require a successful full-membership query with no result.
            guard let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
                  windows.isEmpty, foldCallbackIsCurrent(expected) else { return }
            forceCleanup(id)
            return
        }
        if notification == (kAXWindowDeminiaturizedNotification as String) {
            if state.hide == .minimized {
                guard windowID(of: state.element) == id,
                      axObservedBoolAttribute(state.element, kAXMinimizedAttribute as String) == false,
                      foldCallbackIsCurrent(expected) else { return }
                if isFocusShelfMember(id: id) {
                    revealFocusShelfMemberFromOutside(id: id, state: state, reason: "deminiaturized")
                    return
                }
                revealNotificationUnfolds += 1
                unshade(id)
            }
        } else if notification == (kAXApplicationShownNotification as String) {
            if MainActor.assumeIsolated({ glance.holdsReveal(id) }) {
                wlog("ignore app reveal caused by glance id=\(id) app=\(state.appName)")
                return
            }
            if Date() < state.ignoreAppRevealUntil {
                wlog("ignore early app reveal notification=\(notification) id=\(id) app=\(state.appName)")
                return
            }
            if state.hide == .hidden {
                guard let app = runningApp(pid: state.pid), !app.isTerminated, !app.isHidden,
                      windowID(of: state.element) == id, foldCallbackIsCurrent(expected) else { return }
                if isFocusShelfMember(id: id) {
                    revealFocusShelfMemberFromOutside(id: id, state: state, reason: "app-shown")
                    return
                }
                revealNotificationUnfolds += 1
                unshade(id)
            }
        } else {
            wlog("ignore reveal notification=\(notification) id=\(id) app=\(state.appName)")
        }
    }

    @objc func appTerminated(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        windowBrowserController?.applicationTerminated(pid: app.processIdentifier)
        pinnedPreviewController.stopPreviews(forPID: app.processIdentifier, reason: "source-app-terminated")
        MainActor.assumeIsolated { carry.stop(pid: app.processIdentifier, reason: "app-terminated") }
        for id in shaded.filter({ $0.value.pid == app.processIdentifier }).map(\.key) {
            forceCleanup(id)
        }
    }

    @objc func frontmostApplicationChanged(_ note: Notification) {
        // 卡顿归因：这几条系统回调以前不在任何标记里，出了长卡顿只能看到「未标记」。
        MainThreadActivity.push("system: 前台应用变化")
        defer { MainThreadActivity.pop() }
        hideHoverPreview()
        hideMenuHoverPreview()
        MainActor.assumeIsolated {
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                glance.takeOverUnhiddenSessions(for: app.processIdentifier) { id in
                    _ = self.unshade(id)
                }
            }
            glance.cancelAll(reason: "frontmost-app")
        }
        windowBrowserController?.closeTemporaryDockPanel(reason: "frontmost-app")
        windowBrowserController?.noteAppBecameActive()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.refreshPinnedPreviewTarget(reason: "frontmost-app")
        }
        refreshOverlayPresentation()
    }









    @objc func screenParametersChanged(_ note: Notification) {
        MainThreadActivity.push("system: 屏幕参数变化")
        defer { MainThreadActivity.pop() }
        // 菜单栏时隐时现、Dock 高度差一点也会发这条通知（接 Studio Display 的 Mac 上每隔几秒
        // 一次）。只有显示器本身变了才关窗口浏览、排回窗口、找回屏幕外的窗口；
        // 可用区域变了只做跟它有关的事：卷帘条别压在菜单栏下，携带窗口那排卷帘条跟着菜单栏挪。
        let layout = DisplayLayout.current()
        let visibleFrames = NSScreen.screens.map(\.visibleFrame)
        let displaysChanged = layout != lastDisplayLayout
        let visibleChanged = visibleFrames != lastVisibleFrames
        lastDisplayLayout = layout
        lastVisibleFrames = visibleFrames
        if displaysChanged || visibleChanged { foldPresentationID = UUID() }
        if displaysChanged {
            wlog("screen: displays changed count=\(layout.screens.count)")
            windowBrowserController?.screensDidChange()
        }
        if displaysChanged || visibleChanged {
            MainActor.assumeIsolated {
                carry.layout()
                if displaysChanged { gestures.screensChanged(); slideOver.screensChanged(); pip.screensChanged() }
            }
        }
        if displaysChanged {
            pinnedPreviewController.refreshAll(reason: "screen")
        }
        for (id, state) in shaded {
            guard let overlay = state.overlay else { continue }
            let oldFrame = overlay.frame
            // 同 reconcile：卷帘条贴着标题栏，顶到屏幕边是正常位置，不留 8 点边距。
            let newFrame = clampedFrame(oldFrame, margin: 0, preferredDisplayID: state.sourceDisplayID)
            if !framesAlmostEqual(oldFrame, newFrame) {
                overlay.setFrame(newFrame, display: true)
                if arrangedOverlayFrames[id] == nil {
                    syncRestoreJournal(id: id, fromOverlayFrame: newFrame, reason: "screen-clamp")
                }
                wlog("screen: clamped overlay id=\(id) frame=(\(Int(newFrame.minX)),\(Int(newFrame.minY)) \(Int(newFrame.width))x\(Int(newFrame.height)))")
            }
        }
        if let active = activePreview, active.trigger == .titlebarPeek {
            updateHoverPreviewFrame(active.ownerID)
        }
        if displaysChanged, shaded.isEmpty {
            rescueOffscreenWindows(silent: true)
        }
    }

    /// 卷帘条被按住 / 松开。按住期间切桌面，把原窗口一起带过去。
    func setStripHold(id: CGWindowID, held: Bool) {
        if held {
            heldStripWindowID = id
        } else if heldStripWindowID == id {
            heldStripWindowID = nil
        }
    }

    /// 按住卷帘条切了桌面：把藏起来的原窗口移到新桌面，卷帘条跟着过去。
    /// 私有函数不可用、或拿不到桌面编号时什么都不做，保持窗口留在原桌面。
    func moveHeldStripWindowIfNeeded() {
        guard let id = heldStripWindowID, let state = shaded[id] else { return }
        guard let display = state.sourceDisplayID,
              let sid = PrivateSLSWindowMover.shared.currentSpace(displayID: display),
              sid != state.sourceSpaceID else { return }
        let previousSid = state.sourceSpaceID
        guard BridgedSpaceMove.move(windows: [UInt32(id)], toSpace: sid) else {
            wlog("space: held window move unavailable id=\(id) to=\(sid) method=fallback")
            return
        }
        if let overlayID = state.overlayID {
            _ = PrivateSLSWindowMover.shared.moveWindow(id: overlayID, toSpace: sid)
        }
        // 私有函数是异步的：返回只代表请求交出去了。稍后核对窗口真的到了新桌面，
        // 没到就把卷帘条挪回原桌面，状态保持原样。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, var current = self.shaded[id] else { return }
            if PrivateSLSWindowMover.shared.windowSpace(id: id) == sid {
                current.sourceSpaceID = sid
                self.shaded[id] = current
                wlog("space: held window moved id=\(id) to=\(sid) method=bridged-operation")
                return
            }
            wlog("space: held window move unconfirmed id=\(id) target=\(sid) previous=\(previousSid.map { String($0) } ?? "-") method=fallback")
            if let overlayID = current.overlayID, let previousSid {
                _ = PrivateSLSWindowMover.shared.moveWindow(id: overlayID, toSpace: previousSid)
            }
        }
    }

    @objc func activeSpaceChanged(_ note: Notification) {
        foldPresentationID = UUID()
        MainThreadActivity.push("system: 切换桌面")
        defer { MainThreadActivity.pop() }
        moveHeldStripWindowIfNeeded()
        restorePendingSourceSpacesIfNeeded(reason: "active-space-changed")
        windowBrowserController?.spaceDidChange()
        // 轻操作即时执行；开启置顶预览的动画抑制窗口期。
        hideHoverPreview()
        hideMenuHoverPreview()
        MainActor.assumeIsolated {
            glance.cancelAll(reason: "space-changed")
            carry.activeSpaceChanged()
            notch.activeSpaceChanged()
            gestures.cancel(reason: "space-changed")
        }
        menuPreviewHoverID = nil
        menuPreviewAnchor = nil
        pinnedPreviewController.noteSpaceTransition()
        // 重操作（逐窗口 AX/WindowServer 查询 + overlay space enforce）合并防抖：
        // 连续切 Space / 切换动画期间的通知风暴只结算一次。
        spaceRefreshWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.spaceRefreshWorkItem = nil
            self.pinnedPreviewController.refreshAll(reason: "space")
            self.refreshOverlayPresentation(bringForward: false)
            wlog("space: active space changed; overlays enforced in assigned spaces")
        }
        spaceRefreshWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }
}

/// 收起时要在后台队列上发出的三个 AX 通知注册。观察者与元素都是指向系统／别的进程对象的不可变引用，
/// AXObserverAddNotification 可以在任意线程发起（回调仍由主线程 runloop 上的 source 投递）；
/// 这里只把引用带过去，注册完不再碰。
private struct RevealObserverRegistration: @unchecked Sendable {
    let observer: AXObserver
    let app: AXUIElement
    let window: AXUIElement
    let serial: UInt

    /// 三个里至少一个成功就算注册上了（和原来的判断相同）。
    func register() -> Bool {
        let refcon = UnsafeMutableRawPointer(bitPattern: serial)
        let results = [
            AXObserverAddNotification(observer, app, kAXApplicationShownNotification as CFString, refcon),
            AXObserverAddNotification(observer, window, kAXWindowDeminiaturizedNotification as CFString, refcon),
            AXObserverAddNotification(observer, window, kAXUIElementDestroyedNotification as CFString, refcon)
        ]
        return results.contains(.success)
    }
}

/// applyRestoredGeometryAX 的结果：值与 AX 元素引用，可从 AX 队列交回主线程。
struct RestoredGeometryResult: Sendable {
    let window: AXUIElement
    let sizeError: AXError
    let positionError: AXError
    let actual: String
}

/// 展开后几次校正共用的「上一档解析出的元素」：只在主线程读写。
private final class PinElementBox {
    var element: AXUIElement?
}

/// 校正结果的回调：主线程造好，经 AX 队列带过去，只在回到主队列后调用。
private struct MainQueueGeometryReport: @unchecked Sendable {
    let call: (RestoredGeometryResult) -> Void
}
