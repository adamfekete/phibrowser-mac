// Copyright 2026 Phinomenon Inc.
//
// Use of this source code is governed by an Apache license that can be
// found in the LICENSE file.

import AppKit
import XCTest
@testable import Phi

@MainActor
final class PictureInPictureSwipeTests: XCTestCase {
    private let screen = NSRect(x: 0, y: 70, width: 1700, height: 1000)
    private let margin: CGFloat = 10

    // MARK: - Fingers on the trackpad

    func testWindowFollowsTheFingers() {
        let window = makeWindow()
        let swipe = makeSwipe { $0 === window }

        XCTAssertTrue(swipe.handle(scroll(over: window, phase: .began), screens: [screen]))
        // The pointer is no longer over the window: the swipe still owns it.
        // Fingers moving down scroll by a positive amount; AppKit's y points up.
        XCTAssertTrue(swipe.handle(scroll(over: nil, dx: -30, dy: 20, phase: .changed), screens: [screen]))
        XCTAssertEqual(window.frame.origin, NSPoint(x: 473, y: 482))
    }

    func testSmallNudgeStaysWhereItWasPutDespiteSystemMomentum() async throws {
        let window = makeWindow()
        let swipe = makeSwipe { $0 === window }
        _ = swipe.handle(scroll(over: window, phase: .began), screens: [screen])
        for index in 1...5 {
            _ = swipe.handle(scroll(over: nil, dx: 1, phase: .changed, time: Double(index) * 0.016), screens: [screen])
        }
        _ = swipe.handle(scroll(over: nil, phase: .ended, time: 0.09), screens: [screen])
        XCTAssertTrue(swipe.handle(scroll(over: nil, dx: 30, momentum: .changed), screens: [screen]))
        XCTAssertTrue(swipe.handle(scroll(over: nil, momentum: .ended), screens: [screen]))
        XCTAssertFalse(swipe.handle(scroll(over: nil, dx: 30, momentum: .changed), screens: [screen]))
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(window.frame.minX, 504.5, accuracy: 1.5)
        XCTAssertEqual(window.frame.minY, 500)
    }

    func testOtherScrollingIsLeftAlone() {
        let window = makeWindow()
        let ordinary = makeSwipe { _ in false }
        XCTAssertFalse(ordinary.handle(scroll(over: window, phase: .began), screens: [screen]))
        XCTAssertFalse(ordinary.handle(scroll(over: window, dx: 30, phase: .changed), screens: [screen]))

        let mouseWheel = makeSwipe { _ in true }
        XCTAssertFalse(mouseWheel.handle(scroll(over: window, dy: 30), screens: [screen]))
        XCTAssertEqual(window.frame.origin, NSPoint(x: 500, y: 500))
    }

    func testFingersThatStopBeforeLiftingLeaveNoVelocity() {
        var velocity = SwipeVelocity()
        for index in 0..<5 { velocity.add(CGVector(dx: 40, dy: 0), at: Double(index) * 0.01) }
        XCTAssertEqual(velocity.atRelease(0.05).dx, 2500, accuracy: 0.01)
        XCTAssertEqual(velocity.atRelease(0.3), .zero)
    }

    func testFastMovementFollowsTheCursorSpeedAndSlowMovementStaysPrecise() {
        let fastest = SwipeGain(cursorSpeed: 3)
        XCTAssertEqual(fastest.factor(at: .zero), 0.9)
        XCTAssertLessThan(fastest.factor(at: CGVector(dx: 50, dy: 0)), 1.2)
        XCTAssertEqual(fastest.factor(at: CGVector(dx: 0, dy: -3000)), 0.9 * 3 / 0.6875, accuracy: 0.001)
        XCTAssertEqual(SwipeGain(cursorSpeed: 0.6875).factor(at: CGVector(dx: 3000, dy: 0)), 0.9)
        XCTAssertLessThan(SwipeGain(cursorSpeed: 0.2).factor(at: CGVector(dx: 3000, dy: 0)), 0.9)
    }

