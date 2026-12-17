import CoreFoundation
import Darwin
import DasungTouchCore
import Foundation
import IOKit
import IOKit.hid
import IOKit.serial

/// Discovers and drives DASUNG CH340 USB-serial E-Ink monitors (`1a86:7523`) at 115200 8N1.
final class DasungSerialController {
    var onStateChanged: ((DasungPanelState) -> Void)?
    var onLog: ((String) -> Void)?

    private let stateLock = NSLock()
    private var _state = DasungPanelState()

    var state: DasungPanelState {
        stateLock.withLock { _state }
    }

    private let ioQueue = DispatchQueue(label: "local.dasungtouch.ch340")
    private let ioQueueKey = DispatchSpecificKey<UInt8>()
    private var fd: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var reconnectSource: DispatchSourceTimer?
    private var connectionGeneration: UInt64 = 0
    private var parser = DasungFrameStreamParser()

    init() {
        ioQueue.setSpecific(key: ioQueueKey, value: 1)
    }

    deinit {
        stop()
    }

    func start() {
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.attemptConnectIfNeeded()
            self.startReconnectTimerOnQueue()
        }
    }

    func stop() {
        let stopBlock = {
            self.reconnectSource?.cancel()
            self.reconnectSource = nil
            self.closePort()
        }
        if DispatchQueue.getSpecific(key: ioQueueKey) != nil {
            stopBlock()
        } else {
            ioQueue.sync(execute: stopBlock)
        }
    }

    private func startReconnectTimerOnQueue() {
        reconnectSource?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: ioQueue)
        timer.schedule(deadline: .now() + 3.0, repeating: 3.0, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            guard let self, self.fd < 0 else { return }
            self.attemptConnectIfNeeded()
        }
        reconnectSource = timer
        timer.resume()
    }

    /// Synchronous read-only probe for CLI `--panel-status`.
    static func probeOnce(timeoutSeconds: Double = 0.35) -> DasungPanelState? {
        guard let port = discoverCH340Ports().first else { return nil }
        guard let handle = tryOpenSerial(path: port) else { return nil }
        defer { Darwin.close(handle) }

        var state = DasungPanelState(connected: true, portPath: port)
        var parser = DasungFrameStreamParser()
        let regs: [DasungRegister] = [.controllerVersion, .modelVersion, .contrast, .displayMode, .frontLight, .temperature, .brightness]
        for reg in regs {
            let pkt = DasungSerialCodec.encodeQuery(reg)
            _ = pkt.withUnsafeBytes { buf -> Int in
                guard let base = buf.baseAddress else { return 0 }
                return Darwin.write(handle, base, pkt.count)
            }
            let raw = readAvailable(fd: handle, maxWait: timeoutSeconds)
            for reply in parser.feed(raw) {
                state.apply(reply)
            }
        }
        return state
    }

    /// Synchronous one-shot write for CLI (`--panel-clear`, `--panel-mode`, `--panel-contrast`).
    @discardableResult
    static func sendOneShot(_ register: DasungRegister, value: UInt8) -> Bool {
        guard let port = discoverCH340Ports().first,
              let handle = tryOpenSerial(path: port) else { return false }
        defer { Darwin.close(handle) }

        let pkt = DasungSerialCodec.encode(register, value: value)
        let written = pkt.withUnsafeBytes { buf -> Int in
            guard let base = buf.baseAddress else { return -1 }
            return Darwin.write(handle, base, pkt.count)
        }
        usleep(120_000)
        return written == pkt.count
    }

    /// Locates CH340 `/dev/cu.usbserial-*` nodes owned by `VID 0x1A86, PID 0x7523`, falling back to any `/dev/cu.usbserial-*`.
    static func discoverCH340Ports() -> [String] {
        var matched: [String] = []
        let matching = IOServiceMatching(kIOSerialBSDServiceValue)
        var iter: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS {
            defer { IOObjectRelease(iter) }
            while case let service = IOIteratorNext(iter), service != 0 {
                defer { IOObjectRelease(service) }
                guard let devRef = IORegistryEntryCreateCFProperty(service, kIOCalloutDeviceKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String else {
                    continue
                }
                if isCH340Parent(service: service) {
                    matched.append(devRef)
                }
            }
        }

        if !matched.isEmpty {
            return matched.sorted()
        }

        // Fallback strictly to WCH-prefixed CH340 callout path (avoid probing arbitrary FTDI/Arduino cu.usbserial-*).
        if let entries = try? FileManager.default.contentsOfDirectory(atPath: "/dev") {
            let fallback = entries.filter { $0.hasPrefix("cu.wchusbserial") }
                .sorted()
                .map { "/dev/\($0)" }
            return fallback
        }
        return []
    }

    private static func isCH340Parent(service: io_object_t) -> Bool {
        var current = service
        IOObjectRetain(current)
        for _ in 0..<8 {
            var parent: io_registry_entry_t = 0
            let kr = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            IOObjectRelease(current)
            guard kr == KERN_SUCCESS, parent != 0 else { return false }
            current = parent

            let vid = (IORegistryEntryCreateCFProperty(current, "idVendor" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
            let pid = (IORegistryEntryCreateCFProperty(current, "idProduct" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
            if vid == 0x1A86 && (pid == 0x7523 || pid == 0x5523 || pid == 0x55D4) {
                IOObjectRelease(current)
                return true
            }
        }
        IOObjectRelease(current)
        return false
    }

    private static func tryOpenSerial(path: String) -> Int32? {
        let handle = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)
        guard handle >= 0 else { return nil }

        var options = termios()
        guard tcgetattr(handle, &options) == 0 else {
            Darwin.close(handle)
            return nil
        }

        cfmakeraw(&options)
        options.c_cflag |= tcflag_t(CLOCAL | CREAD | CS8)
        options.c_cflag &= ~tcflag_t(PARENB | CSTOPB | CRTSCTS)
        cfsetspeed(&options, speed_t(B115200))
        guard tcsetattr(handle, TCSANOW, &options) == 0 else {
            Darwin.close(handle)
            return nil
        }

        // Clear DTR/RTS to prevent panel MCU reset quirks
        var modemBits: Int32 = TIOCM_DTR | TIOCM_RTS
        _ = ioctl(handle, TIOCMBIC, &modemBits)
        tcflush(handle, TCIOFLUSH)
        return handle
    }

    private static func readAvailable(fd: Int32, maxWait: Double) -> [UInt8] {
        var collected: [UInt8] = []
        let deadline = CFAbsoluteTimeGetCurrent() + maxWait
        var buf = [UInt8](repeating: 0, count: 256)
        while CFAbsoluteTimeGetCurrent() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let rv = Darwin.poll(&pfd, 1, 50)
            if rv > 0 && (pfd.revents & Int16(POLLIN)) != 0 {
                let n = Darwin.read(fd, &buf, buf.count)
                if n > 0 {
                    collected.append(contentsOf: buf.prefix(n))
                    if collected.count >= DasungSerialCodec.frameLength {
                        break
                    }
                }
            }
        }
        return collected
    }

    // MARK: - Live Session Control

    private func attemptConnectIfNeeded() {
        guard fd < 0 else { return }
        guard let port = Self.discoverCH340Ports().first,
              let handle = Self.tryOpenSerial(path: port) else {
            return
        }

        fd = handle
        connectionGeneration &+= 1
        stateLock.withLock {
            _state = DasungPanelState(connected: true, portPath: port)
        }
        parser = DasungFrameStreamParser()

        let src = DispatchSource.makeReadSource(fileDescriptor: handle, queue: ioQueue)
        src.setEventHandler { [weak self] in
            self?.drainIncoming()
        }
        src.setCancelHandler { [handle] in
            Darwin.close(handle)
        }
        readSource = src
        src.resume()

        onLog?("Connected DASUNG CH340 panel control at \(port)")
        emitState()
        refreshQueries()
    }

    private func closePort() {
        connectionGeneration &+= 1
        if let src = readSource {
            src.cancel()
            readSource = nil
        } else if fd >= 0 {
            Darwin.close(fd)
        }
        fd = -1
        let wasConnected: Bool = stateLock.withLock {
            guard _state.connected else { return false }
            _state.connected = false
            _state.portPath = nil
            return true
        }
        if wasConnected {
            emitState()
        }
    }

    private func drainIncoming() {
        guard fd >= 0 else { return }
        var buf = [UInt8](repeating: 0, count: 512)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n > 0 {
                let replies = parser.feed(buf.prefix(n))
                if !replies.isEmpty {
                    stateLock.withLock {
                        for r in replies { _state.apply(r) }
                    }
                    emitState()
                }
            } else if n == 0 {
                onLog?("DASUNG CH340 serial disconnected")
                closePort()
                return
            } else {
                if errno == EAGAIN || errno == EWOULDBLOCK { break }
                onLog?("DASUNG CH340 serial read error errno=\(errno)")
                closePort()
                return
            }
        }
    }

    func refreshQueries() {
        let regs: [DasungRegister] = [.controllerVersion, .modelVersion, .contrast, .displayMode, .frontLight, .temperature, .brightness]
        ioQueue.async { [weak self] in
            guard let self, self.fd >= 0 else { return }
            let gen = self.connectionGeneration
            for (idx, r) in regs.enumerated() {
                self.ioQueue.asyncAfter(deadline: .now() + .milliseconds(idx * 45)) { [weak self] in
                    guard let self, self.connectionGeneration == gen else { return }
                    self.writePacket(DasungSerialCodec.encodeQuery(r))
                }
            }
        }
    }

    func setDisplayMode(_ value: UInt8, force: Bool = false) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let currentMode = self.stateLock.withLock { self._state.displayMode }
            if !force && currentMode == value {
                return
            }
            if self.writePacket(DasungSerialCodec.encode(.displayMode, value: value)) {
                self.stateLock.withLock {
                    self._state.displayMode = value
                }
                self.emitState()
            }
        }
    }

    func cycleMode() {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let next = self.stateLock.withLock { self._state.nextMode(after: self._state.displayMode) }
            guard let next else { return }
            if self.writePacket(DasungSerialCodec.encode(.displayMode, value: next.id)) {
                self.stateLock.withLock {
                    self._state.displayMode = next.id
                }
                self.emitState()
            }
        }
    }

    func setContrast(_ value: Int) {
        let clamped = min(9, max(1, value))
        ioQueue.async { [weak self] in
            guard let self else { return }
            if self.writePacket(DasungSerialCodec.encode(.contrast, value: UInt8(clamped))) {
                self.stateLock.withLock {
                    self._state.contrast = clamped
                }
                self.emitState()
            }
        }
    }

    func stepContrast(_ delta: Int) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let base = self.stateLock.withLock { self._state.contrast ?? 5 }
            let clamped = min(9, max(1, base + delta))
            if self.writePacket(DasungSerialCodec.encode(.contrast, value: UInt8(clamped))) {
                self.stateLock.withLock {
                    self._state.contrast = clamped
                }
                self.emitState()
            }
        }
    }

    func triggerRefresh() {
        ioQueue.async { [weak self] in
            _ = self?.writePacket(DasungSerialCodec.encode(.refresh, value: 0x01))
        }
    }

    func setFrontLight(_ mode: DasungFrontLight) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            if self.writePacket(DasungSerialCodec.encode(.frontLight, value: mode.rawValue)) {
                self.stateLock.withLock {
                    self._state.frontLight = mode
                }
                self.emitState()
            }
        }
    }

    func setBrightness(_ level: Int) {
        let clamped = min(100, max(0, level))
        ioQueue.async { [weak self] in
            guard let self else { return }
            if self.writePacket(DasungSerialCodec.encode(.brightness, value: UInt8(clamped))) {
                self.stateLock.withLock {
                    self._state.brightness = clamped
                }
                self.emitState()
            }
        }
    }

    func setTemperature(_ level: Int) {
        let clamped = min(100, max(0, level))
        ioQueue.async { [weak self] in
            guard let self else { return }
            if self.writePacket(DasungSerialCodec.encode(.temperature, value: UInt8(clamped))) {
                self.stateLock.withLock {
                    self._state.temperature = clamped
                }
                self.emitState()
            }
        }
    }

    @discardableResult
    private func writePacket(_ packet: Data) -> Bool {
        guard fd >= 0 else { return false }
        var totalWritten = 0
        var retries = 0
        let ok = packet.withUnsafeBytes { buf -> Bool in
            guard let base = buf.baseAddress else { return false }
            while totalWritten < packet.count {
                let n = Darwin.write(fd, base.advanced(by: totalWritten), packet.count - totalWritten)
                if n > 0 {
                    totalWritten += n
                    retries = 0
                } else if n < 0 && errno == EINTR {
                    continue
                } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) && retries < 4 {
                    retries += 1
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    _ = Darwin.poll(&pfd, 1, 50)
                } else {
                    return false
                }
            }
            return true
        }
        if !ok {
            onLog?("DASUNG CH340 write failed errno=\(errno)")
            closePort()
            return false
        }
        return true
    }

    private func emitState() {
        let snap = stateLock.withLock { _state }
        DispatchQueue.main.async { [weak self] in
            self?.onStateChanged?(snap)
        }
    }
}

