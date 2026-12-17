import CoreGraphics
import DasungTouchCore
import Foundation

/// CLI inspection, read-only probing, and built-in `--self-test` verification.
enum InspectorCLI {
    static func runInspect() -> Int32 {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let im = HIDTouchBackend.hasInputMonitoringPermission() ? "granted" : "NOT granted"
        let ax = HIDTouchBackend.hasAccessibilityPermission(prompt: false) ? "granted" : "NOT granted"

        print("DasungTouch Inspector (macOS \(os))")
        print("Permissions: Input Monitoring=\(im), Accessibility=\(ax)\n")

        let displays = DisplayManager.onlineDisplays()
        print("Online Displays (\(displays.count)):")
        for d in displays {
            let score = CoordinateMapper.scoreEinkDisplay(d)
            let role = d.isBuiltin ? "built-in" : (d.isMain ? "external, main" : "external")
            print("  [\(d.id)] \(d.name) (\(role)) key=\(d.key)")
            print("       pixels=\(d.pixelWidth)x\(d.pixelHeight) bounds=(\(Int(d.bounds.origin.x)),\(Int(d.bounds.origin.y)) \(Int(d.bounds.width))x\(Int(d.bounds.height))) rot=\(d.rotationDegrees)° einkScore=\(score)")
        }
        if let auto = CoordinateMapper.bestAutoDisplay(from: displays) {
            print("  Auto-selected target display: \(auto.name) [\(auto.id)]\n")
        } else {
            print("")
        }

        let usbDevices = RawUSBBackend.listUSBDevices()
        print("Connected USB Devices (\(usbDevices.count)):")
        for u in usbDevices {
            let knownTag = KnownController.match(u.usbID).map { " [KNOWN: \($0.name)]" } ?? ""
            print(String(format: "  %@  %@ %@  loc=0x%x%@", u.usbID.description, u.vendorName, u.productName, u.locationID, knownTag))
        }
        print("")

        let hidDevices = HIDTouchBackend.inspectConnectedHIDDevices()
        print("HID Digitizers & Pointers (non-Apple, \(hidDevices.count)):")
        if hidDevices.isEmpty {
            print("  (none connected)")
        } else {
            for h in hidDevices {
                print("  \(h.productName) (\(h.usbID), serial='\(h.serial)', loc=0x\(String(h.locationID, radix: 16))) -> \(h.kind.displayLabel)")
                if let parsed = h.parsedDescriptor {
                    print(parsed.prettySummary())
                } else {
                    print("  (no HID report descriptor readable)")
                }
            }
        }
        print("")

        let config = ConfigStore().load()
        print("Saved Profiles (\(config.profiles.count)):")
        if config.profiles.isEmpty {
            print("  (none)")
        } else {
            for (k, p) in config.profiles.sorted(by: { $0.key < $1.key }) {
                print("  \(k): name='\(p.name)' mode=\(p.interactionMode.rawValue) display=\(p.displayKey ?? "auto") cal=\(p.calibration.isIdentity ? "identity" : "custom")")
            }
        }
        return 0
    }

    static func runProbe(rawHex: Bool) -> Int32 {
        print("DasungTouch Probe (read-only, rawHex=\(rawHex)) — Ctrl+C to exit")
        let backend = HIDTouchBackend()
        backend.allowSeizeAndTap = false
        backend.captureRawHex = rawHex
        backend.onLog = { line in
            print("[log] \(line)")
            fflush(stdout)
        }
        backend.onFrame = { key, usbID, _, name, kind, frame, hex in
            let points = frame.contacts.map {
                String(format: "#%d(%.3f,%.3f)", $0.id, $0.x, $0.y)
            }.joined(separator: " ")
            let hexSuffix = (rawHex && hex != nil) ? "  raw=[\(hex!)]" : ""
            print(String(format: "[%8.3f] %@ (%@, %@): %d contact(s) %@%@",
                         frame.timestamp, name, usbID.description, kind.rawValue, frame.contacts.count, points, hexSuffix))
            _ = key
            fflush(stdout)
        }
        backend.start()
        RunLoop.main.run()
        return 0
    }

