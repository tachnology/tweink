import AppKit
import CoreGraphics
import DasungTouchCore
import Foundation
import IOKit.pwr_mgt

/// Posts tagged Quartz `CGEvent`s for synthetic touch pointer, scroll, zoom, and desktop gestures.
final class EventInjector {
    /// Magic userData tag `"DSTC"` (`0x44535443`) so our `CGEventTap` never swallows synthetic events.
    static let syntheticSourceTag: Int64 = 0x4453_5443

    private var source: CGEventSource?
    private var assertionID: IOPMAssertionID = 0

    init() {
        source = CGEventSource(stateID: .hidSystemState)
    }

    deinit {
        if assertionID != 0 {
            IOPMAssertionRelease(assertionID)
            assertionID = 0
        }
    }

    private func ensureSource() -> CGEventSource? {
        if source == nil {
            source = CGEventSource(stateID: .hidSystemState)
        }
        return source
    }

    func post(_ event: SyntheticEvent, logger: ((String) -> Void)? = nil) {
        switch event {
        case .wakeDisplay:
            declareUserActivity()
        case .mouseMove(let point):
            postMouse(type: .mouseMoved, point: point, button: .left, clickCount: 1)
        case .leftMouseDown(let point, let clickCount):
            postMouse(type: .leftMouseDown, point: point, button: .left, clickCount: clickCount)
        case .leftMouseDragged(let point):
            postMouse(type: .leftMouseDragged, point: point, button: .left, clickCount: 1)
        case .leftMouseUp(let point, let clickCount):
            postMouse(type: .leftMouseUp, point: point, button: .left, clickCount: clickCount)
        case .rightClick(let point):
            postMouse(type: .mouseMoved, point: point, button: .left, clickCount: 1)
            postMouse(type: .rightMouseDown, point: point, button: .right, clickCount: 1)
            postMouse(type: .rightMouseUp, point: point, button: .right, clickCount: 1)
        case .scroll(let dx, let dy, let phase, let momentumPhase):
            postScroll(dx: dx, dy: dy, phase: phase, momentumPhase: momentumPhase)
        case .zoom(let dir):
            // Cmd+= (keyCode 24) / Cmd+- (keyCode 27)
            postKeyCombo(keyCode: dir == .zoomIn ? 24 : 27, flags: .maskCommand)
        case .swipeAction(let action):
            triggerSwipeAction(action, logger: logger)
        case .feedbackRing:
            break
        }
    }

    func declareUserActivity() {
        _ = IOPMAssertionDeclareUserActivity(
            "DasungTouch touch activity" as CFString,
            IOPMUserActiveType(rawValue: kIOPMUserActiveLocal.rawValue),
            &assertionID
        )
    }

    private func postMouse(type: CGEventType, point: CGPoint, button: CGMouseButton, clickCount: Int) {
        guard let src = ensureSource(),
              let ev = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: point, mouseButton: button) else {
            return
        }
        ev.setIntegerValueField(.eventSourceUserData, value: Self.syntheticSourceTag)
        ev.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, clickCount)))
        ev.post(tap: .cghidEventTap)
    }

    private func postScroll(dx: Double, dy: Double, phase: ScrollPhase, momentumPhase: ScrollPhase) {
        guard dx.isFinite && dy.isFinite else { return }
        let clampedDX = max(-10_000.0, min(10_000.0, dx.rounded()))
        let clampedDY = max(-10_000.0, min(10_000.0, dy.rounded()))
        guard let src = ensureSource(),
              let ev = CGEvent(
                  scrollWheelEvent2Source: src,
                  units: .pixel,
                  wheelCount: 2,
                  wheel1: Int32(clampedDY),
                  wheel2: Int32(clampedDX),
                  wheel3: 0
              ) else {
            return
        }
        ev.setIntegerValueField(.eventSourceUserData, value: Self.syntheticSourceTag)
        ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        ev.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(clampedDY))
        ev.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(clampedDX))
        ev.setIntegerValueField(.scrollWheelEventScrollPhase, value: cgScrollPhaseValue(phase))
        ev.setIntegerValueField(.scrollWheelEventMomentumPhase, value: cgMomentumPhaseValue(momentumPhase))
        ev.post(tap: .cghidEventTap)
    }

    private func postKeyCombo(keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let src = ensureSource(),
              let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticSourceTag)
        up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticSourceTag)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func triggerSwipeAction(_ action: SwipeAction, logger: ((String) -> Void)?) {
        switch action {
        case .missionControl:
            launchCoreServicesApp(named: "Mission Control", logger: logger)
        case .appExpose:
            // Ctrl + Down Arrow (125)
            postKeyCombo(keyCode: 125, flags: .maskControl)
        case .spaceLeft:
            // Ctrl + Left Arrow (123)
            postKeyCombo(keyCode: 123, flags: .maskControl)
        case .spaceRight:
            // Ctrl + Right Arrow (124)
            postKeyCombo(keyCode: 124, flags: .maskControl)
        }
    }

    private func launchCoreServicesApp(named appName: String, logger: ((String) -> Void)?) {
        let candidates = [
            "/System/Applications/\(appName).app",
            "/System/Library/CoreServices/\(appName).app",
        ]
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.openApplication(
                at: URL(fileURLWithPath: path),
                configuration: NSWorkspace.OpenConfiguration()
            ) { _, err in
                if let err {
                    logger?("Failed launching \(appName): \(err.localizedDescription)")
                }
            }
            return
        }
        // Fallback shortcut Ctrl+Up
        postKeyCombo(keyCode: 126, flags: .maskControl)
    }

    private func cgScrollPhaseValue(_ phase: ScrollPhase) -> Int64 {
        switch phase {
        case .none: return 0
        case .began: return Int64(CGScrollPhase.began.rawValue)
        case .changed: return Int64(CGScrollPhase.changed.rawValue)
        case .ended: return Int64(CGScrollPhase.ended.rawValue)
        case .cancelled: return Int64(CGScrollPhase.cancelled.rawValue)
        }
    }

    private func cgMomentumPhaseValue(_ phase: ScrollPhase) -> Int64 {
        switch phase {
        case .none: return Int64(CGMomentumScrollPhase.none.rawValue)
        case .began: return Int64(CGMomentumScrollPhase.begin.rawValue)
        case .changed: return 2 // kCGMomentumScrollPhaseContinue = 2
        case .ended, .cancelled: return Int64(CGMomentumScrollPhase.end.rawValue)
        }
    }
}