    func testCursorSpeedMovesTheWindowFurther() {
        func distance(cursorSpeed: CGFloat) -> CGFloat {
            let window = makeWindow()
            let swipe = makeSwipe(cursorSpeed: cursorSpeed) { $0 === window }
            _ = swipe.handle(scroll(over: window, phase: .began), screens: [screen])
            for index in 1...8 {
                _ = swipe.handle(scroll(over: nil, dx: 15, phase: .changed, time: Double(index) * 0.01), screens: [screen])
            }
            return window.frame.minX - 500
        }
        XCTAssertEqual(distance(cursorSpeed: 0.6875), 108, accuracy: 8)
        XCTAssertGreaterThan(distance(cursorSpeed: 3), 300)
    }

    // MARK: - Edges

    func testWindowRestsAtTheSameMarginOnEveryEdge() {
        let range = PictureInPictureBounds.range(for: NSSize(width: 770, height: 433),
                                                 in: NSRect(x: 0, y: 0, width: 1728, height: 1084))
        XCTAssertEqual(range, .init(x: 10...948, y: 10...641))
    }

    func testPullingPastAnEdgeResistsAndPullingBackDoesNot() {
        func pulled(_ position: CGFloat, _ delta: CGFloat) -> CGFloat {
            PictureInPictureBounds.pulled(position, by: delta, range: 20...1000)
        }
        XCTAssertEqual(pulled(990, 10), 1000)
        XCTAssertEqual(pulled(1000, 20), 1010)
        XCTAssertLessThan(pulled(1040, 20), 1050)
        XCTAssertLessThanOrEqual(pulled(1040, 9_000), 1080)
        XCTAssertEqual(pulled(1040, -20), 1020)
        XCTAssertEqual(pulled(20, -20), 10)
    }

    func testWindowCrossesFreelyToASecondScreen() {
        let right = NSRect(x: 1700, y: 0, width: 1900, height: 1080)
        let frame = NSRect(x: 1290, y: 500, width: 400, height: 225)
        let delta = CGVector(dx: 100, dy: 0)
        XCTAssertEqual(PictureInPictureBounds.dragged(frame, by: delta, screens: [screen, right]).x, 1390)
        XCTAssertLessThan(PictureInPictureBounds.dragged(frame, by: delta, screens: [screen]).x, 1390)
    }

    // MARK: - After release

    func testFlickTravelsWithItsSpeedAndSlowsDown() {
        let slow = positions(from: NSPoint(x: 100, y: 500), velocity: CGVector(dx: 600, dy: 0)).map(\.x)
        let fast = positions(from: NSPoint(x: 100, y: 500), velocity: CGVector(dx: 2400, dy: 0)).map(\.x)
        XCTAssertEqual(slow.last!, 100 + 600 / 4, accuracy: 5)
        XCTAssertEqual(fast.last!, 100 + 2400 / 4, accuracy: 5)
        XCTAssertGreaterThan(fast[10] - fast[9], fast[60] - fast[59])
        XCTAssertEqual(fast, fast.sorted())
    }

    func testFlickIntoAnEdgeOvershootsAndSpringsBackToTheMargin() {
        let resting = screen.maxX - 400 - margin
        let x = positions(from: NSPoint(x: 1000, y: 500), velocity: CGVector(dx: 4000, dy: 0)).map(\.x)
        XCTAssertGreaterThan(x.max()!, resting + 20)
        XCTAssertLessThan(x.max()!, resting + 90)
        XCTAssertEqual(x.last!, resting)
    }

    func testReleasingAPulledWindowSpringsItBack() {
        let end = positions(from: NSPoint(x: -30, y: 1000), velocity: .zero).last
        XCTAssertEqual(end, NSPoint(x: margin, y: screen.maxY - 225 - margin))
    }

    func testWindowThrownPastEveryScreenComesBack() {
        for (dx, dy) in [(9_000, 0), (-9_000, 0), (0, 9_000), (0, -9_000), (9_000, 9_000)] as [(CGFloat, CGFloat)] {
            let frame = NSRect(x: 500, y: 500, width: 400, height: 225)
            let dragged = PictureInPictureBounds.dragged(frame, by: CGVector(dx: dx, dy: dy), screens: [screen])
            XCTAssertTrue(screen.intersects(NSRect(origin: dragged, size: frame.size)), "one huge step: \(dx), \(dy)")

            // Already off the screen, and still flying away from it.
            let lost = NSPoint(x: 500 + dx, y: 500 + dy)
            let end = positions(from: lost, velocity: CGVector(dx: dx, dy: dy)).last!
            XCTAssertTrue(screen.contains(NSRect(origin: end, size: frame.size)), "flick: \(dx), \(dy)")
        }
    }

