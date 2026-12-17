import Foundation

/// Transport protocol used by an external E-Ink monitor panel controller.
public enum EinkPanelKind: String, Codable, Equatable, Sendable {
    case dasungCH340
    case booxMiraHID
    case genericDDC
    case genericDisplay
}

/// Hardware refresh/waveform mode exposed by an E-Ink panel.
public struct EinkRefreshMode: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: UInt8
    public let name: String

    public init(id: UInt8, name: String) {
        self.id = id
        self.name = name
    }
}

/// Frontlight presets supported by DASUNG Paperlike displays (`0x07`).
public enum DasungFrontLight: UInt8, Codable, CaseIterable, Equatable, Identifiable, Sendable {
    case off = 0
    case cold = 1
    case warm = 2
    case mixed = 3

    public var id: UInt8 { rawValue }

    public var name: String {
        switch self {
        case .off: return "Off"
        case .cold: return "Cold"
        case .warm: return "Warm"
        case .mixed: return "Mixed"
        }
    }
}

/// Register addresses for DASUNG's 24-byte CH340 ASCII protocol (`5FF5 ... A0FA`).
public enum DasungRegister: UInt8, CaseIterable, Equatable, Sendable {
    case contrast = 0x01
    case displayMode = 0x02
    case refresh = 0x03
    case frontLight = 0x07
    case temperature = 0x08
    case brightness = 0x09
    case query = 0x0A
    case controllerVersion = 0x10
    case modelVersion = 0x13
    case ditherControl = 0x20
}

/// Decoded packet emitted by a DASUNG CH340 MCU.
public enum DasungSerialReply: Equatable, Sendable {
    case acknowledged(UInt8)
    case report(register: UInt8, value: UInt8, extraBytes: [UInt8])
    case heartbeat(UInt8)
}

/// Pure encoder & incremental parser for DASUNG CH340 24-byte ASCII frames (`5FF5...A0FA`).
public enum DasungSerialCodec {
    public static let frameLength = 24
    public static let headerBytes = Array("5FF5".utf8)
    public static let trailerBytes = Array("A0FA".utf8)
    public static let ackByte: UInt8 = 0xF0
    public static let heartbeatByte: UInt8 = 0xF5

    /// Encodes a register write command as 24 uppercase ASCII hex bytes.
    public static func encode(_ register: DasungRegister, value: UInt8) -> Data {
        encodeRaw(command: register.rawValue, option: value)
    }

    /// Encodes a register read query (`0x0A <reg>`).
    public static func encodeQuery(_ register: DasungRegister) -> Data {
        encode(.query, value: register.rawValue)
    }

    /// Encodes an arbitrary `(command, option)` pair into `5FF5 CC OO 000000000000 A0FA`.
    public static func encodeRaw(command: UInt8, option: UInt8, payload: [UInt8] = []) -> Data {
        var padded = Array(payload.prefix(6))
        while padded.count < 6 {
            padded.append(0)
        }
        let payloadHex = padded.map { String(format: "%02X", $0) }.joined()
        let packet = String(format: "5FF5%02X%02X%@A0FA", command, option, payloadHex)
        return Data(packet.utf8)
    }

    /// Decodes a single 24-byte ASCII slice if well-formed.
    public static func decode(_ slice: ArraySlice<UInt8>) -> DasungSerialReply? {
        let bytes = Array(slice)
        guard bytes.count == frameLength,
              bytes.starts(with: headerBytes),
              bytes.suffix(4).elementsEqual(trailerBytes) else {
            return nil
        }

        // 8 payload bytes follow header `5FF5` (offsets 4..<20, 2 ASCII hex chars each).
        var fields: [UInt8] = []
        fields.reserveCapacity(8)
        for i in 0..<8 {
            let off = 4 + i * 2
            guard let val = parseHexByte(bytes[off], bytes[off + 1]) else { return nil }
            fields.append(val)
        }

        switch (fields[0], fields[1]) {
        case (ackByte, DasungRegister.query.rawValue):
            return .report(register: fields[2], value: fields[3], extraBytes: Array(fields.dropFirst(4)))
        case (ackByte, let command):
            return .acknowledged(command)
        case (heartbeatByte, let value):
            return .heartbeat(value)
        case (let register, let value):
            return .report(register: register, value: value, extraBytes: Array(fields.dropFirst(2)))
        }
    }

