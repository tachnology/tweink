import CoreGraphics
import DasungTouchCore
import Foundation
import IOKit
import IOUSBHost

/// Read-only USB bus entry returned for `--inspect`.
struct ConnectedUSBDevice {
    let usbID: USBID
    let vendorName: String
    let productName: String
    let serialNumber: String
    let locationID: Int
}

/// Fallback direct USB driver and `--capture` protocol reverse-engineering tool
/// built on Apple's `IOUSBHost` framework.
final class RawUSBBackend {
    var onFrame: ((_ key: String, _ usbID: USBID, _ serial: String, _ name: String, _ frame: TouchFrame) -> Void)?
    var onLog: ((String) -> Void)?

    private var activeReaders: [RawUSBReader] = []
    private let usbQueue = DispatchQueue(label: "local.dasungtouch.rawusb")
    private let usbQueueKey = DispatchSpecificKey<UInt8>()

    init() {
        usbQueue.setSpecific(key: usbQueueKey, value: 1)
    }

    deinit {
        stop()
    }

    private final class RawUSBReader {
        let spec: RawUSBInterfaceSpec
        let productName: String
        let serial: String
        var device: IOUSBHostDevice?
        var interface: IOUSBHostInterface?
        var pipe: IOUSBHostPipe?
        var inEndpointAddress: UInt8 = 0
        var maxPacketSize: Int = 64
        var closed = false
        var consecutiveFailures = 0
        weak var owner: RawUSBBackend?

        init(spec: RawUSBInterfaceSpec, productName: String, serial: String, owner: RawUSBBackend) {
            self.spec = spec
            self.productName = productName
            self.serial = serial
            self.owner = owner
        }

        func start(service: io_service_t) {
            do {
                let options: IOUSBHostObjectInitOptions = spec.takeDevice ? .deviceSeize : []
                let dev = try IOUSBHostDevice(
                    __ioService: service,
                    options: options,
                    queue: owner?.usbQueue,
                    interestHandler: { [weak self] _, msgType, _ in
                        if msgType == IOMessage(0xE000_0010) { // kIOMessageServiceIsTerminated
                            self?.owner?.usbQueue.async { self?.close(reason: "USB device removed") }
                        }
                    }
                )
                device = dev

                if let cfg = dev.configurationDescriptor {
                    let parsedEndpoints = RawUSBBackend.parseConfigDescriptor(cfg, targetInterface: spec.interfaceNumber)
                    inEndpointAddress = parsedEndpoints.inEndpoint ?? 0
                    maxPacketSize = parsedEndpoints.maxPacketSize ?? 64
                    if spec.takeDevice {
                        try? dev.__configure(withValue: 0, matchInterfaces: false)
                        try dev.__configure(withValue: Int(cfg.pointee.bConfigurationValue), matchInterfaces: false)
                    }
                }

                guard let ifaceService = RawUSBBackend.findInterfaceService(under: service, interfaceNumber: spec.interfaceNumber) else {
                    owner?.emitLog("RawUSB: interface \(spec.interfaceNumber) not found for \(spec.id)")
                    close(reason: "missing interface")
                    return
                }
                defer { IOObjectRelease(ifaceService) }

                let iface = try IOUSBHostInterface(__ioService: ifaceService, options: [], queue: owner?.usbQueue, interestHandler: nil)
                interface = iface

                guard inEndpointAddress != 0 else {
                    owner?.emitLog("RawUSB: no interrupt-IN endpoint on \(spec.id) iface \(spec.interfaceNumber)")
                    close(reason: "no endpoint")
                    return
                }

                let p = try iface.copyPipe(withAddress: Int(inEndpointAddress))
                pipe = p
                queueNextRead()
                owner?.emitLog("RawUSB: reading \(productName) (\(spec.id)) iface \(spec.interfaceNumber) EP 0x\(String(inEndpointAddress, radix: 16))")
            } catch {
                owner?.emitLog("RawUSB failed for \(spec.id): \(error.localizedDescription)")
                close(reason: error.localizedDescription)
            }
        }

