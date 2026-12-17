import CoreGraphics
import Foundation

/// Scroll delivery phase mirroring macOS `CGScrollPhase`.
public enum ScrollPhase: Equatable, Sendable {
    case none
    case began
    case changed
    case ended
    case cancelled
}

/// Direction for pinch-to-zoom events.
public enum ZoomDirection: Equatable, Sendable {
    case zoomIn
    case zoomOut
}

/// Desktop navigation triggers from 3-finger swipes.
public enum SwipeAction: Equatable, Sendable {
    case missionControl
    case appExpose
    case spaceLeft
    case spaceRight
}

/// Pure, platform-agnostic output events emitted by `GestureEngine`.
public enum SyntheticEvent: Equatable, Sendable {
    case wakeDisplay
    case mouseMove(CGPoint)
    case leftMouseDown(CGPoint, clickCount: Int)
    case leftMouseDragged(CGPoint)
    case leftMouseUp(CGPoint, clickCount: Int)
    case rightClick(CGPoint)
    case scroll(dx: Double, dy: Double, phase: ScrollPhase, momentumPhase: ScrollPhase)
    case zoom(ZoomDirection)
    case swipeAction(SwipeAction)
    case feedbackRing(CGPoint?, progress: Double)
}

/// Stateful multi-touch gesture recognizer converting normalized HID contacts
/// into macOS mouse, scroll, zoom, and desktop swipe actions.
public final class GestureEngine {
    private enum Phase {
        case idle
        case wakingFromSleep
        case oneFingerPending(
            id: Int,
            startPoint: CGPoint,
            lastPoint: CGPoint,
            smoothedPoint: CGPoint,
            startTime: Double,
            ringShown: Bool
        )
        case oneFingerDragging(
            id: Int,
            lastPoint: CGPoint,
            smoothedPoint: CGPoint,
            clickCount: Int
        )
        case oneFingerLongPressed(
            id: Int,
            point: CGPoint,
            movedIntoDrag: Bool
        )
        case oneFingerScrolling(
            id: Int,
            lastPoint: CGPoint,
            smoothedPoint: CGPoint,
            vx: Double,
            vy: Double,
            lastTime: Double
        )
        case twoFingerPending(
            startCentroid: CGPoint,
            lastCentroid: CGPoint,
            startSpan: Double,
            lastSpan: Double,
            startTime: Double
        )
        case twoFingerScrolling(
            lastCentroid: CGPoint,
            smoothedCentroid: CGPoint,
            vx: Double,
            vy: Double,
            lastTime: Double
        )
        case twoFingerPinching(
            anchorSpan: Double
        )
        case threeFingerTracking(
            startCentroid: CGPoint,
            triggered: Bool
        )
        case waitAllLift
    }

    private var phase: Phase = .idle
    private var lastTapTime: Double = -10.0
    private var lastTapPoint: CGPoint = .zero
    private var consecutiveClicks: Int = 0
    private var momentumVX: Double = 0
    private var momentumVY: Double = 0
    private var lastTickTime: Double = 0
    private var scrollActive = false

    private let dragThresholdPx: Double = 8.0
    private let deadzonePx: Double = 1.5
    private let multiClickMaxDelay: Double = 0.40
    private let multiClickMaxDistancePx: Double = 24.0
    private let pinchRatioStep: Double = 1.12
    private let threeFingerSwipeThresholdPx: Double = 60.0
    private let emaAlpha: Double = 0.65

    public init() {}

    /// True only while a long-press timer or inertial scroll momentum requires 60 Hz ticks.
    public var needsTick: Bool {
        if case .oneFingerPending = phase { return true }
        return abs(momentumVX) > 0 || abs(momentumVY) > 0
    }

    public func reset() {
        phase = .idle
        momentumVX = 0
        momentumVY = 0
        scrollActive = false
    }

    /// Safely aborts any active drag, scroll, or feedback ring and resets state to idle.
    public func abortAndReset() -> [SyntheticEvent] {
        var events = abortInProgressOperations()
        if abs(momentumVX) > 0 || abs(momentumVY) > 0 {
            momentumVX = 0
            momentumVY = 0
            events.append(.scroll(dx: 0, dy: 0, phase: .none, momentumPhase: .ended))
        }
        phase = .idle
        scrollActive = false
        return events
    }