    private static func parseHexByte(_ high: UInt8, _ low: UInt8) -> UInt8? {
        UInt8(String(decoding: [high, low], as: UTF8.self), radix: 16)
    }
}

/// Streaming byte accumulator for fragmented serial reads.
public struct DasungFrameStreamParser: Sendable {
    private var buffer: [UInt8] = []

    public init() {}

    public mutating func feed<S: Sequence>(_ bytes: S) -> [DasungSerialReply] where S.Element == UInt8 {
        buffer.append(contentsOf: bytes)
        var out: [DasungSerialReply] = []
        while let idx = findHeaderIndex() {
            if idx > 0 {
                buffer.removeFirst(idx)
            }
            guard buffer.count >= DasungSerialCodec.frameLength else {
                return out
            }
            if let decoded = DasungSerialCodec.decode(buffer.prefix(DasungSerialCodec.frameLength)) {
                out.append(decoded)
                buffer.removeFirst(DasungSerialCodec.frameLength)
            } else {
                buffer.removeFirst()
            }
        }
        // Keep up to 3 trailing bytes in case `5FF5` splits across chunks.
        let keep = DasungSerialCodec.headerBytes.count - 1
        if buffer.count > keep {
            buffer.removeFirst(buffer.count - keep)
        }
        return out
    }

    private func findHeaderIndex() -> Int? {
        let header = DasungSerialCodec.headerBytes
        guard buffer.count >= header.count else { return nil }
        for i in 0...(buffer.count - header.count) {
            if buffer[i..<(i + header.count)].elementsEqual(header) {
                return i
            }
        }
        return nil
    }
}

/// Live hardware state tracked for a DASUNG CH340 monitor controller.
public struct DasungPanelState: Codable, Equatable, Sendable {
    public static let contrastRange = 1...9
    public static let lightRange = 0...100

    public var connected: Bool
    public var portPath: String?
    public var contrast: Int?
    public var displayMode: UInt8?
    public var frontLight: DasungFrontLight?
    public var brightness: Int?
    public var temperature: Int?
    public var controllerVersion: UInt8?
    public var controllerVersionString: String?
    public var modelVersion: UInt8?

    public init(
        connected: Bool = false,
        portPath: String? = nil,
        contrast: Int? = nil,
        displayMode: UInt8? = nil,
        frontLight: DasungFrontLight? = nil,
        brightness: Int? = nil,
        temperature: Int? = nil,
        controllerVersion: UInt8? = nil,
        controllerVersionString: String? = nil,
        modelVersion: UInt8? = nil
    ) {
        self.connected = connected
        self.portPath = portPath
        self.contrast = contrast
        self.displayMode = displayMode
        self.frontLight = frontLight
        self.brightness = brightness
        self.temperature = temperature
        self.controllerVersion = controllerVersion
        self.controllerVersionString = controllerVersionString
        self.modelVersion = modelVersion
    }

    /// Available refresh modes derived from the MCU's `0x13` modelVersion register.
    public var availableModes: [EinkRefreshMode] {
        Self.modes(forModelVersion: modelVersion ?? 3)
    }

    public static func modes(forModelVersion version: UInt8) -> [EinkRefreshMode] {
        switch version {
        case 1:
            return [
                EinkRefreshMode(id: 6, name: "M1 Web"),
                EinkRefreshMode(id: 2, name: "M2 Text"),
                EinkRefreshMode(id: 3, name: "M3 Image"),
                EinkRefreshMode(id: 7, name: "M4 Active"),
            ]
        case 2:
            return [
                EinkRefreshMode(id: 6, name: "M1 Web"),
                EinkRefreshMode(id: 2, name: "M2 Text"),
                EinkRefreshMode(id: 3, name: "M3 Image"),
            ]
        case 3:
            return [
                EinkRefreshMode(id: 5, name: "Auto"),
                EinkRefreshMode(id: 2, name: "Text"),
                EinkRefreshMode(id: 3, name: "Image"),
                EinkRefreshMode(id: 7, name: "Active"),
            ]
        default:
            return [
                EinkRefreshMode(id: 2, name: "Text"),
                EinkRefreshMode(id: 3, name: "Image"),
                EinkRefreshMode(id: 7, name: "Active"),
            ]
        }
    }

