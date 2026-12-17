import AppKit
import CoreGraphics
import DasungTouchCore
import Foundation

/// High-contrast monochrome E-ink-friendly visual overlays for:
/// 1. Pairing a touch digitizer to the right external display
/// 2. 4-corner affine touch calibration wizard
/// 3. Optional long-press feedback ring & debug touch dots
final class OverlayManager {
    private final class BorderlessOverlayWindow: NSWindow {
        var onEscape: (() -> Void)?

        override var canBecomeKey: Bool { onEscape != nil }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { // Esc
                onEscape?()
            } else {
                super.keyDown(with: event)
            }
        }
    }

    private final class FeedbackCanvasView: NSView {
        var ringCenter: CGPoint?
        var ringProgress: Double = 0
        var debugPoints: [CGPoint] = []

        override func draw(_ dirtyRect: NSRect) {
            NSColor.clear.setFill()
            dirtyRect.fill()

            if let center = ringCenter, ringProgress > 0 {
                let radius: CGFloat = 28
                let outer = NSBezierPath(ovalIn: CGRect(
                    x: center.x - radius,
                    y: center.y - radius,
                    width: radius * 2,
                    height: radius * 2
                ))
                NSColor.white.setStroke()
                outer.lineWidth = 4
                outer.stroke()

                let arc = NSBezierPath()
                arc.appendArc(
                    withCenter: center,
                    radius: radius,
                    startAngle: 90,
                    endAngle: 90 - CGFloat(ringProgress * 360.0),
                    clockwise: true
                )
                NSColor.black.setStroke()
                arc.lineWidth = 3
                arc.stroke()
            }

            for pt in debugPoints {
                let dotRect = CGRect(x: pt.x - 10, y: pt.y - 10, width: 20, height: 20)
                let path = NSBezierPath(ovalIn: dotRect)
                NSColor.white.setFill()
                path.fill()
                NSColor.black.setStroke()
                path.lineWidth = 2.5
                path.stroke()
            }
        }
    }

    private final class TargetOverlayView: NSView {
        var title: String = ""
        var subtitle: String = ""
        var targetNormalized: CGPoint = CGPoint(x: 0.5, y: 0.5)

        override func draw(_ dirtyRect: NSRect) {
            NSColor(white: 1.0, alpha: 0.88).setFill()
            dirtyRect.fill()

            let cx = bounds.width * targetNormalized.x
            let cy = bounds.height * (1.0 - targetNormalized.y)

            // Crisp high-contrast crosshair
            let ring = NSBezierPath(ovalIn: CGRect(x: cx - 34, y: cy - 34, width: 68, height: 68))
            NSColor.black.setStroke()
            ring.lineWidth = 4
            ring.stroke()

            let cross = NSBezierPath()
            cross.move(to: CGPoint(x: cx - 50, y: cy))
            cross.line(to: CGPoint(x: cx + 50, y: cy))
            cross.move(to: CGPoint(x: cx, y: cy - 50))
            cross.line(to: CGPoint(x: cx, y: cy + 50))
            cross.lineWidth = 3
            cross.stroke()

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 22, weight: .bold),
                .foregroundColor: NSColor.black,
                .paragraphStyle: paragraph,
            ]
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 14, weight: .medium),
                .foregroundColor: NSColor.darkGray,
                .paragraphStyle: paragraph,
            ]

            let boxW = min(bounds.width - 40, 520)
            let titleRect = CGRect(x: (bounds.width - boxW) * 0.5, y: bounds.height * 0.5 + 80, width: boxW, height: 34)
            let subRect = CGRect(x: (bounds.width - boxW) * 0.5, y: bounds.height * 0.5 + 46, width: boxW, height: 28)
            title.draw(in: titleRect, withAttributes: titleAttrs)
            subtitle.draw(in: subRect, withAttributes: subAttrs)
        }
    }

    private var feedbackWindows: [UInt32: (window: BorderlessOverlayWindow, view: FeedbackCanvasView, screen: NSScreen)] = [:]
    private var feedbackVisible = false
    private var modalWindows: [BorderlessOverlayWindow] = []
    private(set) var isWizardActive = false
    private var wizardHandler: ((_ normalizedTouch: CGPoint, _ display: DisplayInfo?) -> Void)?
    private var wizardLastDownPoint: CGPoint?

    private var calibrationDisplay: DisplayInfo?
    var activeCalibrationDisplayID: UInt32? { calibrationDisplay?.id }
    private var calibrationMeasured: [CGPoint] = []
    private var calibrationTargets: [CGPoint] = [
        CGPoint(x: 0.10, y: 0.10),
        CGPoint(x: 0.90, y: 0.10),
        CGPoint(x: 0.90, y: 0.90),
        CGPoint(x: 0.10, y: 0.90),
    ]
    private var calibrationPanelTargets: [CGPoint] = []
    private var calibrationCompletion: ((PanelCalibration?) -> Void)?

    func updateFeedback(ringAtQuartz: CGPoint?, progress: Double, debugQuartzPoints: [CGPoint], showDebug: Bool) {
        let shouldShow = ringAtQuartz != nil || (showDebug && !debugQuartzPoints.isEmpty)
        if !shouldShow {
            guard feedbackVisible else { return }
            feedbackVisible = false
            for entry in feedbackWindows.values {
                entry.window.orderOut(nil)
            }
            return
        }
        feedbackVisible = true

        ensureFeedbackWindows()
        for entry in feedbackWindows.values {
            let screenFrame = entry.screen.frame
            let localRing = ringAtQuartz.flatMap { quartzToViewPoint($0, in: entry.screen) }
            let localDebug = showDebug ? debugQuartzPoints.compactMap { quartzToViewPoint($0, in: entry.screen) } : []

            if localRing != nil || !localDebug.isEmpty {
                entry.window.setFrame(screenFrame, display: false)
                entry.view.ringCenter = localRing
                entry.view.ringProgress = progress
                entry.view.debugPoints = localDebug
                entry.view.needsDisplay = true
                entry.window.orderFrontRegardless()
            } else {
                entry.window.orderOut(nil)
            }
        }
    }

    func beginPairing(
        displays: [DisplayInfo],
        deviceName: String,
        onComplete: @escaping (DisplayInfo?) -> Void
    ) {
        cancelModalWizard()
        isWizardActive = true
        wizardLastDownPoint = nil

        let targets = [
            CGPoint(x: 0.50, y: 0.50),
            CGPoint(x: 0.25, y: 0.50),
            CGPoint(x: 0.75, y: 0.50),
            CGPoint(x: 0.50, y: 0.25),
        ]

        var candidateDisplays = displays.filter { !$0.isBuiltin }
        if candidateDisplays.isEmpty { candidateDisplays = displays }

        var localWindows: [(DisplayInfo, TargetOverlayView, CGPoint)] = []
        for (idx, disp) in candidateDisplays.enumerated() {
            guard let screen = screenForDisplay(disp.id) else { continue }
            let norm = targets[idx % targets.count]
            let win = BorderlessOverlayWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            win.level = .screenSaver
            win.isOpaque = false
            win.backgroundColor = .clear
            win.ignoresMouseEvents = true
            win.onEscape = { [weak self] in
                self?.cancelModalWizard()
                onComplete(nil)
            }
            let view = TargetOverlayView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.title = "Tap the Crosshair on \(disp.name)"
            view.subtitle = "Pairing \(deviceName) • Press Esc to cancel"
            view.targetNormalized = norm
            win.contentView = view
            NSApp.activate(ignoringOtherApps: true)
            win.makeKeyAndOrderFront(nil)
            modalWindows.append(win)
            localWindows.append((disp, view, norm))
        }

        guard !localWindows.isEmpty else {
            cancelModalWizard()
            onComplete(nil)
            return
        }

        wizardHandler = { [weak self] touchNorm, _ in
            guard let self else { return }
            let picked = localWindows.min { a, b in
                hypot(touchNorm.x - a.2.x, touchNorm.y - a.2.y) < hypot(touchNorm.x - b.2.x, touchNorm.y - b.2.y)
            }?.0
            self.cancelModalWizard()
            onComplete(picked)
        }
    }

    func beginCalibration(
        display: DisplayInfo,
        profile: DeviceProfile,
        onComplete: @escaping (PanelCalibration?) -> Void
    ) {
        cancelModalWizard()
        guard let screen = screenForDisplay(display.id) else {
            onComplete(nil)
            return
        }

        isWizardActive = true
        wizardLastDownPoint = nil
        calibrationDisplay = display
        calibrationMeasured = []
        calibrationPanelTargets = calibrationTargets.map {
            CoordinateMapper.displayTargetToPanelSpace($0, profile: profile, display: display)
        }
        calibrationCompletion = onComplete

        let win = BorderlessOverlayWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.level = .screenSaver
        win.isOpaque = false
        win.backgroundColor = .clear
        win.ignoresMouseEvents = true
        win.onEscape = { [weak self] in
            self?.cancelModalWizard()
            onComplete(nil)
        }

        let view = TargetOverlayView(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.title = "Touch Calibration (Step 1 of 4)"
        view.subtitle = "Tap the center of the crosshair • Press Esc to cancel"
        view.targetNormalized = calibrationTargets[0]
        win.contentView = view
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        modalWindows = [win]

        wizardHandler = { [weak self] rawNormalized, _ in
            guard let self else { return }
            self.calibrationMeasured.append(rawNormalized)
            let count = self.calibrationMeasured.count
            if count < self.calibrationTargets.count {
                view.title = "Touch Calibration (Step \(count + 1) of 4)"
                view.targetNormalized = self.calibrationTargets[count]
                view.needsDisplay = true
            } else {
                let measured = self.calibrationMeasured
                let targets = self.calibrationPanelTargets
                let done = self.calibrationCompletion
                self.cancelModalWizard()
                let solved = CoordinateMapper.solveAffineCalibration(measured: measured, targets: targets)
                done?(solved)
            }
        }
    }

    func handleWizardFrame(contacts: [TouchContact], display: DisplayInfo?) -> Bool {
        guard isWizardActive else { return false }
        if let firstDown = contacts.first(where: \.tip) {
            wizardLastDownPoint = CGPoint(x: firstDown.x, y: firstDown.y)
        } else if let liftedPoint = wizardLastDownPoint {
            wizardLastDownPoint = nil
            wizardHandler?(liftedPoint, display)
        }
        return true
    }

    func cancelModalWizard() {
        isWizardActive = false
        wizardHandler = nil
        wizardLastDownPoint = nil
        calibrationCompletion = nil
        calibrationDisplay = nil
        for w in modalWindows {
            w.orderOut(nil)
        }
        modalWindows.removeAll()
    }

    private func ensureFeedbackWindows() {
        var currentIDs = Set<UInt32>()
        for screen in NSScreen.screens {
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let did = num.uint32Value
            currentIDs.insert(did)
            if feedbackWindows[did] == nil {
                let win = BorderlessOverlayWindow(
                    contentRect: screen.frame,
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                win.level = .floating
                win.isOpaque = false
                win.backgroundColor = .clear
                win.ignoresMouseEvents = true
                let view = FeedbackCanvasView(frame: CGRect(origin: .zero, size: screen.frame.size))
                win.contentView = view
                feedbackWindows[did] = (win, view, screen)
            } else {
                feedbackWindows[did]?.screen = screen
            }
        }
        for key in feedbackWindows.keys where !currentIDs.contains(key) {
            feedbackWindows.removeValue(forKey: key)?.window.orderOut(nil)
        }
    }

    private func screenForDisplay(_ displayID: UInt32) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }
    }

    /// Converts global Quartz coordinates (top-left origin) into local AppKit view points (bottom-left origin).
    private func quartzToViewPoint(_ quartz: CGPoint, in screen: NSScreen) -> CGPoint? {
        guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        let bounds = CGDisplayBounds(num.uint32Value)
        guard bounds.contains(quartz) else { return nil }
        let localX = quartz.x - bounds.origin.x
        let localY = bounds.height - (quartz.y - bounds.origin.y)
        return CGPoint(x: localX, y: localY)
    }
}
