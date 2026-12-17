import CoreGraphics
import Foundation

/// USB Vendor ID and Product ID pair (e.g., `1a86:e5e3`).
public struct USBID: Hashable, Codable, CustomStringConvertible, Sendable {
    public let vid: UInt16
    public let pid: UInt16

    public init(_ vid: UInt16, _ pid: UInt16) {
        self.vid = vid
        self.pid = pid
    }

    public init?(parsing text: String) {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        guard parts.count == 2 else { return nil }
        func parseHex(_ s: Substring) -> UInt16? {
            let trimmed = s.lowercased()
            let stripped = trimmed.hasPrefix("0x") ? String(trimmed.dropFirst(2)) : String(trimmed)
            return UInt16(stripped, radix: 16)
        }
        guard let v = parseHex(parts[0]), let p = parseHex(parts[1]) else { return nil }
        self.vid = v
        self.pid = p
    }

    public var description: String {
        String(format: "%04x:%04x", vid, pid)
    }
}

/// Normalized touch contact in panel space (`0.0 ... 1.0`).
public struct TouchContact: Equatable, Sendable {
    public let id: Int
    public let x: Double
    public let y: Double
    public let tip: Bool
    public let inRange: Bool

    public init(id: Int, x: Double, y: Double, tip: Bool, inRange: Bool = true) {
        self.id = id
        self.x = x
        self.y = y
        self.tip = tip
        self.inRange = inRange
    }
}

/// One frame of contacts at a monotonic timestamp in seconds.
public struct TouchFrame: Equatable, Sendable {
    public let timestamp: Double
    public let contacts: [TouchContact]

    public init(timestamp: Double, contacts: [TouchContact]) {
        self.timestamp = timestamp
        self.contacts = contacts
    }
}

/// Classification of a USB touch or pointer device.
public enum DeviceKind: String, Codable, Equatable, Sendable {
    case multiTouchHID
    case singleTouchAbsoluteMouse
    case rawUSB
    case unsupported

    public var displayLabel: String {
        switch self {
        case .multiTouchHID: return "HID Multi-Touch Digitizer"
        case .singleTouchAbsoluteMouse: return "Single-Touch Absolute Mouse"
        case .rawUSB: return "Raw USB Multi-Touch"
        case .unsupported: return "Unsupported"
        }
    }
}

/// How single-finger drag vs scroll behaves.
public enum InteractionMode: String, Codable, CaseIterable, Equatable, Sendable {
    case desktopDrag
    case tabletScroll

    public var displayLabel: String {
        switch self {
        case .desktopDrag: return "Desktop (1-Finger Drag)"
        case .tabletScroll: return "Tablet (1-Finger Scroll)"
        }
    }
}

/// Metadata describing an attached macOS display.
public struct DisplayInfo: Equatable, Codable, Sendable {
    public let id: UInt32
    public let key: String
    public let name: String
    public let vendorID: UInt32
    public let modelID: UInt32
    public let serialNumber: UInt32
    public let bounds: CGRect
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let rotationDegrees: Int
    public let isBuiltin: Bool
    public let isMain: Bool

    public init(
        id: UInt32,
        key: String,
        name: String,
        vendorID: UInt32 = 0,
        modelID: UInt32 = 0,
        serialNumber: UInt32 = 0,
        bounds: CGRect,
        pixelWidth: Int,
        pixelHeight: Int,
        rotationDegrees: Int = 0,
        isBuiltin: Bool = false,
        isMain: Bool = false
    ) {
        self.id = id
        self.key = key
        self.name = name
        self.vendorID = vendorID
        self.modelID = modelID
        self.serialNumber = serialNumber
        self.bounds = bounds
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.rotationDegrees = rotationDegrees
        self.isBuiltin = isBuiltin
        self.isMain = isMain
    }
}

/// 2D affine calibration matrix in normalized panel coordinates (`0...1`).
public struct PanelCalibration: Equatable, Codable, Sendable {
    public var a: Double
    public var b: Double
    public var c: Double
    public var d: Double
    public var tx: Double
    public var ty: Double