/// Optional secondary HID panel controller for Onyx Boox Mira / Mira Pro (`0x0416:0x5020`).
final class BooxMiraHIDController {
    struct State {
        var connected: Bool = false
        var displayMode: BooxMiraRefreshMode = .grayUpdate
        var hasExplicitMode: Bool = false
        var contrast: Int = 7
        var frontLight: DasungFrontLight = .off
        var brightness: Int = 0
        var temperature: Int = 50
    }

    var onStateChanged: (() -> Void)?
    var onLog: ((String) -> Void)?

    private let ioQueue = DispatchQueue(label: "local.dasungtouch.booxmira")
    private let ioQueueKey = DispatchSpecificKey<UInt8>()
    private let stateLock = NSLock()
    private var _state = State()
    private var manager: IOHIDManager?
    private var reconnectSource: DispatchSourceTimer?

    var state: State { stateLock.withLock { _state } }
    var isConnected: Bool { stateLock.withLock { _state.connected } }

    init() {
        ioQueue.setSpecific(key: ioQueueKey, value: 1)
    }

    deinit {
        stop()
    }

    func start() {
        ioQueue.async { [weak self] in
            guard let self, self.manager == nil else { return }
            let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            let matching: [String: Any] = [
                kIOHIDVendorIDKey: Int(BooxMiraHIDCodec.vendorID),
                kIOHIDProductIDKey: Int(BooxMiraHIDCodec.productID),
            ]
            IOHIDManagerSetDeviceMatching(mgr, matching as CFDictionary)
            IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            self.manager = mgr
            self.refreshDevicesLocked()
            self.startReconnectTimerOnQueue()
        }
    }

