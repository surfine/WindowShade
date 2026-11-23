// 看一眼：指针停在卷帘条上出画面、移开收回、单击才真正打开；真窗口不激活、不移动。
// 两种卷帘条（收起的按原尺寸在原处；缩略图从缩略图长回原大小、⌃⌘0 排排后原位卷下来；带到每张桌面的挂在别的
// 桌面右上角按比例缩小）与三种画面来源（直接开流 / 整 App 隐藏时先盖住再临时取消隐藏开流 / 只有截图时右下角
// 照实标明不是实时）见 docs/glance.md「画面从哪来」。

import AVFoundation
import Cocoa
import ScreenCaptureKit

let glanceEnabledDefaultsKey = "GlanceEnabled"

/// 一条能看一眼的卷帘条背后是什么，以及画面该放在哪。
struct GlanceTarget {
    enum Source { case stream, unhideUnderCover, snapshotOnly }

    /// 卷帘条的位置（屏幕坐标）。
    let strip: NSRect
    /// 画面面板的位置（屏幕坐标），含卡片四周给投影留的边距。
    let panel: NSRect
    /// 卡片在面板里的位置（非翻转坐标）。
    let card: NSRect
    /// 整扇窗口的画面在卡片里的位置，超出卡片的部分（标题栏、屏幕外）裁掉。
    let picture: NSRect
    /// 真窗口会在底下临时取消隐藏时，它露在卡片之外的那块区域（屏幕坐标）：
    /// 打开时截一张那里原本的背景垫上。
    let backdropArea: NSRect?
    /// 画面四个角的圆角半径（点），取真窗口自己的。
    let cornerRadius: CGFloat
    let source: Source
    let snapshot: CGImage?
    let pid: pid_t
    let bundleID: String
    let accessibilityTitle: String
    /// 画面不是实时的时候，右下角写什么。
    let staleText: String
    /// 缩略图：卡片从这里（面板坐标）长回原大小、收回时缩回这里。nil = 照卷帘条那样卷下、卷上。
    var growFrom: NSRect? = nil
}

/// 带到每张桌面的窗口：由 CarryController 提供。
@MainActor
protocol GlanceCarrySource: AnyObject {
    func carriedStripFrame(_ id: CGWindowID) -> NSRect?
    func glanceTarget(forCarried id: CGWindowID) -> GlanceTarget?
    func openCarriedWindow(_ id: CGWindowID)
}

/// 别的桌面上的窗口：由刘海那一排提供（停在那一格上看一眼，点一下过去）。
@MainActor
protocol GlanceElsewhereSource: AnyObject {
    /// 指着的那一格在屏幕上的位置（画面从这里长出来、缩回这里）；不是正在指着的就返回 nil。
    func elsewhereAnchorFrame(_ id: CGWindowID) -> NSRect?
    func glanceTarget(forElsewhere id: CGWindowID) -> GlanceTarget?
    func openElsewhereWindow(_ id: CGWindowID)
}

/// 探针与日志读的数字：从指针决定打开到画面出现、到第一帧实时画面各用了多久。
struct GlanceDiagnostics {
    var opens = 0
    var lastShowedStaleNotice = false
}

private final class GlanceHoverRelay: NSResponder {
    let id: CGWindowID
    weak var controller: GlanceController?
    weak var view: NSView?
    var area: NSTrackingArea?

    init(id: CGWindowID, controller: GlanceController) {
        self.id = id
        self.controller = controller
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    override func mouseEntered(with event: NSEvent) {
        controller?.pointerEntered(id)
    }

    override func mouseExited(with event: NSEvent) {
        controller?.pointerExited(id)
    }

    func uninstall() {
        if let area { view?.removeTrackingArea(area) }
        area = nil
    }
}

private final class GlanceSession {
    enum Stage { case preparing, waitingForFrame, shown, closing, expanding }

    let id: CGWindowID
    let preparedAt: TimeInterval
    let stripFrame: NSRect
    let liveExpected: Bool
    let carried: Bool
    var stage: Stage = .preparing
    var capture: WindowStreamCapture?
    var startupTask: Task<Void, Never>?
    var captureFailed = false
    var cancelled = false
    var panel: GlancePanel?
    var content: GlanceContentView?
    var openRequestedAt: TimeInterval?
    var showDeadline: TimeInterval?
    var shownAt: TimeInterval?
    var firstFrameAt: TimeInterval?
    /// 被整体隐藏的 App：画面盖好之后在原处取消隐藏，拿到实时画面；收回时先藏回去再卷上。
    var viaUnhide = false
    var pid: pid_t = 0
    var bundleID = ""
    var unhideAt: TimeInterval?
    var unhiddenAt: TimeInterval?
    var frontmostBeforeUnhide: pid_t?
    var rehiddenAt: TimeInterval?
    /// 卡片在屏幕上的位置：“指针在画面上”只看卡片，不算投影边距。
    var cardScreen: NSRect?
    var hasBackdrop = false
    /// 背景图正在后台截（性能计划 1D）：这段时间里不再开第二次。
    var backdropPending = false
    /// 缩略图：卡片从这里（面板坐标）长出来、缩回这里。
    var growFrom: NSRect?

    init(id: CGWindowID, preparedAt: TimeInterval, stripFrame: NSRect, liveExpected: Bool,
         carried: Bool) {
        self.id = id
        self.preparedAt = preparedAt
        self.stripFrame = stripFrame
        self.liveExpected = liveExpected
        self.carried = carried
    }

    var hasLiveFrame: Bool { firstFrameAt != nil }

    /// 只从主线程的 GlanceController 收画面。
    @MainActor
    func tearDown() {
        cancelled = true
        startupTask?.cancel()
        startupTask = nil
        capture?.stop()
        capture = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        content = nil
    }
}

@MainActor
final class GlanceController {
    /// 实时画面最多等这么久；等不到就先给截图。
    static let firstFrameWait: TimeInterval = 0.25
    /// 显示后仍没有实时画面，就标明这不是实时画面。
    static let staleNoticeDelay: TimeInterval = 0.5

