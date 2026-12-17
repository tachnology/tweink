import Foundation

/// Scrubs user paths, email addresses, hardware serials, and LAN IPs before exporting diagnostics.
public enum SupportBundleRedactor {
    public static func redact(_ input: String) -> String {
        var text = input

        // 1. macOS home directory usernames: /Users/<name> or \/Users\/<name> -> /Users/<redacted>
        text = replacingMatches(
            in: text,
            pattern: "(?:\\\\)?/Users(?:\\\\)?/[A-Za-z0-9._-]+",
            with: "/Users/<redacted>"
        )

        // 2. Email addresses
        text = replacingMatches(
            in: text,
            pattern: "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}",
            with: "<redacted-email>"
        )

        // 3. Private LAN IPv4 addresses (10.x, 192.168.x, 172.16-31.x), IPv6, and .local hostnames
        text = replacingMatches(
            in: text,
            pattern: "\\b(?:10\\.(?:\\d{1,3}\\.){2}\\d{1,3}|192\\.168\\.\\d{1,3}\\.\\d{1,3}|172\\.(?:1[6-9]|2\\d|3[0-1])\\.\\d{1,3}\\.\\d{1,3})\\b",
            with: "<redacted-ip>"
        )
        text = replacingMatches(
            in: text,
            pattern: "\\b(?:[0-9a-fA-F]{1,4}:){3,7}[0-9a-fA-F]{0,4}\\b",
            with: "<redacted-ipv6>"
        )
        text = replacingMatches(
            in: text,
            pattern: "\\b[A-Za-z0-9-]+\\.local\\b",
            with: "<redacted-host>.local"
        )

        // 4. Explicit serials in logs or EDID keys (e.g. `1263:01bf:1234567890`, `serial='...'`, `"serialNumber": 123456`)
        text = replacingMatches(
            in: text,
            pattern: "([0-9a-fA-F]{4}:[0-9a-fA-F]{4}):\\d{3,}",
            with: "$1:<redacted-serial>"
        )
        text = replacingMatches(
            in: text,
            pattern: "\"serialNumber\"\\s*:\\s*\\d+",
            with: "\"serialNumber\": 0"
        )
        text = replacingMatches(
            in: text,
            pattern: "\"serial\"\\s*:\\s*\"[^\"]+\"",
            with: "\"serial\": \"<redacted>\""
        )
        text = replacingMatches(
            in: text,
            pattern: "(serial\\s*=\\s*')([^']+)(')",
            with: "$1<redacted>$3"
        )
        text = replacingMatches(
            in: text,
            pattern: "/dev/cu\\.[A-Za-z0-9._-]+",
            with: "/dev/cu.<redacted-port>"
        )

        return text
    }

    private static func replacingMatches(in input: String, pattern: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return input
        }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: template)
    }
}

/// Anonymized diagnostic snapshot exported for community support or hardware bug reports.
public struct SupportBundleReport: Codable, Equatable, Sendable {
    public struct DisplaySnapshot: Codable, Equatable, Sendable {
        public let redactedKey: String
        public let name: String
        public let logicalSize: String
        public let pixelSize: String
        public let rotationDegrees: Int
        public let isBuiltin: Bool

        public init(
            redactedKey: String,
            name: String,
            logicalSize: String,
            pixelSize: String,
            rotationDegrees: Int,
            isBuiltin: Bool
        ) {
            self.redactedKey = redactedKey
            self.name = name
            self.logicalSize = logicalSize
            self.pixelSize = pixelSize
            self.rotationDegrees = rotationDegrees
            self.isBuiltin = isBuiltin
        }
    }

    public struct HIDSnapshot: Codable, Equatable, Sendable {
        public let vidPid: String
        public let productName: String
        public let kind: String
        public let descriptorBytes: Int
        public let isSeized: Bool

        public init(vidPid: String, productName: String, kind: String, descriptorBytes: Int, isSeized: Bool) {
            self.vidPid = vidPid
            self.productName = productName
            self.kind = kind
            self.descriptorBytes = descriptorBytes
            self.isSeized = isSeized
        }
    }

    public let generatedAtISO8601: String
    public let appVersion: String
    public let macOSVersion: String
    public let architecture: String
    public let permissions: [String: Bool]
    public let panelState: DasungPanelState
    public let displays: [DisplaySnapshot]
    public let hidDevices: [HIDSnapshot]
    public let registeredPanelProfiles: [String]
    public let recentRedactedLogs: [String]

    public init(
        generatedAtISO8601: String,
        appVersion: String,
        macOSVersion: String,
        architecture: String,
        permissions: [String: Bool],
        panelState: DasungPanelState,
        displays: [DisplaySnapshot],
        hidDevices: [HIDSnapshot],
        registeredPanelProfiles: [String],
        recentRedactedLogs: [String]
    ) {
        self.generatedAtISO8601 = generatedAtISO8601
        self.appVersion = appVersion
        self.macOSVersion = macOSVersion
        self.architecture = architecture
        self.permissions = permissions
        self.panelState = panelState
        self.displays = displays
        self.hidDevices = hidDevices
        self.registeredPanelProfiles = registeredPanelProfiles
        self.recentRedactedLogs = recentRedactedLogs
    }

    /// Serializes JSON and runs `SupportBundleRedactor` over the serialized text as a final guarantee.
    public func encodeRedactedJSON() throws -> Data {
        var cleanPanel = panelState
        if cleanPanel.portPath != nil {
            cleanPanel.portPath = "/dev/cu.<redacted-port>"
        }

        let sanitized = SupportBundleReport(
            generatedAtISO8601: generatedAtISO8601,
            appVersion: appVersion,
            macOSVersion: macOSVersion,
            architecture: architecture,
            permissions: permissions,
            panelState: cleanPanel,
            displays: displays,
            hidDevices: hidDevices,
            registeredPanelProfiles: registeredPanelProfiles,
            recentRedactedLogs: recentRedactedLogs
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let rawData = try encoder.encode(sanitized)
        let rawString = String(decoding: rawData, as: UTF8.self)
        let scrubbed = SupportBundleRedactor.redact(rawString)
        return Data(scrubbed.utf8)
    }
}
