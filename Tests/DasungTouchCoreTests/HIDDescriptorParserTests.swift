import Testing
@testable import DasungTouchCore

@Suite("HID Descriptor Parser")
struct HIDDescriptorParserTests {
    private static func fingerCollection(
        maxX: UInt16,
        maxY: UInt16,
        duplicatedXY: Bool = false
    ) -> [UInt8] {
        let rc: UInt8 = duplicatedXY ? 0x02 : 0x01
        return [
            0x05, 0x0D,                         // Usage Page (Digitizers)
            0x09, 0x22,                         // Usage (Finger)
            0xA1, 0x02,                         // Collection (Logical)
            0x09, 0x42,                         //   Usage (Tip Switch)
            0x15, 0x00,                         //   Logical Minimum (0)
            0x25, 0x01,                         //   Logical Maximum (1)
            0x75, 0x01,                         //   Report Size (1)
            0x95, 0x01,                         //   Report Count (1)
            0x81, 0x02,                         //   Input (Data, Var, Abs)
            0x95, 0x07,                         //   Report Count (7)
            0x81, 0x03,                         //   Input (Const, Var, Abs)
            0x75, 0x08,                         //   Report Size (8)
            0x95, 0x01,                         //   Report Count (1)
            0x09, 0x51,                         //   Usage (Contact Identifier)
            0x25, 0x7F,                         //   Logical Maximum (127)
            0x81, 0x02,                         //   Input (Data, Var, Abs)
            0x05, 0x01,                         //   Usage Page (Generic Desktop)
            0x26, UInt8(maxX & 0xFF), UInt8(maxX >> 8), // Logical Maximum (X)
            0x75, 0x10,                         //   Report Size (16)
            0x95, rc,                           //   Report Count (1 or 2)
            0x09, 0x30,                         //   Usage (X)
            0x81, 0x02,                         //   Input (Data, Var, Abs)
            0x26, UInt8(maxY & 0xFF), UInt8(maxY >> 8), // Logical Maximum (Y)
            0x09, 0x31,                         //   Usage (Y)
            0x81, 0x02,                         //   Input (Data, Var, Abs)
            0xC0,                               // End Collection (Finger)
        ]
    }

    static func makeWCH5FingerDescriptor() -> [UInt8] {
        var bytes: [UInt8] = [
            0x05, 0x0D,       // Usage Page (Digitizers)
            0x09, 0x04,       // Usage (Touch Screen)
            0xA1, 0x01,       // Collection (Application)
            0x85, 0x01,       //   Report ID (1)
        ]
        for _ in 0..<5 {
            bytes += fingerCollection(maxX: 4096, maxY: 4096)
        }
        bytes += [
            0x05, 0x0D,       //   Usage Page (Digitizers)
            0x09, 0x54,       //   Usage (Contact Count)
            0x15, 0x00,
            0x25, 0x05,
            0x75, 0x08,
            0x95, 0x01,
            0x81, 0x02,       //   Input (Data, Var, Abs)
            0x85, 0x02,       //   Report ID (2)
            0x09, 0x55,       //   Usage (Contact Count Maximum)
            0xB1, 0x02,       //   Feature (Data, Var, Abs)
            0xC0,             // End Collection
        ]
        return bytes
    }

    static func makeWindows10PointWithTHQADescriptor() -> [UInt8] {
        var bytes: [UInt8] = [
            0x05, 0x0D,       // Usage Page (Digitizers)
            0x09, 0x04,       // Usage (Touch Screen)
            0xA1, 0x01,       // Collection (Application)
            0x85, 0x01,       //   Report ID (1)
        ]
        for _ in 0..<10 {
            bytes += fingerCollection(maxX: 2624, maxY: 1856)
        }
        bytes += [
            0x05, 0x0D,       //   Usage Page (Digitizers)
            0x09, 0x54,       //   Usage (Contact Count)
            0x15, 0x00,
            0x25, 0x0A,
            0x75, 0x08,
            0x95, 0x01,
            0x81, 0x02,       //   Input
            0x85, 0x0A,       //   Report ID (10)
            0x09, 0x55,       //   Usage (Contact Count Maximum)
            0xB1, 0x02,       //   Feature
            0x85, 0x0B,       //   Report ID (11)
            0x09, 0x52,       //   Usage (Device Mode / Input Mode)
            0x09, 0x57,       //   Usage (Surface Switch)
            0x09, 0x58,       //   Usage (Button Switch)
            0x95, 0x03,       //   Report Count (3)
            0xB1, 0x02,       //   Feature
            0x85, 0x44,       //   Report ID (68)
            0x06, 0x00, 0xFF, //   Usage Page (0xFF00)
            0x09, 0xC5,       //   Usage (0xC5 THQA)
            0x96, 0x00, 0x01, //   Report Count (256)
            0xB1, 0x02,       //   Feature
            0xC0,             // End Collection
        ]
        return bytes
    }