    func testRealFlickOffTheScreenComesBackInTheWindow() async throws {
        let window = makeWindow()
        window.orderFront(nil)
        defer { window.close() }
        let visible = try XCTUnwrap(NSScreen.screens.first).visibleFrame
        let swipe = makeSwipe(cursorSpeed: 3) { $0 === window }
        _ = swipe.handle(scroll(over: window, phase: .began), screens: [visible])
        for index in 1...6 {
            _ = swipe.handle(scroll(over: nil, dx: 400, dy: 100, phase: .changed, time: Double(index) * 0.01),
                             screens: [visible])
        }
        _ = swipe.handle(scroll(over: nil, phase: .ended, time: 0.065), screens: [visible])
        try await Task.sleep(for: .seconds(2))

        XCTAssertEqual(window.frame.maxX, visible.maxX - margin, accuracy: 1)
        XCTAssertEqual(window.frame.minY, visible.minY + margin, accuracy: 1)
    }

    func testFlickCanLandOnASecondScreen() {
        let right = NSRect(x: 1700, y: 0, width: 1900, height: 1080)
        let end = positions(from: NSPoint(x: 1200, y: 500), velocity: CGVector(dx: 4000, dy: 0),
                            screens: [screen, right]).last
        XCTAssertGreaterThan(end!.x, 2000)
    }

    /// One origin per frame at 60 fps, until the window rests.
    private func positions(from origin: NSPoint, velocity: CGVector, screens: [NSRect]? = nil) -> [NSPoint] {
        var coast = PictureInPictureCoast(frame: NSRect(origin: origin, size: NSSize(width: 400, height: 225)),
                                          velocity: velocity, screens: screens ?? [screen])
        var result = [coast.origin]
        while !coast.isSettled, result.count < 300 {
            coast.advance(by: 1.0 / 60)
            result.append(coast.origin)
        }
        XCTAssertTrue(coast.isSettled)
        return result
    }

    private func makeSwipe(cursorSpeed: CGFloat = SwipeGain.defaultCursorSpeed,
                           isPictureInPicture: @escaping (NSWindow) -> Bool) -> PictureInPictureSwipe {
        PictureInPictureSwipe(isPictureInPicture: isPictureInPicture, cursorSpeed: { cursorSpeed })
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 500, y: 500, width: 400, height: 225),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    /// `over: nil` stands for an event that reached another window.
    private func scroll(
        over window: NSWindow?, dx: CGFloat = 0, dy: CGFloat = 0,
        phase: NSEvent.Phase = [], momentum: NSEvent.Phase = [], time: TimeInterval = 0
    ) -> NSEvent {
        ScrollEvent(window: window, dx: dx, dy: dy, phase: phase, momentumPhase: momentum, time: time)
    }
}

private final class ScrollEvent: NSEvent {
    private weak var target: NSWindow?
    private let deltaPoint: CGPoint
    private let gesturePhase: NSEvent.Phase
    private let momentum: NSEvent.Phase
    private let time: TimeInterval

    init(window: NSWindow?, dx: CGFloat, dy: CGFloat, phase: NSEvent.Phase, momentumPhase: NSEvent.Phase, time: TimeInterval) {
        self.time = time
        target = window
        deltaPoint = CGPoint(x: dx, y: dy)
        gesturePhase = phase
        momentum = momentumPhase
        super.init()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var type: NSEvent.EventType { .scrollWheel }
    override var window: NSWindow? { target }
    override var locationInWindow: NSPoint { NSPoint(x: 10, y: 10) }
    override var scrollingDeltaX: CGFloat { deltaPoint.x }
    override var scrollingDeltaY: CGFloat { deltaPoint.y }
    override var timestamp: TimeInterval { time }
    override var phase: NSEvent.Phase { gesturePhase }
    override var momentumPhase: NSEvent.Phase { momentum }
    override var isDirectionInvertedFromDevice: Bool { true }
}
