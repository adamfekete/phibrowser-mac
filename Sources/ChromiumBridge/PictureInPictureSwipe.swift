// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit

/// A two-finger swipe over a picture-in-picture window moves the window. It
/// follows the fingers at the user's cursor speed, coasts on when they flick it, and springs back
/// when it goes too far past the edge of the screen. AppKit delivers scrolling
/// to the window under the pointer without activating it, so the user keeps
/// working in another window or app meanwhile.
///
/// The page inside a document picture-in-picture window keeps its scrolling.
@MainActor
final class PictureInPictureSwipe: NSObject {
    private static let shared = PictureInPictureSwipe(
        isPictureInPicture: { ChromiumLauncher.sharedInstance().bridge?.isPictureInPictureWindow?($0) == true },
        cursorSpeed: SwipeGain.systemCursorSpeed)

    private let isPictureInPicture: (NSWindow) -> Bool
    private let cursorSpeed: () -> CGFloat
    /// The window of the current gesture, until its momentum events end. The
    /// pointer may leave the window in between.
    private weak var window: NSWindow?
    private var gain = SwipeGain(cursorSpeed: SwipeGain.defaultCursorSpeed)
    private var fingerVelocity = SwipeVelocity()
    private var windowVelocity = SwipeVelocity()

    private weak var coastingWindow: NSWindow?
    private var coast: PictureInPictureCoast?
    private var displayLink: CADisplayLink?
    private var lastFrameTime: CFTimeInterval = 0
    private var lastFrame = NSRect.zero

    init(isPictureInPicture: @escaping (NSWindow) -> Bool, cursorSpeed: @escaping () -> CGFloat) {
        self.isPictureInPicture = isPictureInPicture
        self.cursorSpeed = cursorSpeed
    }

    /// Whether the event belonged to a picture-in-picture window and must go no further.
    @objc static func routeScroll(_ event: NSEvent) -> Bool {
        shared.handle(event, screens: NSScreen.screens.map(\.visibleFrame))
    }

    func handle(_ event: NSEvent, screens: [NSRect]) -> Bool {
        // Only a trackpad gesture has phases; a mouse wheel does not.
        guard event.phase != [] || event.momentumPhase != [] else { return false }
        if event.phase == .began || event.phase == .mayBegin {
            window = event.window.flatMap { canMove($0, at: event.locationInWindow) ? $0 : nil }
            gain = SwipeGain(cursorSpeed: cursorSpeed())
            fingerVelocity = SwipeVelocity()
            windowVelocity = SwipeVelocity()
            // Fingers resting on a coasting window catch it.
            if window != nil { stopCoasting() }
        }
        guard let window else { return false }

        // The system's momentum also follows a small nudge and knows no edges,
        // so its events are dropped and the window coasts on its own.
        guard event.momentumPhase == [] else {
            if event.momentumPhase == .ended || event.momentumPhase == .cancelled { self.window = nil }
            return true
        }

        let direction: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        let fingers = CGVector(dx: event.scrollingDeltaX * direction, dy: -event.scrollingDeltaY * direction)
        fingerVelocity.add(fingers, at: event.timestamp)
        let factor = gain.factor(at: fingerVelocity.current(event.timestamp))
        let delta = CGVector(dx: fingers.dx * factor, dy: fingers.dy * factor)
        windowVelocity.add(delta, at: event.timestamp)
        window.setFrameOrigin(PictureInPictureBounds.dragged(window.frame, by: delta, screens: screens))

        if event.phase == .ended || event.phase == .cancelled {
            startCoasting(window, velocity: windowVelocity.atRelease(event.timestamp), screens: screens)
        }
        return true
    }

    private func canMove(_ window: NSWindow, at point: NSPoint) -> Bool {
        guard isPictureInPicture(window) else { return false }
        guard let pageViewClass = NSClassFromString("RenderWidgetHostViewCocoa"),
              let hit = window.contentView?.superview?.hitTest(point) else { return true }
        return !sequence(first: hit, next: \.superview).contains { $0.isKind(of: pageViewClass) }
    }

    // MARK: - Coasting

