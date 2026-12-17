import AppKit
import CoreGraphics
import DasungTouchCore
import Foundation
import IOKit

/// Live macOS E-Ink display optimizer: audits all 12 steps, applies/reverts automated
/// steps (1-8) with full backup restoration, and opens System Settings for guided steps (9-12).
final class EinkOptimizer {
    private let backupStore: OptimizerBackupStore

    private let globalDomain = kCFPreferencesAnyApplication
    private let dockDomain = "com.apple.dock" as CFString
    private let uaDomain = "com.apple.universalaccess" as CFString

    private let managedGlobalKeys = [
        "AppleFontSmoothing",
        "NSAutomaticWindowAnimationsEnabled",
        "NSWindowResizeTime",
        "NSScrollAnimationEnabled",
        "AppleShowScrollBars",
        "AppleInterfaceStyle",
        "AppleInterfaceStyleSwitchesAutomatically",
    ]

    private let managedDockKeys = [
        "expose-animation-duration",
        "autohide-time-modifier",
        "mineffect",
    ]

    init(backupStore: OptimizerBackupStore = OptimizerBackupStore()) {
        self.backupStore = backupStore
    }

    var hasBackup: Bool {
        backupStore.hasBackup
    }

    // MARK: - Live Audit (12 Steps)

    func audit(targetDisplay: DisplayInfo? = nil, displays: [DisplayInfo]? = nil) -> OptimizationAuditReport {
        let online = displays ?? DisplayManager.onlineDisplays()
        let resolved = targetDisplay ?? CoordinateMapper.bestAutoDisplay(from: online)
        var reports: [OptimizationStepReport] = []
        reports.reserveCapacity(OptimizerCatalog.allSteps.count)

        for step in OptimizerCatalog.allSteps {
            reports.append(auditStep(step, targetDisplay: resolved, onlineDisplays: online))
        }
        return OptimizationAuditReport(reports: reports, hasBackup: backupStore.hasBackup)
    }

