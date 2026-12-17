import Foundation

/// Errors surfaced by `HIDFeatureTransport` during Windows HID handshake.
public enum HandshakeError: Error, Equatable, Sendable {
    case timeout
    case notPermitted
    case unsupported
    case ioError(Int32)
}

/// Abstract HID feature report transport so handshake logic is unit-testable without hardware.
public protocol HIDFeatureTransport {
    func getFeatureReport(reportID: UInt8, maxLength: Int) throws -> [UInt8]
    func getFeatureValue(usagePage: UInt16, usage: UInt16) throws -> Int
    func setFeatureValue(usagePage: UInt16, usage: UInt16, value: Int) throws
}

/// Outcome of performing the Windows multi-touch HID enumeration sequence.
public struct HandshakeResult: Equatable, Sendable {
    public let contactCountMax: Int?
    public let thqaBytesRead: Int?
    public let multiTouchModeSet: Bool
    public let surfaceSwitchSet: Bool
    public let buttonSwitchSet: Bool
    public let steps: [String]

    public init(
        contactCountMax: Int?,
        thqaBytesRead: Int?,
        multiTouchModeSet: Bool,
        surfaceSwitchSet: Bool,
        buttonSwitchSet: Bool,
        steps: [String]
    ) {
        self.contactCountMax = contactCountMax
        self.thqaBytesRead = thqaBytesRead
        self.multiTouchModeSet = multiTouchModeSet
        self.surfaceSwitchSet = surfaceSwitchSet
        self.buttonSwitchSet = buttonSwitchSet
        self.steps = steps
    }
}

/// Reproduces the Windows `hidclass.sys` / HID Multitouch initialization sequence that
/// wakes Windows-spec touch panels out of single-touch mouse emulation.
public enum WindowsHIDHandshake {
    public static func perform(
        descriptor: ParsedHIDDescriptor?,
        extraUnlockReportIDs: [UInt8] = [],
        transport: HIDFeatureTransport,
        maxRetries: Int = 3,
        retryDelaySeconds: Double = 0.25,
        sleep: (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }
    ) -> HandshakeResult {
        var steps: [String] = []
        var contactCountMax: Int?
        var thqaBytesRead: Int?
        var multiTouchSet = false
        var surfaceSet = false
        var buttonSet = false

        // 1. Read Contact Count Maximum (0x0D / 0x55)
        if let maxField = descriptor?.contactCountMaxFeature, maxField.reportID != 0 {
            if let bytes = retryOnTimeout(
                maxRetries: maxRetries,
                delay: retryDelaySeconds,
                sleep: sleep,
                label: String(format: "Feature 0x%02X (ContactCountMax)", maxField.reportID),
                steps: &steps,
                operation: { try transport.getFeatureReport(reportID: maxField.reportID, maxLength: min(4096, max(16, maxField.byteLength + 1))) }
            ) {
                if bytes.count >= 2 {
                    contactCountMax = Int(bytes[1])
                }
            }
        } else {
            if let val = retryOnTimeout(
                maxRetries: maxRetries,
                delay: retryDelaySeconds,
                sleep: sleep,
                label: "Feature 0x0D/0x55 (ContactCountMax)",
                steps: &steps,
                operation: { try transport.getFeatureValue(usagePage: 0x0D, usage: 0x55) }
            ) {
                contactCountMax = val
            }
        }

        // 2. Read THQA Windows Touch Certification Status (0xFF00/0xC5 or 0x0D/0xC5, 256-byte blob)
        // plus any known controller-specific feature unlock report IDs (e.g. HotLotus 0x02/0x03).
        var certIDs = descriptor?.thqaCertificationReportIDs ?? []
        for extra in extraUnlockReportIDs where !certIDs.contains(extra) {
            certIDs.append(extra)
        }
        // If descriptor wasn't readable, probe standard 0x44 THQA ID safely? Only when descriptor exists or explicitly requested;
        // if descriptor is nil and no extra IDs, skip blindly hitting unknown IDs.
        for reportID in certIDs {
            let expectedLen = descriptor?.featureFields
                .first(where: { $0.reportID == reportID })?
                .byteLength ?? 256
            let bufLen = min(4096, max(257, expectedLen + 1))
            if let bytes = retryOnTimeout(
                maxRetries: maxRetries,
                delay: retryDelaySeconds,
                sleep: sleep,
                label: String(format: "THQA/Unlock Feature 0x%02X", reportID),
                steps: &steps,
                operation: { try transport.getFeatureReport(reportID: reportID, maxLength: bufLen) }
            ) {
                thqaBytesRead = (thqaBytesRead ?? 0) + bytes.count
            }
        }

        // 3. Switch device to Multi-Touch Input Mode (0x0D/0x52 = 2) and enable Surface/Button switches.
        if descriptor == nil || descriptor?.inputModeFeature != nil {
            if retryOnTimeout(
                maxRetries: maxRetries,
                delay: retryDelaySeconds,
                sleep: sleep,
                label: "Set InputMode (0x0D/0x52) = 2",
                steps: &steps,
                operation: { try transport.setFeatureValue(usagePage: 0x0D, usage: 0x52, value: 2) }
            ) != nil {
                multiTouchSet = true
            }
        }

        if descriptor == nil || descriptor?.surfaceSwitchFeature != nil {
            if retryOnTimeout(
                maxRetries: maxRetries,
                delay: retryDelaySeconds,
                sleep: sleep,
                label: "Set SurfaceSwitch (0x0D/0x57) = 1",
                steps: &steps,
                operation: { try transport.setFeatureValue(usagePage: 0x0D, usage: 0x57, value: 1) }
            ) != nil {
                surfaceSet = true
            }
        }

        if descriptor == nil || descriptor?.buttonSwitchFeature != nil {
            if retryOnTimeout(
                maxRetries: maxRetries,
                delay: retryDelaySeconds,
                sleep: sleep,
                label: "Set ButtonSwitch (0x0D/0x58) = 1",
                steps: &steps,
                operation: { try transport.setFeatureValue(usagePage: 0x0D, usage: 0x58, value: 1) }
            ) != nil {
                buttonSet = true
            }
        }

        return HandshakeResult(
            contactCountMax: contactCountMax,
            thqaBytesRead: thqaBytesRead,
            multiTouchModeSet: multiTouchSet,
            surfaceSwitchSet: surfaceSet,
            buttonSwitchSet: buttonSet,
            steps: steps
        )
    }

    private static func retryOnTimeout<T>(
        maxRetries: Int,
        delay: Double,
        sleep: (Double) -> Void,
        label: String,
        steps: inout [String],
        operation: () throws -> T
    ) -> T? {
        let attempts = max(1, maxRetries)
        for attempt in 1...attempts {
            do {
                let result = try operation()
                steps.append("\(label): ok (attempt \(attempt))")
                return result
            } catch HandshakeError.timeout {
                steps.append("\(label): timeout (attempt \(attempt))")
                if attempt < attempts {
                    sleep(delay)
                }
            } catch HandshakeError.notPermitted {
                steps.append("\(label): not permitted (TCC)")
                return nil
            } catch HandshakeError.unsupported {
                steps.append("\(label): unsupported")
                return nil
            } catch {
                steps.append("\(label): error (\(error))")
                return nil
            }
        }
        return nil
    }
}
