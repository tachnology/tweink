import Foundation

/// A scalar HID field inside an Input report, located at an exact bit offset.
public struct HIDBitField: Equatable, Sendable {
    public let usagePage: UInt16
    public let usage: UInt16
    public let bitOffset: Int
    public let bitSize: Int
    public let reportCount: Int
    public let logicalMin: Int
    public let logicalMax: Int
    public let isRelative: Bool
    public let duplicated16Bit: Bool

    public var isSigned: Bool { logicalMin < 0 }

    public init(
        usagePage: UInt16,
        usage: UInt16,
        bitOffset: Int,
        bitSize: Int,
        reportCount: Int = 1,
        logicalMin: Int,
        logicalMax: Int,
        isRelative: Bool = false,
        duplicated16Bit: Bool = false
    ) {
        self.usagePage = usagePage
        self.usage = usage
        self.bitOffset = bitOffset
        self.bitSize = bitSize
        self.reportCount = reportCount
        self.logicalMin = logicalMin
        self.logicalMax = logicalMax
        self.isRelative = isRelative
        self.duplicated16Bit = duplicated16Bit
    }
}

/// Parsed fields belonging to one Finger collection (`0x0D/0x22`).
public struct FingerSlotSchema: Equatable, Sendable {
    public var tipSwitch: HIDBitField?
    public var inRange: HIDBitField?
    public var contactID: HIDBitField?
    public var x: HIDBitField?
    public var y: HIDBitField?

    public var isComplete: Bool {
        tipSwitch != nil && x != nil && y != nil
    }
}

/// Parsed schema for a single Input Report ID (or ID 0 when Report IDs are unused).
public struct InputReportSchema: Equatable, Sendable {
    public let reportID: UInt8
    public var totalBits: Int
    public var fingers: [FingerSlotSchema]
    public var contactCount: HIDBitField?
    public var mouseX: HIDBitField?
    public var mouseY: HIDBitField?
    public var mouseButton1: HIDBitField?

    public var byteLength: Int { (totalBits + 7) / 8 }
}

/// Parsed HID Feature item metadata needed for Windows HID Touch handshake.
public struct HIDFeatureField: Equatable, Sendable {
    public let reportID: UInt8
    public let usagePage: UInt16
    public let usage: UInt16
    public let bitSize: Int
    public let reportCount: Int

    public var byteLength: Int {
        let clampedBits = min(256, max(0, bitSize))
        let clampedCount = min(4096, max(0, reportCount))
        let (bits, overflow) = clampedBits.multipliedReportingOverflow(by: clampedCount)
        if overflow || bits > 65_536 {
            return 4096
        }
        return min(4096, max(1, (bits + 7) / 8))
    }
}

/// Result of parsing a raw USB HID report descriptor byte array.
public struct ParsedHIDDescriptor: Equatable, Sendable {
    public let rawBytes: [UInt8]
    public let deviceKind: DeviceKind
    public let usesReportIDs: Bool
    public let inputReports: [UInt8: InputReportSchema]
    public let featureFields: [HIDFeatureField]
    public let warnings: [String]

    public var thqaCertificationReportIDs: [UInt8] {
        var seen = Set<UInt8>()
        var ids: [UInt8] = []
        for f in featureFields {
            let isTHQA = (f.usagePage == 0xFF00 && f.usage == 0xC5)
                || (f.usagePage == 0x000D && f.usage == 0xC5)
                || (f.byteLength >= 256 && f.usagePage >= 0xFF00)
            if isTHQA && seen.insert(f.reportID).inserted {
                ids.append(f.reportID)
            }
        }
        return ids
    }

    public var contactCountMaxFeature: HIDFeatureField? {
        featureFields.first { $0.usagePage == 0x0D && $0.usage == 0x55 }
    }

    public var inputModeFeature: HIDFeatureField? {
        featureFields.first { $0.usagePage == 0x0D && $0.usage == 0x52 }
    }

    public var surfaceSwitchFeature: HIDFeatureField? {
        featureFields.first { $0.usagePage == 0x0D && $0.usage == 0x57 }
    }

    public var buttonSwitchFeature: HIDFeatureField? {
        featureFields.first { $0.usagePage == 0x0D && $0.usage == 0x58 }
    }