    public func process(
        frame: TouchFrame,
        display: DisplayInfo,
        profile: DeviceProfile,
        config: AppConfig,
        displayAsleep: Bool = false
    ) -> [SyntheticEvent] {
        guard config.enabled, !profile.ignored else {
            return abortAndReset()
        }

        let active = frame.contacts
            .filter(\.tip)
            .sorted { $0.id < $1.id }
        let mapped = active.map { contact in
            (
                id: contact.id,
                point: CoordinateMapper.mapToDisplay(
                    nx: contact.x,
                    ny: contact.y,
                    profile: profile,
                    display: display
                )
            )
        }

        var events: [SyntheticEvent] = []
        let now = frame.timestamp

        if mapped.isEmpty {
            events.append(contentsOf: handleLift(now: now, profile: profile, config: config))
            return events
        }

        // If display is asleep when the first touch lands, wake without clicking.
        if case .idle = phase, displayAsleep {
            momentumVX = 0
            momentumVY = 0
            phase = .wakingFromSleep
            return [.wakeDisplay]
        }

        if case .wakingFromSleep = phase {
            return []
        }

        // Cancel active momentum on new touch down
        if case .idle = phase, (abs(momentumVX) > 0 || abs(momentumVY) > 0) {
            momentumVX = 0
            momentumVY = 0
            events.append(.scroll(dx: 0, dy: 0, phase: .none, momentumPhase: .ended))
        }

        if mapped.count >= 3 {
            let centroid = averagePoint(mapped.map(\.point))
            switch phase {
            case .threeFingerTracking(let start, let triggered):
                if !triggered {
                    let dx = Double(centroid.x - start.x)
                    let dy = Double(centroid.y - start.y)
                    if config.threeFingerSwipesEnabled && hypot(dx, dy) >= threeFingerSwipeThresholdPx {
                        let action: SwipeAction
                        if abs(dx) > abs(dy) {
                            action = dx > 0 ? .spaceRight : .spaceLeft
                        } else {
                            // Quartz Y grows downward: smaller Y is swipe UP (Mission Control)
                            action = dy < 0 ? .missionControl : .appExpose
                        }
                        events.append(.swipeAction(action))
                        phase = .threeFingerTracking(startCentroid: start, triggered: true)
                    }
                }
            default:
                events.append(contentsOf: abortInProgressOperations())
                phase = .threeFingerTracking(startCentroid: centroid, triggered: false)
            }
            return events
        }

        if mapped.count == 2 {
            let p1 = mapped[0].point
            let p2 = mapped[1].point
            let centroid = CGPoint(x: (p1.x + p2.x) * 0.5, y: (p1.y + p2.y) * 0.5)
            let span = max(1.0, hypot(Double(p2.x - p1.x), Double(p2.y - p1.y)))

            switch phase {
            case .twoFingerPending(let startC, let lastC, let startSpan, _, let startTime):
                let panDist = hypot(Double(centroid.x - startC.x), Double(centroid.y - startC.y))
                let spanDelta = abs(span - startSpan)
                let scaleFactor = max(span / max(1.0, startSpan), startSpan / max(1.0, span))

                if config.pinchZoomEnabled && scaleFactor >= pinchRatioStep && spanDelta > panDist * 0.9 {
                    let dir: ZoomDirection = span > startSpan ? .zoomIn : .zoomOut
                    events.append(.zoom(dir))
                    phase = .twoFingerPinching(anchorSpan: span)
                } else if panDist >= dragThresholdPx {
                    let dx = scrollDelta(Double(centroid.x - lastC.x), natural: profile.naturalScroll)
                    let dy = scrollDelta(Double(centroid.y - lastC.y), natural: profile.naturalScroll)
                    scrollActive = true
                    events.append(.scroll(dx: dx, dy: dy, phase: .began, momentumPhase: .none))
                    let dt = max(0.004, now - startTime)
                    phase = .twoFingerScrolling(
                        lastCentroid: centroid,
                        smoothedCentroid: centroid,
                        vx: dx / dt,
                        vy: dy / dt,
                        lastTime: now
                    )
                }

            case .twoFingerScrolling(let lastC, let smoothedC, let prevVX, let prevVY, let lastTime):
                let dist = hypot(Double(centroid.x - lastC.x), Double(centroid.y - lastC.y))
                guard dist >= deadzonePx else { return events }
                let nextSmoothed = ema(current: centroid, previous: smoothedC)
                let dx = scrollDelta(Double(nextSmoothed.x - smoothedC.x), natural: profile.naturalScroll)
                let dy = scrollDelta(Double(nextSmoothed.y - smoothedC.y), natural: profile.naturalScroll)
                let dt = max(0.004, now - lastTime)
                let instVX = dx / dt
                let instVY = dy / dt
                let vx = prevVX * 0.5 + instVX * 0.5
                let vy = prevVY * 0.5 + instVY * 0.5
                events.append(.scroll(dx: dx, dy: dy, phase: .changed, momentumPhase: .none))
                phase = .twoFingerScrolling(
                    lastCentroid: centroid,
                    smoothedCentroid: nextSmoothed,
                    vx: vx,
                    vy: vy,
                    lastTime: now
                )

            case .twoFingerPinching(let anchorSpan):
                if config.pinchZoomEnabled {
                    if span >= anchorSpan * pinchRatioStep {
                        events.append(.zoom(.zoomIn))
                        phase = .twoFingerPinching(anchorSpan: span)
                    } else if span <= anchorSpan / pinchRatioStep {
                        events.append(.zoom(.zoomOut))
                        phase = .twoFingerPinching(anchorSpan: span)
                    }
                }

            default:
                events.append(contentsOf: abortInProgressOperations())
                phase = .twoFingerPending(
                    startCentroid: centroid,
                    lastCentroid: centroid,
                    startSpan: span,
                    lastSpan: span,
                    startTime: now
                )
            }
            return events
        }

        // Single finger (mapped.count == 1)
        let contact = mapped[0]
        switch phase {
        case .idle:
            phase = .oneFingerPending(
                id: contact.id,
                startPoint: contact.point,
                lastPoint: contact.point,
                smoothedPoint: contact.point,
                startTime: now,
                ringShown: false
            )

        case .oneFingerPending(let id, let start, let last, let smoothed, let startTime, let ringShown):
            if id != contact.id {
                phase = .oneFingerPending(
                    id: contact.id,
                    startPoint: contact.point,
                    lastPoint: contact.point,
                    smoothedPoint: contact.point,
                    startTime: now,
                    ringShown: false
                )
                return events
            }

            let movedFromStart = hypot(Double(contact.point.x - start.x), Double(contact.point.y - start.y))
            if movedFromStart >= dragThresholdPx {
                if ringShown {
                    events.append(.feedbackRing(nil, progress: 0))
                }
                if profile.interactionMode == .desktopDrag {
                    let count = nextClickCount(at: start, now: startTime)
                    events.append(.mouseMove(start))
                    events.append(.leftMouseDown(start, clickCount: count))
                    events.append(.leftMouseDragged(contact.point))
                    phase = .oneFingerDragging(
                        id: id,
                        lastPoint: contact.point,
                        smoothedPoint: contact.point,
                        clickCount: count
                    )
                } else {
                    let dx = scrollDelta(Double(contact.point.x - start.x), natural: profile.naturalScroll)
                    let dy = scrollDelta(Double(contact.point.y - start.y), natural: profile.naturalScroll)
                    scrollActive = true
                    events.append(.scroll(dx: dx, dy: dy, phase: .began, momentumPhase: .none))
                    let dt = max(0.004, now - startTime)
                    phase = .oneFingerScrolling(
                        id: id,
                        lastPoint: contact.point,
                        smoothedPoint: contact.point,
                        vx: dx / dt,
                        vy: dy / dt,
                        lastTime: now
                    )
                }
            } else {
                let elapsed = now - startTime
                if elapsed >= config.longPressDuration {
                    if profile.interactionMode == .desktopDrag {
                        events.append(.feedbackRing(nil, progress: 0))
                        events.append(.rightClick(start))
                        phase = .waitAllLift
                    } else {
                        events.append(.feedbackRing(start, progress: 1.0))
                        phase = .oneFingerLongPressed(id: id, point: start, movedIntoDrag: false)
                    }
                } else if elapsed >= 0.15 {
                    let denom = max(0.05, config.longPressDuration - 0.15)
                    let progress = min(1.0, max(0.0, (elapsed - 0.15) / denom))
                    events.append(.feedbackRing(start, progress: progress))
                    phase = .oneFingerPending(
                        id: id,
                        startPoint: start,
                        lastPoint: last,
                        smoothedPoint: smoothed,
                        startTime: startTime,
                        ringShown: true
                    )
                }
            }

        case .oneFingerDragging(let id, let last, let smoothed, let clickCount):
            guard id == contact.id else { return events }
            let dist = hypot(Double(contact.point.x - last.x), Double(contact.point.y - last.y))
            guard dist >= deadzonePx else { return events }
            let nextSmoothed = ema(current: contact.point, previous: smoothed)
            events.append(.leftMouseDragged(nextSmoothed))
            phase = .oneFingerDragging(
                id: id,
                lastPoint: contact.point,
                smoothedPoint: nextSmoothed,
                clickCount: clickCount
            )

        case .oneFingerLongPressed(let id, let anchor, let movedIntoDrag):
            guard id == contact.id else { return events }
            let dist = hypot(Double(contact.point.x - anchor.x), Double(contact.point.y - anchor.y))
            if !movedIntoDrag && dist >= dragThresholdPx {
                events.append(.feedbackRing(nil, progress: 0))
                events.append(.mouseMove(anchor))
                events.append(.leftMouseDown(anchor, clickCount: 1))
                events.append(.leftMouseDragged(contact.point))
                phase = .oneFingerDragging(
                    id: id,
                    lastPoint: contact.point,
                    smoothedPoint: contact.point,
                    clickCount: 1
                )
            }

        case .oneFingerScrolling(let id, let last, let smoothed, let prevVX, let prevVY, let lastTime):
            guard id == contact.id else { return events }
            let dist = hypot(Double(contact.point.x - last.x), Double(contact.point.y - last.y))
            guard dist >= deadzonePx else { return events }
            let nextSmoothed = ema(current: contact.point, previous: smoothed)
            let dx = scrollDelta(Double(nextSmoothed.x - smoothed.x), natural: profile.naturalScroll)
            let dy = scrollDelta(Double(nextSmoothed.y - smoothed.y), natural: profile.naturalScroll)
            let dt = max(0.004, now - lastTime)
            let vx = prevVX * 0.5 + (dx / dt) * 0.5
            let vy = prevVY * 0.5 + (dy / dt) * 0.5
            events.append(.scroll(dx: dx, dy: dy, phase: .changed, momentumPhase: .none))
            phase = .oneFingerScrolling(
                id: id,
                lastPoint: contact.point,
                smoothedPoint: nextSmoothed,
                vx: vx,
                vy: vy,
                lastTime: now
            )

        case .twoFingerPending, .twoFingerScrolling, .twoFingerPinching, .threeFingerTracking:
            // Transitioned down from multi-finger to 1 finger: wait until all fingers lift.
            events.append(contentsOf: abortInProgressOperations())
            phase = .waitAllLift

        case .waitAllLift, .wakingFromSleep:
            break
        }

        return events
    }

