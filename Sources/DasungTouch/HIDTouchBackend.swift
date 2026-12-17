import ApplicationServices
import CoreGraphics
import DasungTouchCore
import Foundation
import IOKit
import IOKit.hid
import IOKit.hidsystem

/// Snapshot of a live HID touch or mouse device surfaced to UI and CLI diagnostics.
struct ConnectedHIDDevice {
    let key: String
    let usbID: USBID
    let serial: String
    let productName: String
    let locationID: Int
    let kind: DeviceKind
    let parsedDescriptor: ParsedHIDDescriptor?
    let isSeized: Bool
    let handshakeResult: HandshakeResult?
}

/// Manages `IOHIDManager` discovery, Windows HID handshaking, report/value/poll input reading,
/// and macOS cursor-suppression (`kIOHIDOptionsTypeSeizeDevice` + `CGEventTap` fallback).
final class HIDTouchBackend {
    var onFrame: ((_ deviceKey: String, _ usbID: USBID, _ serial: String, _ name: String, _ kind: DeviceKind, _ frame: TouchFrame, _ rawHex: String?) -> Void)?
    var onDevicesChanged: (([ConnectedHIDDevice]) -> Void)?
    var onLog: ((String) -> Void)?

    /// Controlled by coordinator: when false (e.g., `--probe`), skips seizing and event taps.
    var allowSeizeAndTap: Bool = true
    /// Only format per-packet raw hex strings when `--probe --raw` requests them.
    var captureRawHex: Bool = false
    /// Reflects whether the touch driver is currently enabled; clears cursor suppression when paused.
    var isDriverEnabled: Bool = true {
        didSet {
            if !isDriverEnabled {
                clearAllUnseizedTouches()
            }
        }
    }
    var shouldSeizeDevice: ((_ usbID: USBID, _ serial: String, _ kind: DeviceKind) -> Bool)?

    private var manager: IOHIDManager?
    private var sessions: [ObjectIdentifier: DeviceSession] = [:]
    private var eventTap: CFMachPort?
    private var eventTapSource: CFRunLoopSource?
    private let handshakeQueue = DispatchQueue(label: "local.dasungtouch.handshake")
    private var pollTimer: Timer?
    private var isSleeping = false
    private var activeUnseizedTouchKeys: Set<String> = []
    private let touchLock = NSLock()

    deinit {
        stop()
    }

    private final class DeviceSession {
        let device: IOHIDDevice
        let key: String
        let usbID: USBID
        let serial: String
        let productName: String
        let locationID: Int
        let kind: DeviceKind
        let preferPolling: Bool
        let parsedDescriptor: ParsedHIDDescriptor?
        var isOpen: Bool = false
        var isSeized: Bool = false
        var handshakeResult: HandshakeResult?

        var reportBuffer: UnsafeMutablePointer<UInt8>?
        var reportCapacity: Int = 0
        var receivedInputReports: Bool = false
        var receivedInputValues: Bool = false

        // Value / Element-poll fallback state (cached bounds avoid repeated IOKit queries)
        struct AxisElement {
            let element: IOHIDElement
            let logicalMin: Int
            let logicalMax: Int
        }
        var tipElements: [IOHIDElement] = []
        var xElements: [AxisElement] = []
        var yElements: [AxisElement] = []
        var idElements: [IOHIDElement] = []
        var countElement: IOHIDElement?
        var lastInputReportCount: Int = 0
        var lastPollHadContacts: Bool = false
        var pendingFingerValues: [Int: (tip: Bool?, x: Int?, y: Int?, id: Int?)] = [:]
        var elementToSlot: [IOHIDElement: (slot: Int, role: ElementRole)] = [:]

        enum ElementRole {
            case tip, x, y, id, count
        }

        weak var owner: HIDTouchBackend?