        private func queueNextRead() {
            guard !closed, let pipe, let data = NSMutableData(capacity: maxPacketSize) else { return }
            data.length = maxPacketSize
            do {
                try pipe.enqueueIORequest(with: data, completionTimeout: 0) { [weak self] status, transferred in
                    guard let self, !self.closed else { return }
                    if status == kIOReturnSuccess, transferred > 0 {
                        self.consecutiveFailures = 0
                        let rawBytes = Array(UnsafeBufferPointer(
                            start: data.bytes.assumingMemoryBound(to: UInt8.self),
                            count: min(transferred, data.length)
                        ))
                        if let contacts = RawReportDecoder.decodeRawLayout(rawBytes, layout: self.spec.layout) {
                            let frame = TouchFrame(
                                timestamp: ProcessInfo.processInfo.systemUptime,
                                contacts: contacts
                            )
                            let key = "raw:\(self.spec.id)"
                            DispatchQueue.main.async {
                                self.owner?.onFrame?(key, self.spec.id, self.serial, self.productName, frame)
                            }
                        }
                        self.queueNextRead()
                    } else if status != kIOReturnAborted {
                        self.consecutiveFailures += 1
                        if self.consecutiveFailures > 40 {
                            self.close(reason: "too many USB errors")
                        } else {
                            self.owner?.usbQueue.asyncAfter(deadline: .now() + 0.15) {
                                self.queueNextRead()
                            }
                        }
                    }
                }
            } catch {
                self.close(reason: error.localizedDescription)
            }
        }

        func close(reason: String) {
            guard !closed else { return }
            closed = true
            pipe = nil
            interface?.destroy()
            interface = nil
            device?.destroy()
            device = nil
            owner?.emitLog("RawUSB closed (\(spec.id)): \(reason)")
            owner?.activeReaders.removeAll { $0 === self }
        }
    }