    /// 被整体隐藏的 App 在画面下面临时取消隐藏以拿到实时画面。
    /// 实测（macOS 27.0）：辅助功能取消隐藏 23ms 回到原处、前台不变；首帧 104ms；藏回 13ms。
    nonisolated static let unhideForLiveEnabled = true
    /// 取消隐藏后出现前台切换的 App：不再对它这样做。
    private var activatesOnUnhide: Set<String> = []
    /// 这段时间内“App 又显示出来”是看一眼自己造成的，不当作用户唤回。
    private var revealHoldUntil: [CGWindowID: TimeInterval] = [:]

    /// 探针不改用户的偏好设置，只在本进程里强制打开。
    nonisolated(unsafe) static var probeOverride: Bool?

    nonisolated static var isEnabled: Bool {
        get {
            if let probeOverride { return probeOverride }
            let defaults = UserDefaults.standard
            return defaults.object(forKey: glanceEnabledDefaultsKey) == nil
                ? true : defaults.bool(forKey: glanceEnabledDefaultsKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: glanceEnabledDefaultsKey) }
    }

    unowned let owner: AppDelegate
    weak var carrySource: GlanceCarrySource?
    weak var elsewhereSource: GlanceElsewhereSource?
    let intent = GlanceIntent()
    /// 探针替换这两个入口来模拟指针与时钟；平时读真实的指针位置。
    var pointerLocation: () -> NSPoint = { NSEvent.mouseLocation }
    var clock: () -> TimeInterval = { CACurrentMediaTime() }
    /// 探针的临时窗口可能被别的窗口挡住：只按几何判断指针在哪。
    var hitTestsByGeometry = false
    private(set) var diagnostics = GlanceDiagnostics()

    private var relays: [CGWindowID: GlanceHoverRelay] = [:]
    private var cornerRadii: [CGWindowID: CGFloat] = [:]
    private var sessions: [CGWindowID: GlanceSession] = [:]
    private var timer: DispatchSourceTimer?
    private var timerIsFast = false

    init(owner: AppDelegate) {
        self.owner = owner
    }

    // MARK: 卷帘条进出

    /// 卷帘条装好后调用：挂上悬停跟踪。收起那一下指针还停在上面，先挡住这一条。
    func attach(id: CGWindowID, overlay: NSWindow) {
        relays.removeValue(forKey: id)?.uninstall()
        guard let view = overlay.contentView else { return }
        let relay = GlanceHoverRelay(id: id, controller: self)
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: relay, userInfo: nil)
        view.addTrackingArea(area)
        relay.view = view
        relay.area = area
        relays[id] = relay
        if overlay.isVisible, overlay.frame.insetBy(dx: -2, dy: -2).contains(pointerLocation()) {
            intent.block(id)
            ensureTimer()
        }
    }

    /// 卷帘条没了（展开、清理、不再带着）：它的看一眼立刻撤掉，不播卷上。
    func detach(id: CGWindowID) {
        relays.removeValue(forKey: id)?.uninstall()
        cornerRadii.removeValue(forKey: id)
        let effects = intent.forget(id)
        if let session = sessions[id], session.stage != .expanding {
            finish(session, reason: "detached")
        }
        apply(effects.filter { $0 != .close(id) && $0 != .discard(id) })
    }

    func pointerEntered(_ id: CGWindowID) {
        guard Self.isEnabled, stripFrame(id) != nil,
              !owner.hoverPreviewIsSuppressed(id) else { return }
        apply(intent.entered(id, at: clock()))
    }

    func pointerExited(_ id: CGWindowID) {
        intent.unblock(id)
    }

    // MARK: 在卷帘条上往下拉：拉一点就是看一眼，拉满才展开

    /// 正被手指拉着的那一条，和拉到几成（卡片跟着卷下）。
    private var pulling: CGWindowID?
    private var pullFraction: CGFloat = 0
    /// 开始拉的时候看一眼已经开着（指针先停出来的）：卡片保持全开，不先缩回去再跟手。
    private var pullStartedOpen = false

    /// 两指在卷帘条上往下拉（认出方向之后）：不等计时，马上开看一眼，卡片跟着手指卷下来。
    /// 返回 false：这一条此刻看不了（下面放不下、没开看一眼），调用方照旧处理。
    func pullBegan(_ id: CGWindowID) -> Bool {
        guard Self.isEnabled, stripFrame(id) != nil, !owner.hoverPreviewIsSuppressed(id) else { return false }
        let wasOpen = sessions[id]?.stage == .shown
        pulling = id
        pullFraction = wasOpen ? 1 : 0
        pullStartedOpen = wasOpen
        apply(intent.clicked(id, at: clock()))
        guard let session = sessions[id], session.stage != .closing, session.stage != .expanding else {
            pulling = nil
            return false
        }
        if !wasOpen { session.content?.setRoll(0) }
        return true
    }

    /// fraction：拉到几成（1 = 拉满，松手就展开）。被隐藏的 App 要等卡片整张盖住原处才在下面取消隐藏，
    /// 所以拉着的时候先给已有的画面，卷满才接实时画面。
    func pullChanged(_ id: CGWindowID, fraction: CGFloat) {
        guard pulling == id, let session = sessions[id] else { return }
        pullFraction = max(0, min(1, fraction))
        if session.stage == .shown, !pullStartedOpen { session.content?.setRoll(pullFraction) }
        if pullFraction >= 1, session.viaUnhide, session.stage == .shown, session.unhideAt == nil {
            session.unhideAt = clock() + 0.02
        }
    }