    static func runSelfTest() -> Int32 {
        var passed = 0
        var failed = 0

        func check(_ name: String, _ condition: Bool) {
            if condition {
                passed += 1
                print("  PASS: \(name)")
            } else {
                failed += 1
                print("  FAIL: \(name)")
            }
        }

        print("Running DasungTouch built-in self-tests...")

        // 1. Verify KnownController RawReportLayout samples
        for ctrl in KnownController.all {
            guard let raw = ctrl.rawInterface else { continue }
            for (idx, sample) in raw.samples.enumerated() {
                let bytes = sample.bytes(for: raw.layout)
                let decoded = bytes.flatMap { RawReportDecoder.decodeRawLayout($0, layout: raw.layout) }
                let ok = decoded != nil && decoded?.count == sample.contacts.count
                check("KnownController[\(ctrl.name)] sample #\(idx)", ok)
            }
        }

        // 2. Verify ELAN duplicated 16-bit unpack
        check("ELAN duplicated-16bit unpack", RawReportDecoder.unpackDuplicated16Bit(0x043C_043C, logicalMax: 2624) == 1084)

        // 3. Verify Paperlike 103 display scoring & coordinate rotations
        let p103 = DisplayInfo(
            id: 99, key: "pl103", name: "DASUNG Paperlike 103",
            bounds: CGRect(x: -1872, y: 0, width: 1872, height: 1404),
            pixelWidth: 1872, pixelHeight: 1404, rotationDegrees: 90,
            isBuiltin: false, isMain: false
        )
        let profile = DeviceProfile(key: "p", name: "Paperlike 103", vid: 0x1A86, pid: 0xE5E3)
        let mapped = CoordinateMapper.mapToDisplay(nx: 0.25, ny: 0.10, profile: profile, display: p103)
        let rotOk = abs(mapped.x - (-1872 + 0.10 * 1872)) < 0.01 && abs(mapped.y - (0.75 * 1404)) < 0.01
        check("Paperlike 103 score & 90° negative-origin mapping", CoordinateMapper.scorePaperlike103(p103) >= 200 && rotOk)

        // 4. Verify 4-corner affine solver
        let measured = [CGPoint(x: 0.12, y: 0.09), CGPoint(x: 0.89, y: 0.11), CGPoint(x: 0.88, y: 0.91), CGPoint(x: 0.11, y: 0.88)]
        let targets = [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.9, y: 0.1), CGPoint(x: 0.9, y: 0.9), CGPoint(x: 0.1, y: 0.9)]
        let cal = CoordinateMapper.solveAffineCalibration(measured: measured, targets: targets)
        let calOk = cal.map { c in
            zip(measured, targets).allSatisfy { hypot(c.apply($0.0).x - $0.1.x, c.apply($0.0).y - $0.1.y) < 0.03 }
        } ?? false
        check("4-corner affine calibration solver", calOk)

        // 5. Verify GestureEngine sleep wake & single tap
        let engine = GestureEngine()
        let cfg = AppConfig()
        let wake = engine.process(
            frame: TouchFrame(timestamp: 1.0, contacts: [TouchContact(id: 1, x: 0.5, y: 0.5, tip: true)]),
            display: p103, profile: profile, config: cfg, displayAsleep: true
        )
        _ = engine.process(frame: TouchFrame(timestamp: 1.1, contacts: []), display: p103, profile: profile, config: cfg)
        check("Sleep wake suppresses click-through", wake == [.wakeDisplay])

        // 6. Verify real Paperlike 103 (1a86:e5e3) 455-byte descriptor & 52-byte packet decode
        let realDescHex = "050d0904a10185010922a10209421500250175019501810295078101750809519501810205012600107510550e6511093035004679088102260010464c0509318102050d09488102c00922a10209421500250175019501810295078101750809519501810205012600107510550e6511093035004679088102260010464c0509318102050d09488102c00922a10209421500250175019501810295078101750809519501810205012600107510550e6511093035004679088102260010464c0509318102050d09488102c00922a10209421500250175019501810295078101750809519501810205012600107510550e6511093035004679088102260010464c0509318102050d09488102c00922a10209421500250175019501810295078101750809519501810205012600107510550e6511093035004679088102260010464c0509318102050d09488102c00922a10209421500250175019501810295078101750809519501810205012600107510550e6511093035004679088102260010464c0509318102050d09488102c0050d27ffff0000751095010956810209541500257f950175088102850209559501250ab10285030600ff09c5150026ff007508960001b102c0"
        var descBytes: [UInt8] = []
        var idx = realDescHex.startIndex
        while idx < realDescHex.endIndex {
            let next = realDescHex.index(idx, offsetBy: 2)
            if let b = UInt8(realDescHex[idx..<next], radix: 16) { descBytes.append(b) }
            idx = next
        }
        let parsedReal = HIDDescriptorParser.parse(descBytes)
        var pkt = [UInt8](repeating: 0, count: 52)
        pkt[0] = 0x01; pkt[1] = 0x01; pkt[2] = 0x01
        pkt[3] = 0x00; pkt[4] = 0x08; pkt[5] = 0x00; pkt[6] = 0x04; pkt[51] = 1
        let decodedReal = RawReportDecoder.decodeHIDInputReport(pkt, descriptor: parsedReal)
        let realOk = parsedReal.deviceKind == .multiTouchHID
            && parsedReal.inputReports[0x01]?.fingers.count == 6
            && parsedReal.thqaCertificationReportIDs == [0x03]
            && decodedReal?.count == 1
            && abs((decodedReal?[0].x ?? 0) - 0.5) < 0.001
        check("Real Paperlike 103 (1a86:e5e3) 455B descriptor & 52B packet", realOk)

