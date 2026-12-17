import AppKit
import CoreGraphics
import Darwin
import DasungTouchCore
import Foundation
import ServiceManagement

/// Menu-bar daemon coordinating HID/USB backends, calibration/pairing overlays,
/// gesture recognition, and synthetic Quartz event injection.
final class MenuBarController: NSObject, NSMenuDelegate, NSApplicationDelegate {
    private let configStore = ConfigStore()
    private var config: AppConfig
    private let displayManager = DisplayManager()
    private let hidBackend = HIDTouchBackend()
    private let rawUSBBackend = RawUSBBackend()
    private let eventInjector = EventInjector()
    private let overlayManager = OverlayManager()
    private let optimizer = EinkOptimizer()
    private let panelController = UnifiedPanelController()

    private var engines: [String: GestureEngine] = [:]
    private var engineProfileKeys: [String: String] = [:]
    private var displays: [DisplayInfo] = []
    private var connectedHID: [ConnectedHIDDevice] = []
    private var activeProfileKey: String?
    private var tickTimer: Timer?
    private var rawScanTimer: Timer?
    private var statusItem: NSStatusItem!
    private lazy var tweinkWindow = TweinkWindowController()

    private let logLock = NSLock()
    private let logQueue = DispatchQueue(label: "local.dasungtouch.log", qos: .utility)
    private var logRing: [String] = []
    private let maxLogRingLines = 200
    private let maxLogFileBytes: Int64 = 1_048_576
    private let isoFormatter = ISO8601DateFormatter()
    private let logURL: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/DasungTouch.log", isDirectory: false)
    private var workspaceObservers: [NSObjectProtocol] = []

    override init() {
        self.config = configStore.load()
        super.init()
        seedLogRingFromDisk()
    }

    deinit {
        removeWorkspaceObservers()
    }

