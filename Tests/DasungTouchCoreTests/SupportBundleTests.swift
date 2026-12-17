import Foundation
import Testing
@testable import DasungTouchCore

@Suite("Support Bundle Redaction")
struct SupportBundleTests {
    @Test("SupportBundleRedactor removes macOS usernames, serial numbers, emails, ports, and private IPs")
    func supportBundleRedactorScrubsPII() throws {
        let sample = """
        User path: /Users/sampleuser/Library/Logs/DasungTouch.log
        Contact: developer@example.com from 10.0.0.42 and 192.168.1.9 and devbox.local
        EDID key: 1263:01bf:9876543210, serial='PL103-XYZ999', "serialNumber": 9876543210
        Port: /dev/cu.usbserial-1120
        """
        let redacted = SupportBundleRedactor.redact(sample)
        #expect(!redacted.contains("sampleuser"))
        #expect(!redacted.contains("developer@example.com"))
        #expect(!redacted.contains("10.0.0.42"))
        #expect(!redacted.contains("192.168.1.9"))
        #expect(!redacted.contains("devbox.local"))
        #expect(!redacted.contains("9876543210"))
        #expect(!redacted.contains("PL103-XYZ999"))
        #expect(!redacted.contains("usbserial-1120"))
        #expect(redacted.contains("/Users/<redacted>"))
        #expect(redacted.contains("1263:01bf:<redacted-serial>"))
        #expect(redacted.contains("/dev/cu.<redacted-port>"))

        let report = SupportBundleReport(
            generatedAtISO8601: "2026-12-17T12:00:00Z",
            appVersion: "1.2.0",
            macOSVersion: "Version 15.0",
            architecture: "arm64",
            permissions: ["inputMonitoring": true, "accessibility": true],
            panelState: DasungPanelState(connected: true, portPath: "/dev/cu.usbserial-1120"),
            displays: [
                .init(
                    redactedKey: "1263:01bf:9876543210",
                    name: "PL103FT",
                    logicalSize: "1872x1404",
                    pixelSize: "1872x1404",
                    rotationDegrees: 0,
                    isBuiltin: false
                )
            ],
            hidDevices: [],
            registeredPanelProfiles: ["dasung-pl103ft"],
            recentRedactedLogs: ["/Users/sampleuser connected from 10.0.0.42"]
        )
        let encoded = String(decoding: try report.encodeRedactedJSON(), as: UTF8.self)
        #expect(!encoded.contains("sampleuser"))
        #expect(!encoded.contains("10.0.0.42"))
        #expect(!encoded.contains("9876543210"))
        #expect(!encoded.contains("usbserial-1120"))
    }
}
