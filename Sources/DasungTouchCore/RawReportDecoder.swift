import CoreGraphics
import Foundation

/// Decodes raw HID Input Reports, Absolute Mouse reports, and vendor raw USB frames.
public enum RawReportDecoder {
    /// Decodes a multi-touch HID Input report using the device's parsed descriptor.
    public static func decodeHIDInputReport(
        _ bytes: [UInt8],
        descriptor: ParsedHIDDescriptor
    ) -> [TouchContact]? {
        guard descriptor.deviceKind == .multiTouchHID else { return nil }
        let reportID: UInt8
        let bitBase: Int
        if descriptor.usesReportIDs {
            guard !bytes.isEmpty else { return nil }
            reportID = bytes[0]
            bitBase = 8
        } else {
            reportID = 0
            bitBase = 0
        }

        guard let schema = descriptor.inputReports[reportID], !schema.fingers.isEmpty else {
            return nil
        }

        var slotLimit = schema.fingers.count
        if let countField = schema.contactCount,
           let count = readBitField(bytes: bytes, bitBase: bitBase, field: countField) {
            if count == 0 {
                return []
            }
            slotLimit = min(slotLimit, count)
        }

        var contacts: [TouchContact] = []
        contacts.reserveCapacity(slotLimit)
        for index in 0..<slotLimit {
            let slot = schema.fingers[index]
            guard let tipField = slot.tipSwitch,
                  let xField = slot.x,
                  let yField = slot.y else { continue }

            let tip = (readBitField(bytes: bytes, bitBase: bitBase, field: tipField) ?? 0) != 0
            guard tip else { continue }

            guard let rawX = readCoordinateField(bytes: bytes, bitBase: bitBase, field: xField),
                  let rawY = readCoordinateField(bytes: bytes, bitBase: bitBase, field: yField) else {
                continue
            }

            let inRange = slot.inRange.flatMap {
                readBitField(bytes: bytes, bitBase: bitBase, field: $0)
            }.map { $0 != 0 } ?? true

            let contactID = slot.contactID.flatMap {
                readBitField(bytes: bytes, bitBase: bitBase, field: $0)
            } ?? index

            let nx = normalize(rawX, min: xField.logicalMin, max: xField.logicalMax)
            let ny = normalize(rawY, min: yField.logicalMin, max: yField.logicalMax)
            contacts.append(TouchContact(id: contactID, x: nx, y: ny, tip: true, inRange: inRange))
        }
        return contacts
    }

    /// Decodes a single-touch absolute mouse HID report into 0 or 1 `TouchContact`.
    public static func decodeAbsoluteMouseReport(
        _ bytes: [UInt8],
        descriptor: ParsedHIDDescriptor
    ) -> [TouchContact]? {
        let reportID: UInt8
        let bitBase: Int
        if descriptor.usesReportIDs {
            guard !bytes.isEmpty else { return nil }
            reportID = bytes[0]
            bitBase = 8
        } else {
            reportID = 0
            bitBase = 0
        }

        guard let schema = descriptor.inputReports[reportID],
              let xField = schema.mouseX,
              let yField = schema.mouseY,
              let buttonField = schema.mouseButton1 else {
            return nil
        }

        let button = (readBitField(bytes: bytes, bitBase: bitBase, field: buttonField) ?? 0) != 0
        guard button else { return [] }

        guard let rawX = readCoordinateField(bytes: bytes, bitBase: bitBase, field: xField),
              let rawY = readCoordinateField(bytes: bytes, bitBase: bitBase, field: yField) else {
            return nil
        }

        let nx = normalize(rawX, min: xField.logicalMin, max: xField.logicalMax)
        let ny = normalize(rawY, min: yField.logicalMin, max: yField.logicalMax)
        return [TouchContact(id: 0, x: nx, y: ny, tip: true)]
    }