    /// 松手。commit：拉满了，真正展开（画面留到真窗口回到原处再撤）。否则：拉过一点就停在看一眼，
    /// 指针移开照常收回；几乎没拉（或拉回去了）就收掉。
    @discardableResult
    func pullEnded(_ id: CGWindowID, commit: Bool) -> Bool {
        guard pulling == id else { return false }
        pulling = nil
        guard let session = sessions[id] else { return false }
        if commit {
            expand(id)
            return true
        }
        if pullStartedOpen { return true }
        guard pullFraction >= 0.15, session.stage == .shown, let content = session.content else {
            apply(intent.cancel())
            return false
        }
        let duration = content.settleRoll()
        if session.viaUnhide, session.unhideAt == nil { session.unhideAt = clock() + duration + 0.02 }
        return true
    }

    // MARK: 从别处按住的看一眼（刘海里停在一格上）

    /// 别处按住的那一个：指针不在卷帘条上也不收，直到 releaseHeld。
    private var held: CGWindowID?

    /// 刘海里指着一扇收进去的窗口：在它原处开看一眼（实时画面，被隐藏的 App 也照常先盖住再临时显示）。
    /// 返回 false：看一眼关着或这里放不下，调用方退回截图。
    func showHeld(_ id: CGWindowID) -> Bool {
        guard Self.isEnabled, stripFrame(id) != nil else { return false }
        if let previous = held, previous != id { releaseHeld(previous) }
        held = id
        apply(intent.clicked(id, at: clock()))
        guard let session = sessions[id], session.stage != .closing, session.stage != .expanding else {
            held = nil
            return false
        }
        return true
    }

    func releaseHeld(_ id: CGWindowID) {
        guard held == id else { return }
        held = nil
        apply(intent.cancel())
    }

    /// 单击卷帘条：不等计时，马上看。
    func stripClicked(_ id: CGWindowID) {
        guard Self.isEnabled, stripFrame(id) != nil else { return }
        apply(intent.clicked(id, at: clock()))
    }

    /// 更多窗口菜单关闭后，给指针从菜单移到预览的时间；不激活源窗口。
    func previewFromMenu(_ id: CGWindowID) {
        guard Self.isEnabled, stripFrame(id) != nil else { return }
        apply(intent.menuSelected(id, at: clock()))
    }

    /// 切换 App、换桌面、关掉设置：收回正在看的那一个。
    func cancelAll(reason: String) {
        let effects = intent.cancel()
        if !effects.isEmpty { wlog("glance: cancel reason=\(reason)") }
        apply(effects)
    }

    /// 用户切回临时取消隐藏的 App：先交出隐藏所有权，再走正常展开，不能把它藏回去。
    func takeOverUnhiddenSessions(for pid: pid_t, restore: (CGWindowID) -> Void) {
        for session in Array(sessions.values) where session.pid == pid
            && session.viaUnhide && session.frontmostBeforeUnhide != nil
            && session.stage != .expanding {
            session.stage = .expanding
            _ = intent.forget(session.id)
            revealHoldUntil.removeValue(forKey: session.id)
            finish(session, reason: "user-activated-source")
            restore(session.id)
        }
        ensureTimer()
    }

    func hasSession(_ id: CGWindowID) -> Bool { sessions[id] != nil }

    /// 这一扇的看一眼正显示着（或已决定显示、等第一帧）。
    func isShown(_ id: CGWindowID) -> Bool {
        guard let stage = sessions[id]?.stage else { return false }
        return stage == .shown || stage == .waitingForFrame
    }

    /// 这一扇先别看一眼（缩略图被拖动、正飞回原处）：收掉它的，指针离开一次才恢复。
    func suppress(_ id: CGWindowID) {
        apply(intent.forget(id))
        intent.block(id)
        ensureTimer()
    }

    /// 探针用：这一扇的看一眼正在用的流（没开流时为 nil）。
    func captureForProbe(_ id: CGWindowID) -> WindowStreamCapture? {
        sessions[id]?.capture
    }

    /// 探针用：这一扇的卡片右下角此刻看得见“收起时的画面”。
    func showsStaleNoticeForProbe(_ id: CGWindowID) -> Bool {
        sessions[id]?.content?.showsStaleNotice == true
    }

    /// 探针用：这一扇的卡片正在收回（卷上或缩回缩略图）。
    func isClosingForProbe(_ id: CGWindowID) -> Bool {
        sessions[id]?.stage == .closing
    }

    /// “App 又显示出来 / 窗口在屏幕上”是不是看一眼自己造成的。
    func holdsReveal(_ id: CGWindowID) -> Bool {
        if let session = sessions[id], session.viaUnhide, session.unhideAt != nil,
           session.stage != .expanding {
            return true
        }
        guard let until = revealHoldUntil[id] else { return false }
        if clock() < until { return true }
        revealHoldUntil.removeValue(forKey: id)
        return false
    }

    var isShowing: Bool {
        sessions.values.contains { $0.stage == .shown || $0.stage == .waitingForFrame }
    }

    func panelFrame(for id: CGWindowID) -> NSRect? {
        sessions[id]?.panel?.frame
    }

    /// 卡片在屏幕上的位置。
    func cardFrame(for id: CGWindowID) -> NSRect? {
        sessions[id]?.cardScreen
    }

    func hasBackdrop(_ id: CGWindowID) -> Bool {
        sessions[id]?.hasBackdrop == true
    }

    /// 实时画面真的显示在看一眼里：收到了带像素的帧，而且视频层挂在画面上。
    func isLive(_ id: CGWindowID) -> Bool {
        guard let session = sessions[id] else { return false }
        return session.hasLiveFrame && session.content?.showsVideo == true
    }

    func pixelFrames(_ id: CGWindowID) -> UInt64 {
        sessions[id]?.capture?.pixelFrameCount ?? 0
    }

    // MARK: 目标

    private func stripFrame(_ id: CGWindowID) -> NSRect? {
        if let overlay = owner.shaded[id]?.overlay { return overlay.frame }
        return carrySource?.carriedStripFrame(id) ?? elsewhereSource?.elsewhereAnchorFrame(id)
    }