    func stop() {
        let closeBlock = {
            self.reconnectSource?.cancel()
            self.reconnectSource = nil
            if let mgr = self.manager {
                IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
                self.manager = nil
            }
            self.stateLock.withLock {
                self._state.connected = false
            }
        }
        if DispatchQueue.getSpecific(key: ioQueueKey) != nil {
            closeBlock()
        } else {
            ioQueue.sync(execute: closeBlock)
        }
    }

    private func startReconnectTimerOnQueue() {
        reconnectSource?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: ioQueue)
        timer.schedule(deadline: .now() + 4.0, repeating: 4.0, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in
            self?.refreshDevicesLocked()
        }
        reconnectSource = timer
        timer.resume()
    }

    func refreshDevices() {
        ioQueue.async { [weak self] in
            self?.refreshDevicesLocked()
        }
    }

    private func refreshDevicesLocked() {
        guard let mgr = manager,
              let set = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> else {
            updateConnected(false)
            return
        }
        updateConnected(!set.isEmpty)
    }

    private func updateConnected(_ nowConnected: Bool) {
        let changed = stateLock.withLock { () -> Bool in
            guard _state.connected != nowConnected else { return false }
            _state.connected = nowConnected
            return true
        }
        if changed {
            onLog?(nowConnected ? "Connected Onyx Boox Mira HID panel control (0416:5020)" : "Boox Mira HID panel disconnected")
            DispatchQueue.main.async { [weak self] in
                self?.onStateChanged?()
            }
        }
    }

    func setMode(_ mode: BooxMiraRefreshMode, force: Bool = false) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let same = self.stateLock.withLock { self._state.hasExplicitMode && self._state.displayMode == mode }
            if !force && same { return }
            if self.sendReportLocked(BooxMiraHIDCodec.encodeMode(mode)) {
                self.stateLock.withLock {
                    self._state.displayMode = mode
                    self._state.hasExplicitMode = true
                }
                self.notifyStateChanged()
            }
        }
    }

    func cycleMode() {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let cur = self.stateLock.withLock { self._state.displayMode }
            let all = BooxMiraRefreshMode.allCases
            let nextIdx = (all.firstIndex(of: cur) ?? -1) + 1
            let next = all[nextIdx % all.count]
            if self.sendReportLocked(BooxMiraHIDCodec.encodeMode(next)) {
                self.stateLock.withLock {
                    self._state.displayMode = next
                    self._state.hasExplicitMode = true
                }
                self.notifyStateChanged()
            }
        }
    }

    func setContrast(_ val: Int) {
        let clamped = min(15, max(0, val))
        ioQueue.async { [weak self] in
            guard let self else { return }
            if self.sendReportLocked(BooxMiraHIDCodec.encodeContrast(clamped)) {
                self.stateLock.withLock { self._state.contrast = clamped }
                self.notifyStateChanged()
            }
        }
    }

    func stepContrast(_ delta: Int) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let base = self.stateLock.withLock { self._state.contrast }
            let clamped = min(15, max(0, base + delta))
            if self.sendReportLocked(BooxMiraHIDCodec.encodeContrast(clamped)) {
                self.stateLock.withLock { self._state.contrast = clamped }
                self.notifyStateChanged()
            }
        }
    }

    func triggerRefresh() {
        ioQueue.async { [weak self] in
            _ = self?.sendReportLocked(BooxMiraHIDCodec.encodeRefresh())
        }
    }

    func setFrontLight(_ mode: DasungFrontLight) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            let st = self.stateLock.withLock { () -> State in
                self._state.frontLight = mode
                if mode != .off && self._state.brightness == 0 {
                    self._state.brightness = 50
                }
                return self._state
            }
            self.applyFrontLightLocked(st)
            self.notifyStateChanged()
        }
    }

    func setBrightness(_ level: Int) {
        let clamped = min(100, max(0, level))
        ioQueue.async { [weak self] in
            guard let self else { return }
            let st = self.stateLock.withLock { () -> State in
                self._state.brightness = clamped
                return self._state
            }
            self.applyFrontLightLocked(st)
            self.notifyStateChanged()
        }
    }

    func setTemperature(_ level: Int) {
        let clamped = min(100, max(0, level))
        ioQueue.async { [weak self] in
            guard let self else { return }
            let st = self.stateLock.withLock { () -> State in
                self._state.temperature = clamped
                return self._state
            }
            self.applyFrontLightLocked(st)
            self.notifyStateChanged()
        }
    }

    private func applyFrontLightLocked(_ st: State) {
        let maxLevel = Double(st.brightness) * 2.54
        let cold: Int
        let warm: Int
        switch st.frontLight {
        case .off:
            cold = 0
            warm = 0
        case .cold:
            cold = Int(round(maxLevel))
            warm = 0
        case .warm:
            cold = 0
            warm = Int(round(maxLevel))
        case .mixed:
            let warmFrac = Double(st.temperature) / 100.0
            warm = Int(round(maxLevel * warmFrac))
            cold = Int(round(maxLevel * (1.0 - warmFrac)))
        }
        _ = sendReportLocked(BooxMiraHIDCodec.encodeColdLight(cold))
        _ = sendReportLocked(BooxMiraHIDCodec.encodeWarmLight(warm))
    }

    @discardableResult
    func sendReport(_ bytes: [UInt8]) -> Bool {
        if DispatchQueue.getSpecific(key: ioQueueKey) != nil {
            return sendReportLocked(bytes)
        }
        return ioQueue.sync {
            sendReportLocked(bytes)
        }
    }

    @discardableResult
    private func sendReportLocked(_ bytes: [UInt8]) -> Bool {
        guard let mgr = manager,
              let set = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>,
              let dev = set.first else {
            return false
        }
        let openRC = IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone))
        guard openRC == kIOReturnSuccess else { return false }
        defer { IOHIDDeviceClose(dev, IOOptionBits(kIOHIDOptionsTypeNone)) }

        var copy = bytes
        let rc = IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, CFIndex(bytes.first ?? 0), &copy, copy.count)
        return rc == kIOReturnSuccess
    }

    private func notifyStateChanged() {
        DispatchQueue.main.async { [weak self] in
            self?.onStateChanged?()
        }
    }
}