    public func prettySummary() -> String {
        var lines: [String] = []
        lines.append("HID Kind: \(deviceKind.displayLabel) (usesReportIDs=\(usesReportIDs), bytes=\(rawBytes.count))")
        for id in inputReports.keys.sorted() {
            guard let rep = inputReports[id] else { continue }
            var desc = "  Input Report \(id == 0 && !usesReportIDs ? "(no ID)" : String(format: "0x%02X", id)): \(rep.byteLength) byte(s)"
            if !rep.fingers.isEmpty {
                let firstX = rep.fingers.first?.x
                let firstY = rep.fingers.first?.y
                let rangeStr = (firstX != nil && firstY != nil)
                    ? " X[\(firstX!.logicalMin)..\(firstX!.logicalMax)] Y[\(firstY!.logicalMin)..\(firstY!.logicalMax)]"
                    : ""
                let dup = (firstX?.duplicated16Bit == true || firstY?.duplicated16Bit == true) ? " [duplicated-16bit quirk]" : ""
                desc += ", \(rep.fingers.count) finger slot(s)\(rangeStr)\(dup)"
            }
            if rep.mouseX != nil && rep.mouseY != nil {
                desc += ", AbsMouse X[\(rep.mouseX!.logicalMin)..\(rep.mouseX!.logicalMax)] Y[\(rep.mouseY!.logicalMin)..\(rep.mouseY!.logicalMax)]"
            }
            lines.append(desc)
        }
        if !featureFields.isEmpty {
            let featSummary = featureFields.map {
                String(format: "ID=0x%02X (0x%04X:0x%04X, %dB)", $0.reportID, $0.usagePage, $0.usage, $0.byteLength)
            }.joined(separator: ", ")
            lines.append("  Features: \(featSummary)")
        }
        if !warnings.isEmpty {
            lines.append("  Warnings: \(warnings.joined(separator: "; "))")
        }
        return lines.joined(separator: "\n")
    }
}

/// Pure-Swift parser for USB HID 1.11 Report Descriptors.
public enum HIDDescriptorParser {
    private struct GlobalState {
        var usagePage: UInt16 = 0
        var logicalMin: Int = 0
        var logicalMax: Int = 0
        var reportSize: Int = 0
        var reportCount: Int = 0
        var reportID: UInt8 = 0
    }

    private struct LocalState {
        var usages: [UInt32] = []
        var usageMin: UInt32?
        var usageMax: UInt32?

        mutating func reset() {
            usages.removeAll(keepingCapacity: true)
            usageMin = nil
            usageMax = nil
        }

        func resolvedUsages(defaultPage: UInt16) -> [UInt32] {
            if !usages.isEmpty {
                return usages
            }
            if let minU = usageMin, let maxU = usageMax, maxU >= minU {
                let count = min(Int(maxU - minU) + 1, 256)
                return (0..<count).map { minU + UInt32($0) }
            }
            _ = defaultPage
            return []
        }
    }

    private struct CollectionEntry {
        let collectionType: UInt8
        let usagePage: UInt16
        let usage: UInt16
        var fingerIndex: Int?
    }