        print("Self-test summary: \(passed) passed, \(failed) failed")
        return failed == 0 ? 0 : 1
    }

    // MARK: - Optimizer CLI

    private static func resolveCLITargetDisplay(_ config: AppConfig) -> DisplayInfo? {
        CoordinateMapper.resolveTargetDisplay(
            preferredKey: config.targetDisplayKey,
            displays: DisplayManager.onlineDisplays()
        )
    }

    static func runOptimizeStatus() -> Int32 {
        let config = ConfigStore().load()
        let optimizer = EinkOptimizer()
        let report = optimizer.audit(targetDisplay: resolveCLITargetDisplay(config))
        print(report.renderText())
        print("\nCommands:")
        print("  Apply steps 1-8 (backs up originals): DasungTouch --optimize-apply")
        print("  Apply one step (1-8):                 DasungTouch --optimize-step=1")
        print("  Revert to original Mac settings:      DasungTouch --optimize-revert")
        return 0
    }

    static func runOptimizeApply() -> Int32 {
        let store = ConfigStore()
        var config = store.load()
        let target = resolveCLITargetDisplay(config)
        let optimizer = EinkOptimizer()
        let logs = optimizer.applyRecommended(config: &config, targetDisplay: target)
        try? store.save(config)

        for line in logs {
            print(line)
        }
        print("\nUpdated audit:")
        print(optimizer.audit(targetDisplay: target).renderText())
        return 0
    }

    static func runOptimizeStep(_ number: Int) -> Int32 {
        let store = ConfigStore()
        var config = store.load()
        let target = resolveCLITargetDisplay(config)
        let optimizer = EinkOptimizer()
        let msg = optimizer.applyStep(number, config: &config, targetDisplay: target)
        try? store.save(config)
        print(msg)
        return (1...12).contains(number) ? 0 : 2
    }

    static func runOptimizeRevert() -> Int32 {
        let store = ConfigStore()
        var config = store.load()
        let target = resolveCLITargetDisplay(config)
        let optimizer = EinkOptimizer()
        let logs = optimizer.revert(config: &config, targetDisplay: target)
        try? store.save(config)

        for line in logs {
            print(line)
        }
        return 0
    }

    static func runOptimizeDither(disabled: Bool) -> Int32 {
        let store = ConfigStore()
        var config = store.load()
        config.disableDitherOnPaperlike = disabled
        try? store.save(config)

        let optimizer = EinkOptimizer()
        let result = optimizer.setPaperlikeDithering(disabled: disabled, targetDisplay: resolveCLITargetDisplay(config))
        print(result.message)
        return 0
    }

    // MARK: - Panel Hardware & Support Bundle CLI

    static func runPanelStatus() -> Int32 {
        let ports = DasungSerialController.discoverCH340Ports()
        print("CH340 Serial Ports Found: \(ports.isEmpty ? "none" : ports.joined(separator: ", "))")
        guard let st = DasungSerialController.probeOnce() else {
            fputs("Could not read Paperlike serial registers (is a DASUNG display attached via full USB-C?).\n", stderr)
            return 1
        }
        let modeName = st.availableModes.first(where: { $0.id == st.displayMode })?.name
            ?? st.displayMode.map { "0x\(String(format: "%02X", $0))" }
            ?? "unknown"
        print("Port:            \(st.portPath ?? "unknown")")
        print("MCU Version:     \(st.controllerVersionString ?? "unknown")")
        print("Model Version:   \(st.modelVersion.map(String.init) ?? "unknown")")
        print("Refresh Mode:    \(modeName)")
        print("Contrast:        \(st.contrast.map { "\($0)/9" } ?? "unknown")")
        print("Frontlight:      \(st.frontLight?.name ?? "off") (bright=\(st.brightness ?? 0), temp=\(st.temperature ?? 0))")
        print("Supported Modes: \(st.availableModes.map { "\($0.name)(\($0.id))" }.joined(separator: ", "))")
        return 0
    }

    static func runPanelClear() -> Int32 {
        let ok = DasungSerialController.sendOneShot(.refresh, value: 0x01)
        print(ok ? "Sent CH340 full-clear packet (5FF50301...A0FA)." : "Failed: no CH340 serial port available.")
        return ok ? 0 : 1
    }

    static func runPanelMode(_ mode: Int) -> Int32 {
        guard (0...255).contains(mode) else { return 2 }
        let ok = DasungSerialController.sendOneShot(.displayMode, value: UInt8(mode))
        print(ok ? "Sent CH340 display mode 0x\(String(format: "%02X", mode))." : "Failed: no CH340 serial port available.")
        return ok ? 0 : 1
    }

    static func runPanelContrast(_ contrast: Int) -> Int32 {
        let clamped = min(9, max(1, contrast))
        let ok = DasungSerialController.sendOneShot(.contrast, value: UInt8(clamped))
        print(ok ? "Sent CH340 contrast \(clamped)/9." : "Failed: no CH340 serial port available.")
        return ok ? 0 : 1
    }

    static func buildSupportBundle(
        panelState: DasungPanelState,
        connectedHID: [ConnectedHIDDevice],
        displays: [DisplayInfo],
        recentLogs: [String]
    ) -> SupportBundleReport {
        let dispSnaps: [SupportBundleReport.DisplaySnapshot] = displays.map { disp in
            SupportBundleReport.DisplaySnapshot(
                redactedKey: SupportBundleRedactor.redact(disp.key),
                name: disp.name,
                logicalSize: "\(Int(disp.bounds.width))x\(Int(disp.bounds.height))",
                pixelSize: "\(disp.pixelWidth)x\(disp.pixelHeight)",
                rotationDegrees: disp.rotationDegrees,
                isBuiltin: disp.isBuiltin
            )
        }
        let hidSnaps = connectedHID.map { d in
            SupportBundleReport.HIDSnapshot(
                vidPid: d.usbID.description,
                productName: d.productName,
                kind: d.kind.rawValue,
                descriptorBytes: d.parsedDescriptor?.rawBytes.count ?? 0,
                isSeized: d.isSeized
            )
        }
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        return SupportBundleReport(
            generatedAtISO8601: ISO8601DateFormatter().string(from: Date()),
            appVersion: "1.2.0",
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            architecture: arch,
            permissions: [
                "inputMonitoring": HIDTouchBackend.hasInputMonitoringPermission(),
                "accessibility": HIDTouchBackend.hasAccessibilityPermission(prompt: false),
            ],
            panelState: panelState,
            displays: dispSnaps,
            hidDevices: hidSnaps,
            registeredPanelProfiles: PanelProfileCatalog.loadAll().map(\.id),
            recentRedactedLogs: recentLogs.map { SupportBundleRedactor.redact($0) }
        )
    }

    static func runExportSupportBundle(outputPath: String?) -> Int32 {
        let displays = DisplayManager.onlineDisplays()
        let hids = HIDTouchBackend.inspectConnectedHIDDevices()
        let panelState = DasungSerialController.probeOnce() ?? DasungPanelState()
        let logURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DasungTouch.log", isDirectory: false)
        let logLines = ((try? String(contentsOf: logURL, encoding: .utf8)) ?? "")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .suffix(60)
            .map(String.init)

        let report = buildSupportBundle(
            panelState: panelState,
            connectedHID: hids,
            displays: displays,
            recentLogs: logLines
        )

        let targetPath: String
        if let outputPath, !outputPath.isEmpty {
            targetPath = outputPath
        } else {
            let desktop = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Desktop", isDirectory: true)
            targetPath = desktop.appendingPathComponent("tweink-support-bundle.json").path
        }

        do {
            let outURL = URL(fileURLWithPath: targetPath)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: outURL.path),
               (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
                fputs("Refusing to write support bundle through symlink at \(targetPath)\n", stderr)
                return 1
            }
            let data = try report.encodeRedactedJSON()
            try data.write(to: outURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: outURL.path)
            print("Exported redacted support bundle to \(targetPath)")
            return 0
        } catch {
            fputs("Failed to write support bundle: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }
}