        init(
            device: IOHIDDevice,
            key: String,
            usbID: USBID,
            serial: String,
            productName: String,
            locationID: Int,
            kind: DeviceKind,
            parsedDescriptor: ParsedHIDDescriptor?,
            owner: HIDTouchBackend
        ) {
            self.device = device
            self.key = key
            self.usbID = usbID
            self.serial = serial
            self.productName = productName
            self.locationID = locationID
            self.kind = kind
            self.preferPolling = KnownController.match(usbID)?.preferPolling ?? false
            self.parsedDescriptor = parsedDescriptor
            self.owner = owner
        }

        func closeAndUnregister() {
            if isOpen {
                if let buf = reportBuffer {
                    IOHIDDeviceRegisterInputReportCallback(device, buf, 0, nil, nil)
                }
                IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
                IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
                IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
                isOpen = false
                isSeized = false
            }
            if let buf = reportBuffer {
                buf.deallocate()
                reportBuffer = nil
                reportCapacity = 0
            }
        }

        deinit {
            closeAndUnregister()
        }
    }

    private final class IOKitFeatureTransport: HIDFeatureTransport {
        let device: IOHIDDevice
        let elements: [IOHIDElement]

        init(device: IOHIDDevice) {
            self.device = device
            self.elements = (IOHIDDeviceCopyMatchingElements(device, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement]) ?? []
        }

        func getFeatureReport(reportID: UInt8, maxLength: Int) throws -> [UInt8] {
            let cap = min(4096, max(2, maxLength))
            var buf = [UInt8](repeating: 0, count: cap)
            buf[0] = reportID
            var len = CFIndex(cap)
            let kr = IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, CFIndex(reportID), &buf, &len)
            if kr == kIOReturnSuccess {
                return Array(buf.prefix(max(0, Int(len))))
            }
            throw mapIOReturn(kr)
        }

        func getFeatureValue(usagePage: UInt16, usage: UInt16) throws -> Int {
            guard let el = elements.first(where: {
                IOHIDElementGetType($0) == kIOHIDElementTypeFeature
                    && IOHIDElementGetUsagePage($0) == UInt32(usagePage)
                    && IOHIDElementGetUsage($0) == UInt32(usage)
            }) else {
                throw HandshakeError.unsupported
            }
            let dummy = IOHIDValueCreateWithIntegerValue(kCFAllocatorDefault, el, 0, 0)
            var val = Unmanaged<IOHIDValue>.passUnretained(dummy)
            let kr = IOHIDDeviceGetValue(device, el, &val)
            if kr == kIOReturnSuccess {
                return Int(IOHIDValueGetIntegerValue(val.takeUnretainedValue()))
            }
            throw mapIOReturn(kr)
        }

        func setFeatureValue(usagePage: UInt16, usage: UInt16, value: Int) throws {
            let matches = elements.filter {
                IOHIDElementGetType($0) == kIOHIDElementTypeFeature
                    && IOHIDElementGetUsagePage($0) == UInt32(usagePage)
                    && IOHIDElementGetUsage($0) == UInt32(usage)
            }
            guard !matches.isEmpty else {
                throw HandshakeError.unsupported
            }
            for el in matches {
                let hidVal = IOHIDValueCreateWithIntegerValue(kCFAllocatorDefault, el, mach_absolute_time(), value)
                let kr = IOHIDDeviceSetValue(device, el, hidVal)
                if kr != kIOReturnSuccess {
                    throw mapIOReturn(kr)
                }
            }
        }