    public static let identity = PanelCalibration(a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0)

    public init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        self.a = a
        self.b = b
        self.c = c
        self.d = d
        self.tx = tx
        self.ty = ty
    }

    public func apply(_ p: CGPoint) -> CGPoint {
        CGPoint(
            x: a * p.x + b * p.y + tx,
            y: c * p.x + d * p.y + ty
        )
    }

    public var isIdentity: Bool {
        self == .identity
    }

    public var determinant: Double {
        a * d - b * c
    }

    public var isValid: Bool {
        let vals = [a, b, c, d, tx, ty]
        guard vals.allSatisfy(\.isFinite) else { return false }
        let det = abs(determinant)
        return det >= 0.4 && det <= 2.5 && abs(tx) <= 0.35 && abs(ty) <= 0.35
    }
}

/// Persisted configuration profile for one physical touch device.
public struct DeviceProfile: Equatable, Codable, Sendable {
    public var key: String
    public var name: String
    public var vid: UInt16
    public var pid: UInt16
    public var serial: String
    public var displayKey: String?
    public var interactionMode: InteractionMode
    public var flipX: Bool
    public var flipY: Bool
    public var swapXY: Bool
    public var calibration: PanelCalibration
    public var naturalScroll: Bool
    public var ignored: Bool
    public var preferPolling: Bool

    public init(
        key: String,
        name: String,
        vid: UInt16,
        pid: UInt16,
        serial: String = "",
        displayKey: String? = nil,
        interactionMode: InteractionMode = .tabletScroll,
        flipX: Bool = false,
        flipY: Bool = false,
        swapXY: Bool = false,
        calibration: PanelCalibration = .identity,
        naturalScroll: Bool = true,
        ignored: Bool = false,
        preferPolling: Bool = false
    ) {
        self.key = key
        self.name = name
        self.vid = vid
        self.pid = pid
        self.serial = serial
        self.displayKey = displayKey
        self.interactionMode = interactionMode
        self.flipX = flipX
        self.flipY = flipY
        self.swapXY = swapXY
        self.calibration = calibration
        self.naturalScroll = naturalScroll
        self.ignored = ignored
        self.preferPolling = preferPolling
    }
}

/// Global user configuration persisted to disk.
public struct AppConfig: Equatable, Codable, Sendable {
    public var enabled: Bool
    public var targetDisplayKey: String?
    public var longPressDuration: Double
    public var pinchZoomEnabled: Bool
    public var threeFingerSwipesEnabled: Bool
    public var scrollMomentumEnabled: Bool
    public var debugOverlayEnabled: Bool
    public var disableDitherOnPaperlike: Bool
    public var profiles: [String: DeviceProfile]

    public init(
        enabled: Bool = true,
        targetDisplayKey: String? = nil,
        longPressDuration: Double = 0.55,
        pinchZoomEnabled: Bool = true,
        threeFingerSwipesEnabled: Bool = true,
        scrollMomentumEnabled: Bool = true,
        debugOverlayEnabled: Bool = false,
        disableDitherOnPaperlike: Bool = false,
        profiles: [String: DeviceProfile] = [:]
    ) {
        self.enabled = enabled
        self.targetDisplayKey = targetDisplayKey
        self.longPressDuration = longPressDuration
        self.pinchZoomEnabled = pinchZoomEnabled
        self.threeFingerSwipesEnabled = threeFingerSwipesEnabled
        self.scrollMomentumEnabled = scrollMomentumEnabled
        self.debugOverlayEnabled = debugOverlayEnabled
        self.disableDitherOnPaperlike = disableDitherOnPaperlike
        self.profiles = profiles
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        self.targetDisplayKey = try c.decodeIfPresent(String.self, forKey: .targetDisplayKey)
        self.longPressDuration = try c.decodeIfPresent(Double.self, forKey: .longPressDuration) ?? 0.55
        self.pinchZoomEnabled = try c.decodeIfPresent(Bool.self, forKey: .pinchZoomEnabled) ?? true
        self.threeFingerSwipesEnabled = try c.decodeIfPresent(Bool.self, forKey: .threeFingerSwipesEnabled) ?? true
        self.scrollMomentumEnabled = try c.decodeIfPresent(Bool.self, forKey: .scrollMomentumEnabled) ?? true
        self.debugOverlayEnabled = try c.decodeIfPresent(Bool.self, forKey: .debugOverlayEnabled) ?? false
        self.disableDitherOnPaperlike = try c.decodeIfPresent(Bool.self, forKey: .disableDitherOnPaperlike) ?? false
        self.profiles = try c.decodeIfPresent([String: DeviceProfile].self, forKey: .profiles) ?? [:]
    }
}

