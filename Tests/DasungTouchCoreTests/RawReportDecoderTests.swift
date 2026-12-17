import Testing
@testable import DasungTouchCore

@Suite("Raw Report Decoder")
struct RawReportDecoderTests {
    @Test("Decodes multi-finger WCH HID input reports and lift frames")
    func decodesMultiFingerHIDReports() {
        let descriptor = HIDDescriptorParser.parse(HIDDescriptorParserTests.makeWCH5FingerDescriptor())

        // Report ID 1, 5 slots * 6 bytes + 1 count byte = 32 bytes
        var report = [UInt8](repeating: 0, count: 32)
        report[0] = 0x01 // Report ID
        // Slot 0: tip=1, contactID=1, X=2048 (0x0800), Y=1024 (0x0400)
        report[1] = 0x01
        report[2] = 0x01
        report[3] = 0x00; report[4] = 0x08
        report[5] = 0x00; report[6] = 0x04
        // Slot 1: tip=1, contactID=2, X=3072 (0x0C00), Y=3072 (0x0C00)
        report[7] = 0x01
        report[8] = 0x02
        report[9] = 0x00; report[10] = 0x0C
        report[11] = 0x00; report[12] = 0x0C
        report[31] = 2 // Contact Count

        let twoFingers = RawReportDecoder.decodeHIDInputReport(report, descriptor: descriptor)
        #expect(twoFingers?.count == 2)
        #expect(twoFingers?[0].id == 1)
        #expect(abs((twoFingers?[0].x ?? 0) - 0.5) < 0.001)
        #expect(abs((twoFingers?[0].y ?? 0) - 0.25) < 0.001)
        #expect(twoFingers?[1].id == 2)
        #expect(abs((twoFingers?[1].x ?? 0) - 0.75) < 0.001)

        // Finger 1 lifts (tip=0), count=1 (only slot 0 included or slot 0 lifted)
        report[1] = 0x00 // tip=0 on slot 0
        report[31] = 1
        let lifted = RawReportDecoder.decodeHIDInputReport(report, descriptor: descriptor)
        #expect(lifted?.isEmpty == true)

        // Contact count == 0 clears immediately
        report[1] = 0x01
        report[31] = 0
        let zeroCount = RawReportDecoder.decodeHIDInputReport(report, descriptor: descriptor)
        #expect(zeroCount?.isEmpty == true)
    }

    @Test("Unpacks ELAN duplicated 16-bit X/Y values (0x043C043C -> 1084)")
    func unpacksDuplicated16BitValues() {
        #expect(RawReportDecoder.unpackDuplicated16Bit(0x043C_043C, logicalMax: 2624) == 1084)
        #expect(RawReportDecoder.unpackDuplicated16Bit(0x04B4_04B4, logicalMax: 1856) == 1204)
        #expect(RawReportDecoder.unpackDuplicated16Bit(1500, logicalMax: 2624) == 1500)
    }

    @Test("Decodes single-touch absolute mouse press and release")
    func decodesAbsoluteMouseReport() {
        let absMouse: [UInt8] = [
            0x05, 0x01, 0x09, 0x02, 0xA1, 0x01,
            0x05, 0x09, 0x19, 0x01, 0x29, 0x01, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x01, 0x81, 0x02,
            0x95, 0x07, 0x81, 0x03,
            0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x15, 0x00, 0x26, 0xFF, 0x0F, 0x75, 0x10, 0x95, 0x02, 0x81, 0x02,
            0xC0,
        ]
        let descriptor = HIDDescriptorParser.parse(absMouse)

        // Button=1, X=2047 (FF 07), Y=4095 (FF 0F)
        let down = RawReportDecoder.decodeAbsoluteMouseReport([0x01, 0xFF, 0x07, 0xFF, 0x0F], descriptor: descriptor)
        #expect(down?.count == 1)
        #expect(abs((down?[0].x ?? 0) - (2047.0 / 4095.0)) < 0.001)
        #expect(abs((down?[0].y ?? 0) - 1.0) < 0.001)

        let up = RawReportDecoder.decodeAbsoluteMouseReport([0x00, 0xFF, 0x07, 0xFF, 0x0F], descriptor: descriptor)
        #expect(up?.isEmpty == true)
    }

    @Test("Verifies all KnownController raw USB report samples")
    func verifiesKnownControllerSamples() {
        for controller in KnownController.all {
            guard let rawSpec = controller.rawInterface else { continue }
            #expect(!rawSpec.samples.isEmpty)
            for sample in rawSpec.samples {
                let bytes = sample.bytes(for: rawSpec.layout)
                #expect(bytes != nil)
                let decoded = bytes.flatMap {
                    RawReportDecoder.decodeRawLayout($0, layout: rawSpec.layout)
                }
                #expect(decoded != nil)
                #expect(decoded?.count == sample.contacts.count)
                for contact in decoded ?? [] {
                    let expected = sample.contacts[contact.id]
                    #expect(expected != nil)
                    if let expected {
                        let ex = Double(expected.x) / rawSpec.layout.maxX
                        let ey = Double(expected.y) / rawSpec.layout.maxY
                        #expect(abs(contact.x - ex) < 1e-6)
                        #expect(abs(contact.y - ey) < 1e-6)
                    }
                }
            }
        }
    }

    @Test("Decodes 52-byte real Paperlike 103 Report ID 0x01 packets (1, 2 fingers, and lift)")
    func decodesRealPaperlike103Packets() {
        let bytes = HIDDescriptorParserTests.hexToBytes(HIDDescriptorParserTests.realPaperlike103ReportDescriptorHex)
        let descriptor = HIDDescriptorParser.parse(bytes)

        // 52-byte packet: Report ID (1) + 6 slots * 8 bytes + Scan Time (2) + Contact Count (1)
        var packet = [UInt8](repeating: 0, count: 52)
        packet[0] = 0x01
        // Slot 0 (offset 1): tip=1, contactID=1, X=2048 (0x0800), Y=1024 (0x0400), Width=10
        packet[1] = 0x01
        packet[2] = 0x01
        packet[3] = 0x00; packet[4] = 0x08
        packet[5] = 0x00; packet[6] = 0x04
        packet[7] = 0x0A; packet[8] = 0x00
        packet[51] = 1 // Contact Count

        let oneFinger = RawReportDecoder.decodeHIDInputReport(packet, descriptor: descriptor)
        #expect(oneFinger?.count == 1)
        #expect(oneFinger?[0].id == 1)
        #expect(abs((oneFinger?[0].x ?? 0) - 0.5) < 0.001)
        #expect(abs((oneFinger?[0].y ?? 0) - 0.25) < 0.001)

        // Add Slot 1 (offset 9): tip=1, contactID=3, X=3072 (0x0C00), Y=3072 (0x0C00)
        packet[9] = 0x01
        packet[10] = 0x03
        packet[11] = 0x00; packet[12] = 0x0C
        packet[13] = 0x00; packet[14] = 0x0C
        packet[51] = 2

        let twoFingers = RawReportDecoder.decodeHIDInputReport(packet, descriptor: descriptor)
        #expect(twoFingers?.count == 2)
        #expect(twoFingers?[1].id == 3)
        #expect(abs((twoFingers?[1].x ?? 0) - 0.75) < 0.001)

        // Lift with count=1 and tip=0
        packet[1] = 0x00
        packet[51] = 1
        let lifted = RawReportDecoder.decodeHIDInputReport(packet, descriptor: descriptor)
        #expect(lifted?.isEmpty == true)
    }
}
