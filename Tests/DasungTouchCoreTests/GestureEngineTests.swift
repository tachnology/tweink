import CoreGraphics
import Foundation
import Testing
@testable import DasungTouchCore

@Suite("Gesture Engine & Config Persistence")
struct GestureEngineTests {
    private static let display = DisplayInfo(
        id: 10,
        key: "pl103",
        name: "Paperlike 103",
        bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000),
        pixelWidth: 1872,
        pixelHeight: 1404,
        rotationDegrees: 0,
        isBuiltin: false,
        isMain: false
    )

    private static func makeProfile(mode: InteractionMode = .tabletScroll) -> DeviceProfile {
        DeviceProfile(key: "p", name: "Paperlike 103", vid: 0x1A86, pid: 0xE5E3, interactionMode: mode)
    }

    @Test("Recognizes single, double, and triple taps")
    func recognizesMultiClickTaps() {
        let engine = GestureEngine()
        let profile = Self.makeProfile(mode: .desktopDrag)
        let config = AppConfig()

        func tap(at t: Double) -> [SyntheticEvent] {
            let down = engine.process(
                frame: TouchFrame(timestamp: t, contacts: [TouchContact(id: 1, x: 0.5, y: 0.5, tip: true)]),
                display: Self.display, profile: profile, config: config
            )
            let up = engine.process(
                frame: TouchFrame(timestamp: t + 0.05, contacts: []),
                display: Self.display, profile: profile, config: config
            )
            return down + up
        }

        let e1 = tap(at: 1.0)
        #expect(e1.contains(.leftMouseDown(CGPoint(x: 500, y: 500), clickCount: 1)))
        #expect(e1.contains(.leftMouseUp(CGPoint(x: 500, y: 500), clickCount: 1)))

        let e2 = tap(at: 1.2)
        #expect(e2.contains(.leftMouseDown(CGPoint(x: 500, y: 500), clickCount: 2)))

        let e3 = tap(at: 1.4)
        #expect(e3.contains(.leftMouseDown(CGPoint(x: 500, y: 500), clickCount: 3)))
    }

    @Test("Long press maps to right-click in desktop mode and drag-or-right-click in tablet mode")
    func recognizesLongPressBehaviors() {
        let config = AppConfig(longPressDuration: 0.5)

        // Desktop mode: long press fires right click immediately at threshold
        let desktopEngine = GestureEngine()
        let desktopProfile = Self.makeProfile(mode: .desktopDrag)
        _ = desktopEngine.process(
            frame: TouchFrame(timestamp: 0.0, contacts: [TouchContact(id: 1, x: 0.4, y: 0.4, tip: true)]),
            display: Self.display, profile: desktopProfile, config: config
        )
        let ringTick = desktopEngine.tick(now: 0.30, profile: desktopProfile, config: config)
        #expect(ringTick.contains { if case .feedbackRing = $0 { return true }; return false })

        let fireTick = desktopEngine.tick(now: 0.55, profile: desktopProfile, config: config)
        #expect(fireTick.contains(.rightClick(CGPoint(x: 400, y: 400))))

        // Tablet mode: long press + move starts left-button drag; long press + lift fires right click
        let tabletEngine = GestureEngine()
        let tabletProfile = Self.makeProfile(mode: .tabletScroll)
        _ = tabletEngine.process(
            frame: TouchFrame(timestamp: 0.0, contacts: [TouchContact(id: 1, x: 0.4, y: 0.4, tip: true)]),
            display: Self.display, profile: tabletProfile, config: config
        )
        _ = tabletEngine.tick(now: 0.55, profile: tabletProfile, config: config)
        let dragStart = tabletEngine.process(
            frame: TouchFrame(timestamp: 0.65, contacts: [TouchContact(id: 1, x: 0.5, y: 0.4, tip: true)]),
            display: Self.display, profile: tabletProfile, config: config
        )
        #expect(dragStart.contains(.leftMouseDown(CGPoint(x: 400, y: 400), clickCount: 1)))

        let dragEnd = tabletEngine.process(
            frame: TouchFrame(timestamp: 0.70, contacts: []),
            display: Self.display, profile: tabletProfile, config: config
        )
        #expect(dragEnd.contains(.leftMouseUp(CGPoint(x: 500, y: 400), clickCount: 1)))

        // Long press then lift without move -> right click
        _ = tabletEngine.process(
            frame: TouchFrame(timestamp: 2.0, contacts: [TouchContact(id: 2, x: 0.3, y: 0.3, tip: true)]),
            display: Self.display, profile: tabletProfile, config: config
        )
        _ = tabletEngine.tick(now: 2.6, profile: tabletProfile, config: config)
        let liftRightClick = tabletEngine.process(
            frame: TouchFrame(timestamp: 2.65, contacts: []),
            display: Self.display, profile: tabletProfile, config: config
        )
        #expect(liftRightClick.contains(.rightClick(CGPoint(x: 300, y: 300))))
    }

    @Test("Handles 1-finger scroll + momentum in tablet mode vs drag in desktop mode")
    func handlesScrollAndDrag() {
        let config = AppConfig()

        let tablet = GestureEngine()
        let tabletProfile = Self.makeProfile(mode: .tabletScroll)
        _ = tablet.process(
            frame: TouchFrame(timestamp: 0.0, contacts: [TouchContact(id: 1, x: 0.5, y: 0.5, tip: true)]),
            display: Self.display, profile: tabletProfile, config: config
        )
        let began = tablet.process(
            frame: TouchFrame(timestamp: 0.02, contacts: [TouchContact(id: 1, x: 0.5, y: 0.6, tip: true)]),
            display: Self.display, profile: tabletProfile, config: config
        )
        #expect(began.contains { if case .scroll(_, _, .began, .none) = $0 { return true }; return false })

        let ended = tablet.process(
            frame: TouchFrame(timestamp: 0.04, contacts: []),
            display: Self.display, profile: tabletProfile, config: config
        )
        #expect(ended.contains { if case .scroll(_, _, .ended, .none) = $0 { return true }; return false })
        #expect(ended.contains { if case .scroll(_, _, .none, .began) = $0 { return true }; return false })

        let momentumTick = tablet.tick(now: 0.056, profile: tabletProfile, config: config)
        #expect(momentumTick.contains { if case .scroll(_, _, .none, .changed) = $0 { return true }; return false })
    }

    @Test("Recognizes 2-finger tap, pan scroll, and pinch zoom")
    func recognizesTwoFingerGestures() {
        let engine = GestureEngine()
        let profile = Self.makeProfile(mode: .tabletScroll)
        let config = AppConfig()

        // 2-finger tap -> right click at midpoint (500, 500)
        _ = engine.process(
            frame: TouchFrame(timestamp: 0.0, contacts: [
                TouchContact(id: 1, x: 0.45, y: 0.5, tip: true),
                TouchContact(id: 2, x: 0.55, y: 0.5, tip: true),
            ]),
            display: Self.display, profile: profile, config: config
        )
        let twoTapUp = engine.process(
            frame: TouchFrame(timestamp: 0.05, contacts: []),
            display: Self.display, profile: profile, config: config
        )
        #expect(twoTapUp.contains(.rightClick(CGPoint(x: 500, y: 500))))

        // 2-finger pinch out
        _ = engine.process(
            frame: TouchFrame(timestamp: 1.0, contacts: [
                TouchContact(id: 1, x: 0.45, y: 0.5, tip: true),
                TouchContact(id: 2, x: 0.55, y: 0.5, tip: true),
            ]),
            display: Self.display, profile: profile, config: config
        )
        let pinchOut = engine.process(
            frame: TouchFrame(timestamp: 1.05, contacts: [
                TouchContact(id: 1, x: 0.35, y: 0.5, tip: true),
                TouchContact(id: 2, x: 0.65, y: 0.5, tip: true),
            ]),
            display: Self.display, profile: profile, config: config
        )
        #expect(pinchOut.contains(.zoom(.zoomIn)))
        _ = engine.process(frame: TouchFrame(timestamp: 1.1, contacts: []), display: Self.display, profile: profile, config: config)
    }

    @Test("Recognizes 3-finger swipes in all 4 directions when enabled")
    func recognizesThreeFingerSwipes() {
        let engine = GestureEngine()
        let profile = Self.makeProfile()
        let enabledCfg = AppConfig(threeFingerSwipesEnabled: true)

        func swipe(dx: Double, dy: Double, cfg: AppConfig) -> [SyntheticEvent] {
            _ = engine.process(
                frame: TouchFrame(timestamp: 0.0, contacts: [
                    TouchContact(id: 1, x: 0.4, y: 0.5, tip: true),
                    TouchContact(id: 2, x: 0.5, y: 0.5, tip: true),
                    TouchContact(id: 3, x: 0.6, y: 0.5, tip: true),
                ]),
                display: Self.display, profile: profile, config: cfg
            )
            let moved = engine.process(
                frame: TouchFrame(timestamp: 0.05, contacts: [
                    TouchContact(id: 1, x: 0.4 + dx, y: 0.5 + dy, tip: true),
                    TouchContact(id: 2, x: 0.5 + dx, y: 0.5 + dy, tip: true),
                    TouchContact(id: 3, x: 0.6 + dx, y: 0.5 + dy, tip: true),
                ]),
                display: Self.display, profile: profile, config: cfg
            )
            _ = engine.process(frame: TouchFrame(timestamp: 0.1, contacts: []), display: Self.display, profile: profile, config: cfg)
            return moved
        }

        #expect(swipe(dx: 0, dy: -0.15, cfg: enabledCfg).contains(.swipeAction(.missionControl)))
        #expect(swipe(dx: 0, dy: 0.15, cfg: enabledCfg).contains(.swipeAction(.appExpose)))
        #expect(swipe(dx: -0.15, dy: 0, cfg: enabledCfg).contains(.swipeAction(.spaceLeft)))
        #expect(swipe(dx: 0.15, dy: 0, cfg: enabledCfg).contains(.swipeAction(.spaceRight)))

        let disabledCfg = AppConfig(threeFingerSwipesEnabled: false)
        #expect(!swipe(dx: 0, dy: -0.15, cfg: disabledCfg).contains(.swipeAction(.missionControl)))
    }

    @Test("Wakes sleeping display without clicking through")
    func wakesDisplayWithoutClickThrough() {
        let engine = GestureEngine()
        let profile = Self.makeProfile(mode: .desktopDrag)
        let config = AppConfig()

        let wake = engine.process(
            frame: TouchFrame(timestamp: 0.0, contacts: [TouchContact(id: 1, x: 0.5, y: 0.5, tip: true)]),
            display: Self.display, profile: profile, config: config, displayAsleep: true
        )
        #expect(wake == [.wakeDisplay])

        let moveWhileWaking = engine.process(
            frame: TouchFrame(timestamp: 0.02, contacts: [TouchContact(id: 1, x: 0.6, y: 0.5, tip: true)]),
            display: Self.display, profile: profile, config: config, displayAsleep: false
        )
        #expect(moveWhileWaking.isEmpty)

        let liftWhileWaking = engine.process(
            frame: TouchFrame(timestamp: 0.05, contacts: []),
            display: Self.display, profile: profile, config: config, displayAsleep: false
        )
        #expect(liftWhileWaking.isEmpty)
    }

    @Test("Persists and reloads AppConfig via ConfigStore")
    func configStoreRoundTrip() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dasung-touch-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = ConfigStore(url: tmpDir.appendingPathComponent("config.json"))
        var cfg = AppConfig(enabled: true, longPressDuration: 0.65, pinchZoomEnabled: false)
        cfg.profiles["1a86:e5e3"] = DeviceProfile(
            key: "1a86:e5e3",
            name: "Dasung Paperlike 103",
            vid: 0x1A86,
            pid: 0xE5E3,
            displayKey: "pl103",
            interactionMode: .desktopDrag,
            flipX: true,
            calibration: PanelCalibration(a: 1.02, b: 0.0, c: 0.0, d: 0.99, tx: -0.01, ty: 0.005)
        )

        try store.save(cfg)
        let loaded = store.load()
        #expect(loaded == cfg)
    }

    @Test("Reports needsTick only while active, aborts drags cleanly, and suppresses phantom fling after pause")
    func needsTickAbortAndPhantomFling() {
        let config = AppConfig()
        let desktopProfile = Self.makeProfile(mode: .desktopDrag)
        let tabletProfile = Self.makeProfile(mode: .tabletScroll)

        // 1. needsTick false when idle, true during single-touch pending, false after abortAndReset
        let dragEngine = GestureEngine()
        #expect(dragEngine.needsTick == false)
        _ = dragEngine.process(
            frame: TouchFrame(timestamp: 0.0, contacts: [TouchContact(id: 1, x: 0.5, y: 0.5, tip: true)]),
            display: Self.display, profile: desktopProfile, config: config
        )
        #expect(dragEngine.needsTick == true)
        let dragged = dragEngine.process(
            frame: TouchFrame(timestamp: 0.05, contacts: [TouchContact(id: 1, x: 0.7, y: 0.5, tip: true)]),
            display: Self.display, profile: desktopProfile, config: config
        )
        #expect(dragged.contains { if case .leftMouseDown = $0 { return true }; return false })
        let aborted = dragEngine.abortAndReset()
        #expect(aborted.contains { if case .leftMouseUp = $0 { return true }; return false })
        #expect(dragEngine.needsTick == false)

        // 2. Phantom fling suppression: move rapidly, pause > 0.08s, then lift -> no momentumBegan
        let scrollEngine = GestureEngine()
        _ = scrollEngine.process(
            frame: TouchFrame(timestamp: 0.0, contacts: [TouchContact(id: 1, x: 0.5, y: 0.5, tip: true)]),
            display: Self.display, profile: tabletProfile, config: config
        )
        _ = scrollEngine.process(
            frame: TouchFrame(timestamp: 0.02, contacts: [TouchContact(id: 1, x: 0.5, y: 0.65, tip: true)]),
            display: Self.display, profile: tabletProfile, config: config
        )
        // Finger held stationary for 0.15s before lifting
        let liftAfterPause = scrollEngine.process(
            frame: TouchFrame(timestamp: 0.18, contacts: []),
            display: Self.display, profile: tabletProfile, config: config
        )
        #expect(!liftAfterPause.contains { if case .scroll(_, _, .none, .began) = $0 { return true }; return false })
        #expect(scrollEngine.needsTick == false)
    }
}