    func start(openWindow: Bool = true) {
        NSApp.delegate = self
        NSApp.setActivationPolicy(openWindow ? .regular : .accessory)
        setupStatusItem()

        tweinkWindow.onAction = { [weak self] action, payload in
            self?.handleWindowAction(action, payload: payload)
        }

        displays = DisplayManager.onlineDisplays()
        displayManager.onDisplaysChanged = { [weak self] updated in
            guard let self else { return }
            self.displays = updated
            if self.overlayManager.isWizardActive,
               let calID = self.overlayManager.activeCalibrationDisplayID,
               !updated.contains(where: { $0.id == calID }) {
                self.overlayManager.cancelModalWizard()
                self.appendLog("Canceled calibration wizard because target display disconnected")
            }
            let target = self.currentTargetDisplay()
            if self.config.disableDitherOnPaperlike {
                self.optimizer.setPaperlikeDithering(disabled: true, targetDisplay: target)
            }
            self.refreshMenuIcon()
            self.pushStateToWindow()
        }
        displayManager.startObserving()
        let initialTarget = currentTargetDisplay()
        if config.disableDitherOnPaperlike {
            optimizer.setPaperlikeDithering(disabled: true, targetDisplay: initialTarget)
        }

        panelController.onLog = { [weak self] line in self?.appendLog(line) }
        panelController.onStateChanged = { [weak self] _ in self?.pushStateToWindow() }
        panelController.start()

        hidBackend.onLog = { [weak self] line in self?.appendLog(line) }
        rawUSBBackend.onLog = { [weak self] line in self?.appendLog(line) }

        hidBackend.shouldSeizeDevice = { [weak self] usbID, serial, kind in
            guard let self, self.config.enabled else { return false }
            let profile = self.findOrCreateProfile(usbID: usbID, serial: serial, name: usbID.description)
            if profile.ignored { return false }
            return kind == .multiTouchHID || (kind == .singleTouchAbsoluteMouse && profile.displayKey != nil)
        }

        hidBackend.isDriverEnabled = config.enabled

        hidBackend.onDevicesChanged = { [weak self] devs in
            guard let self else { return }
            self.connectedHID = devs
            let activeKeys = Set(devs.map(\.key))
            for key in Array(self.engines.keys) where !key.hasPrefix("raw:") && !activeKeys.contains(key) {
                if let eng = self.engines.removeValue(forKey: key) {
                    for ev in eng.abortAndReset() {
                        self.eventInjector.post(ev) { [weak self] msg in self?.appendLog(msg) }
                    }
                }
                self.engineProfileKeys.removeValue(forKey: key)
            }
            self.updateTickTimerState()
            self.refreshMenuIcon()
            self.pushStateToWindow()
        }

        hidBackend.onFrame = { [weak self] key, usbID, serial, name, _, frame, _ in
            self?.handleTouchFrame(deviceKey: key, usbID: usbID, serial: serial, name: name, frame: frame)
        }

        rawUSBBackend.onFrame = { [weak self] key, usbID, serial, name, frame in
            self?.handleTouchFrame(deviceKey: key, usbID: usbID, serial: serial, name: name, frame: frame)
        }

        hidBackend.start()
        rawUSBBackend.scanKnownRawDevices()
        hidBackend.refreshSeizeStates()
        installWorkspaceObservers()

        rawScanTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.rawUSBBackend.scanKnownRawDevices()
        }
        rawScanTimer?.tolerance = 0.5
        appendLog("tweink started (v1.2.0, universal E-Ink & USB-C touch driver)")
        refreshMenuIcon()
        pushStateToWindow()
        if openWindow {
            openTweinkWindow()
        }
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        refreshMenuIcon()
    }

    private func refreshMenuIcon() {
        guard let button = statusItem?.button else { return }
        let hasTouch = !connectedHID.isEmpty
        let symbolName = (config.enabled && hasTouch) ? "hand.tap.fill" : "hand.tap"
        button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "DasungTouch")
    }

    private func handleTouchFrame(
        deviceKey: String,
        usbID: USBID,
        serial: String,
        name: String,
        frame: TouchFrame
    ) {
        let profile = findOrCreateProfile(usbID: usbID, serial: serial, name: name)
        activeProfileKey = profile.key
        engineProfileKeys[deviceKey] = profile.key
        guard config.enabled, !profile.ignored else { return }

        let targetDisplay = DisplayManager.resolveDisplay(for: profile, displays: displays)
        if overlayManager.isWizardActive {
            _ = overlayManager.handleWizardFrame(contacts: frame.contacts, display: targetDisplay)
            return
        }

        guard let display = targetDisplay else { return }
        let engine = engines[deviceKey] ?? {
            let e = GestureEngine()
            engines[deviceKey] = e
            return e
        }()

        let asleep = DisplayManager.isAsleep(display.id)
        let events = engine.process(
            frame: frame,
            display: display,
            profile: profile,
            config: config,
            displayAsleep: asleep
        )

        var ringPt: CGPoint?
        var ringProg = 0.0
        for ev in events {
            switch ev {
            case .feedbackRing(let pt, let prog):
                ringPt = pt
                ringProg = prog
            default:
                eventInjector.post(ev) { [weak self] msg in self?.appendLog(msg) }
            }
        }

        let debugPts = config.debugOverlayEnabled
            ? frame.contacts.filter(\.tip).map {
                CoordinateMapper.mapToDisplay(nx: $0.x, ny: $0.y, profile: profile, display: display)
            }
            : []
        overlayManager.updateFeedback(
            ringAtQuartz: ringPt,
            progress: ringProg,
            debugQuartzPoints: debugPts,
            showDebug: config.debugOverlayEnabled
        )

        if tweinkWindow.isVisible {
            let contacts = frame.contacts.map { c in
                let sx = profile.swapXY ? c.y : c.x
                let sy = profile.swapXY ? c.x : c.y
                return TweinkContactDTO(id: c.id, x: sx, y: sy, tip: c.tip)
            }
            tweinkWindow.pushTouchFrame(TweinkTouchFrameDTO(contacts: contacts))
        }

        updateTickTimerState()
    }

    private func updateTickTimerState() {
        let shouldRun = config.enabled
            && !overlayManager.isWizardActive
            && engines.values.contains(where: \.needsTick)
        if shouldRun {
            if tickTimer == nil {
                let timer = Timer.scheduledTimer(withTimeInterval: 0.016, repeats: true) { [weak self] _ in
                    self?.handleTick()
                }
                timer.tolerance = 0.002
                tickTimer = timer
            }
        } else {
            tickTimer?.invalidate()
            tickTimer = nil
        }
    }

    private func abortAllEngines() {
        for engine in engines.values {
            for ev in engine.abortAndReset() {
                eventInjector.post(ev) { [weak self] msg in self?.appendLog(msg) }
            }
        }
        overlayManager.updateFeedback(ringAtQuartz: nil, progress: 0, debugQuartzPoints: [], showDebug: false)
        updateTickTimerState()
    }

    private func installWorkspaceObservers() {
        removeWorkspaceObservers()
        let nc = NSWorkspace.shared.notificationCenter
        let sleepNames: [Notification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
        ]
        let wakeNames: [Notification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
        ]
        for name in sleepNames {
            workspaceObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.handleSystemSleep()
            })
        }
        for name in wakeNames {
            workspaceObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.handleSystemWake()
            })
        }
    }

    private func removeWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            nc.removeObserver(obs)
        }
        workspaceObservers.removeAll()
    }

    private func handleSystemSleep() {
        hidBackend.setSleeping(true)
        abortAllEngines()
        appendLog("System/display sleep: paused HID polling and aborted active gestures")
    }

    private func handleSystemWake() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self else { return }
            self.hidBackend.setSleeping(false)
            self.displays = DisplayManager.onlineDisplays()
            let target = self.currentTargetDisplay()
            if self.config.disableDitherOnPaperlike {
                self.optimizer.setPaperlikeDithering(disabled: true, targetDisplay: target)
            }
            self.refreshMenuIcon()
            self.pushStateToWindow()
            self.appendLog("System/display wake: restored display dithering state")
        }
    }

    private func handleTick() {
        guard config.enabled, !overlayManager.isWizardActive else {
            updateTickTimerState()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let activeProfile = currentActiveProfile()

        var ringPt: CGPoint?
        var ringProg = 0.0
        var anyRing = false

        for (deviceKey, engine) in engines {
            guard engine.needsTick else { continue }
            let profile = engineProfileKeys[deviceKey].flatMap { config.profiles[$0] } ?? activeProfile
            let events = engine.tick(now: now, profile: profile, config: config)
            for ev in events {
                switch ev {
                case .feedbackRing(let pt, let prog):
                    ringPt = pt
                    ringProg = prog
                    anyRing = true
                default:
                    eventInjector.post(ev) { [weak self] msg in self?.appendLog(msg) }
                }
            }
        }

        if anyRing {
            overlayManager.updateFeedback(
                ringAtQuartz: ringPt,
                progress: ringProg,
                debugQuartzPoints: [],
                showDebug: config.debugOverlayEnabled
            )
        }
        updateTickTimerState()
    }

    private func profileKey(usbID: USBID, serial: String) -> String {
        serial.isEmpty ? usbID.description : "\(usbID.description)#\(serial)"
    }

    private func findOrCreateProfile(usbID: USBID, serial: String, name: String) -> DeviceProfile {
        let key = profileKey(usbID: usbID, serial: serial)
        if let existing = config.profiles[key] {
            return existing
        }
        let autoDisp = CoordinateMapper.bestAutoDisplay(from: displays)
        let autoExternalKey = (autoDisp?.isBuiltin == false) ? autoDisp?.key : nil
        let profile = DeviceProfile(
            key: key,
            name: name,
            vid: usbID.vid,
            pid: usbID.pid,
            serial: serial,
            displayKey: autoExternalKey,
            interactionMode: .tabletScroll
        )
        config.profiles[key] = profile
        saveConfig()
        return profile
    }

    private func currentActiveProfile() -> DeviceProfile {
        if let key = activeProfileKey, key != "default", let p = config.profiles[key] {
            return p
        }
        if let firstDev = connectedHID.first {
            return findOrCreateProfile(usbID: firstDev.usbID, serial: firstDev.serial, name: firstDev.productName)
        }
        if let saved = config.profiles.values
            .filter({ $0.key != "default" })
            .sorted(by: { $0.key < $1.key })
            .first {
            return saved
        }
        return DeviceProfile(key: "default", name: "Generic USB-C Touch", vid: 0x1A86, pid: 0xE5E3)
    }

    private func targetPreferenceKey() -> String? {
        if let k = config.targetDisplayKey, !k.isEmpty { return k }
        let pKey = currentActiveProfile().displayKey
        return (pKey?.isEmpty == false) ? pKey : nil
    }

    private func currentTargetDisplay() -> DisplayInfo? {
        CoordinateMapper.resolveTargetDisplay(preferredKey: targetPreferenceKey(), displays: displays)
    }

    @discardableResult
    private func triggerHardwareClear() -> String {
        if panelController.triggerRefresh() {
            return "Sent \(panelController.activeDriverLabel) ghost-clear"
        }
        return "No hardware serial/HID E-Ink panel connected"
    }

    private func updateCurrentProfile(_ mutate: (inout DeviceProfile) -> Void) {
        var profile = currentActiveProfile()
        if profile.key != "default" {
            mutate(&profile)
            activeProfileKey = profile.key
            config.profiles[profile.key] = profile
        }
        saveConfig()
        hidBackend.refreshSeizeStates()
        refreshMenuIcon()
        pushStateToWindow()
    }

    private func saveConfig() {
        do {
            try configStore.save(config)
        } catch {
            appendLog("Failed saving config: \(error.localizedDescription)")
        }
    }

    // MARK: - NSApplicationDelegate

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openTweinkWindow()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        shutdownSubsystems()
    }

    private func shutdownSubsystems() {
        removeWorkspaceObservers()
        abortAllEngines()
        panelController.stop()
        tickTimer?.invalidate()
        tickTimer = nil
        rawScanTimer?.invalidate()
        rawScanTimer = nil
        hidBackend.stop()
        rawUSBBackend.stop()
        displayManager.stopObserving()
    }

    // MARK: - Tweink Window Bridge

    private func pushStateToWindow() {
        tweinkWindow.pushState(buildTweinkState())
    }

    private func buildTweinkState() -> TweinkStatePayload {
        displays = DisplayManager.onlineDisplays()
        let active = currentActiveProfile()
        let targetDisp = currentTargetDisplay()
        let prefKey = targetPreferenceKey() ?? ""

        let devDTOs: [TweinkDeviceDTO] = connectedHID.map { d in
            let hsDesc: String
            if let hs = d.handshakeResult {
                var parts: [String] = []
                if let maxC = hs.contactCountMax {
                    parts.append("Feature 0x02 (max=\(maxC))")
                }
                if let thqa = hs.thqaBytesRead {
                    parts.append("Feature 0x03 (\(thqa)B)")
                }
                hsDesc = parts.isEmpty ? "Multitouch mode (\(hs.steps.count) steps)" : parts.joined(separator: " + ")
            } else if d.kind == .singleTouchAbsoluteMouse {
                hsDesc = "Absolute pointer fallback"
            } else {
                hsDesc = "HID descriptor \(d.parsedDescriptor?.rawBytes.count ?? 0)B"
            }
            return TweinkDeviceDTO(
                key: d.key,
                productName: d.productName,
                vidPid: d.usbID.description,
                isSeized: d.isSeized,
                handshakeSummary: hsDesc
            )
        }

        let dispDTOs: [TweinkDisplayDTO] = displays.map { d in
            TweinkDisplayDTO(
                key: d.key,
                name: d.name,
                boundsWidth: Int(d.bounds.width),
                boundsHeight: Int(d.bounds.height),
                pixelWidth: d.pixelWidth,
                pixelHeight: d.pixelHeight,
                rotationDegrees: d.rotationDegrees,
                isPaperlike: CoordinateMapper.scorePaperlike103(d) >= 100,
                isEink: CoordinateMapper.isKnownEinkDisplay(d),
                isBuiltin: d.isBuiltin,
                isTarget: d.id == targetDisp?.id
            )
        }

        let audit = optimizer.audit(targetDisplay: targetDisp, displays: displays)
        let stepDTOs: [TweinkOptimizerStepDTO] = audit.reports.map { r in
            let stateCode: String
            switch r.state {
            case .applied: stateCode = "applied"
            case .notApplied: stateCode = "notApplied"
            case .guided: stateCode = "guided"
            case .unavailable: stateCode = "unavailable"
            }
            return TweinkOptimizerStepDTO(
                id: r.step.id,
                number: r.step.number,
                title: r.step.title,
                category: r.step.category.label,
                kind: r.step.kind.rawValue,
                state: stateCode,
                whyItMatters: r.step.whyItMatters,
                currentDetail: r.currentDetail
            )
        }

        let cal = active.calibration
        let profileDTO = TweinkProfileDTO(
            key: active.key,
            name: active.name,
            interactionMode: active.interactionMode.rawValue,
            displayKey: prefKey,
            flipX: active.flipX,
            flipY: active.flipY,
            swapXY: active.swapXY,
            naturalScroll: active.naturalScroll,
            calibration: TweinkCalibrationDTO(
                scaleX: cal.a,
                scaleY: cal.d,
                offsetX: cal.tx,
                offsetY: cal.ty,
                isIdentity: cal.isIdentity
            )
        )

        let pState = panelController.state
        let activeKind = panelController.activeKind
        let contrastRange = panelController.contrastRange
        let hasFL = activeKind == .dasungCH340 ? pState.hasFrontLight : (activeKind == .booxMiraHID)
        let panelDTO = TweinkPanelDTO(
            connected: pState.connected,
            hardwareConnected: panelController.isHardwareConnected,
            transport: activeKind.rawValue,
            driverLabel: panelController.activeDriverLabel,
            portPath: pState.portPath ?? "",
            mcuVersion: pState.controllerVersionString ?? (panelController.mira.isConnected ? "HID 0416:5020" : "none"),
            modelVersion: Int(pState.modelVersion ?? 3),
            displayMode: panelController.activeDisplayMode ?? 2,
            contrast: panelController.activeContrast ?? contrastRange.lowerBound,
            contrastMin: contrastRange.lowerBound,
            contrastMax: contrastRange.upperBound,
            frontLight: panelController.activeFrontLight?.name.lowercased() ?? "off",
            brightness: panelController.activeBrightness ?? 0,
            temperature: panelController.activeTemperature ?? 70,
            hasFrontLight: hasFL,
            miraConnected: panelController.mira.isConnected,
            modes: panelController.availableModes.map { TweinkPanelModeDTO(id: $0.id, name: $0.name) }
        )

        let targetName = targetDisp?.name ?? "External / E-Ink Display"

        return TweinkStatePayload(
            enabled: config.enabled,
            targetDisplayKey: prefKey,
            targetDisplayName: targetName,
            disableDitherOnPaperlike: config.disableDitherOnPaperlike,
            pinchZoomEnabled: config.pinchZoomEnabled,
            threeFingerSwipesEnabled: config.threeFingerSwipesEnabled,
            scrollMomentumEnabled: config.scrollMomentumEnabled,
            debugOverlayEnabled: config.debugOverlayEnabled,
            loginItemEnabled: SMAppService.mainApp.status == .enabled,
            inputMonitoringGranted: HIDTouchBackend.hasInputMonitoringPermission(),
            accessibilityGranted: HIDTouchBackend.hasAccessibilityPermission(prompt: false),
            profile: profileDTO,
            devices: devDTOs,
            displays: dispDTOs,
            optimizer: TweinkOptimizerDTO(
                appliedCount: audit.appliedCount,
                totalCount: audit.totalTrackedCount,
                hasBackup: audit.hasBackup,
                steps: stepDTOs
            ),
            panel: panelDTO,
            panelProfiles: panelController.profiles.map { "\($0.name) (\($0.kind.rawValue))" },
            logs: tailLogs(limit: 80)
        )
    }

    private func tailLogs(limit: Int) -> [String] {
        logLock.withLock {
            if logRing.isEmpty {
                return ["No log entries yet at \(logURL.path)"]
            }
            return Array(logRing.suffix(limit))
        }
    }

    private func seedLogRingFromDisk() {
        let fd = open(logURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0 else { return }
        let readLen = Int(min(st.st_size, 32_768))
        if st.st_size > Int64(readLen) {
            _ = lseek(fd, st.st_size - Int64(readLen), SEEK_SET)
        }
        var buf = [UInt8](repeating: 0, count: readLen)
        let n = read(fd, &buf, readLen)
        guard n > 0, let text = String(bytes: buf[0..<n], encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        logLock.withLock {
            logRing = Array(lines.suffix(maxLogRingLines))
        }
    }

    private func handleWindowAction(_ action: String, payload: [String: Any]) {
        switch action {
        case "requestState":
            pushStateToWindow()
        case "toggleEnabled":
            toggleEnabled()
        case "setMode":
            if let raw = payload["mode"] as? String, let mode = InteractionMode(rawValue: raw) {
                updateCurrentProfile { $0.interactionMode = mode }
            }
        case "setDisplay":
            let key = payload["displayKey"] as? String ?? ""
            config.targetDisplayKey = key.isEmpty ? nil : key
            updateCurrentProfile { $0.displayKey = key.isEmpty ? nil : key }
            let target = currentTargetDisplay()
            if config.disableDitherOnPaperlike {
                optimizer.setPaperlikeDithering(disabled: true, targetDisplay: target)
            }
            pushStateToWindow()
            tweinkWindow.pushToast("Target display set to \(target?.name ?? "Auto")")
        case "toggleFlipX":
            toggleFlipX()
        case "toggleFlipY":
            toggleFlipY()
        case "toggleSwapXY":
            toggleSwapXY()
        case "toggleNaturalScroll":
            toggleNaturalScroll()
        case "togglePinchZoom":
            togglePinchZoom()
        case "toggleThreeFingerSwipes":
            toggleThreeFingerSwipes()
        case "toggleMomentum":
            toggleMomentum()
        case "toggleDebugOverlay":
            toggleDebugOverlay()
        case "startPairing":
            startPairing()
        case "startCalibration":
            startCalibration()
        case "resetCalibration":
            resetCalibration()
            tweinkWindow.pushToast("Calibration reset to identity")
        case "togglePaperlikeDither":
            togglePaperlikeDither()
            tweinkWindow.pushToast(config.disableDitherOnPaperlike ? "Target display GPU dithering disabled" : "Target display GPU dithering enabled")
        case "applyEinkPreset":
            applyEinkPreset()
            tweinkWindow.pushToast("Applied E-Ink preset (Steps 1 to 8) with backup")
        case "applyOptimizerStep":
            if let stepNum = payload["step"] as? Int {
                let target = currentTargetDisplay()
                let msg = withLocalConfigCopy { optimizer.applyStep(stepNum, config: &$0, targetDisplay: target) }
                saveConfig()
                appendLog(msg)
                pushStateToWindow()
                tweinkWindow.pushToast(msg)
            }
        case "applyWhiteWallpaper":
            applyPaperlikeWhiteWallpaper()
            tweinkWindow.pushToast("Applied pure white wallpaper to \(currentTargetDisplay()?.name ?? "target display")")
        case "revertEinkPreset":
            revertEinkPreset()
            tweinkWindow.pushToast("Restored original macOS defaults from backup")
        case "openSettings":
            let target = payload["target"] as? String ?? ""
            switch target {
            case "accessibilityDisplay": openAccessibilityDisplay()
            case "displays": openDisplaysSettings()
            case "inputMonitoring": openInputMonitoring()
            case "accessibility": openAccessibility()
            default: break
            }
        case "panelSetMode":
            if let modeNum = (payload["mode"] as? NSNumber)?.intValue {
                panelController.setMode(UInt8(clamping: modeNum), force: true)
                tweinkWindow.pushToast("Hardware refresh mode updated")
            }
        case "panelCycleMode":
            panelController.cycleMode()
            tweinkWindow.pushToast("Cycled panel hardware mode")
        case "panelSetContrast":
            if let val = (payload["contrast"] as? NSNumber)?.intValue {
                panelController.setContrast(val)
            }
        case "panelStepContrast":
            if let delta = (payload["delta"] as? NSNumber)?.intValue {
                panelController.stepContrast(delta)
            }
        case "panelClear":
            let msg = triggerHardwareClear()
            tweinkWindow.pushToast(msg)
        case "panelSetFrontLight":
            if let raw = payload["frontLight"] as? String,
               let fl = DasungFrontLight.allCases.first(where: { $0.name.lowercased() == raw.lowercased() }) {
                panelController.setFrontLight(fl)
            }
        case "panelSetBrightness":
            if let v = (payload["brightness"] as? NSNumber)?.intValue {
                panelController.setBrightness(v)
            }
        case "panelSetTemperature":
            if let v = (payload["temperature"] as? NSNumber)?.intValue {
                panelController.setTemperature(v)
            }
        case "exportSupportBundle":
            exportSupportBundleFromUI()
        case "toggleLoginItem":
            toggleLoginItem()
        case "openLog":
            openLog()
        default:
            appendLog("Unknown tweink window action: \(action)")
        }
    }

    // MARK: - NSMenuDelegate

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        displays = DisplayManager.onlineDisplays()

        let active = currentActiveProfile()
        let boundDisplay = DisplayManager.resolveDisplay(for: active, displays: displays)

        let statusTitle: String
        if connectedHID.isEmpty {
            statusTitle = "tweink: Waiting for USB touch / E-Ink device"
        } else {
            let names = connectedHID.map { "\($0.productName) (\($0.usbID))" }.joined(separator: ", ")
            statusTitle = "Connected: \(names)"
        }
        let statusItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusItem.isEnabled = false
        menu.addItem(statusItem)

        let openItem = NSMenuItem(title: "Open tweink…", action: #selector(openTweinkWindow), keyEquivalent: "o")
        openItem.target = self
        menu.addItem(openItem)

        let enabledItem = NSMenuItem(title: "Enable Touch Driver", action: #selector(toggleEnabled), keyEquivalent: "")
        enabledItem.target = self
        enabledItem.state = config.enabled ? .on : .off
        menu.addItem(enabledItem)

        menu.addItem(.separator())

        // Mode
        let modeHeader = NSMenuItem(title: "Interaction Mode", action: nil, keyEquivalent: "")
        modeHeader.isEnabled = false
        menu.addItem(modeHeader)

        for mode in InteractionMode.allCases {
            let item = NSMenuItem(title: "  \(mode.displayLabel)", action: #selector(selectMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = active.interactionMode == mode ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())

        // Target display
        let dispSubmenu = NSMenu()
        let autoItem = NSMenuItem(title: "Auto (Prefer E-Ink / External)", action: #selector(selectDisplay(_:)), keyEquivalent: "")
        autoItem.target = self
        autoItem.representedObject = ""
        let curPref = targetPreferenceKey()
        autoItem.state = (curPref == nil) ? .on : .off
        dispSubmenu.addItem(autoItem)
        dispSubmenu.addItem(.separator())
        for d in displays {
            let item = NSMenuItem(title: "\(d.name) (\(d.pixelWidth)×\(d.pixelHeight))", action: #selector(selectDisplay(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = d.key
            item.state = curPref == d.key ? .on : .off
            dispSubmenu.addItem(item)
        }
        let targetDisp = currentTargetDisplay() ?? boundDisplay
        let dispRoot = NSMenuItem(title: "Target Display: \(targetDisp?.name ?? "None")", action: nil, keyEquivalent: "")
        dispRoot.submenu = dispSubmenu
        menu.addItem(dispRoot)

        let pairItem = NSMenuItem(title: "Pair Touchscreen by Tap…", action: #selector(startPairing), keyEquivalent: "")
        pairItem.target = self
        menu.addItem(pairItem)

        let calItem = NSMenuItem(title: "4-Corner Calibration…", action: #selector(startCalibration), keyEquivalent: "")
        calItem.target = self
        menu.addItem(calItem)

        let resetCalItem = NSMenuItem(title: "Reset Calibration", action: #selector(resetCalibration), keyEquivalent: "")
        resetCalItem.target = self
        resetCalItem.isEnabled = !active.calibration.isIdentity
        menu.addItem(resetCalItem)

        menu.addItem(.separator())

        // Axis & Gestures submenu
        let optMenu = NSMenu()
        func addToggle(_ title: String, checked: Bool, action: Selector) {
            let m = NSMenuItem(title: title, action: action, keyEquivalent: "")
            m.target = self
            m.state = checked ? .on : .off
            optMenu.addItem(m)
        }
        addToggle("Flip X Axis", checked: active.flipX, action: #selector(toggleFlipX))
        addToggle("Flip Y Axis", checked: active.flipY, action: #selector(toggleFlipY))
        addToggle("Swap X / Y Axes", checked: active.swapXY, action: #selector(toggleSwapXY))
        addToggle("Natural Scroll", checked: active.naturalScroll, action: #selector(toggleNaturalScroll))
        optMenu.addItem(.separator())
        addToggle("Pinch to Zoom", checked: config.pinchZoomEnabled, action: #selector(togglePinchZoom))
        addToggle("3-Finger Swipes", checked: config.threeFingerSwipesEnabled, action: #selector(toggleThreeFingerSwipes))
        addToggle("Scroll Momentum", checked: config.scrollMomentumEnabled, action: #selector(toggleMomentum))
        addToggle("Debug Touch Overlay", checked: config.debugOverlayEnabled, action: #selector(toggleDebugOverlay))

        let optRoot = NSMenuItem(title: "Axes & Gestures", action: nil, keyEquivalent: "")
        optRoot.submenu = optMenu
        menu.addItem(optRoot)

        // E-Ink Optimizer submenu
        let audit = optimizer.audit(targetDisplay: currentTargetDisplay(), displays: displays)
        let einkMenu = NSMenu()
        let einkStatus = NSMenuItem(title: "Status: \(audit.appliedCount)/\(audit.totalTrackedCount) optimized", action: nil, keyEquivalent: "")
        einkStatus.isEnabled = false
        einkMenu.addItem(einkStatus)
        einkMenu.addItem(.separator())

        let ditherItem = NSMenuItem(title: "Disable GPU Dithering (Target Display)", action: #selector(togglePaperlikeDither), keyEquivalent: "")
        ditherItem.target = self
        ditherItem.state = config.disableDitherOnPaperlike ? .on : .off
        einkMenu.addItem(ditherItem)

        let applyOptItem = NSMenuItem(title: "Apply Recommended E-Ink Preset (Steps 1–8)", action: #selector(applyEinkPreset), keyEquivalent: "")
        applyOptItem.target = self
        einkMenu.addItem(applyOptItem)

        let whiteWallItem = NSMenuItem(title: "Set Pure White Wallpaper (Target Display)", action: #selector(applyPaperlikeWhiteWallpaper), keyEquivalent: "")
        whiteWallItem.target = self
        einkMenu.addItem(whiteWallItem)

        let revertOptItem = NSMenuItem(title: "Restore Original Mac Settings", action: #selector(revertEinkPreset), keyEquivalent: "")
        revertOptItem.target = self
        revertOptItem.isEnabled = optimizer.hasBackup
        einkMenu.addItem(revertOptItem)

        einkMenu.addItem(.separator())

        let axDispItem = NSMenuItem(title: "Open Accessibility Display (Contrast / Transparency / Motion)…", action: #selector(openAccessibilityDisplay), keyEquivalent: "")
        axDispItem.target = self
        einkMenu.addItem(axDispItem)

        let dispPrefItem = NSMenuItem(title: "Open Display Settings (True Tone / Night Shift / Scaling)…", action: #selector(openDisplaysSettings), keyEquivalent: "")
        dispPrefItem.target = self
        einkMenu.addItem(dispPrefItem)

        let einkRoot = NSMenuItem(title: "E-Ink Optimizer", action: nil, keyEquivalent: "")
        einkRoot.submenu = einkMenu
        menu.addItem(einkRoot)

        // Permissions
        let imGranted = HIDTouchBackend.hasInputMonitoringPermission()
        let axGranted = HIDTouchBackend.hasAccessibilityPermission(prompt: false)
        if !imGranted || !axGranted {
            menu.addItem(.separator())
            if !imGranted {
                let imItem = NSMenuItem(title: "Grant Input Monitoring Permission…", action: #selector(openInputMonitoring), keyEquivalent: "")
                imItem.target = self
                menu.addItem(imItem)
            }
            if !axGranted {
                let axItem = NSMenuItem(title: "Grant Accessibility Permission…", action: #selector(openAccessibility), keyEquivalent: "")
                axItem.target = self
                menu.addItem(axItem)
            }
        }

        menu.addItem(.separator())

        let loginItem = NSMenuItem(title: "Start at Login", action: #selector(toggleLoginItem), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(loginItem)

        let logItem = NSMenuItem(title: "Open Driver Log", action: #selector(openLog), keyEquivalent: "")
        logItem.target = self
        menu.addItem(logItem)

        let quitItem = NSMenuItem(title: "Quit tweink", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc func openTweinkWindow() {
        pushStateToWindow()
        tweinkWindow.showWindow()
    }

    // MARK: - Actions

    @objc private func toggleEnabled() {
        config.enabled.toggle()
        hidBackend.isDriverEnabled = config.enabled
        if !config.enabled {
            abortAllEngines()
        }
        saveConfig()
        hidBackend.refreshSeizeStates()
        refreshMenuIcon()
        pushStateToWindow()
    }

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = InteractionMode(rawValue: raw) else { return }
        updateCurrentProfile { $0.interactionMode = mode }
    }

    @objc private func selectDisplay(_ sender: NSMenuItem) {
        let key = sender.representedObject as? String ?? ""
        config.targetDisplayKey = key.isEmpty ? nil : key
        updateCurrentProfile { $0.displayKey = key.isEmpty ? nil : key }
        let target = currentTargetDisplay()
        if config.disableDitherOnPaperlike {
            optimizer.setPaperlikeDithering(disabled: true, targetDisplay: target)
        }
    }

    @objc private func startPairing() {
        let active = currentActiveProfile()
        overlayManager.beginPairing(displays: displays, deviceName: active.name) { [weak self] picked in
            guard let self, let picked else { return }
            self.config.targetDisplayKey = picked.key
            self.updateCurrentProfile { $0.displayKey = picked.key }
        }
    }

    @objc private func startCalibration() {
        let active = currentActiveProfile()
        guard let disp = DisplayManager.resolveDisplay(for: active, displays: displays) else { return }
        overlayManager.beginCalibration(display: disp, profile: active) { [weak self] cal in
            guard let self, let cal else { return }
            self.updateCurrentProfile { $0.calibration = cal }
        }
    }

    @objc private func resetCalibration() {
        updateCurrentProfile { $0.calibration = .identity }
    }

    @objc private func toggleFlipX() { updateCurrentProfile { $0.flipX.toggle() } }
    @objc private func toggleFlipY() { updateCurrentProfile { $0.flipY.toggle() } }
    @objc private func toggleSwapXY() { updateCurrentProfile { $0.swapXY.toggle() } }
    @objc private func toggleNaturalScroll() { updateCurrentProfile { $0.naturalScroll.toggle() } }

    @objc private func togglePinchZoom() { config.pinchZoomEnabled.toggle(); saveConfig(); pushStateToWindow() }
    @objc private func toggleThreeFingerSwipes() { config.threeFingerSwipesEnabled.toggle(); saveConfig(); pushStateToWindow() }
    @objc private func toggleMomentum() { config.scrollMomentumEnabled.toggle(); saveConfig(); pushStateToWindow() }
    @objc private func toggleDebugOverlay() { config.debugOverlayEnabled.toggle(); saveConfig(); pushStateToWindow() }

    @objc private func togglePaperlikeDither() {
        config.disableDitherOnPaperlike.toggle()
        saveConfig()
        let res = optimizer.setPaperlikeDithering(disabled: config.disableDitherOnPaperlike, targetDisplay: currentTargetDisplay())
        appendLog(res.message)
        pushStateToWindow()
    }

    private func withLocalConfigCopy<T>(_ mutate: (inout AppConfig) -> T) -> T {
        var copy = config
        let result = mutate(&copy)
        config = copy
        return result
    }

    @objc private func applyEinkPreset() {
        let target = currentTargetDisplay()
        let logs = withLocalConfigCopy { optimizer.applyRecommended(config: &$0, targetDisplay: target) }
        saveConfig()
        for line in logs {
            appendLog(line)
        }
        pushStateToWindow()
    }

    @objc private func applyPaperlikeWhiteWallpaper() {
        let msg = optimizer.applyWhiteWallpaperToPaperlike(targetDisplay: currentTargetDisplay())
        appendLog("Wallpaper: \(msg)")
        pushStateToWindow()
    }

    @objc private func revertEinkPreset() {
        let target = currentTargetDisplay()
        let logs = withLocalConfigCopy { optimizer.revert(config: &$0, targetDisplay: target) }
        saveConfig()
        for line in logs {
            appendLog(line)
        }
        pushStateToWindow()
    }

    @objc private func openAccessibilityDisplay() {
        EinkOptimizer.openAccessibilityDisplaySettings()
    }

    @objc private func openDisplaysSettings() {
        EinkOptimizer.openDisplaySettings()
    }

    @objc private func openInputMonitoring() {
        HIDTouchBackend.requestInputMonitoringPermission()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openAccessibility() {
        _ = HIDTouchBackend.hasAccessibilityPermission(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                removeLegacyLaunchAgentIfPresent()
                try SMAppService.mainApp.register()
            }
        } catch {
            appendLog("Login item update failed: \(error.localizedDescription)")
        }
        pushStateToWindow()
    }

    private func removeLegacyLaunchAgentIfPresent() {
        let plistURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/local.dasungtouch.agent.plist", isDirectory: false)
        guard FileManager.default.fileExists(atPath: plistURL.path) else { return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = ["bootout", "gui/\(getuid())", plistURL.path]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try? proc.run()
        proc.waitUntilExit()
        try? FileManager.default.removeItem(at: plistURL)
        appendLog("Removed legacy LaunchAgent plist to avoid duplicate launch with Login Item")
    }

    @objc private func openLog() {
        if !FileManager.default.fileExists(atPath: logURL.path) {
            appendLog("Log initialized")
        }
        NSWorkspace.shared.open(logURL)
    }

    @objc private func quitApp() {
        shutdownSubsystems()
        NSApp.terminate(nil)
    }

    private func exportSupportBundleFromUI() {
        let report = InspectorCLI.buildSupportBundle(
            panelState: panelController.state,
            connectedHID: connectedHID,
            displays: displays,
            recentLogs: tailLogs(limit: 80)
        )
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
        let outURL = desktop.appendingPathComponent("tweink-support-bundle.json", isDirectory: false)
        do {
            var st = stat()
            if lstat(outURL.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
                throw NSError(domain: "local.dasungtouch", code: 1, userInfo: [NSLocalizedDescriptionKey: "Refusing to overwrite symlink at Desktop/tweink-support-bundle.json"])
            }
            let data = try report.encodeRedactedJSON()
            try data.write(to: outURL, options: .atomic)
            _ = chmod(outURL.path, 0o600)
            NSWorkspace.shared.activateFileViewerSelecting([outURL])
            tweinkWindow.pushToast("Saved redacted bundle to Desktop/tweink-support-bundle.json")
        } catch {
            tweinkWindow.pushToast("Export failed: \(error.localizedDescription)")
        }
    }

    private func appendLog(_ line: String) {
        let formatted = "[\(isoFormatter.string(from: Date()))] \(line)"
        logLock.withLock {
            logRing.append(formatted)
            if logRing.count > maxLogRingLines {
                logRing.removeFirst(logRing.count - maxLogRingLines)
            }
        }
        let path = logURL.path
        let dir = logURL.deletingLastPathComponent()
        let maxBytes = maxLogFileBytes
        logQueue.async {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var st = stat()
            if lstat(path, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK { return }
                if st.st_size >= maxBytes {
                    let backupPath = path + ".1"
                    unlink(backupPath)
                    _ = rename(path, backupPath)
                }
            }
            let fd = open(path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return }
            defer { close(fd) }
            _ = fchmod(fd, 0o600)
            let bytes = Array((formatted + "\n").utf8)
            bytes.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return }
                var written = 0
                while written < ptr.count {
                    let n = Darwin.write(fd, base.advanced(by: written), ptr.count - written)
                    if n <= 0 { break }
                    written += n
                }
            }
        }
    }
}