/// Coordinates DASUNG CH340, Boox Mira HID, software clear fallback, and extensible JSON `PanelProfileCatalog` drivers.
final class UnifiedPanelController {
    var onStateChanged: ((DasungPanelState) -> Void)?
    var onLog: ((String) -> Void)?

    let dasung = DasungSerialController()
    let mira = BooxMiraHIDController()
    private(set) var profiles: [EinkPanelProfile] = PanelProfileCatalog.loadAll()

    func start() {
        dasung.onStateChanged = { [weak self] s in self?.onStateChanged?(s) }
        dasung.onLog = { [weak self] l in self?.onLog?(l) }
        mira.onStateChanged = { [weak self] in
            guard let self else { return }
            self.onStateChanged?(self.dasung.state)
        }
        mira.onLog = { [weak self] l in self?.onLog?(l) }
        dasung.start()
        mira.start()
    }

    func stop() {
        dasung.stop()
        mira.stop()
    }

    var state: DasungPanelState { dasung.state }

    var activeKind: EinkPanelKind {
        if dasung.state.connected { return .dasungCH340 }
        if mira.isConnected { return .booxMiraHID }
        return .genericDisplay
    }

    var isHardwareConnected: Bool {
        dasung.state.connected || mira.isConnected
    }

    var activeDriverLabel: String {
        switch activeKind {
        case .dasungCH340: return "DASUNG CH340"
        case .booxMiraHID: return "Boox Mira HID"
        case .genericDDC: return "Generic DDC/CI"
        case .genericDisplay: return "Touch & Optimizer Only"
        }
    }