    /// Advances long-press timers and inertial scroll momentum.
    public func tick(
        now: Double,
        profile: DeviceProfile,
        config: AppConfig
    ) -> [SyntheticEvent] {
        guard config.enabled, !profile.ignored else { return [] }
        var events: [SyntheticEvent] = []

        if case .oneFingerPending(let id, let start, let last, let smoothed, let startTime, _) = phase {
            let elapsed = now - startTime
            if elapsed >= config.longPressDuration {
                if profile.interactionMode == .desktopDrag {
                    events.append(.feedbackRing(nil, progress: 0))
                    events.append(.rightClick(start))
                    phase = .waitAllLift
                } else {
                    events.append(.feedbackRing(start, progress: 1.0))
                    phase = .oneFingerLongPressed(id: id, point: start, movedIntoDrag: false)
                }
            } else if elapsed >= 0.15 {
                let denom = max(0.05, config.longPressDuration - 0.15)
                let progress = min(1.0, max(0.0, (elapsed - 0.15) / denom))
                events.append(.feedbackRing(start, progress: progress))
                phase = .oneFingerPending(
                    id: id,
                    startPoint: start,
                    lastPoint: last,
                    smoothedPoint: smoothed,
                    startTime: startTime,
                    ringShown: true
                )
            }
        }

        if case .idle = phase, config.scrollMomentumEnabled,
           (abs(momentumVX) > 15.0 || abs(momentumVY) > 15.0) {
            let dt = lastTickTime > 0 ? min(0.05, max(0.004, now - lastTickTime)) : 0.016
            let dx = momentumVX * dt
            let dy = momentumVY * dt
            let decay = pow(0.015, dt) // rapid smooth exponential decay (~0.4s tail)
            momentumVX *= decay
            momentumVY *= decay
            if abs(momentumVX) <= 15.0 && abs(momentumVY) <= 15.0 {
                momentumVX = 0
                momentumVY = 0
                events.append(.scroll(dx: dx, dy: dy, phase: .none, momentumPhase: .ended))
            } else {
                events.append(.scroll(dx: dx, dy: dy, phase: .none, momentumPhase: .changed))
            }
        }
        lastTickTime = now
        return events
    }