    /// Decodes a raw fixed-offset vendor interrupt-IN packet.
    public static func decodeRawLayout(
        _ bytes: [UInt8],
        layout: RawReportLayout
    ) -> [TouchContact]? {
        let countAt = layout.countOffset ?? (bytes.count - 1)
        let minRequired = layout.firstContact + layout.contactSize + (layout.countOffset == nil ? 1 : 0)
        guard bytes.first == layout.reportID,
              bytes.count >= minRequired,
              countAt > 0, countAt < bytes.count else {
            return nil
        }

        let reportedCount = Int(bytes[countAt])
        if reportedCount == 0 {
            return []
        }

        let limit = min(reportedCount, layout.maxContacts)
        var contacts: [TouchContact] = []
        contacts.reserveCapacity(limit)

        for k in 0..<limit {
            let start = layout.firstContact + k * layout.contactSize
            let end = start + layout.contactSize
            guard end <= bytes.count else { break }
            if layout.countOffset == nil && end > countAt { break }

            let status = bytes[start]
            guard (status & layout.tipMask) != 0 else { continue }
            guard start + layout.xOffset + 1 < bytes.count,
                  start + layout.yOffset + 1 < bytes.count else { break }

            let rawX = Int(bytes[start + layout.xOffset]) | (Int(bytes[start + layout.xOffset + 1]) << 8)
            let rawY = Int(bytes[start + layout.yOffset]) | (Int(bytes[start + layout.yOffset + 1]) << 8)
            let id = layout.idShift < 8 ? Int(status >> layout.idShift) : k
            let nx = clamp01(Double(rawX) / layout.maxX)
            let ny = clamp01(Double(rawY) / layout.maxY)
            contacts.append(TouchContact(id: id, x: nx, y: ny, tip: true))
        }
        return contacts
    }

    /// Unpacks 32-bit coalesced X/Y values produced when a panel declares `Report Count 2`
    /// on a 16-bit axis (observed on ELAN and related Windows-spec controllers on macOS).
    public static func unpackDuplicated16Bit(_ raw: Int, logicalMax: Int) -> Int {
        guard logicalMax > 0, raw > logicalMax else { return raw }
        let low = raw & 0xFFFF
        let high = (raw >> 16) & 0xFFFF
        if low == high {
            return low
        }
        if high == 0 && low <= logicalMax {
            return low
        }
        return raw
    }

    public static func normalize(_ raw: Int, min: Int, max: Int) -> Double {
        let span = max - min
        guard span > 0 else { return 0 }
        return clamp01(Double(raw - min) / Double(span))
    }

    private static func readCoordinateField(
        bytes: [UInt8],
        bitBase: Int,
        field: HIDBitField
    ) -> Int? {
        if field.duplicated16Bit && field.bitSize == 16 && field.reportCount == 2 {
            let wideField = HIDBitField(
                usagePage: field.usagePage,
                usage: field.usage,
                bitOffset: field.bitOffset,
                bitSize: 32,
                reportCount: 1,
                logicalMin: field.logicalMin,
                logicalMax: field.logicalMax,
                isRelative: field.isRelative,
                duplicated16Bit: true
            )
            guard let raw32 = readBitField(bytes: bytes, bitBase: bitBase, field: wideField) else {
                return nil
            }
            return unpackDuplicated16Bit(raw32, logicalMax: field.logicalMax)
        }
        return readBitField(bytes: bytes, bitBase: bitBase, field: field)
    }

    public static func readBitField(
        bytes: [UInt8],
        bitBase: Int,
        field: HIDBitField
    ) -> Int? {
        let offset = bitBase + field.bitOffset
        let width = field.bitSize
        guard offset >= 0, width > 0, width <= 32 else { return nil }
        guard (offset + width + 7) / 8 <= bytes.count else { return nil }

        var raw: UInt64 = 0
        for b in 0..<width {
            let bitPos = offset + b
            let bit = (bytes[bitPos >> 3] >> (bitPos & 7)) & 1
            raw |= UInt64(bit) << b
        }

        if field.isSigned && width < 64 && ((raw >> (width - 1)) & 1) != 0 {
            let extended = raw | (~0 << width)
            return Int(Int64(bitPattern: extended))
        }
        return Int(raw)
    }

    private static func clamp01(_ v: Double) -> Double {
        Swift.min(1.0, Swift.max(0.0, v))
    }
}