        private func mapIOReturn(_ kr: IOReturn) -> HandshakeError {
            switch kr {
            case kIOReturnTimeout: return .timeout
            case kIOReturnNotPermitted: return .notPermitted
            case kIOReturnUnsupported: return .unsupported
            default: return .ioError(kr)
            }
        }
    }

    static func hasInputMonitoringPermission() -> Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    static func requestInputMonitoringPermission() {
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    static func hasAccessibilityPermission(prompt: Bool = false) -> Bool {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(opts)
    }

    /// Read-only inspection snapshot (safe even without Input Monitoring permission).
    static func inspectConnectedHIDDevices() -> [ConnectedHIDDevice] {
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let criteria: [[String: Any]] = [
            [kIOHIDDeviceUsagePageKey as String: 0x0D, kIOHIDDeviceUsageKey as String: 0x04],
            [kIOHIDDeviceUsagePageKey as String: 0x01, kIOHIDDeviceUsageKey as String: 0x02],
        ]
        IOHIDManagerSetDeviceMatchingMultiple(mgr, criteria as CFArray)
        _ = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        defer { IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone)) }
        let devices = (IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>) ?? []
        var list: [ConnectedHIDDevice] = []
        for dev in devices {
            let vid = intProp(dev, kIOHIDVendorIDKey)
            let pid = intProp(dev, kIOHIDProductIDKey)
            if vid == 0x05AC { continue }
            let usbID = USBID(UInt16(truncatingIfNeeded: vid), UInt16(truncatingIfNeeded: pid))
            let serial = strProp(dev, kIOHIDSerialNumberKey)
            let name = strProp(dev, kIOHIDProductKey)
            let location = intProp(dev, kIOHIDLocationIDKey)
            let descData = IOHIDDeviceGetProperty(dev, kIOHIDReportDescriptorKey as CFString) as? Data
            let parsed = descData.map { HIDDescriptorParser.parse([UInt8]($0)) }
            let kind = parsed?.deviceKind ?? .unsupported
            let key = "\(usbID)@\(location)"
            list.append(ConnectedHIDDevice(
                key: key,
                usbID: usbID,
                serial: serial,
                productName: name.isEmpty ? usbID.description : name,
                locationID: location,
                kind: kind,
                parsedDescriptor: parsed,
                isSeized: false,
                handshakeResult: nil
            ))
        }
        return list.sorted { $0.key < $1.key }
    }

    func start() {
        guard manager == nil else { return }

        if allowSeizeAndTap {
            installEventTapIfPermitted()
        }

        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let criteria: [[String: Any]] = [
            [kIOHIDDeviceUsagePageKey as String: 0x0D, kIOHIDDeviceUsageKey as String: 0x04],
            [kIOHIDDeviceUsagePageKey as String: 0x01, kIOHIDDeviceUsageKey as String: 0x02],
        ]
        IOHIDManagerSetDeviceMatchingMultiple(mgr, criteria as CFArray)

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(mgr, { context, _, _, device in
            guard let context else { return }
            Unmanaged<HIDTouchBackend>.fromOpaque(context).takeUnretainedValue().deviceAttached(device)
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(mgr, { context, _, _, device in
            guard let context else { return }
            Unmanaged<HIDTouchBackend>.fromOpaque(context).takeUnretainedValue().deviceRemoved(device)
        }, ctx)

        IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let openStatus = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        if openStatus != kIOReturnSuccess {
            onLog?("IOHIDManagerOpen returned 0x\(String(UInt32(bitPattern: openStatus), radix: 16))")
        }
        manager = mgr

        if let initial = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> {
            for dev in initial {
                deviceAttached(dev)
            }
        }

        updatePollTimerState()
    }

    func setSleeping(_ sleeping: Bool) {
        isSleeping = sleeping
        if sleeping {
            clearAllUnseizedTouches()
        }
        updatePollTimerState()
    }

    private func updatePollTimerState() {
        let needsPoll = !isSleeping && sessions.values.contains { s in
            s.isOpen && s.preferPolling && !s.receivedInputReports && !s.receivedInputValues
                && !s.tipElements.isEmpty
                && s.tipElements.count == s.xElements.count
                && s.tipElements.count == s.yElements.count
        }
        if needsPoll {
            if pollTimer == nil {
                let timer = Timer.scheduledTimer(withTimeInterval: 0.008, repeats: true) { [weak self] _ in
                    self?.pollFallbackDevices()
                }
                timer.tolerance = 0.002
                pollTimer = timer
            }
        } else {
            pollTimer?.invalidate()
            pollTimer = nil
        }
    }

    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
        clearAllUnseizedTouches()

        for session in sessions.values {
            session.closeAndUnregister()
        }
        sessions.removeAll()

        if let mgr = manager {
            IOHIDManagerRegisterDeviceMatchingCallback(mgr, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(mgr, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            manager = nil
        }
        removeEventTap()
    }

    func refreshSeizeStates() {
        if allowSeizeAndTap && eventTap == nil {
            installEventTapIfPermitted()
        }
        let copy = Array(sessions.values)
        for session in copy {
            let wantSeize = computeWantSeize(for: session)
            if wantSeize != session.isSeized {
                reopenSession(session, seize: wantSeize)
            }
        }
        notifyDeviceList()
    }

    private func hasSiblingMultiTouch(for session: DeviceSession) -> Bool {
        guard session.locationID != 0 else { return false }
        return sessions.values.contains { other in
            other !== session
                && other.kind == .multiTouchHID
                && other.usbID.vid == session.usbID.vid
                && other.locationID == session.locationID
        }
    }

    private func computeWantSeize(for session: DeviceSession) -> Bool {
        guard allowSeizeAndTap else { return false }
        if shouldSeizeDevice?(session.usbID, session.serial, session.kind) ?? false {
            return true
        }
        if session.kind == .singleTouchAbsoluteMouse && hasSiblingMultiTouch(for: session) {
            return shouldSeizeDevice?(session.usbID, session.serial, .multiTouchHID) ?? false
        }
        return false
    }

    func connectedSnapshot() -> [ConnectedHIDDevice] {
        sessions.values.map {
            ConnectedHIDDevice(
                key: $0.key,
                usbID: $0.usbID,
                serial: $0.serial,
                productName: $0.productName,
                locationID: $0.locationID,
                kind: $0.kind,
                parsedDescriptor: $0.parsedDescriptor,
                isSeized: $0.isSeized,
                handshakeResult: $0.handshakeResult
            )
        }.sorted { $0.key < $1.key }
    }

    private func deviceAttached(_ device: IOHIDDevice) {
        let oid = ObjectIdentifier(device)
        if sessions[oid] != nil { return }

        let vid = Self.intProp(device, kIOHIDVendorIDKey)
        let pid = Self.intProp(device, kIOHIDProductIDKey)
        if vid == 0x05AC { return } // Ignore Apple built-in mice/trackpads

        let usbID = USBID(UInt16(truncatingIfNeeded: vid), UInt16(truncatingIfNeeded: pid))
        let serial = Self.strProp(device, kIOHIDSerialNumberKey)
        let nameRaw = Self.strProp(device, kIOHIDProductKey)
        let productName = nameRaw.isEmpty ? usbID.description : nameRaw
        let location = Self.intProp(device, kIOHIDLocationIDKey)

        let descData = IOHIDDeviceGetProperty(device, kIOHIDReportDescriptorKey as CFString) as? Data
        let parsed = descData.map { HIDDescriptorParser.parse([UInt8]($0)) }
        let kind = parsed?.deviceKind ?? .unsupported
        guard kind == .multiTouchHID || kind == .singleTouchAbsoluteMouse else {
            return
        }

        let key = "\(usbID)@\(location)"
        let session = DeviceSession(
            device: device,
            key: key,
            usbID: usbID,
            serial: serial,
            productName: productName,
            locationID: location,
            kind: kind,
            parsedDescriptor: parsed,
            owner: self
        )
        sessions[oid] = session
        let wantSeize = computeWantSeize(for: session)
        openSession(session, seize: wantSeize)

        if kind == .multiTouchHID {
            runWindowsHandshake(for: session)
            refreshSeizeStates()
        } else {
            notifyDeviceList()
        }
    }

    private func deviceRemoved(_ device: IOHIDDevice) {
        let oid = ObjectIdentifier(device)
        guard let session = sessions.removeValue(forKey: oid) else { return }
        setUnseizedTouchActive(false, forKey: session.key)
        session.closeAndUnregister()
        updatePollTimerState()
        onLog?("Detached HID device \(session.productName) (\(session.usbID))")
        notifyDeviceList()
    }

    private func reopenSession(_ session: DeviceSession, seize: Bool) {
        session.closeAndUnregister()
        openSession(session, seize: seize)
    }

    private func openSession(_ session: DeviceSession, seize: Bool) {
        if !Self.hasInputMonitoringPermission() {
            onLog?("Input Monitoring permission not granted; cannot open \(session.usbID) reliably under TCC")
        }

        var didSeize = false
        var status = kIOReturnError
        if seize {
            status = IOHIDDeviceOpen(session.device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
            if status == kIOReturnSuccess {
                didSeize = true
            } else {
                onLog?("Seize failed for \(session.usbID) (0x\(String(UInt32(bitPattern: status), radix: 16))); opening shared with CGEventTap fallback")
                status = IOHIDDeviceOpen(session.device, IOOptionBits(kIOHIDOptionsTypeNone))
            }
        } else {
            status = IOHIDDeviceOpen(session.device, IOOptionBits(kIOHIDOptionsTypeNone))
        }

        guard status == kIOReturnSuccess else {
            onLog?("IOHIDDeviceOpen failed for \(session.usbID): 0x\(String(UInt32(bitPattern: status), radix: 16))")
            session.isOpen = false
            session.isSeized = false
            return
        }

        session.isOpen = true
        session.isSeized = didSeize
        IOHIDDeviceScheduleWithRunLoop(session.device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)

        indexElements(for: session)

        let maxReportBytes = min(4096, max(64, (session.parsedDescriptor?.inputReports.values.map(\.byteLength).max() ?? 64) + 1))
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: maxReportBytes)
        buf.initialize(repeating: 0, count: maxReportBytes)
        session.reportBuffer = buf
        session.reportCapacity = maxReportBytes

        let ctx = Unmanaged.passUnretained(session).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(session.device, buf, CFIndex(maxReportBytes), { context, _, _, _, reportID, report, reportLength in
            guard let context, reportLength > 0 else { return }
            let s = Unmanaged<DeviceSession>.fromOpaque(context).takeUnretainedValue()
            let safeLen = min(Int(reportLength), s.reportCapacity)
            let bytes = Array(UnsafeBufferPointer(start: report, count: safeLen))
            s.owner?.handleInputReport(session: s, reportID: reportID, bytes: bytes)
        }, ctx)

        IOHIDDeviceRegisterInputValueCallback(session.device, { context, _, _, value in
            guard let context else { return }
            let s = Unmanaged<DeviceSession>.fromOpaque(context).takeUnretainedValue()
            s.owner?.handleInputValue(session: s, value: value)
        }, ctx)

        updatePollTimerState()
        onLog?("Opened HID \(session.productName) (\(session.usbID)) kind=\(session.kind.rawValue) seized=\(didSeize)")
    }

    private func runWindowsHandshake(for session: DeviceSession) {
        let extraIDs = KnownController.match(session.usbID)?.featureUnlockReportIDs ?? []
        let parsed = session.parsedDescriptor
        let device = session.device
        handshakeQueue.async { [weak self, weak session] in
            let transport = IOKitFeatureTransport(device: device)
            let result = WindowsHIDHandshake.perform(
                descriptor: parsed,
                extraUnlockReportIDs: extraIDs,
                transport: transport
            )
            DispatchQueue.main.async {
                guard let self, let session, session.isOpen else { return }
                session.handshakeResult = result
                self.onLog?("Handshake for \(session.usbID): \(result.steps.joined(separator: " | "))")
                self.notifyDeviceList()
            }
        }
    }

    private func handleInputReport(session: DeviceSession, reportID: UInt32, bytes: [UInt8]) {
        guard let parsed = session.parsedDescriptor else { return }
        var normalizedBytes = bytes
        if parsed.usesReportIDs && reportID != 0 {
            let rid = UInt8(truncatingIfNeeded: reportID)
            if let schema = parsed.inputReports[rid], normalizedBytes.count == schema.byteLength {
                normalizedBytes = [rid] + normalizedBytes
            }
        }
        let contacts: [TouchContact]?
        switch session.kind {
        case .multiTouchHID:
            contacts = RawReportDecoder.decodeHIDInputReport(normalizedBytes, descriptor: parsed)
        case .singleTouchAbsoluteMouse:
            contacts = RawReportDecoder.decodeAbsoluteMouseReport(normalizedBytes, descriptor: parsed)
        default:
            contacts = nil
        }
        guard let contacts else { return }
        if !session.receivedInputReports {
            session.receivedInputReports = true
            updatePollTimerState()
        }
        let hex = captureRawHex ? normalizedBytes.map { String(format: "%02x", $0) }.joined(separator: " ") : nil
        deliverContacts(session: session, contacts: contacts, rawHex: hex)
    }

    private func handleInputValue(session: DeviceSession, value: IOHIDValue) {
        // Prefer decoded raw HID input reports once they are flowing.
        if session.receivedInputReports { return }
        let el = IOHIDValueGetElement(value)
        guard let mapping = session.elementToSlot[el] else { return }
        if !session.receivedInputValues {
            session.receivedInputValues = true
            updatePollTimerState()
        }

        let rawInt = Int(IOHIDValueGetIntegerValue(value))
        var slot = session.pendingFingerValues[mapping.slot] ?? (nil, nil, nil, nil)
        switch mapping.role {
        case .tip:
            slot.tip = rawInt != 0
        case .x:
            let logicalMax = mapping.slot < session.xElements.count ? session.xElements[mapping.slot].logicalMax : Int(IOHIDElementGetLogicalMax(el))
            slot.x = RawReportDecoder.unpackDuplicated16Bit(rawInt, logicalMax: logicalMax)
        case .y:
            let logicalMax = mapping.slot < session.yElements.count ? session.yElements[mapping.slot].logicalMax : Int(IOHIDElementGetLogicalMax(el))
            slot.y = RawReportDecoder.unpackDuplicated16Bit(rawInt, logicalMax: logicalMax)
        case .id:
            slot.id = rawInt
        case .count:
            // Commit frame when Contact Count arrives
            let count = rawInt
            var contacts: [TouchContact] = []
            let limit = count == 0 ? 0 : min(count, session.tipElements.count)
            for idx in 0..<limit {
                if let entry = session.pendingFingerValues[idx],
                   entry.tip == true,
                   let rx = entry.x,
                   let ry = entry.y,
                   idx < session.xElements.count,
                   idx < session.yElements.count {
                    let xAxis = session.xElements[idx]
                    let yAxis = session.yElements[idx]
                    contacts.append(TouchContact(
                        id: entry.id ?? idx,
                        x: RawReportDecoder.normalize(rx, min: xAxis.logicalMin, max: xAxis.logicalMax),
                        y: RawReportDecoder.normalize(ry, min: yAxis.logicalMin, max: yAxis.logicalMax),
                        tip: true
                    ))
                }
            }
            deliverContacts(session: session, contacts: contacts, rawHex: nil)
            return
        }
        session.pendingFingerValues[mapping.slot] = slot
    }

    private func pollFallbackDevices() {
        for session in sessions.values where session.isOpen && session.preferPolling && !session.receivedInputReports && !session.receivedInputValues {
            guard !session.tipElements.isEmpty,
                  session.tipElements.count == session.xElements.count,
                  session.tipElements.count == session.yElements.count else { continue }

            // Check DebugState.InputReportCount to avoid spinning when idle
            if let debug = IOHIDDeviceGetProperty(session.device, "DebugState" as CFString) as? NSDictionary,
               let reportCount = (debug["InputReportCount"] as? NSNumber)?.intValue {
                if reportCount == session.lastInputReportCount && !session.lastPollHadContacts {
                    continue
                }
                session.lastInputReportCount = reportCount
            }

            var contacts: [TouchContact] = []
            for idx in 0..<session.tipElements.count {
                let xAxis = session.xElements[idx]
                let yAxis = session.yElements[idx]
                guard let tip = readElement(session.device, session.tipElements[idx]), tip != 0,
                      let rawX = readElement(session.device, xAxis.element),
                      let rawY = readElement(session.device, yAxis.element) else {
                    continue
                }
                let rx = RawReportDecoder.unpackDuplicated16Bit(rawX, logicalMax: xAxis.logicalMax)
                let ry = RawReportDecoder.unpackDuplicated16Bit(rawY, logicalMax: yAxis.logicalMax)
                let cid = (idx < session.idElements.count ? readElement(session.device, session.idElements[idx]) : nil) ?? idx
                contacts.append(TouchContact(
                    id: cid,
                    x: RawReportDecoder.normalize(rx, min: xAxis.logicalMin, max: xAxis.logicalMax),
                    y: RawReportDecoder.normalize(ry, min: yAxis.logicalMin, max: yAxis.logicalMax),
                    tip: true
                ))
            }
            if contacts.isEmpty && !session.lastPollHadContacts {
                continue
            }
            session.lastPollHadContacts = !contacts.isEmpty
            deliverContacts(session: session, contacts: contacts, rawHex: nil)
        }
    }

    private func deliverContacts(session: DeviceSession, contacts: [TouchContact], rawHex: String?) {
        if !session.isSeized {
            setUnseizedTouchActive(isDriverEnabled && !contacts.isEmpty, forKey: session.key)
        }
        if session.kind == .singleTouchAbsoluteMouse && hasSiblingMultiTouch(for: session) {
            return
        }
        let frame = TouchFrame(timestamp: ProcessInfo.processInfo.systemUptime, contacts: contacts)
        onFrame?(session.key, session.usbID, session.serial, session.productName, session.kind, frame, rawHex)
    }

    private func isInsideFingerCollection(_ element: IOHIDElement) -> Bool {
        var current: IOHIDElement? = IOHIDElementGetParent(element)
        var hops = 0
        var sawFinger = false
        while let parent = current, hops < 16 {
            let pPage = IOHIDElementGetUsagePage(parent)
            let pUsage = IOHIDElementGetUsage(parent)
            if pPage == 0x0D && (pUsage == 0x02 || pUsage == 0x20) {
                return false // Ignore Pen / Stylus collections
            }
            if pPage == 0x0D && pUsage == 0x22 {
                sawFinger = true
            }
            current = IOHIDElementGetParent(parent)
            hops += 1
        }
        return sawFinger
    }

    private func indexElements(for session: DeviceSession) {
        let elements = (IOHIDDeviceCopyMatchingElements(session.device, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement]) ?? []
        session.tipElements.removeAll()
        session.xElements.removeAll()
        session.yElements.removeAll()
        session.idElements.removeAll()
        session.countElement = nil
        session.elementToSlot.removeAll()

        let requireFingerParent = (session.kind == .multiTouchHID) && elements.contains { isInsideFingerCollection($0) }

        for el in elements {
            let type = IOHIDElementGetType(el)
            guard type == kIOHIDElementTypeInput_Misc || type == kIOHIDElementTypeInput_Button || type == kIOHIDElementTypeInput_Axis else {
                continue
            }
            let page = IOHIDElementGetUsagePage(el)
            let usage = IOHIDElementGetUsage(el)
            if page == 0x0D && usage == 0x54 && session.countElement == nil {
                session.countElement = el
                session.elementToSlot[el] = (0, .count)
                continue
            }
            if requireFingerParent && !isInsideFingerCollection(el) {
                continue
            }
            if page == 0x0D && usage == 0x42 {
                let idx = session.tipElements.count
                session.tipElements.append(el)
                session.elementToSlot[el] = (idx, .tip)
            } else if page == 0x01 && usage == 0x30 {
                let idx = session.xElements.count
                session.xElements.append(.init(
                    element: el,
                    logicalMin: Int(IOHIDElementGetLogicalMin(el)),
                    logicalMax: Int(IOHIDElementGetLogicalMax(el))
                ))
                session.elementToSlot[el] = (idx, .x)
            } else if page == 0x01 && usage == 0x31 {
                let idx = session.yElements.count
                session.yElements.append(.init(
                    element: el,
                    logicalMin: Int(IOHIDElementGetLogicalMin(el)),
                    logicalMax: Int(IOHIDElementGetLogicalMax(el))
                ))
                session.elementToSlot[el] = (idx, .y)
            } else if page == 0x0D && usage == 0x51 {
                let idx = session.idElements.count
                session.idElements.append(el)
                session.elementToSlot[el] = (idx, .id)
            }
        }
    }

    private func readElement(_ device: IOHIDDevice, _ element: IOHIDElement) -> Int? {
        let dummy = IOHIDValueCreateWithIntegerValue(kCFAllocatorDefault, element, 0, 0)
        var val = Unmanaged<IOHIDValue>.passUnretained(dummy)
        guard IOHIDDeviceGetValue(device, element, &val) == kIOReturnSuccess else {
            return nil
        }
        return Int(IOHIDValueGetIntegerValue(val.takeUnretainedValue()))
    }

    private func clearAllUnseizedTouches() {
        touchLock.lock()
        activeUnseizedTouchKeys.removeAll()
        touchLock.unlock()
    }

    private func setUnseizedTouchActive(_ active: Bool, forKey key: String) {
        touchLock.lock()
        if active {
            activeUnseizedTouchKeys.insert(key)
        } else {
            activeUnseizedTouchKeys.remove(key)
        }
        touchLock.unlock()
    }

    private func hasActiveUnseizedTouch() -> Bool {
        touchLock.lock()
        let active = !activeUnseizedTouchKeys.isEmpty
        touchLock.unlock()
        return active
    }

    private func installEventTapIfPermitted() {
        guard eventTap == nil, Self.hasAccessibilityPermission(prompt: false) else { return }
        var mask: CGEventMask = 0
        for type: CGEventType in [
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .mouseMoved, .tabletPointer, .tabletProximity,
        ] {
            mask |= (1 << type.rawValue)
        }

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let backend = Unmanaged<HIDTouchBackend>.fromOpaque(refcon).takeUnretainedValue()
                return backend.filterEvent(type: type, event: event)
            },
            userInfo: ctx
        ) else {
            onLog?("Could not create CGEventTap (Accessibility required for fallback mouse suppression)")
            return
        }

        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        eventTapSource = src
    }

    private func removeEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let src = eventTapSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
            }
            CFMachPortInvalidate(tap)
            eventTap = nil
            eventTapSource = nil
        }
    }

    private func filterEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // CRITICAL: Never swallow our own synthetic events.
        if event.getIntegerValueField(.eventSourceUserData) == EventInjector.syntheticSourceTag {
            return Unmanaged.passUnretained(event)
        }

        if hasActiveUnseizedTouch() {
            switch type {
            case .leftMouseDown, .leftMouseUp, .leftMouseDragged,
                 .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                 .mouseMoved:
                return nil
            default:
                break
            }
        }
        return Unmanaged.passUnretained(event)
    }

    private func notifyDeviceList() {
        onDevicesChanged?(connectedSnapshot())
    }

    private static func intProp(_ dev: IOHIDDevice, _ key: String) -> Int {
        (IOHIDDeviceGetProperty(dev, key as CFString) as? NSNumber)?.intValue ?? 0
    }

    private static func strProp(_ dev: IOHIDDevice, _ key: String) -> String {
        (IOHIDDeviceGetProperty(dev, key as CFString) as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