    public var hasFrontLight: Bool {
        guard let v = controllerVersion else { return true }
        return (v & 0xFE) == 0x30
    }

    public func nextMode(after current: UInt8?) -> EinkRefreshMode? {
        let modes = availableModes
        guard !modes.isEmpty else { return nil }
        let idx = modes.firstIndex { $0.id == current } ?? -1
        return modes[(idx + 1) % modes.count]
    }

    public mutating func apply(_ reply: DasungSerialReply) {
        guard case .report(let rawReg, let value, let extra) = reply,
              let reg = DasungRegister(rawValue: rawReg) else {
            return
        }
        switch reg {
        case .contrast:
            contrast = Int(value)
        case .displayMode:
            displayMode = value
        case .frontLight:
            frontLight = DasungFrontLight(rawValue: value)
        case .brightness:
            brightness = Int(value)
        case .temperature:
            temperature = Int(value)
        case .controllerVersion:
            controllerVersion = value
            let v1 = extra.count > 0 ? extra[0] : 0
            let v2 = extra.count > 1 ? extra[1] : 0
            controllerVersionString = String(format: "%02X.%02X.%02X", value, v1, v2)
        case .modelVersion:
            modelVersion = value
        case .refresh, .query, .ditherControl:
            break
        }
    }
}

/// Boox Mira / Mira Pro USB HID opcodes (`VID 0x0416, PID 0x5020`).
public enum BooxMiraRefreshMode: UInt8, Codable, CaseIterable, Equatable, Sendable {
    case directUpdate = 0x01
    case grayUpdate = 0x02
    case a2 = 0x03

    public var displayName: String {
        switch self {
        case .directUpdate: return "Direct"
        case .grayUpdate: return "Gray"
        case .a2: return "A2 Fast"
        }
    }

    public static let allModes: [EinkRefreshMode] = allCases.map {
        EinkRefreshMode(id: $0.rawValue, name: $0.displayName)
    }
}

/// Pure HID report packet encoder for Onyx Boox Mira E-Ink monitors.
public enum BooxMiraHIDCodec {
    public static let vendorID: UInt16 = 0x0416
    public static let productID: UInt16 = 0x5020
    public static let reportID: UInt8 = 0x00

    public enum OpCode: UInt8 {
        case refresh = 0x01
        case setRefreshMode = 0x02
        case setSpeed = 0x04
        case setContrast = 0x05
        case setColdLight = 0x06
        case setWarmLight = 0x07
        case setDitherMode = 0x09
        case setColorFilter = 0x11
    }

    public static func encodeRefresh() -> [UInt8] {
        [reportID, OpCode.refresh.rawValue]
    }

    public static func encodeMode(_ mode: BooxMiraRefreshMode) -> [UInt8] {
        [reportID, OpCode.setRefreshMode.rawValue, mode.rawValue]
    }

    public static func encodeSpeed(_ speed: Int) -> [UInt8] {
        [reportID, OpCode.setSpeed.rawValue, UInt8(min(7, max(1, speed)))]
    }

    public static func encodeContrast(_ contrast: Int) -> [UInt8] {
        [reportID, OpCode.setContrast.rawValue, UInt8(min(15, max(0, contrast)))]
    }

    public static func encodeColdLight(_ level: Int) -> [UInt8] {
        [reportID, OpCode.setColdLight.rawValue, UInt8(min(254, max(0, level)))]
    }

    public static func encodeWarmLight(_ level: Int) -> [UInt8] {
        [reportID, OpCode.setWarmLight.rawValue, UInt8(min(254, max(0, level)))]
    }

    public static func encodeColorFilter(white: Int, black: Int) -> [UInt8] {
        [
            reportID,
            OpCode.setColorFilter.rawValue,
            UInt8(min(254, max(0, white))),
            UInt8(min(254, max(0, black))),
        ]
    }
}