    private func handleLift(
        now: Double,
        profile: DeviceProfile,
        config: AppConfig
    ) -> [SyntheticEvent] {
        var events: [SyntheticEvent] = []
        switch phase {
        case .oneFingerPending(_, let start, _, _, _, let ringShown):
            if ringShown {
                events.append(.feedbackRing(nil, progress: 0))
            }
            let count = nextClickCount(at: start, now: now)
            events.append(.mouseMove(start))
            events.append(.leftMouseDown(start, clickCount: count))
            events.append(.leftMouseUp(start, clickCount: count))

        case .oneFingerDragging(_, _, let smoothed, let clickCount):
            events.append(.leftMouseUp(smoothed, clickCount: clickCount))

        case .oneFingerLongPressed(_, let point, _):
            events.append(.feedbackRing(nil, progress: 0))
            events.append(.rightClick(point))

        case .oneFingerScrolling(_, _, _, let vx, let vy, let lastTime):
            scrollActive = false
            events.append(.scroll(dx: 0, dy: 0, phase: .ended, momentumPhase: .none))
            if config.scrollMomentumEnabled && (now - lastTime) < 0.08 && hypot(vx, vy) > 120.0 {
                momentumVX = vx
                momentumVY = vy
                lastTickTime = now
                events.append(.scroll(dx: 0, dy: 0, phase: .none, momentumPhase: .began))
            }

        case .twoFingerPending(let startC, _, _, _, _):
            events.append(.rightClick(startC))

        case .twoFingerScrolling(_, _, let vx, let vy, let lastTime):
            scrollActive = false
            events.append(.scroll(dx: 0, dy: 0, phase: .ended, momentumPhase: .none))
            if config.scrollMomentumEnabled && (now - lastTime) < 0.08 && hypot(vx, vy) > 120.0 {
                momentumVX = vx
                momentumVY = vy
                lastTickTime = now
                events.append(.scroll(dx: 0, dy: 0, phase: .none, momentumPhase: .began))
            }

        case .twoFingerPinching, .threeFingerTracking, .waitAllLift, .wakingFromSleep, .idle:
            break
        }
        phase = .idle
        return events
    }