    private func emitLog(_ message: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onLog?(message)
        }
    }

    static func listUSBDevices() -> [ConnectedUSBDevice] {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iter) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iter) }

        var list: [ConnectedUSBDevice] = []
        while case let svc = IOIteratorNext(iter), svc != 0 {
            defer { IOObjectRelease(svc) }
            guard let id = readUSBID(svc) else { continue }
            list.append(ConnectedUSBDevice(
                usbID: id,
                vendorName: readUSBString(svc, "USB Vendor Name"),
                productName: readUSBString(svc, "USB Product Name"),
                serialNumber: readUSBString(svc, "kUSBSerialNumberString"),
                locationID: readUSBInt(svc, "locationID") ?? 0
            ))
        }
        return list.sorted { $0.usbID.description < $1.usbID.description }
    }

    func scanKnownRawDevices() {
        usbQueue.async { [weak self] in
            self?.scanKnownRawDevicesOnQueue()
        }
    }

    private func scanKnownRawDevicesOnQueue() {
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iter) == KERN_SUCCESS else {
            return
        }
        defer { IOObjectRelease(iter) }

        while case let svc = IOIteratorNext(iter), svc != 0 {
            defer { IOObjectRelease(svc) }
            guard let id = Self.readUSBID(svc),
                  let controller = KnownController.match(id),
                  let spec = controller.rawInterface,
                  spec.id == id else {
                continue
            }
            if activeReaders.contains(where: { $0.spec.id == id }) {
                continue
            }
            let product = Self.readUSBString(svc, "USB Product Name")
            let serial = Self.readUSBString(svc, "kUSBSerialNumberString")
            let reader = RawUSBReader(
                spec: spec,
                productName: product.isEmpty ? controller.name : product,
                serial: serial,
                owner: self
            )
            activeReaders.append(reader)
            reader.start(service: svc)
        }
    }

    func stop() {
        let stopBlock = {
            let copy = self.activeReaders
            for r in copy {
                r.close(reason: "backend stopped")
            }
            self.activeReaders.removeAll()
        }
        if DispatchQueue.getSpecific(key: usbQueueKey) != nil {
            stopBlock()
        } else {
            usbQueue.sync(execute: stopBlock)
        }
    }

    /// `--capture=VID:PID[:IFACE]` reverse-engineering workflow.
    static func runCapture(target: USBID, interfaceNumber: Int, seconds: Double) -> Int32 {
        guard (0...255).contains(interfaceNumber) else {
            fputs("Error: interface number \(interfaceNumber) out of range (0..255).\n", stderr)
            return 2
        }
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iter) == KERN_SUCCESS else {
            fputs("Error: could not query IOUSBHostDevice services.\n", stderr)
            return 1
        }
        var targetService: io_service_t = 0
        while case let svc = IOIteratorNext(iter), svc != 0 {
            if targetService == 0, readUSBID(svc) == target {
                targetService = svc
            } else {
                IOObjectRelease(svc)
            }
        }
        IOObjectRelease(iter)

        guard targetService != 0 else {
            fputs("Error: USB device \(target) is not connected.\n", stderr)
            return 1
        }
        defer { IOObjectRelease(targetService) }

        let product = readUSBString(targetService, "USB Product Name")
        let captureQueue = DispatchQueue(label: "local.dasungtouch.capture")

        do {
            let dev = try IOUSBHostDevice(__ioService: targetService, options: .deviceSeize, queue: captureQueue, interestHandler: nil)
            defer { dev.destroy() }

            guard let cfg = dev.configurationDescriptor else {
                fputs("Error: \(target) has no configuration descriptor.\n", stderr)
                return 1
            }

            let totalLen = Int(cfg.pointee.wTotalLength)
            guard totalLen >= 9 else {
                fputs("Error: invalid USB configuration descriptor length \(totalLen).\n", stderr)
                return 1
            }
            let rawCfg = Array(UnsafeRawBufferPointer(start: UnsafeRawPointer(cfg), count: totalLen))
            print("Device \(target) (\(product)) configuration descriptor (\(rawCfg.count) bytes):")
            print("  \(hexString(rawCfg))")

            let parsed = parseConfigDescriptor(cfg, targetInterface: interfaceNumber, verbosePrint: true)

            try? dev.__configure(withValue: 0, matchInterfaces: false)
            try dev.__configure(withValue: Int(cfg.pointee.bConfigurationValue), matchInterfaces: false)

            guard let ifaceSvc = findInterfaceService(under: targetService, interfaceNumber: interfaceNumber) else {
                fputs("Error: interface \(interfaceNumber) not found on \(target).\n", stderr)
                return 1
            }
            defer { IOObjectRelease(ifaceSvc) }

            let iface = try IOUSBHostInterface(__ioService: ifaceSvc, options: [], queue: captureQueue, interestHandler: nil)
            defer { iface.destroy() }

            // Attempt GET_DESCRIPTOR (HID Report Descriptor: bmRequestType=0x81, bRequest=0x06, wValue=0x2200)
            let descLen = max(256, parsed.hidReportDescriptorLength ?? 1024)
            if let descData = NSMutableData(capacity: descLen) {
                descData.length = descLen
                var transferred = 0
                let req = IOUSBDeviceRequest(
                    bmRequestType: 0x81,
                    bRequest: 0x06,
                    wValue: 0x2200,
                    wIndex: UInt16(interfaceNumber),
                    wLength: UInt16(min(descLen, 4096))
                )
                do {
                    try iface.__send(req, data: descData, bytesTransferred: &transferred, completionTimeout: 1.0)
                    if transferred > 0 {
                        let safeCount = min(transferred, descData.length)
                        let bytes = Array(UnsafeBufferPointer(
                            start: descData.bytes.assumingMemoryBound(to: UInt8.self),
                            count: safeCount
                        ))
                        let filename = "capture_\(target.vid)_\(target.pid)_if\(interfaceNumber).bin"
                        try? Data(bytes).write(to: URL(fileURLWithPath: filename))
                        print("HID Report Descriptor (\(transferred) bytes, saved to \(filename)):")
                        print(HIDDescriptorParser.parse(bytes).prettySummary())
                    }
                } catch {
                    print("Device refused/stalled GET_DESCRIPTOR(HID Report): \(error.localizedDescription)")
                }
            }

            guard let ep = parsed.inEndpoint else {
                fputs("Error: interface \(interfaceNumber) has no interrupt-IN endpoint.\n", stderr)
                return 1
            }

            let packetSize = parsed.maxPacketSize ?? 64
            let pipe = try iface.copyPipe(withAddress: Int(ep))

            print("\nCapturing interrupt-IN reports on EP 0x\(String(ep, radix: 16)) for \(Int(seconds))s...")
            print("Suggested touches: (1) 1 finger center  (2) drag left->right  (3) drag top->bottom  (4) 2 fingers  (5) corners\n")

            var lastBytes: [UInt8] = []
            var running = true
            let lock = NSLock()

            func scheduleRead() {
                lock.lock()
                let active = running
                lock.unlock()
                guard active, let buf = NSMutableData(capacity: packetSize) else { return }
                buf.length = packetSize
                try? pipe.enqueueIORequest(with: buf, completionTimeout: 0) { status, count in
                    if status == kIOReturnSuccess, count > 0 {
                        let safeCount = min(count, buf.length)
                        let bytes = Array(UnsafeBufferPointer(
                            start: buf.bytes.assumingMemoryBound(to: UInt8.self),
                            count: safeCount
                        ))
                        lock.lock()
                        let shouldPrint = running && bytes != lastBytes
                        if shouldPrint {
                            lastBytes = bytes
                        }
                        lock.unlock()
                        if shouldPrint {
                            print(String(format: "[%6.3fs] %@", ProcessInfo.processInfo.systemUptime, hexString(bytes)))
                            fflush(stdout)
                        }
                        scheduleRead()
                    }
                }
            }

            scheduleRead()
            Thread.sleep(forTimeInterval: max(1.0, seconds))
            lock.lock()
            running = false
            lock.unlock()
            try? pipe.__abort(with: .synchronous)
            return 0
        } catch {
            fputs("Capture failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    private struct ConfigScan {
        var inEndpoint: UInt8?
        var maxPacketSize: Int?
        var hidReportDescriptorLength: Int?
    }

    private static func parseConfigDescriptor(
        _ cfg: UnsafePointer<IOUSBConfigurationDescriptor>,
        targetInterface: Int,
        verbosePrint: Bool = false
    ) -> ConfigScan {
        let total = Int(cfg.pointee.wTotalLength)
        guard total >= 9 else { return ConfigScan() }
        let bytes = Array(UnsafeRawBufferPointer(start: UnsafeRawPointer(cfg), count: total))
        var scan = ConfigScan()
        var idx = 0
        var currentIface = -1

        while idx + 1 < bytes.count {
            let len = Int(bytes[idx])
            guard len > 0, idx + len <= bytes.count else { break }
            let descType = bytes[idx + 1]
            if descType == 4 && len >= 9 {
                currentIface = Int(bytes[idx + 2])
                if verbosePrint {
                    print("  Interface \(currentIface): class=\(bytes[idx + 5]) subclass=\(bytes[idx + 6]) proto=\(bytes[idx + 7]) endpoints=\(bytes[idx + 4])")
                }
            } else if descType == 0x21 && len >= 9 {
                let rptLen = Int(bytes[idx + 7]) | (Int(bytes[idx + 8]) << 8)
                if currentIface == targetInterface {
                    scan.hidReportDescriptorLength = rptLen
                }
                if verbosePrint {
                    print("    HID descriptor: reportDescriptorLength=\(rptLen)")
                }
            } else if descType == 5 && len >= 7 {
                let addr = bytes[idx + 2]
                let attrs = bytes[idx + 3] & 0x03
                let rawMaxPkt = Int(bytes[idx + 4]) | (Int(bytes[idx + 5]) << 8)
                let maxPkt = rawMaxPkt & 0x07FF
                if verbosePrint {
                    print(String(format: "    Endpoint 0x%02x %@ maxPacket=%d interval=%dms", addr, attrs == 3 ? "Interrupt" : "Other", maxPkt, bytes[idx + 6]))
                }
                if currentIface == targetInterface && (addr & 0x80) != 0 && attrs == 3 && maxPkt > 0 && scan.inEndpoint == nil {
                    scan.inEndpoint = addr
                    scan.maxPacketSize = maxPkt
                }
            }
            idx += len
        }
        return scan
    }

    private static func findInterfaceService(under deviceService: io_service_t, interfaceNumber: Int) -> io_service_t? {
        for _ in 0..<20 {
            var iter: io_iterator_t = 0
            if IORegistryEntryGetChildIterator(deviceService, kIOServicePlane, &iter) == KERN_SUCCESS {
                defer { IOObjectRelease(iter) }
                while case let child = IOIteratorNext(iter), child != 0 {
                    if IOObjectConformsTo(child, "IOUSBHostInterface") != 0,
                       readUSBInt(child, "bInterfaceNumber") == interfaceNumber {
                        return child
                    }
                    IOObjectRelease(child)
                }
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return nil
    }

    private static func readUSBID(_ service: io_service_t) -> USBID? {
        guard let vid = readUSBInt(service, "idVendor"),
              let pid = readUSBInt(service, "idProduct") else {
            return nil
        }
        return USBID(UInt16(truncatingIfNeeded: vid), UInt16(truncatingIfNeeded: pid))
    }

    private static func readUSBInt(_ service: io_service_t, _ key: String) -> Int? {
        let prop = IORegistryEntrySearchCFProperty(
            service,
            kIOServicePlane,
            key as CFString,
            kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        )
        return (prop as? NSNumber)?.intValue
    }

    private static func readUSBString(_ service: io_service_t, _ key: String) -> String {
        let prop = IORegistryEntrySearchCFProperty(
            service,
            kIOServicePlane,
            key as CFString,
            kCFAllocatorDefault,
            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        )
        return (prop as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func hexString(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
    }
}