    private func target(for id: CGWindowID) -> GlanceTarget? {
        if let state = owner.shaded[id] {
            guard let overlay = state.overlay else { return nil }
            if state.appearanceMode == .thumbnail {
                return thumbnailTarget(id: id, state: state, overlay: overlay)
            }
            return shadedTarget(state: state, strip: overlay.frame)
        }
        if carrySource?.carriedStripFrame(id) != nil { return carrySource?.glanceTarget(forCarried: id) }
        return elsewhereSource?.glanceTarget(forElsewhere: id)
    }

    /// 卡片和卷帘条之间的缝（点）。
    static let cardGap: CGFloat = 6

    /// 收起的窗口：原貌卷帘条不动，卡片挂在它下面、隔一道缝，按原尺寸显示标题栏以下的
    /// 内容；超出屏幕可见区域的部分裁掉，上沿不动。
    private func shadedTarget(state: ShadeState, strip: NSRect) -> GlanceTarget? {
        let size = state.originalSize
        let barH = min(strip.height, max(0, size.height - 40))
        let contentH = size.height - barH
        let wanted = NSRect(x: strip.minX, y: strip.minY - Self.cardGap - contentH,
                            width: size.width, height: contentH)
        let card = wanted.intersection(owner.visibleFrame(for: strip))
        guard !card.isNull, card.width >= 80, card.height >= 40,
              abs(card.maxY - wanted.maxY) < 0.5 else { return nil }
        let clippedLeft = card.minX - wanted.minX
        let margin = GlanceContentView.shadowMargin
        var panel = NSRect(x: card.minX - margin, y: card.minY - margin,
                           width: card.width + 2 * margin, height: strip.minY - (card.minY - margin))
        if let screen = screenForCocoaFrame(strip)?.frame { panel = panel.intersection(screen) }
        let picture = NSRect(x: -clippedLeft, y: card.height + barH - size.height,
                             width: size.width, height: size.height)
        let snapshot = state.previewImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let canRecord = hasScreenRecordingPermission()
        let source: GlanceTarget.Source
        // 真窗口临时回来时，卷帘条下面那块（标题栏以下）就是它的内容区：缝和卡片的圆角缺口
        // 都落在这里，要垫背景。
        let realContent = NSRect(x: strip.minX, y: strip.minY - contentH,
                                 width: size.width, height: contentH)
        var backdropArea: NSRect?
        if (state.hide == .offscreen || state.hide == .privateOffscreen) && canRecord {
            source = .stream
        } else if canRecord, canUnhideUnderCover(state: state, strip: strip, card: card,
                                                   wanted: wanted, panel: panel,
                                                   realContent: realContent) {
            source = .unhideUnderCover
            backdropArea = realContent
        } else {
            source = .snapshotOnly
        }
        return GlanceTarget(
            strip: strip, panel: panel, card: card.offsetBy(dx: -panel.minX, dy: -panel.minY),
            picture: picture, backdropArea: backdropArea,
            cornerRadius: windowCornerRadius(state.sourceWindowID, snapshot: snapshot,
                                             windowWidth: size.width),
            source: source,
            snapshot: snapshot,
            pid: state.pid, bundleID: state.bundleID,
            accessibilityTitle: descriptiveDisplayTitle(appName: state.appName, windowTitle: state.title),
            staleText: "收起时的画面")
    }

    /// 缩略图：卡片就是整扇窗口（连标题栏），左上角对着缩略图的左上角，从缩略图长回原大小。
    /// 排成一排以后（⌃⌘0）缩略图不在原位：卡片放回原位，像卷帘条那样卷下来。
    /// 上边顶到菜单栏时整张往下挪，下边、左右超出可用区域的部分裁掉。
    private func thumbnailTarget(id: CGWindowID, state: ShadeState, overlay: NSWindow) -> GlanceTarget? {
        let strip = overlay.frame
        let home = owner.restoreReferenceFrame(id: id, overlay: overlay)
        let growing = framesAlmostEqual(home, strip)
        let size = state.originalSize
        let visible = owner.visibleFrame(for: home)
        var wanted = NSRect(x: home.minX, y: home.maxY - size.height, width: size.width, height: size.height)
        if wanted.maxY > visible.maxY { wanted.origin.y = visible.maxY - size.height }
        let card = wanted.intersection(visible)
        guard !card.isNull, card.width >= 80, card.height >= 40 else { return nil }
        let clippedLeft = card.minX - wanted.minX
        let margin = GlanceContentView.shadowMargin
        var panel = card.insetBy(dx: -margin, dy: -margin)
        if let screen = screenForCocoaFrame(home)?.frame { panel = panel.intersection(screen) }
        let picture = NSRect(x: -clippedLeft, y: card.height + (wanted.maxY - card.maxY) - size.height,
                             width: size.width, height: size.height)
        let snapshot = state.previewImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let canRecord = hasScreenRecordingPermission()
        let original = cocoaFrame(fromAXPosition: state.originalPosition, size: state.originalSize)
        let source: GlanceTarget.Source
        var backdropArea: NSRect?
        if (state.hide == .offscreen || state.hide == .privateOffscreen) && canRecord {
            source = .stream
        } else if canRecord, Self.unhideForLiveEnabled, state.hide == .hidden, FastCapture.isAvailable,
                  !activatesOnUnhide.contains(state.bundleID),
                  framesAlmostEqual(card, original, tolerance: 0.5),
                  panel.insetBy(dx: -0.5, dy: -0.5).contains(original) {
            // 真窗口临时回到原处时，整张卡片正好盖住它。
            source = .unhideUnderCover
            backdropArea = original
        } else {
            source = .snapshotOnly
        }
        let thumbnail = ThumbnailLayout.thumbnail(inOverlayFrame: strip)
        return GlanceTarget(
            strip: strip, panel: panel, card: card.offsetBy(dx: -panel.minX, dy: -panel.minY),
            picture: picture, backdropArea: backdropArea,
            cornerRadius: windowCornerRadius(state.sourceWindowID, snapshot: snapshot, windowWidth: size.width),
            source: source,
            snapshot: snapshot,
            pid: state.pid, bundleID: state.bundleID,
            accessibilityTitle: descriptiveDisplayTitle(appName: state.appName, windowTitle: state.title),
            staleText: "收起时的画面",
            growFrom: growing ? thumbnail.offsetBy(dx: -panel.minX, dy: -panel.minY) : nil)
    }