    private func startCoasting(_ window: NSWindow, velocity: CGVector, screens: [NSRect]) {
        stopCoasting()
        let coast = PictureInPictureCoast(frame: window.frame, velocity: velocity, screens: screens)
        guard !coast.isSettled else { return }
        self.coast = coast
        coastingWindow = window
        lastFrameTime = CACurrentMediaTime()
        lastFrame = window.frame
        let link = window.displayLink(target: self, selector: #selector(displayLinkFired(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopCoasting() {
        displayLink?.invalidate()
        displayLink = nil
        coast = nil
        coastingWindow = nil
    }

    @objc private func displayLinkFired(_ link: CADisplayLink) {
        guard var coast, let window = coastingWindow, window.isVisible,
              window.frame == lastFrame else {
            // Closed, or the user or Chromium moved or resized it meanwhile.
            stopCoasting()
            return
        }
        coast.advance(by: link.timestamp - lastFrameTime)
        lastFrameTime = link.timestamp
        window.setFrameOrigin(coast.origin)
        // AppKit may align the origin to whole pixels.
        lastFrame = window.frame
        self.coast = coast
        if coast.isSettled { stopCoasting() }
    }
}

/// Brings the window up to the speed of the user's cursor. Scroll distances
/// already follow the system's scroll speed setting, but not its cursor speed.
struct SwipeGain {
    /// Where macOS starts; scroll distances are used as they are.
    static let defaultCursorSpeed: CGFloat = 0.6875
    /// The finger speed, in points per second, from which the whole gain
    /// applies. As with the cursor, slower movement stays precise.
    private static let fullGainSpeed: CGFloat = 1000
    /// Matching the cursor outright feels a little fast for a whole window.
    private static let scale: CGFloat = 0.9

    private let fullGain: CGFloat

    init(cursorSpeed: CGFloat) {
        fullGain = cursorSpeed / Self.defaultCursorSpeed
    }

    func factor(at velocity: CGVector) -> CGFloat {
        Self.scale * (1 + (fullGain - 1) * min(hypot(velocity.dx, velocity.dy) / Self.fullGainSpeed, 1))
    }

    /// System Settings > Trackpad > Tracking speed.
    static func systemCursorSpeed() -> CGFloat {
        let speed = UserDefaults.standard.double(forKey: "com.apple.trackpad.scaling")
        return speed > 0 ? speed : defaultCursorSpeed
    }
}

/// The speed of recent movement, in points per second.
struct SwipeVelocity {
    /// Older movement says nothing about the release; fingers that stopped
    /// before lifting leave none in here.
    private static let window: TimeInterval = 0.08
    /// Slower than this is placing the window, not flicking it.
    private static let slowestFlick: CGFloat = 250

    private var movements: [(delta: CGVector, time: TimeInterval)] = []

    mutating func add(_ delta: CGVector, at time: TimeInterval) {
        movements.append((delta, time))
        movements.removeAll { time - $0.time > Self.window }
    }

    func current(_ time: TimeInterval) -> CGVector {
        let recent = movements.filter { time - $0.time <= Self.window }
        let dx = recent.reduce(0) { $0 + $1.delta.dx } / Self.window
        let dy = recent.reduce(0) { $0 + $1.delta.dy } / Self.window
        return CGVector(dx: dx, dy: dy)
    }

    func atRelease(_ time: TimeInterval) -> CGVector {
        let velocity = current(time)
        return hypot(velocity.dx, velocity.dy) < Self.slowestFlick ? .zero : velocity
    }
}

/// Where a picture-in-picture window may rest, and how it resists going further.
enum PictureInPictureBounds {
    /// The gap Phi's picture-in-picture windows keep from the edges they rest at.
    private static let margin: CGFloat = 10
    /// The furthest the fingers can pull the window past its resting place.
    private static let furthestPull: CGFloat = 80
    /// This close to a second screen the window crosses over freely.
    private static let crossingDistance: CGFloat = 50

    struct Range: Equatable {
        let x: ClosedRange<CGFloat>
        let y: ClosedRange<CGFloat>
    }

    /// The origins that keep a window of `size` inside `screen`, `margin` from its edges.
    static func range(for size: NSSize, in screen: NSRect) -> Range {
        func origins(from start: CGFloat, length: CGFloat, windowLength: CGFloat) -> ClosedRange<CGFloat> {
            let free = max(0, length - windowLength)
            let inset = min(margin, free / 2)
            return (start + inset)...(start + free - inset)
        }
        return Range(x: origins(from: screen.minX, length: screen.width, windowLength: size.width),
                     y: origins(from: screen.minY, length: screen.height, windowLength: size.height))
    }

    /// The screen `frame` overlaps most, or nil when it is on none.
    static func screen(under frame: NSRect, among screens: [NSRect]) -> NSRect? {
        func overlap(_ screen: NSRect) -> CGFloat {
            let shared = screen.intersection(frame)
            return shared.width * shared.height
        }
        return screens.filter { overlap($0) > 0 }.max { overlap($0) < overlap($1) }
    }