/// Fixed-offset input report layout for driverless raw USB multi-touch interfaces.
public struct RawReportLayout: Equatable, Sendable {
    public var reportID: UInt8
    public var firstContact: Int
    public var contactSize: Int
    public var maxContacts: Int
    public var tipMask: UInt8
    public var idShift: Int
    public var xOffset: Int
    public var yOffset: Int
    public var countOffset: Int?
    public var maxX: Double
    public var maxY: Double

    public init(
        reportID: UInt8,
        firstContact: Int = 1,
        contactSize: Int = 5,
        maxContacts: Int = 10,
        tipMask: UInt8 = 0x01,
        idShift: Int = 1,
        xOffset: Int = 1,
        yOffset: Int = 3,
        countOffset: Int? = nil,
        maxX: Double,
        maxY: Double
    ) {
        self.reportID = reportID
        self.firstContact = firstContact
        self.contactSize = contactSize
        self.maxContacts = maxContacts
        self.tipMask = tipMask
        self.idShift = idShift
        self.xOffset = xOffset
        self.yOffset = yOffset
        self.countOffset = countOffset
        self.maxX = maxX
        self.maxY = maxY
    }
}

/// Integer point used inside recorded raw USB test samples.
public struct RawSamplePoint: Equatable, Sendable {
    public let x: Int
    public let y: Int

    public init(x: Int, y: Int) {
        self.x = x
        self.y = y
    }
}

/// Recorded raw USB report sample verified by `--self-test` and unit tests.
public struct RawSample: Equatable, Sendable {
    public let start: String
    public let length: Int
    public let count: UInt8
    public let contacts: [Int: RawSamplePoint]

    public init(start: String, length: Int, count: UInt8, contacts: [Int: (x: Int, y: Int)]) {
        self.start = start
        self.length = length
        self.count = count
        self.contacts = contacts.mapValues { RawSamplePoint(x: $0.x, y: $0.y) }
    }

    public func bytes(for layout: RawReportLayout) -> [UInt8]? {
        var b = start.split(separator: " ").compactMap { UInt8($0, radix: 16) }
        guard length > 0, b.count <= length else { return nil }
        b += [UInt8](repeating: 0, count: length - b.count)
        let at = layout.countOffset ?? (length - 1)
        guard at >= 0, at < length else { return nil }
        b[at] = count
        return b
    }
}

/// Raw USB fallback specification when a controller stalls standard HID descriptor retrieval.
public struct RawUSBInterfaceSpec: Equatable, Sendable {
    public let id: USBID
    public let interfaceNumber: Int
    public let layout: RawReportLayout
    public let takeDevice: Bool
    public let samples: [RawSample]

    public init(
        id: USBID,
        interfaceNumber: Int,
        layout: RawReportLayout,
        takeDevice: Bool = false,
        samples: [RawSample] = []
    ) {
        self.id = id
        self.interfaceNumber = interfaceNumber
        self.layout = layout
        self.takeDevice = takeDevice
        self.samples = samples
    }
}