    /// 真窗口临时回到原处时，必须被卷帘条（标题栏）和面板（卡片 + 背景垫片）完全盖住。
    private func canUnhideUnderCover(state: ShadeState, strip: NSRect, card: NSRect,
                                     wanted: NSRect, panel: NSRect, realContent: NSRect) -> Bool {
        guard Self.unhideForLiveEnabled, state.hide == .hidden, FastCapture.isAvailable,
              !activatesOnUnhide.contains(state.bundleID) else { return false }
        let original = cocoaFrame(fromAXPosition: state.originalPosition, size: state.originalSize)
        let stripAtOrigin = abs(strip.minX - original.minX) < 1 && abs(strip.maxY - original.maxY) < 1
            && strip.width >= original.width - 1
        let cardWhole = framesAlmostEqual(card, wanted, tolerance: 0.5)
        return stripAtOrigin && cardWhole && panel.insetBy(dx: -0.5, dy: -0.5).contains(realContent)
    }

    // MARK: 效果

    private func apply(_ effects: [GlanceEffect]) {
        for effect in effects {
            switch effect {
            case .prewarm(let id): prepare(id)
            case .discard(let id): discard(id)
            case .open(let id): open(id)
            case .close(let id): close(id)
            }
        }
        ensureTimer()
    }

    private func prepare(_ id: CGWindowID) {
        let signpost = SystemLog.glanceSignposter.beginInterval("prepare", id: SystemLog.glanceSignposter.makeSignpostID(), "window=\(id)")
        defer { SystemLog.glanceSignposter.endInterval("prepare", signpost) }
        if let existing = sessions[id] {
            if existing.stage == .closing, existing.rehiddenAt != nil {
                // 真窗口已藏回、视频流已停：旧画面不能再当作实时会话复用。
                finish(existing, reason: "reenter-after-rehide")
            } else if existing.stage == .closing,
                      let frame = stripFrame(id), !framesAlmostEqual(frame, existing.stripFrame) {
                // 收回途中，它的起点换了地方（刘海那一排重排过，同一扇窗的格子挪了）：旧画面的位置不对，
                // 不能接着用，否则下一拍就被当成“卷帘条被拖走”撤掉。卷帘条的外框不会这样变，原有行为不受影响。
                finish(existing, reason: "reenter-moved")
            } else {
                if existing.stage == .closing {
                    // 卷上途中指针回来了：接着用同一路画面。
                    existing.content?.cancelRollUp()
                    existing.stage = .shown
                }
                return
            }
        }
        guard let target = target(for: id) else { return }
        let session = GlanceSession(id: id, preparedAt: clock(), stripFrame: target.strip,
                                    liveExpected: target.source != .snapshotOnly,
                                    carried: owner.shaded[id] == nil)
        session.viaUnhide = target.source == .unhideUnderCover
        session.pid = target.pid
        session.bundleID = target.bundleID
        sessions[id] = session
        // 能直接开流的现在就开；被隐藏的要等画面盖好、取消隐藏之后。
        if target.source == .stream { startCapture(session) }
    }

    private func startCapture(_ session: GlanceSession) {
        let id = session.id
        let capture = WindowStreamCapture()
        session.capture = capture
        // 画面可能已经建好（被隐藏的 App 要等盖住之后才开流）：视频层现在就挂上去。
        session.content?.attachVideo(capture.videoLayer)
        let stripScreen = screenForCocoaFrame(session.stripFrame)
        let wantedDisplay = stripScreen.flatMap { displayID(for: $0) }
        session.startupTask = Task { @MainActor [weak self, weak session] in
            guard let self, let session, !session.cancelled else { return }
            guard let content = await ShareableContentCache.shared.content(requiring: id),
                  let scWindow = content.windows.first(where: { $0.windowID == id }) else {
                session.captureFailed = true
                wlog("glance: no capturable window id=\(id)")
                return
            }
            // rehide 会把 session.capture 换掉：这条流已经不归会话管，就别再开。
            guard !session.cancelled, session.capture === capture else { return }
            let display = content.displays.first { $0.displayID == wantedDisplay }
            do {
                try await capture.start(window: scWindow, display: display)
            } catch {
                session.captureFailed = true
                wlog("glance: capture failed id=\(id) \(error.localizedDescription)")
                return
            }
            guard !session.cancelled, self.sessions[id] === session, session.capture === capture else {
                capture.stop()
                return
            }
            capture.isInteractive = true
        }
    }

    private func discard(_ id: CGWindowID) {
        guard let session = sessions[id] else { return }
        switch session.stage {
        case .preparing:
            finish(session, reason: "discard")
        case .shown:
            // 卷上途中被指针拉回来、随后又没停够就离开：照常收回。
            close(id)
        case .waitingForFrame, .closing, .expanding:
            break
        }
    }