    @Test("Parses WCH 5-finger HID digitizer descriptor")
    func parsesWCH5Finger() {
        let parsed = HIDDescriptorParser.parse(Self.makeWCH5FingerDescriptor())
        #expect(parsed.deviceKind == .multiTouchHID)
        #expect(parsed.usesReportIDs == true)
        #expect(parsed.warnings.isEmpty)

        let rep = parsed.inputReports[0x01]
        #expect(rep != nil)
        #expect(rep?.fingers.count == 5)
        #expect(rep?.fingers.first?.x?.logicalMax == 4096)
        #expect(rep?.fingers.first?.y?.logicalMax == 4096)
        #expect(rep?.contactCount != nil)
        #expect(parsed.contactCountMaxFeature?.reportID == 0x02)
    }

    @Test("Parses Windows 10-point descriptor with THQA and Feature switches")
    func parsesWindowsTHQAAndFeatures() {
        let parsed = HIDDescriptorParser.parse(Self.makeWindows10PointWithTHQADescriptor())
        #expect(parsed.deviceKind == .multiTouchHID)
        #expect(parsed.inputReports[0x01]?.fingers.count == 10)
        #expect(parsed.thqaCertificationReportIDs == [0x44])
        #expect(parsed.contactCountMaxFeature?.reportID == 0x0A)
        #expect(parsed.inputModeFeature?.reportID == 0x0B)
        #expect(parsed.surfaceSwitchFeature?.reportID == 0x0B)
        #expect(parsed.buttonSwitchFeature?.reportID == 0x0B)
    }

    @Test("Detects ELAN Report Count 2 duplicated 16-bit X/Y quirk")
    func detectsElanDuplicated16Bit() {
        var bytes: [UInt8] = [0x05, 0x0D, 0x09, 0x04, 0xA1, 0x01, 0x85, 0x01]
        bytes += Self.fingerCollection(maxX: 2624, maxY: 1856, duplicatedXY: true)
        bytes += [0xC0]

        let parsed = HIDDescriptorParser.parse(bytes)
        #expect(parsed.deviceKind == .multiTouchHID)
        let finger = parsed.inputReports[0x01]?.fingers.first
        #expect(finger?.x?.duplicated16Bit == true)
        #expect(finger?.y?.duplicated16Bit == true)
        #expect(finger?.x?.logicalMax == 2624)
        #expect(finger?.y?.logicalMax == 1856)
    }

    @Test("Classifies absolute mouse vs relative mouse vs stylus-only")
    func classifiesMouseAndStylus() {
        let absMouse: [UInt8] = [
            0x05, 0x01, // Usage Page (Generic Desktop)
            0x09, 0x02, // Usage (Mouse)
            0xA1, 0x01, // Collection (Application)
            0x05, 0x09, //   Usage Page (Button)
            0x19, 0x01, //   Usage Min (1)
            0x29, 0x01, //   Usage Max (1)
            0x15, 0x00, 0x25, 0x01,
            0x75, 0x01, 0x95, 0x01,
            0x81, 0x02, //   Input (Data, Var, Abs)
            0x95, 0x07, 0x81, 0x03,
            0x05, 0x01, //   Usage Page (Generic Desktop)
            0x09, 0x30, //   Usage (X)
            0x09, 0x31, //   Usage (Y)
            0x15, 0x00,
            0x26, 0xFF, 0x0F, // Logical Max (4095)
            0x75, 0x10, 0x95, 0x02,
            0x81, 0x02, //   Input (Data, Var, Abs)
            0xC0,
        ]
        let parsedAbs = HIDDescriptorParser.parse(absMouse)
        #expect(parsedAbs.deviceKind == .singleTouchAbsoluteMouse)
        #expect(parsedAbs.usesReportIDs == false)
        #expect(parsedAbs.inputReports[0]?.mouseX?.logicalMax == 4095)

        var relMouse = absMouse
        relMouse[relMouse.count - 2] = 0x06 // Input (Data, Var, Rel)
        #expect(HIDDescriptorParser.parse(relMouse).deviceKind == .unsupported)

        let stylusOnly: [UInt8] = [
            0x05, 0x0D, // Digitizers
            0x09, 0x02, // Pen
            0xA1, 0x01,
            0x09, 0x20, // Stylus
            0xA1, 0x02,
            0x09, 0x42, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x01, 0x81, 0x02,
            0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x26, 0xFF, 0x0F, 0x75, 0x10, 0x95, 0x02, 0x81, 0x02,
            0xC0, 0xC0,
        ]
        #expect(HIDDescriptorParser.parse(stylusOnly).deviceKind == .unsupported)
    }