    var contrastRange: ClosedRange<Int> {
        activeKind == .booxMiraHID ? 0...15 : DasungPanelState.contrastRange
    }

    var availableModes: [EinkRefreshMode] {
        switch activeKind {
        case .dasungCH340:
            return dasung.state.availableModes
        case .booxMiraHID:
            return BooxMiraRefreshMode.allModes
        case .genericDDC, .genericDisplay:
            return dasung.state.availableModes
        }
    }

    var activeDisplayMode: UInt8? {
        switch activeKind {
        case .dasungCH340: return dasung.state.displayMode
        case .booxMiraHID: return mira.state.displayMode.rawValue
        case .genericDDC, .genericDisplay: return nil
        }
    }

    var activeContrast: Int? {
        switch activeKind {
        case .dasungCH340: return dasung.state.contrast
        case .booxMiraHID: return mira.state.contrast
        case .genericDDC, .genericDisplay: return nil
        }
    }

    var activeFrontLight: DasungFrontLight? {
        switch activeKind {
        case .dasungCH340: return dasung.state.frontLight
        case .booxMiraHID: return mira.state.frontLight
        case .genericDDC, .genericDisplay: return nil
        }
    }

    var activeBrightness: Int? {
        switch activeKind {
        case .dasungCH340: return dasung.state.brightness
        case .booxMiraHID: return mira.state.brightness
        case .genericDDC, .genericDisplay: return nil
        }
    }

