import Foundation
import Testing
@testable import DasungTouchCore

@Suite("E-Ink Panel Serial & HID Codecs")
struct PanelProtocolTests {
    @Test("DasungSerialCodec encodes 24-byte ASCII packets and queries matching live PL103FT format")
    func encodesDasungPacketsAndQueries() {
        let queryMCU = String(decoding: DasungSerialCodec.encodeQuery(.controllerVersion), as: UTF8.self)
        #expect(queryMCU == "5FF50A10000000000000A0FA")
        #expect(queryMCU.count == 24)

        let setContrast = String(decoding: DasungSerialCodec.encode(.contrast, value: 5), as: UTF8.self)
        #expect(setContrast == "5FF50105000000000000A0FA")

        let setModeActive = String(decoding: DasungSerialCodec.encode(.displayMode, value: 7), as: UTF8.self)
        #expect(setModeActive == "5FF50207000000000000A0FA")

        let clear = String(decoding: DasungSerialCodec.encode(.refresh, value: 1), as: UTF8.self)
        #expect(clear == "5FF50301000000000000A0FA")
    }

    @Test("DasungFrameStreamParser decodes real live PL103FT replies across split chunks")
    func decodesLivePaperlikeRepliesIncrementally() {
        // Real responses captured from PL103FT on Apple Silicon Mac:
        let raw = "garbage5FF5F00A103111100000A0FA" +
                  "5FF5F00A130300000000A0FA" +
                  "5FF5F00A010200000000A0FA" +
                  "5FF5F00A020200000000A0FA" +
                  "5FF5F00A070000000000A0FA" +
                  "5FF5F00A084600000000A0FA" +
                  "5FF5F002070000000000A0FA"
        let bytes = Array(raw.utf8)

        var parser = DasungFrameStreamParser()
        var replies: [DasungSerialReply] = []
        // Feed 7 bytes at a time to verify boundary resilience
        var idx = 0
        while idx < bytes.count {
            let end = min(bytes.count, idx + 7)
            replies.append(contentsOf: parser.feed(bytes[idx..<end]))
            idx = end
        }

        #expect(replies.count == 7)

        var state = DasungPanelState()
        for r in replies {
            state.apply(r)
        }
        #expect(state.controllerVersion == 0x31)
        #expect(state.controllerVersionString == "31.11.10")
        #expect(state.modelVersion == 3)
        #expect(state.hasFrontLight == true)
        #expect(state.contrast == 2)
        #expect(state.displayMode == 2)
        #expect(state.frontLight == .off)
        #expect(state.temperature == 0x46)
        #expect(state.availableModes.map(\.name) == ["Auto", "Text", "Image", "Active"])
        #expect(state.nextMode(after: 7)?.id == 5)
    }

    @Test("BooxMiraHIDCodec encodes valid USB HID report packets")
    func encodesBooxMiraHID() {
        #expect(BooxMiraHIDCodec.encodeRefresh() == [0x00, 0x01])
        #expect(BooxMiraHIDCodec.encodeMode(.a2) == [0x00, 0x02, 0x03])
        #expect(BooxMiraHIDCodec.encodeContrast(20) == [0x00, 0x05, 15])
        #expect(BooxMiraHIDCodec.encodeSpeed(0) == [0x00, 0x04, 1])
        #expect(BooxMiraHIDCodec.encodeColorFilter(white: 300, black: -5) == [0x00, 0x11, 254, 0])
    }

    @Test("PanelProfileCatalog loads valid custom JSON specs and ignores invalid JSON")
    func loadsCustomProfilesSafely() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dasung-panels-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Malformed JSON should be skipped gracefully
        try Data("{ invalid json".utf8).write(to: dir.appendingPathComponent("broken.json"))

        // Valid custom profile JSON
        let custom = EinkPanelProfile(
            id: "bigme-b251",
            name: "Bigme B251",
            manufacturer: "Bigme",
            kind: .dasungCH340,
            vidHex: "1a86",
            pidHex: "7523",
            edidKeywords: ["bigme", "b251"],
            contrastMin: 1,
            contrastMax: 9,
            supportsFrontLight: true,
            modes: [EinkRefreshMode(id: 2, name: "Text"), EinkRefreshMode(id: 7, name: "Fast")]
        )
        let encoded = try JSONEncoder().encode(custom)
        try encoded.write(to: dir.appendingPathComponent("bigme.json"))

        let loaded = PanelProfileCatalog.loadAll(from: dir)
        #expect(loaded.contains(where: { $0.id == "dasung-pl103ft" }))
        #expect(loaded.contains(where: { $0.id == "dasung-paperlike-series" }))
        #expect(loaded.contains(where: { $0.id == "boox-mira" }))
        #expect(loaded.contains(where: { $0.id == "bigme-eink" }))
        #expect(loaded.contains(where: { $0.id == "modos-paper" }))
        #expect(loaded.contains(where: { $0.id == "generic-eink-display" }))
        #expect(loaded.contains(where: { $0.id == "bigme-b251" }))
    }

    @Test("Legacy AppConfig decodes cleanly with nil targetDisplayKey")
    func legacyAppConfigDefaultsUniversalTarget() throws {
        let legacyJSON = """
        {
          "enabled": true
        }
        """
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.targetDisplayKey == nil)
        #expect(decoded.enabled == true)
    }
}