    @Test("Handles truncated and malformed bytecode without crashing")
    func handlesTruncatedBytes() {
        let truncated: [UInt8] = [0x05, 0x0D, 0x09, 0x04, 0xFE, 0x10]
        let parsed = HIDDescriptorParser.parse(truncated)
        #expect(parsed.deviceKind == .unsupported)
        #expect(!parsed.warnings.isEmpty)
    }

    /// Exact 455-byte ReportDescriptor captured from live Paperlike 103 (`1a86:e5e3` USB2IIC_CTP_CONTROL).
    static let realPaperlike103ReportDescriptorHex =
        "050d0904a10185010922a10209421500250175019501810295078101750809519501810205012600107510550e6511093035004679088102260010464c0509318102050d09488102c00922a10209421500250175019501810295078101750809519501810205012600107510550e6511093035004679088102260010464c0509318102050d09488102c00922a10209421500250175019501810295078101750809519501810205012600107510550e6511093035004679088102260010464c0509318102050d09488102c00922a10209421500250175019501810295078101750809519501810205012600107510550e6511093035004679088102260010464c0509318102050d09488102c00922a10209421500250175019501810295078101750809519501810205012600107510550e6511093035004679088102260010464c0509318102050d09488102c00922a10209421500250175019501810295078101750809519501810205012600107510550e6511093035004679088102260010464c0509318102050d09488102c0050d27ffff0000751095010956810209541500257f950175088102850209559501250ab10285030600ff09c5150026ff007508960001b102c0"

    static func hexToBytes(_ hex: String) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            if let b = UInt8(hex[idx..<next], radix: 16) {
                bytes.append(b)
            }
            idx = next
        }
        return bytes
    }

    @Test("Parses real live Paperlike 103 (1a86:e5e3) 455-byte HID descriptor")
    func parsesRealPaperlike103Descriptor() {
        let bytes = Self.hexToBytes(Self.realPaperlike103ReportDescriptorHex)
        #expect(bytes.count == 455)

        let parsed = HIDDescriptorParser.parse(bytes)
        #expect(parsed.deviceKind == .multiTouchHID)
        #expect(parsed.usesReportIDs == true)
        #expect(parsed.warnings.isEmpty)

        let rep = parsed.inputReports[0x01]
        #expect(rep != nil)
        #expect(rep?.fingers.count == 6)
        #expect(rep?.byteLength == 51) // 52 bytes including leading Report ID 0x01
        #expect(rep?.fingers.first?.x?.logicalMin == 0)
        #expect(rep?.fingers.first?.x?.logicalMax == 4096)
        #expect(rep?.fingers.first?.y?.logicalMin == 0)
        #expect(rep?.fingers.first?.y?.logicalMax == 4096)
        #expect(parsed.contactCountMaxFeature?.reportID == 0x02)
        #expect(parsed.thqaCertificationReportIDs == [0x03])
    }

    @Test("Safely bounds malicious oversized ReportSize, ReportCount, and deep collections")
    func boundsMaliciousOversizedDescriptor() {
        var evil: [UInt8] = [
            0x05, 0x0D,                         // Usage Page (Digitizers)
            0x09, 0x04,                         // Usage (Touch Screen)
            0xA1, 0x01,                         // Collection (Application)
            0x85, 0x01,                         //   Report ID (1)
            0x77, 0xFF, 0xFF, 0xFF, 0xFF,       //   Report Size (0xFFFFFFFF)
            0x97, 0xFF, 0xFF, 0xFF, 0xFF,       //   Report Count (0xFFFFFFFF)
            0x81, 0x02,                         //   Input (Data, Var, Abs)
            0xB1, 0x02,                         //   Feature (Data, Var, Abs)
        ]
        // Deeply nested collections (>32)
        for _ in 0..<64 {
            evil += [0xA1, 0x02]
        }
        for _ in 0..<64 {
            evil += [0xC0]
        }
        evil.append(0xC0)

        let parsed = HIDDescriptorParser.parse(evil)
        #expect(!parsed.warnings.isEmpty)
        for rep in parsed.inputReports.values {
            #expect(rep.byteLength <= 4096)
        }
        for feat in parsed.featureFields {
            #expect(feat.bitSize <= 256)
            #expect(feat.reportCount <= 4096)
            #expect(feat.byteLength <= 4096)
        }
    }
}