    private func auditStep(_ step: OptimizationStep, targetDisplay: DisplayInfo?, onlineDisplays: [DisplayInfo]) -> OptimizationStepReport {
        let targetName = targetDisplay?.name ?? "Target external display"
        switch step.id {
        case "gpu-dither":
            let dither = readPaperlikeDitherState(targetDisplay: targetDisplay)
            switch dither {
            case .disabled:
                return OptimizationStepReport(step: step, state: .applied, currentDetail: "enableDither=false on \(targetName)")
            case .enabled:
                return OptimizationStepReport(step: step, state: .notApplied, currentDetail: "enableDither=true on \(targetName)")
            case .noPaperlikeConnected:
                return OptimizationStepReport(step: step, state: .unavailable("No target framebuffer connected"), currentDetail: "Connect an external/E-Ink display over USB-C/HDMI to control per-display dithering")
            }

        case "font-smoothing":
            let raw = copyPref("AppleFontSmoothing", domain: globalDomain)
            if let num = raw as? NSNumber, num.intValue == 0 {
                return OptimizationStepReport(step: step, state: .applied, currentDetail: "AppleFontSmoothing = 0 (off)")
            }
            let current = raw.map { "\($0)" } ?? "system default (on)"
            return OptimizationStepReport(step: step, state: .notApplied, currentDetail: "AppleFontSmoothing = \(current)")

        case "window-animations":
            let winAnim = copyPref("NSAutomaticWindowAnimationsEnabled", domain: globalDomain) as? Bool
            let resizeTime = (copyPref("NSWindowResizeTime", domain: globalDomain) as? NSNumber)?.doubleValue
            if winAnim == false && (resizeTime ?? 1.0) <= 0.01 {
                return OptimizationStepReport(step: step, state: .applied, currentDetail: "NSAutomaticWindowAnimationsEnabled=false, NSWindowResizeTime=\(resizeTime ?? 0.001)")
            }
            return OptimizationStepReport(
                step: step,
                state: .notApplied,
                currentDetail: "windowAnimations=\(winAnim.map(String.init) ?? "default"), resizeTime=\(resizeTime.map { String(format: "%.3f", $0) } ?? "default")"
            )

        case "scroll-animation":
            let scrollAnim = copyPref("NSScrollAnimationEnabled", domain: globalDomain) as? Bool
            if scrollAnim == false {
                return OptimizationStepReport(step: step, state: .applied, currentDetail: "NSScrollAnimationEnabled = false")
            }
            return OptimizationStepReport(step: step, state: .notApplied, currentDetail: "NSScrollAnimationEnabled = \(scrollAnim.map(String.init) ?? "default (true)")")

        case "dock-animations":
            let expose = (copyPref("expose-animation-duration", domain: dockDomain) as? NSNumber)?.doubleValue
            let autohide = (copyPref("autohide-time-modifier", domain: dockDomain) as? NSNumber)?.doubleValue
            let mineffect = copyPref("mineffect", domain: dockDomain) as? String
            if expose == 0 && autohide == 0 && mineffect == "scale" {
                return OptimizationStepReport(step: step, state: .applied, currentDetail: "expose=0, autohide=0, mineffect=scale")
            }
            return OptimizationStepReport(
                step: step,
                state: .notApplied,
                currentDetail: "expose=\(expose.map { "\($0)" } ?? "default"), autohide=\(autohide.map { "\($0)" } ?? "default"), mineffect=\(mineffect ?? "default")"
            )

        case "show-scrollbars":
            let bars = copyPref("AppleShowScrollBars", domain: globalDomain) as? String
            if bars == "Always" {
                return OptimizationStepReport(step: step, state: .applied, currentDetail: "AppleShowScrollBars = Always")
            }
            return OptimizationStepReport(step: step, state: .notApplied, currentDetail: "AppleShowScrollBars = \(bars ?? "default (Automatic)")")

        case "white-wallpaper":
            guard let screen = findTargetScreen(targetDisplay: targetDisplay) else {
                return OptimizationStepReport(
                    step: step,
                    state: .unavailable("No target external screen connected"),
                    currentDetail: "Connect an external/E-Ink display to set display-only #FFFFFF wallpaper"
                )
            }
            let currentURL = NSWorkspace.shared.desktopImageURL(for: screen)
            if let whiteURL = whiteWallpaperURL(), currentURL?.standardizedFileURL == whiteURL.standardizedFileURL {
                return OptimizationStepReport(step: step, state: .applied, currentDetail: "Pure white PNG active on \(screen.localizedName)")
            }
            return OptimizationStepReport(
                step: step,
                state: .notApplied,
                currentDetail: "Current on \(screen.localizedName): \(currentURL?.lastPathComponent ?? "system default")"
            )

        case "light-appearance":
            let style = copyPref("AppleInterfaceStyle", domain: globalDomain) as? String
            if style == nil || style?.caseInsensitiveCompare("Dark") != .orderedSame {
                return OptimizationStepReport(step: step, state: .applied, currentDetail: "Light mode active")
            }
            return OptimizationStepReport(step: step, state: .notApplied, currentDetail: "Dark mode active (AppleInterfaceStyle=\(style ?? "Dark"))")

        case "accessibility-contrast":
            let incContrast = boolPref("increaseContrast", domain: uaDomain) ?? false
            let redTrans = boolPref("reduceTransparency", domain: uaDomain) ?? false
            let redMotion = boolPref("reduceMotion", domain: uaDomain) ?? false
            let summary = "increaseContrast=\(incContrast ? "ON" : "OFF"), reduceTransparency=\(redTrans ? "ON" : "OFF"), reduceMotion=\(redMotion ? "ON" : "OFF")"
            return OptimizationStepReport(
                step: step,
                state: (incContrast && redTrans && redMotion) ? .applied : .guided,
                currentDetail: summary
            )

        case "contrast-cursor":
            let contrast = (copyPref("contrast", domain: uaDomain) as? NSNumber)?.doubleValue ?? 0.0
            let cursorSize = (copyPref("mouseDriverCursorSize", domain: uaDomain) as? NSNumber)?.doubleValue ?? 1.0
            let summary = String(format: "displayContrast=+%.0f%%, cursorSize=%.1fx", contrast * 100.0, cursorSize)
            return OptimizationStepReport(
                step: step,
                state: (contrast >= 0.04 && cursorSize >= 1.5) ? .applied : .guided,
                currentDetail: summary
            )

        case "disable-true-tone":
            return OptimizationStepReport(
                step: step,
                state: .guided,
                currentDetail: "Manual check in System Settings -> Displays (True Tone / Night Shift / Auto-Brightness)"
            )

        case "panel-tuning":
            if let p = targetDisplay ?? onlineDisplays.first(where: { CoordinateMapper.isKnownEinkDisplay($0) }) ?? onlineDisplays.first(where: { !$0.isBuiltin }) {
                let info = "\(p.name): UI \(Int(p.bounds.width))x\(Int(p.bounds.height)), px \(p.pixelWidth)x\(p.pixelHeight), rot \(p.rotationDegrees)°"
                return OptimizationStepReport(step: step, state: .guided, currentDetail: info)
            }
            return OptimizationStepReport(
                step: step,
                state: .guided,
                currentDetail: "External display not connected; check scaling & physical Mode/Contrast/+/-/C controls once connected"
            )

        default:
            return OptimizationStepReport(step: step, state: .guided, currentDetail: "Unknown step")
        }
    }