    private func abortInProgressOperations() -> [SyntheticEvent] {
        var events: [SyntheticEvent] = []
        switch phase {
        case .oneFingerPending(_, _, _, _, _, let ringShown):
            if ringShown {
                events.append(.feedbackRing(nil, progress: 0))
            }
        case .oneFingerDragging(_, _, let smoothed, let clickCount):
            events.append(.leftMouseUp(smoothed, clickCount: clickCount))
        case .oneFingerLongPressed:
            events.append(.feedbackRing(nil, progress: 0))
        case .oneFingerScrolling, .twoFingerScrolling:
            if scrollActive {
                scrollActive = false
                events.append(.scroll(dx: 0, dy: 0, phase: .ended, momentumPhase: .none))
            }
        default:
            break
        }
        return events
    }

    private func nextClickCount(at point: CGPoint, now: Double) -> Int {
        let dist = hypot(Double(point.x - lastTapPoint.x), Double(point.y - lastTapPoint.y))
        if (now - lastTapTime) <= multiClickMaxDelay && dist <= multiClickMaxDistancePx {
            consecutiveClicks = min(3, consecutiveClicks + 1)
        } else {
            consecutiveClicks = 1
        }
        lastTapTime = now
        lastTapPoint = point
        return consecutiveClicks
    }

    private func scrollDelta(_ rawDelta: Double, natural: Bool) -> Double {
        natural ? rawDelta : -rawDelta
    }

    private func ema(current: CGPoint, previous: CGPoint) -> CGPoint {
        CGPoint(
            x: emaAlpha * Double(current.x) + (1.0 - emaAlpha) * Double(previous.x),
            y: emaAlpha * Double(current.y) + (1.0 - emaAlpha) * Double(previous.y)
        )
    }

    private func averagePoint(_ points: [CGPoint]) -> CGPoint {
        guard !points.isEmpty else { return .zero }
        var sx = 0.0
        var sy = 0.0
        for p in points {
            sx += Double(p.x)
            sy += Double(p.y)
        }
        let n = Double(points.count)
        return CGPoint(x: sx / n, y: sy / n)
    }
}