    var activeTemperature: Int? {
        switch activeKind {
        case .dasungCH340: return dasung.state.temperature
        case .booxMiraHID: return mira.state.temperature
        case .genericDDC, .genericDisplay: return nil
        }
    }

    func setMode(_ modeID: UInt8, force: Bool = false) {
        if dasung.state.connected {
            dasung.setDisplayMode(modeID, force: force)
        } else if mira.isConnected {
            let mapped: BooxMiraRefreshMode?
            if let direct = BooxMiraRefreshMode(rawValue: modeID) {
                mapped = direct
            } else if modeID == 5 {
                mapped = .grayUpdate
            } else if modeID == 7 {
                mapped = .a2
            } else {
                mapped = nil
            }
            if let mapped {
                mira.setMode(mapped, force: force)
            }
        }
    }

    func cycleMode() {
        if dasung.state.connected {
            dasung.cycleMode()
        } else if mira.isConnected {
            mira.cycleMode()
        }
    }

    func setContrast(_ val: Int) {
        if dasung.state.connected {
            dasung.setContrast(val)
        } else if mira.isConnected {
            mira.setContrast(val)
        }
    }

    func stepContrast(_ delta: Int) {
        if dasung.state.connected {
            dasung.stepContrast(delta)
        } else if mira.isConnected {
            mira.stepContrast(delta)
        }
    }

    /// Sends a hardware clear packet if a CH340 or Boox Mira panel is connected; returns false when
    /// only software flash clear is available.
    @discardableResult
    func triggerRefresh() -> Bool {
        if dasung.state.connected {
            dasung.triggerRefresh()
            return true
        } else if mira.isConnected {
            mira.triggerRefresh()
            return true
        }
        return false
    }

    func setFrontLight(_ mode: DasungFrontLight) {
        if dasung.state.connected {
            dasung.setFrontLight(mode)
        } else if mira.isConnected {
            mira.setFrontLight(mode)
        }
    }

    func setBrightness(_ val: Int) {
        if dasung.state.connected {
            dasung.setBrightness(val)
        } else if mira.isConnected {
            mira.setBrightness(val)
        }
    }

    func setTemperature(_ val: Int) {
        if dasung.state.connected {
            dasung.setTemperature(val)
        } else if mira.isConnected {
            mira.setTemperature(val)
        }
    }
}