    // MARK: - Apply & Revert

    func applyRecommended(config: inout AppConfig, targetDisplay: DisplayInfo? = nil) -> [String] {
        let resolved = targetDisplay ?? CoordinateMapper.resolveTargetDisplay(preferredKey: config.targetDisplayKey, displays: DisplayManager.onlineDisplays())
        captureBackupIfNeeded(targetDisplay: resolved)
        var log: [String] = []
        var dockChanged = false

        for stepNumber in 1...8 {
            let result = applyAutomatedStep(stepNumber, config: &config, targetDisplay: resolved, deferDockRestart: true)
            log.append(result.message)
            if result.dockModified { dockChanged = true }
        }
        if dockChanged {
            restartDock()
        }
        return log
    }

    @discardableResult
    func applyStep(_ number: Int, config: inout AppConfig, targetDisplay: DisplayInfo? = nil) -> String {
        let resolved = targetDisplay ?? CoordinateMapper.resolveTargetDisplay(preferredKey: config.targetDisplayKey, displays: DisplayManager.onlineDisplays())
        captureBackupIfNeeded(targetDisplay: resolved)
        let result = applyAutomatedStep(number, config: &config, targetDisplay: resolved, deferDockRestart: false)
        return result.message
    }

    private func applyAutomatedStep(
        _ number: Int,
        config: inout AppConfig,
        targetDisplay: DisplayInfo?,
        deferDockRestart: Bool
    ) -> (message: String, dockModified: Bool) {
        switch number {
        case 1:
            config.disableDitherOnPaperlike = true
            let res = setPaperlikeDithering(disabled: true, targetDisplay: targetDisplay)
            return (res.message, false)

        case 2:
            setPref("AppleFontSmoothing", value: NSNumber(value: 0), domain: globalDomain)
            CFPreferencesAppSynchronize(globalDomain)
            return ("Step 2: AppleFontSmoothing set to 0 (re-open apps for full effect)", false)

        case 3:
            setPref("NSAutomaticWindowAnimationsEnabled", value: kCFBooleanFalse, domain: globalDomain)
            setPref("NSWindowResizeTime", value: NSNumber(value: 0.001), domain: globalDomain)
            CFPreferencesAppSynchronize(globalDomain)
            return ("Step 3: Window open & resize animations disabled", false)

        case 4:
            setPref("NSScrollAnimationEnabled", value: kCFBooleanFalse, domain: globalDomain)
            CFPreferencesAppSynchronize(globalDomain)
            return ("Step 4: Smooth scroll animations disabled", false)

        case 5:
            setPref("expose-animation-duration", value: NSNumber(value: 0.0), domain: dockDomain)
            setPref("autohide-time-modifier", value: NSNumber(value: 0.0), domain: dockDomain)
            setPref("mineffect", value: "scale" as CFString, domain: dockDomain)
            CFPreferencesAppSynchronize(dockDomain)
            if !deferDockRestart { restartDock() }
            return ("Step 5: Dock & Mission Control animations minimized", true)

        case 6:
            setPref("AppleShowScrollBars", value: "Always" as CFString, domain: globalDomain)
            CFPreferencesAppSynchronize(globalDomain)
            return ("Step 6: AppleShowScrollBars set to Always", false)

        case 7:
            let msg = applyWhiteWallpaperToPaperlike(targetDisplay: targetDisplay)
            return ("Step 7: \(msg)", false)

        case 8:
            setPref("AppleInterfaceStyle", value: nil, domain: globalDomain)
            setPref("AppleInterfaceStyleSwitchesAutomatically", value: kCFBooleanFalse, domain: globalDomain)
            CFPreferencesAppSynchronize(globalDomain)
            return ("Step 8: Light appearance applied", false)

        case 9...12:
            if let step = OptimizerCatalog.allSteps.first(where: { $0.number == number }) {
                return ("Step \(number) is guided: \(step.manualAction)", false)
            }
            return ("Unknown step \(number)", false)

        default:
            return ("Step \(number) out of range (valid: 1..12)", false)
        }
    }