/// Catalog entry for known touch controllers and hardware quirks.
public struct KnownController: Equatable, Sendable {
    public let name: String
    public let usbIDs: [USBID]
    public let preferPolling: Bool
    public let featureUnlockReportIDs: [UInt8]
    public let rawInterface: RawUSBInterfaceSpec?
    public let notes: String

    public init(
        name: String,
        usbIDs: [USBID],
        preferPolling: Bool = false,
        featureUnlockReportIDs: [UInt8] = [],
        rawInterface: RawUSBInterfaceSpec? = nil,
        notes: String = ""
    ) {
        self.name = name
        self.usbIDs = usbIDs
        self.preferPolling = preferPolling
        self.featureUnlockReportIDs = featureUnlockReportIDs
        self.rawInterface = rawInterface
        self.notes = notes
    }

    public static let all: [KnownController] = [
        KnownController(
            name: "Dasung Paperlike / WCH USB2IIC_CTP_CONTROL",
            usbIDs: [USBID(0x1A86, 0xE5E3), USBID(0x1A86, 0xE2E3)],
            preferPolling: true,
            notes: "QinHeng WCH HID digitizer used in Dasung Paperlike touch monitors; supports input-report callbacks and 125 Hz element-poll fallback."
        ),
        KnownController(
            name: "HotLotus / wcidtest Multi-Touch",
            usbIDs: [USBID(0x0712, 0x0010)],
            featureUnlockReportIDs: [0x02, 0x03],
            notes: "Remains in mouse emulation until feature report 0x02 or 0x03 is read."
        ),
        KnownController(
            name: "CX158 Raw USB Multi-Touch",
            usbIDs: [USBID(0xEEEF, 0x2828), USBID(0x0416, 0xC169)],
            rawInterface: RawUSBInterfaceSpec(
                id: USBID(0xEEEF, 0x2828),
                interfaceNumber: 0,
                layout: RawReportLayout(reportID: 2, maxX: 4095, maxY: 4095),
                takeDevice: true,
                samples: [
                    RawSample(
                        start: "02 03 10 08 00 04",
                        length: 64,
                        count: 1,
                        contacts: [1: (x: 2064, y: 1024)]
                    ),
                    RawSample(
                        start: "02 02 10 08 00 04",
                        length: 64,
                        count: 1,
                        contacts: [:]
                    ),
                    RawSample(
                        start: "02 03 e8 03 d0 07 05 b8 0b dc 05",
                        length: 64,
                        count: 2,
                        contacts: [1: (x: 1000, y: 2000), 2: (x: 3000, y: 1500)]
                    ),
                ]
            ),
            notes: "Stalls HID descriptor requests unless seized before macOS HID driver binds."
        ),
        KnownController(
            name: "Goodix USB-C Multi-Touch",
            usbIDs: [USBID(0x27C6, 0x0113), USBID(0x27C6, 0x011A), USBID(0x27C6, 0x0818)],
            notes: "Standard HID multi-touch controller used in portable USB-C & E-Ink monitors (Waveshare, Boox)."
        ),
        KnownController(
            name: "ILITEK Multi-Touch Digitizer",
            usbIDs: [USBID(0x222A, 0x0001), USBID(0x222A, 0x004D)],
            notes: "Standard HID multi-touch digitizer supporting Windows Precision Touchpad / Digitizer handshake."
        ),
        KnownController(
            name: "ELAN Touchscreen Digitizer",
            usbIDs: [USBID(0x04F3, 0x2A70), USBID(0x04F3, 0x2234)],
            notes: "HID multi-touch panel digitizer with duplicated 16-bit coordinate compatibility."
        ),
        KnownController(
            name: "SiS / Weida / eGalax Portable USB-C Touch",
            usbIDs: [USBID(0x0457, 0x1079), USBID(0x2575, 0x0204), USBID(0x0EEF, 0xC002)],
            notes: "Universal USB-C external display HID touch digitizers."
        ),
    ]

    public static func match(_ id: USBID) -> KnownController? {
        all.first { $0.usbIDs.contains(id) }
    }
}