    public static func parse(_ bytes: [UInt8]) -> ParsedHIDDescriptor {
        var global = GlobalState()
        var globalStack: [GlobalState] = []
        var local = LocalState()
        var collectionStack: [CollectionEntry] = []

        var usesReportIDs = false
        var inputReports: [UInt8: InputReportSchema] = [:]
        var featureFields: [HIDFeatureField] = []
        var warnings: [String] = []

        var sawTouchScreenApp = false
        var sawMouseApp = false
        var sawValidFinger = false
        var sawAbsMouse = false
        var sawRelativeMouse = false
        var sawPenOrStylus = false

        var activeFingerReportID: UInt8?
        var activeFingerSlot: FingerSlotSchema?

        func ensureReport(_ id: UInt8) -> InputReportSchema {
            inputReports[id] ?? InputReportSchema(reportID: id, totalBits: 0, fingers: [])
        }

        var idx = 0
        while idx < bytes.count {
            let header = bytes[idx]
            if header == 0xFE {
                // Long item: 0xFE, bDataSize, bLongItemTag, data...
                guard idx + 2 < bytes.count else {
                    warnings.append("Truncated long HID item at offset \(idx)")
                    break
                }
                let dataSize = Int(bytes[idx + 1])
                let nextIdx = idx + 3 + dataSize
                guard nextIdx <= bytes.count else {
                    warnings.append("Truncated long HID item payload at offset \(idx)")
                    break
                }
                idx = nextIdx
                continue
            }

            let sizeCode = Int(header & 0x03)
            let dataSize = sizeCode == 3 ? 4 : sizeCode
            let itemType = (header >> 2) & 0x03
            let tag = (header >> 4) & 0x0F

            guard idx + 1 + dataSize <= bytes.count else {
                warnings.append("Truncated short HID item at offset \(idx)")
                break
            }
            let payload = Array(bytes[(idx + 1)..<(idx + 1 + dataSize)])
            idx += 1 + dataSize

            switch itemType {
            case 1: // Global
                switch tag {
                case 0x00:
                    global.usagePage = UInt16(truncatingIfNeeded: unsignedValue(payload))
                case 0x01:
                    global.logicalMin = signedValue(payload)
                case 0x02:
                    let s = signedValue(payload)
                    if global.logicalMin >= 0 && s < 0 {
                        global.logicalMax = Int(clamping: unsignedValue(payload))
                    } else {
                        global.logicalMax = s
                    }
                case 0x07:
                    let rawSize = unsignedValue(payload)
                    if rawSize > 256 {
                        warnings.append("Clamped oversized HID ReportSize \(rawSize) to 256")
                        global.reportSize = 256
                    } else {
                        global.reportSize = Int(rawSize)
                    }
                case 0x08:
                    global.reportID = UInt8(truncatingIfNeeded: unsignedValue(payload))
                    usesReportIDs = true
                case 0x09:
                    let rawCount = unsignedValue(payload)
                    if rawCount > 4096 {
                        warnings.append("Clamped oversized HID ReportCount \(rawCount) to 4096")
                        global.reportCount = 4096
                    } else {
                        global.reportCount = Int(rawCount)
                    }
                case 0x0A:
                    if globalStack.count < 32 {
                        globalStack.append(global)
                    } else {
                        warnings.append("HID Global stack depth limit exceeded")
                    }
                case 0x0B:
                    if let popped = globalStack.popLast() {
                        global = popped
                    } else {
                        warnings.append("HID Pop with empty global stack")
                    }
                default:
                    break
                }

            case 2: // Local
                switch tag {
                case 0x00:
                    let u = decodeUsage(payload, defaultPage: global.usagePage)
                    if local.usages.count < 512 {
                        local.usages.append(u)
                    }
                case 0x01:
                    local.usageMin = decodeUsage(payload, defaultPage: global.usagePage)
                case 0x02:
                    local.usageMax = decodeUsage(payload, defaultPage: global.usagePage)
                default:
                    break
                }

            case 0: // Main
                switch tag {
                case 0x0A: // Collection
                    let colType = payload.first ?? 0
                    let fullUsage = local.resolvedUsages(defaultPage: global.usagePage).first
                        ?? (UInt32(global.usagePage) << 16)
                    let page = UInt16((fullUsage >> 16) & 0xFFFF)
                    let usage = UInt16(fullUsage & 0xFFFF)

                    if colType == 0x01 { // Application
                        if page == 0x0D && usage == 0x04 { sawTouchScreenApp = true }
                        if page == 0x0D && (usage == 0x02 || usage == 0x20) { sawPenOrStylus = true }
                        if page == 0x01 && usage == 0x02 { sawMouseApp = true }
                    }

                    let insideTouchApp = collectionStack.contains {
                        $0.collectionType == 0x01 && $0.usagePage == 0x0D && $0.usage == 0x04
                    }
                    let insidePen = collectionStack.contains {
                        $0.usagePage == 0x0D && ($0.usage == 0x02 || $0.usage == 0x20)
                    }

                    var fingerIdx: Int?
                    if insideTouchApp && !insidePen && page == 0x0D && usage == 0x22 {
                        activeFingerSlot = FingerSlotSchema()
                        activeFingerReportID = nil
                        fingerIdx = collectionStack.count
                    }
                    if collectionStack.count < 32 {
                        collectionStack.append(CollectionEntry(
                            collectionType: colType,
                            usagePage: page,
                            usage: usage,
                            fingerIndex: fingerIdx
                        ))
                    } else {
                        warnings.append("HID Collection nesting depth limit exceeded")
                    }
                    local.reset()

                case 0x0C: // End Collection
                    if let popped = collectionStack.popLast(), popped.fingerIndex != nil {
                        if let slot = activeFingerSlot, slot.isComplete {
                            let repID = activeFingerReportID ?? global.reportID
                            var rep = ensureReport(repID)
                            rep.fingers.append(slot)
                            inputReports[repID] = rep
                            sawValidFinger = true
                        }
                        activeFingerSlot = nil
                        activeFingerReportID = nil
                    }
                    local.reset()

                case 0x08: // Input
                    let flags = payload.first ?? 0
                    let isConstant = (flags & 0x01) != 0
                    let isRelative = (flags & 0x04) != 0
                    let usages = local.resolvedUsages(defaultPage: global.usagePage)

                    var rep = ensureReport(global.reportID)
                    let baseBit = rep.totalBits
                    let safeSize = min(256, max(0, global.reportSize))
                    let safeCount = min(4096, max(0, global.reportCount))
                    let (rawBitsForItem, mulOverflow) = safeSize.multipliedReportingOverflow(by: safeCount)
                    let (nextTotalBits, addOverflow) = rep.totalBits.addingReportingOverflow(rawBitsForItem)
                    if mulOverflow || addOverflow || nextTotalBits > 65_536 {
                        warnings.append("Skipped oversized HID Input item (bits overflow or > 65536)")
                        local.reset()
                        continue
                    }
                    let totalBitsForItem = rawBitsForItem

                    if !isConstant && safeSize > 0 && safeCount > 0 && !usages.isEmpty {
                        let insideTouchApp = collectionStack.contains {
                            $0.collectionType == 0x01 && $0.usagePage == 0x0D && $0.usage == 0x04
                        }
                        let insidePen = collectionStack.contains {
                            $0.usagePage == 0x0D && ($0.usage == 0x02 || $0.usage == 0x20)
                        }
                        let insideMouseApp = collectionStack.contains {
                            $0.collectionType == 0x01 && $0.usagePage == 0x01 && $0.usage == 0x02
                        }
                        let insideFinger = collectionStack.contains { $0.fingerIndex != nil }

                        // Detect ELAN Report Count == 2 duplicated 16-bit X/Y quirk:
                        // single usage (X or Y) with ReportSize=16 and ReportCount=2.
                        if usages.count == 1 && safeSize == 16 && safeCount == 2 {
                            let u = usages[0]
                            let page = UInt16((u >> 16) & 0xFFFF)
                            let usage = UInt16(u & 0xFFFF)
                            if page == 0x01 && (usage == 0x30 || usage == 0x31) {
                                let field = HIDBitField(
                                    usagePage: page,
                                    usage: usage,
                                    bitOffset: baseBit,
                                    bitSize: 16,
                                    reportCount: 2,
                                    logicalMin: global.logicalMin,
                                    logicalMax: global.logicalMax,
                                    isRelative: isRelative,
                                    duplicated16Bit: true
                                )
                                if insideFinger && !insidePen {
                                    activeFingerReportID = global.reportID
                                    if usage == 0x30 && activeFingerSlot?.x == nil { activeFingerSlot?.x = field }
                                    if usage == 0x31 && activeFingerSlot?.y == nil { activeFingerSlot?.y = field }
                                }
                                rep.totalBits += totalBitsForItem
                                inputReports[global.reportID] = rep
                                local.reset()
                                continue
                            }
                        }

                        for slotIdx in 0..<safeCount {
                            let u = usages[min(slotIdx, usages.count - 1)]
                            let page = UInt16((u >> 16) & 0xFFFF)
                            let usage = UInt16(u & 0xFFFF)
                            let field = HIDBitField(
                                usagePage: page,
                                usage: usage,
                                bitOffset: baseBit + slotIdx * safeSize,
                                bitSize: safeSize,
                                reportCount: 1,
                                logicalMin: global.logicalMin,
                                logicalMax: global.logicalMax,
                                isRelative: isRelative,
                                duplicated16Bit: false
                            )

                            if insideTouchApp && !insidePen {
                                if insideFinger {
                                    activeFingerReportID = global.reportID
                                    if page == 0x0D && usage == 0x42 && activeFingerSlot?.tipSwitch == nil {
                                        activeFingerSlot?.tipSwitch = field
                                    } else if page == 0x0D && usage == 0x32 && activeFingerSlot?.inRange == nil {
                                        activeFingerSlot?.inRange = field
                                    } else if page == 0x0D && usage == 0x51 && activeFingerSlot?.contactID == nil {
                                        activeFingerSlot?.contactID = field
                                    } else if page == 0x01 && usage == 0x30 && activeFingerSlot?.x == nil {
                                        activeFingerSlot?.x = field
                                    } else if page == 0x01 && usage == 0x31 && activeFingerSlot?.y == nil {
                                        activeFingerSlot?.y = field
                                    }
                                } else if page == 0x0D && usage == 0x54 && rep.contactCount == nil {
                                    rep.contactCount = field
                                }
                            } else if insideMouseApp {
                                if page == 0x01 && usage == 0x30 {
                                    if isRelative { sawRelativeMouse = true } else { rep.mouseX = field }
                                } else if page == 0x01 && usage == 0x31 {
                                    if isRelative { sawRelativeMouse = true } else { rep.mouseY = field }
                                } else if page == 0x09 && usage == 0x01 && rep.mouseButton1 == nil {
                                    rep.mouseButton1 = field
                                }
                            }
                        }

                        if insideMouseApp, let mx = rep.mouseX, let my = rep.mouseY,
                           !mx.isRelative, !my.isRelative, rep.mouseButton1 != nil {
                            sawAbsMouse = true
                        }
                    }

                    rep.totalBits += totalBitsForItem
                    inputReports[global.reportID] = rep
                    local.reset()

                case 0x0B: // Feature
                    let usages = local.resolvedUsages(defaultPage: global.usagePage)
                    if global.reportSize > 0 && global.reportCount > 0 && featureFields.count < 256 {
                        if !usages.isEmpty {
                            let uniqueCount = min(usages.count, global.reportCount, 256 - featureFields.count)
                            let perFieldCount = usages.count == 1 ? global.reportCount : 1
                            for idx in 0..<uniqueCount {
                                let u = usages[idx]
                                let page = UInt16((u >> 16) & 0xFFFF)
                                let usage = UInt16(u & 0xFFFF)
                                featureFields.append(HIDFeatureField(
                                    reportID: global.reportID,
                                    usagePage: page,
                                    usage: usage,
                                    bitSize: global.reportSize,
                                    reportCount: perFieldCount
                                ))
                            }
                        } else if global.usagePage >= 0xFF00 {
                            featureFields.append(HIDFeatureField(
                                reportID: global.reportID,
                                usagePage: global.usagePage,
                                usage: 0,
                                bitSize: global.reportSize,
                                reportCount: global.reportCount
                            ))
                        }
                    }
                    local.reset()

                case 0x09: // Output
                    local.reset()

                default:
                    local.reset()
                }

            default:
                break
            }
        }

        let kind: DeviceKind
        if sawTouchScreenApp && sawValidFinger {
            kind = .multiTouchHID
        } else if sawMouseApp && sawAbsMouse && !sawRelativeMouse {
            kind = .singleTouchAbsoluteMouse
        } else {
            _ = sawPenOrStylus
            kind = .unsupported
        }

        return ParsedHIDDescriptor(
            rawBytes: bytes,
            deviceKind: kind,
            usesReportIDs: usesReportIDs,
            inputReports: inputReports,
            featureFields: featureFields,
            warnings: warnings
        )
    }

    private static func decodeUsage(_ payload: [UInt8], defaultPage: UInt16) -> UInt32 {
        let raw = unsignedValue(payload)
        if payload.count > 2 {
            return raw
        }
        return (UInt32(defaultPage) << 16) | (raw & 0xFFFF)
    }

    private static func unsignedValue(_ payload: [UInt8]) -> UInt32 {
        var v: UInt32 = 0
        for (i, byte) in payload.enumerated() where i < 4 {
            v |= UInt32(byte) << (i * 8)
        }
        return v
    }

    private static func signedValue(_ payload: [UInt8]) -> Int {
        guard !payload.isEmpty else { return 0 }
        let raw = unsignedValue(payload)
        switch payload.count {
        case 1:
            return Int(Int8(bitPattern: UInt8(truncatingIfNeeded: raw)))
        case 2:
            return Int(Int16(bitPattern: UInt16(truncatingIfNeeded: raw)))
        case 4:
            return Int(Int32(bitPattern: raw))
        default:
            return Int(raw)
        }
    }
}