    func revert(config: inout AppConfig, targetDisplay: DisplayInfo? = nil) -> [String] {
        let resolved = targetDisplay ?? CoordinateMapper.resolveTargetDisplay(preferredKey: config.targetDisplayKey, displays: DisplayManager.onlineDisplays())
        var log: [String] = []
        config.disableDitherOnPaperlike = false

        let ditherRes = setPaperlikeDithering(disabled: false, targetDisplay: resolved)
        log.append(ditherRes.message)

        guard let backup = backupStore.load() else {
            log.append("No saved defaults backup found at \(backupStore.url.path); only GPU dithering was re-enabled.")
            return log
        }

        for (key, orig) in backup.globalDefaults {
            setPref(key, value: decodeDefaultValue(orig), domain: globalDomain)
        }
        CFPreferencesAppSynchronize(globalDomain)
        log.append("Restored \(backup.globalDefaults.count) global preference(s)")

        if !backup.dockDefaults.isEmpty {
            for (key, orig) in backup.dockDefaults {
                setPref(key, value: decodeDefaultValue(orig), domain: dockDomain)
            }
            CFPreferencesAppSynchronize(dockDomain)
            restartDock()
            log.append("Restored \(backup.dockDefaults.count) Dock preference(s)")
        }

        var wallpaperPending = false
        if let prevPath = backup.paperlikePreviousWallpaperURL {
            let candidate = URL(string: prevPath) ?? URL(fileURLWithPath: prevPath)
            if candidate.isFileURL,
               let screen = findTargetScreen(targetDisplay: resolved, fallbackName: backup.paperlikeScreenKey) {
                do {
                    try NSWorkspace.shared.setDesktopImageURL(candidate, for: screen, options: [:])
                    log.append("Restored previous wallpaper on \(screen.localizedName)")
                } catch {
                    wallpaperPending = true
                    log.append("Could not restore wallpaper on \(screen.localizedName): \(error.localizedDescription)")
                }
            } else if candidate.isFileURL {
                wallpaperPending = true
                log.append("Target display disconnected; keeping backup so wallpaper can be restored once reconnected")
            }
        }

        if !wallpaperPending {
            try? backupStore.clear()
            log.append("Cleared optimizer backup")
        }
        return log
    }

    // MARK: - Target Display Framebuffer Dither Control

    enum DitherState {
        case disabled
        case enabled
        case noPaperlikeConnected
    }