/// Community-extensible JSON profile describing an E-Ink panel driver.
public struct EinkPanelProfile: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let manufacturer: String
    public let kind: EinkPanelKind
    public let vidHex: String?
    public let pidHex: String?
    public let edidKeywords: [String]
    public let contrastMin: Int
    public let contrastMax: Int
    public let supportsFrontLight: Bool
    public let modes: [EinkRefreshMode]

    public init(
        id: String,
        name: String,
        manufacturer: String,
        kind: EinkPanelKind,
        vidHex: String? = nil,
        pidHex: String? = nil,
        edidKeywords: [String],
        contrastMin: Int,
        contrastMax: Int,
        supportsFrontLight: Bool,
        modes: [EinkRefreshMode]
    ) {
        self.id = id
        self.name = name
        self.manufacturer = manufacturer
        self.kind = kind
        self.vidHex = vidHex
        self.pidHex = pidHex
        self.edidKeywords = edidKeywords
        self.contrastMin = contrastMin
        self.contrastMax = contrastMax
        self.supportsFrontLight = supportsFrontLight
        self.modes = modes
    }
}

/// Built-in + user-supplied (`~/.config/dasung-touch/panels/*.json`) E-Ink panel catalog.
public enum PanelProfileCatalog {
    public static let builtIn: [EinkPanelProfile] = [
        EinkPanelProfile(
            id: "dasung-pl103ft",
            name: "DASUNG Paperlike 103 (PL103FT)",
            manufacturer: "DASUNG",
            kind: .dasungCH340,
            vidHex: "1a86",
            pidHex: "7523",
            edidKeywords: ["paperlike103", "paperlike", "pl103"],
            contrastMin: 1,
            contrastMax: 9,
            supportsFrontLight: true,
            modes: DasungPanelState.modes(forModelVersion: 3)
        ),
        EinkPanelProfile(
            id: "dasung-paperlike-series",
            name: "DASUNG Paperlike 13K / 253",
            manufacturer: "DASUNG",
            kind: .dasungCH340,
            vidHex: "1a86",
            pidHex: "7523",
            edidKeywords: ["dasung", "paperlike"],
            contrastMin: 1,
            contrastMax: 9,
            supportsFrontLight: true,
            modes: DasungPanelState.modes(forModelVersion: 1)
        ),
        EinkPanelProfile(
            id: "boox-mira",
            name: "Onyx Boox Mira / Mira Pro",
            manufacturer: "BOOX",
            kind: .booxMiraHID,
            vidHex: "0416",
            pidHex: "5020",
            edidKeywords: ["mira", "boox", "onyx"],
            contrastMin: 0,
            contrastMax: 15,
            supportsFrontLight: true,
            modes: BooxMiraRefreshMode.allModes
        ),
        EinkPanelProfile(
            id: "bigme-eink",
            name: "Bigme B13 / B251 E-Ink Monitor",
            manufacturer: "Bigme",
            kind: .genericDisplay,
            edidKeywords: ["bigme", "bigme b13", "b251"],
            contrastMin: 0,
            contrastMax: 0,
            supportsFrontLight: false,
            modes: []
        ),
        EinkPanelProfile(
            id: "modos-paper",
            name: "Modos Paper Monitor",
            manufacturer: "Modos",
            kind: .genericDisplay,
            edidKeywords: ["modos"],
            contrastMin: 0,
            contrastMax: 0,
            supportsFrontLight: false,
            modes: []
        ),
        EinkPanelProfile(
            id: "generic-eink-display",
            name: "Waveshare / HDMI-Only E-Ink",
            manufacturer: "Generic",
            kind: .genericDisplay,
            edidKeywords: ["waveshare", "e-ink", "eink", "epaper", "e-paper", "hisense"],
            contrastMin: 0,
            contrastMax: 0,
            supportsFrontLight: false,
            modes: []
        ),
    ]

    public static func customDirectoryURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("dasung-touch", isDirectory: true)
            .appendingPathComponent("panels", isDirectory: true)
    }

    /// Loads built-in profiles merged with valid JSON specs in `directory` (skipping malformed files).
    public static func loadAll(from directory: URL = customDirectoryURL()) -> [EinkPanelProfile] {
        var result = builtIn
        var seenIDs = Set(result.map(\.id))

        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return result
        }

        let decoder = JSONDecoder()
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where url.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: url),
                  let profile = try? decoder.decode(EinkPanelProfile.self, from: data),
                  !profile.id.isEmpty else {
                continue
            }
            if seenIDs.contains(profile.id) {
                result.removeAll { $0.id == profile.id }
            }
            seenIDs.insert(profile.id)
            result.append(profile)
        }
        return result
    }
}