    /// The screen `frame` is on, or the closest one. Nil only without screens.
    static func screen(nearest frame: NSRect, among screens: [NSRect]) -> NSRect? {
        func distance(_ screen: NSRect) -> CGFloat {
            hypot(max(screen.minX - frame.midX, 0, frame.midX - screen.maxX),
                  max(screen.minY - frame.midY, 0, frame.midY - screen.maxY))
        }
        return screen(under: frame, among: screens) ?? screens.min { distance($0) < distance($1) }
    }

    static func dragged(_ frame: NSRect, by delta: CGVector, screens: [NSRect]) -> NSPoint {
        let moved = frame.offsetBy(dx: delta.dx, dy: delta.dy)
        let nearby = moved.insetBy(dx: -crossingDistance, dy: -crossingDistance)
        guard screens.filter({ $0.intersects(nearby) }).count < 2,
              let screen = screen(nearest: frame, among: screens) else { return moved.origin }
        let range = range(for: frame.size, in: screen)
        return NSPoint(x: pulled(frame.minX, by: delta.dx, range: range.x),
                       y: pulled(frame.minY, by: delta.dy, range: range.y))
    }

    /// Moves freely inside `range` and back towards it; further out, ever less.
    static func pulled(_ position: CGFloat, by delta: CGFloat, range: ClosedRange<CGFloat>) -> CGFloat {
        if delta < 0 { return -pulled(-position, by: -delta, range: -range.upperBound ... -range.lowerBound) }
        let free = max(0, min(delta, range.upperBound - position))
        let past = max(0, position - range.upperBound)
        let resistance = max(0, 1 - past / furthestPull) / 2
        let outward = min((delta - free) * resistance, max(0, furthestPull - past))
        return position + free + outward
    }
}

/// The motion of a released picture-in-picture window: friction slows it, and
/// a spring brings it back from beyond its resting range.
struct PictureInPictureCoast {
    /// A flick travels its speed divided by this.
    private static let friction: CGFloat = 4
    /// Radians per second of the critically damped spring.
    private static let spring: CGFloat = 14
    /// A faster flick hits the edge at this speed, which overshoots about 80 points.
    private static let fastestEdgeHit: CGFloat = 3000
    private static let step: CFTimeInterval = 1.0 / 480

    var origin: NSPoint { NSPoint(x: x.position, y: y.position) }
    private(set) var isSettled = false
    private var x: Axis
    private var y: Axis

    init(frame: NSRect, velocity: CGVector, screens: [NSRect]) {
        let landing = frame.offsetBy(dx: velocity.dx / Self.friction, dy: velocity.dy / Self.friction)
        let screen = PictureInPictureBounds.screen(under: landing, among: screens)
            ?? PictureInPictureBounds.screen(nearest: frame, among: screens)
        let range = screen.map { PictureInPictureBounds.range(for: frame.size, in: $0) }
            ?? .init(x: frame.minX...frame.minX, y: frame.minY...frame.minY)
        x = Axis(position: frame.minX, velocity: velocity.dx, range: range.x)
        y = Axis(position: frame.minY, velocity: velocity.dy, range: range.y)
        settleIfAtRest()
    }

    mutating func advance(by time: CFTimeInterval) {
        // After a stall the window continues from where it was.
        for _ in 0..<Int((min(max(time, 0), 0.05) / Self.step).rounded()) where !isSettled {
            x.advance()
            y.advance()
            settleIfAtRest()
        }
    }

    private mutating func settleIfAtRest() {
        guard hypot(x.velocity, y.velocity) < 10, abs(x.past) < 0.5, abs(y.past) < 0.5 else { return }
        x.position -= x.past
        y.position -= y.past
        isSettled = true
    }

    private struct Axis {
        var position: CGFloat
        private(set) var velocity: CGFloat
        private let range: ClosedRange<CGFloat>
        /// A flick from outside the range, such as from another screen, that
        /// gets inside by itself is not pulled in by the spring.
        private var isEntering: Bool

        /// How far the position is beyond the range; negative below it.
        var past: CGFloat { position - min(max(position, range.lowerBound), range.upperBound) }

        init(position: CGFloat, velocity: CGFloat, range: ClosedRange<CGFloat>) {
            self.position = position
            self.velocity = velocity
            self.range = range
            isEntering = false
            isEntering = past * velocity < 0 && abs(velocity) / friction > abs(past)
        }

        mutating func advance() {
            let past = past
            if past == 0 { isEntering = false }
            if past != 0, !isEntering { velocity = min(max(velocity, -fastestEdgeHit), fastestEdgeHit) }
            let acceleration = past == 0 || isEntering
                ? -friction * velocity
                : -spring * spring * past - 2 * spring * velocity
            let previous = velocity
            velocity += acceleration * step
            position += (previous + velocity) / 2 * step
        }
    }
}