    func readPaperlikeDitherState(targetDisplay: DisplayInfo? = nil) -> DitherState {
        var foundCount = 0
        var allDisabled = true

        forEachTargetFramebuffer(targetDisplay: targetDisplay) { svc, _ in
            foundCount += 1
            let prop = IORegistryEntryCreateCFProperty(svc, "enableDither" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            let enabled = (prop as? Bool) ?? true
            if enabled {
                allDisabled = false
            }
        }
        guard foundCount > 0 else { return .noPaperlikeConnected }
        return allDisabled ? .disabled : .enabled
    }

    @discardableResult
    func setPaperlikeDithering(disabled: Bool, targetDisplay: DisplayInfo? = nil) -> (updatedCount: Int, message: String) {
        let targetName = targetDisplay?.name ?? "target display"
        var updated = 0
        var lastError: IOReturn = kIOReturnSuccess

        forEachTargetFramebuffer(targetDisplay: targetDisplay) { svc, _ in
            let kr1 = IORegistryEntrySetCFProperty(svc, "enableDither" as CFString, disabled ? kCFBooleanFalse! : kCFBooleanTrue!)
            _ = IORegistryEntrySetCFProperty(svc, "uniformity2D" as CFString, disabled ? kCFBooleanFalse! : kCFBooleanTrue!)
            if kr1 == kIOReturnSuccess {
                updated += 1
            } else {
                lastError = kr1
            }
        }

        if updated > 0 {
            return (updated, "Step 1: Set enableDither=\(!disabled) on \(updated) \(targetName) framebuffer(s)")
        }
        if lastError != kIOReturnSuccess {
            return (0, "Step 1: Failed setting enableDither on \(targetName) (0x\(String(UInt32(bitPattern: lastError), radix: 16)))")
        }
        return (0, "Step 1: No external framebuffer connected; setting saved for auto-apply when plugged in")
    }

    private func forEachTargetFramebuffer(targetDisplay: DisplayInfo?, _ body: (io_service_t, NSDictionary) -> Void) {
        let resolved = targetDisplay ?? CoordinateMapper.bestAutoDisplay(from: DisplayManager.onlineDisplays())
        let einkKeywords = ["paperlike", "dasung", "pl103", "13k", "mira", "boox", "bigme", "b13", "b251", "modos", "waveshare", "e-ink", "eink", "epaper"]

        func scanPass(mode: Int) -> Bool {
            // mode 0 = exact target display match, mode 1 = known E-Ink keywords, mode 2 = any external non-builtin
            for className in ["IOMobileFramebuffer", "IOMobileFramebufferAP"] {
                var iter: io_iterator_t = 0
                guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iter) == KERN_SUCCESS else {
                    continue
                }
                defer { IOObjectRelease(iter) }

                var matchedAny = false
                while case let svc = IOIteratorNext(iter), svc != 0 {
                    defer { IOObjectRelease(svc) }
                    guard let attrs = IORegistryEntryCreateCFProperty(svc, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSDictionary,
                          let prod = attrs["ProductAttributes"] as? NSDictionary else {
                        continue
                    }
                    let name = (prod["ProductName"] as? String ?? "").lowercased()
                    let mfg = (prod["ManufacturerID"] as? String ?? "").uppercased()
                    let serial = (prod["SerialNumber"] as? NSNumber)?.uint32Value ?? 0
                    let pid = (prod["ProductID"] as? NSNumber)?.uint32Value ?? 0
                    let isExternalProp = (IORegistryEntryCreateCFProperty(svc, "External" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool)
                        ?? (attrs["External"] as? Bool)
                    let looksBuiltin = (isExternalProp == false) || (mfg == "APP" && (name.contains("color lcd") || name.contains("built-in")))

                    let matches: Bool
                    switch mode {
                    case 0:
                        guard let t = resolved else { matches = false; break }
                        if t.isBuiltin {
                            matches = looksBuiltin || name.contains("color lcd") || name.contains("built-in")
                        } else if !looksBuiltin {
                            let targetLower = t.name.lowercased()
                            let serialMatch = t.serialNumber != 0 && serial == t.serialNumber
                            let modelMatch = t.modelID != 0 && pid == t.modelID && !name.isEmpty
                            let nameMatch = !name.isEmpty && (name == targetLower || targetLower.contains(name) || name.contains(targetLower))
                            matches = serialMatch || modelMatch || nameMatch
                        } else {
                            matches = false
                        }
                    case 1:
                        matches = !looksBuiltin && (mfg == "DSC" || einkKeywords.contains(where: { name.contains($0) }))
                    default:
                        guard let t = resolved, !t.isBuiltin else { matches = false; break }
                        matches = !looksBuiltin && !name.isEmpty
                    }

                    if matches {
                        matchedAny = true
                        body(svc, attrs)
                    }
                }
                if matchedAny { return true }
            }
            return false
        }

        if resolved != nil && scanPass(mode: 0) { return }
        if resolved?.isBuiltin != true && scanPass(mode: 1) { return }
        _ = scanPass(mode: 2)
    }

    // MARK: - Target-Only White Wallpaper

    func applyWhiteWallpaperToPaperlike(targetDisplay: DisplayInfo? = nil) -> String {
        guard let screen = findTargetScreen(targetDisplay: targetDisplay) else {
            return "No external display connected (main built-in display wallpaper left unchanged)"
        }
        guard let pngURL = ensureWhiteWallpaperPNG() else {
            return "Could not create pure white PNG asset"
        }
        do {
            try NSWorkspace.shared.setDesktopImageURL(pngURL, for: screen, options: [
                .imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue,
                .allowClipping: false,
            ])
            return "Set pure #FFFFFF wallpaper on \(screen.localizedName)"
        } catch {
            return "Failed setting wallpaper on \(screen.localizedName): \(error.localizedDescription)"
        }
    }

    private func findTargetScreen(targetDisplay: DisplayInfo? = nil, fallbackName: String? = nil) -> NSScreen? {
        if let fallbackName, !fallbackName.isEmpty,
           let byName = NSScreen.screens.first(where: { $0.localizedName == fallbackName }) {
            return byName
        }
        let displays = DisplayManager.onlineDisplays()
        let resolved = targetDisplay ?? CoordinateMapper.bestAutoDisplay(from: displays)
        if let target = resolved, !target.isBuiltin,
           let screen = NSScreen.screens.first(where: {
               ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == target.id
           }) {
            return screen
        }
        if let target = resolved, targetDisplay != nil,
           let screen = NSScreen.screens.first(where: {
               ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == target.id
           }) {
            return screen
        }
        return nil
    }

    private func whiteWallpaperURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("DasungTouch", isDirectory: true)
            .appendingPathComponent("paperlike-white.png", isDirectory: false)
    }

    private func ensureWhiteWallpaperPNG() -> URL? {
        guard let url = whiteWallpaperURL() else { return nil }
        if FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let size = 64
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: size,
            pixelsHigh: size,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: size, height: size).fill()
        NSGraphicsContext.restoreGraphicsState()

        guard let pngData = rep.representation(using: .png, properties: [:]) else { return nil }
        do {
            try pngData.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    // MARK: - System Settings Deep Links

    static func openAccessibilityDisplaySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.universalaccess?Seeing_Display") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openDisplaySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Backup & CFPreferences Helpers

    private func captureBackupIfNeeded(targetDisplay: DisplayInfo? = nil) {
        try? backupStore.saveOriginalIfAbsent {
            var globals: [String: OptionalStringDefault] = [:]
            for k in managedGlobalKeys {
                globals[k] = encodeDefaultValue(copyPref(k, domain: globalDomain))
            }
            var docks: [String: OptionalStringDefault] = [:]
            for k in managedDockKeys {
                docks[k] = encodeDefaultValue(copyPref(k, domain: dockDomain))
            }
            let targetScreen = findTargetScreen(targetDisplay: targetDisplay)
            let prevWall = targetScreen.flatMap { NSWorkspace.shared.desktopImageURL(for: $0)?.absoluteString }
            let screenKey = targetScreen?.localizedName
            return OptimizerBackup(
                globalDefaults: globals,
                dockDefaults: docks,
                paperlikeScreenKey: screenKey,
                paperlikePreviousWallpaperURL: prevWall
            )
        }
    }

    private func copyPref(_ key: String, domain: CFString) -> Any? {
        if domain == globalDomain {
            return CFPreferencesCopyValue(key as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        return CFPreferencesCopyAppValue(key as CFString, domain)
    }

    private func setPref(_ key: String, value: CFPropertyList?, domain: CFString) {
        if domain == globalDomain {
            CFPreferencesSetValue(key as CFString, value, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        } else {
            CFPreferencesSetAppValue(key as CFString, value, domain)
            CFPreferencesAppSynchronize(domain)
        }
    }

    private func boolPref(_ key: String, domain: CFString) -> Bool? {
        guard let raw = copyPref(key, domain: domain) else { return nil }
        if let b = raw as? Bool { return b }
        if let n = raw as? NSNumber { return n.boolValue }
        return nil
    }

    private func encodeDefaultValue(_ value: Any?) -> OptionalStringDefault {
        guard let value else { return .absent }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return OptionalStringDefault(existed: true, value: "bool:\(num.boolValue ? "1" : "0")")
            }
            let objCType = String(cString: num.objCType)
            if objCType == "d" || objCType == "f" {
                return OptionalStringDefault(existed: true, value: "double:\(num.doubleValue)")
            }
            return OptionalStringDefault(existed: true, value: "int:\(num.intValue)")
        }
        if let str = value as? String {
            return OptionalStringDefault(existed: true, value: "str:\(str)")
        }
        return OptionalStringDefault(existed: true, value: "str:\(value)")
    }

    private func decodeDefaultValue(_ encoded: OptionalStringDefault) -> CFPropertyList? {
        guard encoded.existed, let raw = encoded.value else { return nil }
        if raw.hasPrefix("bool:") {
            return raw.dropFirst(5) == "1" ? kCFBooleanTrue : kCFBooleanFalse
        }
        if raw.hasPrefix("double:"), let d = Double(raw.dropFirst(7)) {
            return NSNumber(value: d)
        }
        if raw.hasPrefix("int:"), let i = Int(raw.dropFirst(4)) {
            return NSNumber(value: i)
        }
        if raw.hasPrefix("str:") {
            return String(raw.dropFirst(4)) as CFString
        }
        return raw as CFString
    }

    private func restartDock() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        task.arguments = ["Dock"]
        try? task.run()
    }
}