    private func open(_ id: CGWindowID) {
        let signpost = SystemLog.glanceSignposter.beginInterval("show", id: SystemLog.glanceSignposter.makeSignpostID(), "window=\(id)")
        defer { SystemLog.glanceSignposter.endInterval("show", signpost) }
        guard let session = sessions[id] else { return }
        if session.stage == .shown || session.stage == .waitingForFrame || session.backdropPending { return }
        guard let target = target(for: id) else {
            // 卷帘条还在，但背后的窗口不再能看一眼：忘掉这条卷帘条的意图，
            // 立刻收掉已经开始准备的会话，别留下没人管的准备。
            wlog("glance: no room id=\(id)")
            _ = intent.forget(id)
            finish(session, reason: "no-room")
            return
        }
        let now = clock()
        session.openRequestedAt = now
        let panel = GlancePanel(frame: target.panel)
        let content = GlanceContentView(
            frame: NSRect(origin: .zero, size: target.panel.size),
            cardFrame: target.card, pictureFrame: target.picture,
            cornerRadius: target.cornerRadius,
            staleText: target.staleText, accessibilityTitle: target.accessibilityTitle)
        session.cardScreen = target.card.offsetBy(dx: target.panel.minX, dy: target.panel.minY)
        session.growFrom = target.growFrom
        if session.viaUnhide {
            // 真窗口还藏着：此刻那块区域的样子就是它背后的背景。截不到就不取消隐藏，只给截图。
            // 性能计划 1D：这一截要等窗口服务器合成（M5 上每次 22–30 ms），原来压在主线程上。
            // 现在在后台截、截完回主线程接着往下做；画面出现的时刻与原来相同（原来也是截完才显示），
            // 截的是同一时刻的画面，`now` 也沿用开头取的那个。等待期间被收回或换了会话就丢掉这次。
            guard let area = target.backdropArea else {
                session.viaUnhide = false
                session.captureFailed = true
                wlog("glance: no backdrop id=\(id); snapshot only")
                finishOpen(session, target: target, panel: panel, content: content, now: now)
                return
            }
            let rect = CGRect(origin: axPosition(fromCocoaFrame: area), size: area.size)
            session.backdropPending = true
            let handoff = GlanceOpenHandoff(session: session, target: target, panel: panel, content: content)
            Self.backdropQueue.async { [weak self] in
                let backdrop = FastCapture.composite(excluding: [], rect: rect).map(SendableCGImage.init)
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let session = handoff.session
                    session.backdropPending = false
                    guard self.sessions[session.id] === session, session.stage == .preparing else { return }
                    if let backdrop {
                        handoff.content.setBackdrop(backdrop.image, frame: area.offsetBy(dx: -handoff.target.panel.minX,
                                                                                         dy: -handoff.target.panel.minY))
                        session.hasBackdrop = true
                    } else {
                        session.viaUnhide = false
                        session.captureFailed = true
                        wlog("glance: no backdrop id=\(session.id); snapshot only")
                    }
                    self.finishOpen(session, target: handoff.target, panel: handoff.panel, content: handoff.content, now: now)
                }
            }
            return
        }
        finishOpen(session, target: target, panel: panel, content: content, now: now)
    }

    /// 截背景用的后台队列（串行：同一时刻最多一张在截）。
    private static let backdropQueue = DispatchQueue(label: "WindowShade.glance-backdrop", qos: .userInitiated)

    /// open 的后半段：装内容、挂面板、按情况显示或等首帧。
    private func finishOpen(_ session: GlanceSession, target: GlanceTarget, panel: GlancePanel,
                            content: GlanceContentView, now: TimeInterval) {
        let id = session.id
        content.setSnapshot(target.snapshot)
        if let capture = session.capture { content.attachVideo(capture.videoLayer) }
        content.onClick = { [weak self] in self?.expand(id) }
        panel.contentView = content
        session.panel = panel
        session.content = content
        refreshLiveState(session, now: now)
        if session.viaUnhide {
            // 卷下（或从缩略图长大）要多久，卡片才整张盖住原处。
            let coverDuration = show(session, now: now)
            // 手指拉着时卡片可能只盖住一部分：等卷满（pullChanged / pullEnded）再取消隐藏。
            session.unhideAt = pulling == id ? nil : now + coverDuration + 0.02
        } else if target.snapshot == nil, session.liveExpected,
                  !session.hasLiveFrame, !session.captureFailed {
            // 有截图就先显示，实时流照常接替；只有没有可用画面时才等首帧。
            session.stage = .waitingForFrame
            session.showDeadline = now + Self.firstFrameWait
        } else {
            show(session, now: now)
        }
    }

    /// 返回卡片要多久才整张盖住原处。
    @discardableResult
    private func show(_ session: GlanceSession, now: TimeInterval) -> TimeInterval {
        guard let panel = session.panel, let content = session.content else { return 0 }
        session.stage = .shown
        session.shownAt = now
        content.setLive(session.hasLiveFrame)
        content.setStaleNoticeVisible(!session.liveExpected || session.captureFailed)
        panel.orderFrontRegardless()
        let coverDuration: TimeInterval
        if pulling == session.id, !pullStartedOpen {
            // 手指拉着：卡片停在手指的位置，不自己卷下。
            content.setRoll(pullFraction)
            coverDuration = 0
        } else if let growFrom = session.growFrom {
            // 缩略图：卡片从缩略图长回原大小。
            coverDuration = content.grow(from: growFrom)
        } else {
            content.rollDown()
            // 卷下用 `calm`；减少动态效果只淡，时长跟 `reducedNotch`。
            coverDuration = Motion.reduced
                ? Motion.Spring.reducedNotch.response
                : Motion.Spring.calm.response
        }
        diagnostics.opens += 1
        diagnostics.lastShowedStaleNotice = !session.liveExpected || session.captureFailed
        let prepared = Int((now - session.preparedAt) * 1000)
        let asked = Int((now - (session.openRequestedAt ?? now)) * 1000)
        wlog("glance: show id=\(session.id) carried=\(session.carried) live=\(session.hasLiveFrame) expected=\(session.liveExpected) sincePointer=\(prepared)ms sinceIntent=\(asked)ms\(session.growFrom == nil ? "" : " grow")")
        return coverDuration
    }

    /// 收回画面：缩略图的缩回缩略图，别的卷上。
    private func putAway(_ session: GlanceSession, content: GlanceContentView, completion: @escaping () -> Void) {
        if let growFrom = session.growFrom {
            content.shrink(to: growFrom, completion: completion)
        } else {
            content.rollUp(completion: completion)
        }
    }

    private func close(_ id: CGWindowID) {
        let signpost = SystemLog.glanceSignposter.beginInterval("hide", id: SystemLog.glanceSignposter.makeSignpostID(), "window=\(id)")
        defer { SystemLog.glanceSignposter.endInterval("hide", signpost) }
        guard let session = sessions[id] else { return }
        switch session.stage {
        case .expanding, .closing:
            return
        case .preparing, .waitingForFrame:
            finish(session, reason: "close-before-show")
        case .shown:
            session.stage = .closing
            guard let content = session.content else {
                finish(session, reason: "close")
                return
            }
            if session.viaUnhide, session.unhideAt != nil, rehide(session) {
                // 先把真窗口藏回去，确认它离开屏幕再卷上画面，免得卷上时露出真窗口。
                return
            }
            putAway(session, content: content) { [weak self, weak session] in
                guard let self, let session, session.stage == .closing else { return }
                self.finish(session, reason: "close")
            }
        }
    }

    private func finish(_ session: GlanceSession, reason: String) {
        let signpost = SystemLog.glanceSignposter.beginInterval("finish", id: SystemLog.glanceSignposter.makeSignpostID(), "\(reason, privacy: .public)")
        defer { SystemLog.glanceSignposter.endInterval("finish", signpost) }
        if sessions[session.id] === session {
            sessions.removeValue(forKey: session.id)
        }
        if session.viaUnhide, session.unhideAt != nil, session.stage != .expanding,
           session.rehiddenAt == nil, owner.shaded[session.id] != nil {
            _ = rehide(session)
        }
        session.tearDown()
        if reason != "discard" && reason != "close-before-show" {
            wlog("glance: end id=\(session.id) reason=\(reason)")
        }
    }

    /// 单击画面：真正打开那扇窗。收起的窗口原地展开，画面留到真窗口回到原处再撤；
    /// 带到每张桌面的窗口：回到它所在的桌面。
    func expand(_ id: CGWindowID) {
        guard let session = sessions[id] else { return }
        session.stage = .expanding
        _ = intent.forget(id)
        if session.carried {
            if carrySource?.carriedStripFrame(id) != nil {
                wlog("glance: open carried window id=\(id)")
                carrySource?.openCarriedWindow(id)
            } else {
                wlog("glance: open window elsewhere id=\(id)")
                elsewhereSource?.openElsewhereWindow(id)
            }
            finish(session, reason: "opened")
            return
        }
        guard owner.shaded[id] != nil else {
            finish(session, reason: "expand-gone")
            return
        }
        wlog("glance: expand id=\(id)")
        let restored = owner.unshadeReturningElement(id, onVerified: { [weak self, weak session] _ in
            guard let self, let session else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                self.finish(session, reason: "expanded")
            }
        })
        if restored == nil {
            finish(session, reason: "expand-failed")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self, weak session] in
            guard let self, let session else { return }
            self.finish(session, reason: "expand-timeout")
        }
    }

    // MARK: 被隐藏的 App：盖住再取消隐藏

    private func driveUnhide(_ session: GlanceSession, now: TimeInterval) {
        guard session.viaUnhide else { return }
        if session.stage == .shown, session.unhiddenAt == nil,
           let at = session.unhideAt, now >= at, session.frontmostBeforeUnhide == nil {
            session.frontmostBeforeUnhide = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
            revealHoldUntil[session.id] = now + 5
            let ok = setAXAppHidden(pid: session.pid, false)
            wlog("glance: unhide under cover id=\(session.id) pid=\(session.pid) ax=\(ok)")
            if !ok { session.captureFailed = true }
        }
        if session.frontmostBeforeUnhide != nil, session.unhiddenAt == nil,
           session.capture == nil, !session.captureFailed,
           windowIsOnScreenNow(session.id) {
            session.unhiddenAt = now
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            if front == session.pid, session.frontmostBeforeUnhide != session.pid {
                // 取消隐藏把它换到了前台：这个 App 以后不再这样做。
                activatesOnUnhide.insert(session.bundleID)
                wlog("glance: unhide activated app bundle=\(session.bundleID); falling back to snapshots for it")
            }
            startCapture(session)
        }
        if session.frontmostBeforeUnhide != nil, session.unhiddenAt == nil,
           let at = session.unhideAt, now - at > 0.8, !session.captureFailed {
            session.captureFailed = true
            wlog("glance: window did not come back under cover id=\(session.id)")
        }
        // rehiddenAt 设成 .infinity 表示「卷上已经发起过」：不带 isFinite 的话，窗口藏回去以后
        // 前半个条件一直成立，每个 tick 都重发一次卷上，动画被反复掐掉重来。
        if session.stage == .closing, let rehiddenAt = session.rehiddenAt, rehiddenAt.isFinite,
           !windowIsOnScreenNow(session.id) || now - rehiddenAt > 0.4 {
            session.rehiddenAt = .infinity
            if let content = session.content {
                putAway(session, content: content) { [weak self, weak session] in
                    guard let self, let session, session.stage == .closing else { return }
                    self.finish(session, reason: "close")
                }
            }
        }
    }

    /// 把临时取消隐藏的 App 藏回去。返回 true 表示要等它离开屏幕再卷上。
    private func rehide(_ session: GlanceSession) -> Bool {
        guard session.frontmostBeforeUnhide != nil, session.rehiddenAt == nil else { return false }
        session.capture?.stop()
        session.capture = nil
        let ok = setAXAppHidden(pid: session.pid, true)
        session.rehiddenAt = clock()
        revealHoldUntil[session.id] = clock() + 1.0
        wlog("glance: hide again id=\(session.id) ax=\(ok)")
        return ok
    }

    // MARK: 定时采样

    private var needsTimer: Bool {
        intent.needsSampling || !intent.blocked.isEmpty || !sessions.isEmpty
    }

    private func ensureTimer() {
        guard needsTimer else {
            timer?.cancel()
            timer = nil
            return
        }
        // 只在准备或显示画面时高频采样；只是等指针离开刚收起的卷帘条，每秒 4 次就够。
        let fast = intent.needsSampling || !sessions.isEmpty
        if let timer {
            if fast != timerIsFast {
                timerIsFast = fast
                timer.schedule(deadline: .now() + .milliseconds(fast ? 16 : 250),
                               repeating: .milliseconds(fast ? 33 : 250), leeway: .milliseconds(fast ? 4 : 50))
            }
            return
        }
        timerIsFast = fast
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + .milliseconds(fast ? 16 : 250),
                        repeating: .milliseconds(fast ? 33 : 250), leeway: .milliseconds(fast ? 4 : 50))
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer = source
        source.resume()
    }

    private func tick() {
        let now = clock()
        let point = pointerLocation()
        for id in intent.blocked {
            guard let frame = stripFrame(id), frame.insetBy(dx: -2, dy: -2).contains(point) else {
                intent.unblock(id)
                continue
            }
        }
        for session in Array(sessions.values) {
            driveUnhide(session, now: now)
            refreshLiveState(session, now: now)
            if session.stage == .waitingForFrame,
               session.hasLiveFrame || session.captureFailed
                || now >= (session.showDeadline ?? now) {
                show(session, now: now)
            }
            if session.stage == .shown, session.liveExpected, !session.hasLiveFrame,
               let shownAt = session.shownAt,
               now - shownAt >= (session.viaUnhide ? 1.0 : Self.staleNoticeDelay) {
                session.content?.setStaleNoticeVisible(true)
                diagnostics.lastShowedStaleNotice = true
            }
            if session.stage != .expanding, session.stage != .closing,
               let frame = stripFrame(session.id), !framesAlmostEqual(frame, session.stripFrame) {
                // 卷帘条被拖走了：画面不跟着飘，直接收回。
                apply(intent.forget(session.id))
                if let stale = sessions[session.id], stale === session {
                    finish(session, reason: "strip-moved")
                }
            }
        }
        // 别处按住的看一眼不按指针收回（指针在刘海上，不在卷帘条上）。
        if intent.needsSampling, held == nil {
            apply(intent.sample(sample(at: point), at: now))
        }
        ensureTimer()
    }

    private func refreshLiveState(_ session: GlanceSession, now: TimeInterval) {
        guard !session.hasLiveFrame, let capture = session.capture,
              capture.pixelFrameCount > 0 else { return }
        session.firstFrameAt = now
        session.content?.setLive(true)
    }

    /// 真窗口的圆角半径（点）：从截图左上角量第一行第一个不透明像素的位置，再按连续曲率换算。
    /// 量不出来就用系统窗口的默认圆角。同一扇窗只量一次。
    func windowCornerRadius(_ id: CGWindowID, snapshot: CGImage?, windowWidth: CGFloat) -> CGFloat {
        if let cached = cornerRadii[id] { return cached }
        guard let snapshot, windowWidth > 0,
              let corner = snapshot.cropping(to: CGRect(x: 0, y: 0, width: min(snapshot.width, 240),
                                                        height: min(snapshot.height, 240))),
              let pixels = estimatedCornerRadiusPixels(from: corner) else {
            return SystemCornerRadius.window
        }
        // 量到的是弧线从哪里开始。窗口用的是连续曲率圆角，弧线起点在半径的约 1.528 倍处，
        // 换算回半径，画面的角才和真窗口重合，不会在外面露出一圈底下的边。
        let extent = pixels / (CGFloat(snapshot.width) / windowWidth)
        let radius = min(40, max(4, extent / 1.528))
        cornerRadii[id] = radius
        return radius
    }

    /// 卷帘条两端的控件区：收起的窗口左边是红绿灯（经典条右边还有缩放与展开）；
    /// 带到每张桌面的卷帘条右边是“不再带着”。
    private func controlsZone(_ id: CGWindowID) -> (left: CGFloat, right: CGFloat) {
        if let state = owner.shaded[id] {
            // 缩略图上没有红绿灯：停在哪都算想看。
            if state.appearanceMode == .thumbnail { return (0, 0) }
            return (78, 0)
        }
        return (0, CarryStripView.closeZoneWidth)
    }

    /// 指针下是哪条卷帘条（收起的与带到每张桌面的都算）。
    private func stripUnder(_ point: NSPoint, preferring active: CGWindowID?) -> CGWindowID? {
        func contains(_ id: CGWindowID) -> Bool {
            stripFrame(id)?.insetBy(dx: -1, dy: -1).contains(point) == true
        }
        if let active, contains(active) { return active }
        for id in relays.keys where contains(id) {
            if let overlay = owner.shaded[id]?.overlay, !overlay.isVisible { continue }
            return id
        }
        return nil
    }

    private func sample(at point: NSPoint) -> GlancePointerSample {
        let active = intent.activeID
        let glanceFrame = active.flatMap { sessions[$0] }.flatMap { session in
            session.panel?.isVisible == true ? session.cardScreen : nil
        }
        if !hitTestsByGeometry {
            // 指针下最上层的窗口不是我们的：卷帘条或画面被别的窗口挡住了。
            let top = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
            if NSApp.window(withWindowNumber: top) == nil {
                return GlancePointerSample(strip: nil)
            }
        }
        let overGlance = glanceFrame?.contains(point) == true
        let strip = stripUnder(point, preferring: active)
        var overControls = false
        if let strip, let frame = stripFrame(strip) {
            let zone = controlsZone(strip)
            overControls = point.x - frame.minX < zone.left || frame.maxX - point.x < zone.right
        }
        return GlancePointerSample(strip: strip, overGlance: overGlance, overControls: overControls)
    }
}

/// 截好的背景图从后台队列交回主线程。CGImage 建好后不可变，跨线程只传引用。
private struct SendableCGImage: @unchecked Sendable {
    let image: CGImage
}

/// open 前半段在主线程建好的会话、目标、面板和内容视图：经后台截图队列带过去，
/// 只在回到主队列后取用，后台那一侧不碰它们。
private struct GlanceOpenHandoff: @unchecked Sendable {
    let session: GlanceSession
    let target: GlanceTarget
    let panel: GlancePanel
    let content: GlanceContentView
}
