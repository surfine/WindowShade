// 把一组窗口的 frame 用真弹簧走到目标（2026-11-17）。
//
// AppKit 的 `animator().setFrame` 只接受时长，拿不到回弹和初速度；岛的尺寸走的是
// `CASpringAnimation`，而窗口 frame 不在图层上，没法直接挂弹簧。这里按 `FlickSpring`
// 的解析解每帧算一次 frame：位置与尺寸各自从当前值出发，结果和 `Motion.Spring` 同一套参数。
//
// 只用在 WindowShade 自己的浮层窗口（缩略图、专注被拉出的覆盖层、排窗代理）上；
// 用户自己的窗口仍然走 `WindowProxy` / `FlickSpring` 那条既有路径。
// 减少动态效果时调用点直接 setFrame，不经过这里。

import Cocoa
import QuartzCore

@MainActor
final class WindowFrameSpring: NSObject {
    /// 同一时间只留一个驱动；新的一次会先停掉旧的（排窗是取代关系，不是叠加）。
    private static var active: WindowFrameSpring?

    private var link: CADisplayLink?
    private var startedAt: CFTimeInterval = 0
    private var moves: [(window: NSWindow, from: NSRect, to: NSRect)] = []
    private var spring = FlickSpring.size
    private var completion: (() -> Void)?

    /// 把每扇窗从当前 frame 弹到 `to`。全部落定后回调一次。
    static func animate(_ moves: [(window: NSWindow, to: NSRect)],
                        spring: FlickSpring = .size,
                        completion: @escaping () -> Void = {}) {
        active?.cancel()
        let driver = WindowFrameSpring()
        active = driver
        driver.run(moves, spring: spring, completion: completion)
    }

    static func cancelActive() {
        active?.cancel()
        active = nil
    }

    private func run(_ moves: [(window: NSWindow, to: NSRect)], spring: FlickSpring,
                     completion: @escaping () -> Void) {
        self.moves = moves.compactMap { pair in
            guard pair.window.frame != pair.to else { return nil }
            return (pair.window, pair.window.frame, pair.to)
        }
        self.spring = spring
        self.completion = completion
        guard !self.moves.isEmpty else { finish(); return }
        // 同一块屏上排的窗，取第一扇窗所在的屏；拿不到就退回主屏。
        let screen = self.moves.first?.window.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else {
            // 拿不到屏（不该发生）：直接落位，不假装动画。
            for move in self.moves { move.window.setFrame(move.to, display: true) }
            finish()
            return
        }
        let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
        // ProMotion 屏想要满帧；普通屏按自己的刷新率。
        let hz = Float(max(1, screen.maximumFramesPerSecond))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: hz, maximum: hz, preferred: hz)
        link.add(to: .main, forMode: .common)
        self.link = link
        startedAt = CACurrentMediaTime()
    }

    /// 停掉这一轮，窗口留在当前帧的位置（不回弹到起点，也不再补落位）。
    private func cancel() {
        link?.invalidate()
        link = nil
        moves = []
        completion = nil
    }

    private func finish() {
        link?.invalidate()
        link = nil
        moves = []
        let done = completion
        completion = nil
        if Self.active === self { Self.active = nil }
        done?()
    }

    @objc private func tick(_ sender: CADisplayLink) {
        // 用显示链接自己的时基：和帧对齐，主线程晚到也不会把弹簧算成变慢。
        let t = max(0, sender.timestamp - startedAt)
        var settled = true
        for move in moves {
            let from = move.from, to = move.to
            let dx = spring.state(displacement: Double(from.minX - to.minX), velocity: 0, at: t).x
            let dy = spring.state(displacement: Double(from.minY - to.minY), velocity: 0, at: t).x
            let dw = spring.state(displacement: Double(from.width - to.width), velocity: 0, at: t).x
            let dh = spring.state(displacement: Double(from.height - to.height), velocity: 0, at: t).x
            if abs(dx) > 0.5 || abs(dy) > 0.5 || abs(dw) > 0.5 || abs(dh) > 0.5 { settled = false }
            let frame = NSRect(x: to.minX + dx, y: to.minY + dy,
                               width: max(0, to.width + dw), height: max(0, to.height + dh))
            move.window.setFrame(frame, display: true)
        }
        // 解析解在 4 个 response 之后已经稳到 0.1 点以内；上限防一口气挂太久。
        if settled || t > spring.response * 4 {
            for move in moves { move.window.setFrame(move.to, display: true) }
            finish()
        }
    }
}
