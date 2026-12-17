import Testing
@testable import DasungTouchCore

@Suite("Windows HID Handshake")
struct WindowsHandshakeTests {
    private final class MockTransport: HIDFeatureTransport {
        enum Call: Equatable {
            case getReport(UInt8, Int)
            case getValue(UInt16, UInt16)
            case setValue(UInt16, UInt16, Int)
        }

        var calls: [Call] = []
        var reportResponses: [UInt8: [Result<[UInt8], HandshakeError>]] = [:]
        var valueResponses: [UInt32: [Result<Int, HandshakeError>]] = [:]
        var setResponses: [UInt32: [Result<Void, HandshakeError>]] = [:]

        private func key(_ page: UInt16, _ usage: UInt16) -> UInt32 {
            (UInt32(page) << 16) | UInt32(usage)
        }

        func getFeatureReport(reportID: UInt8, maxLength: Int) throws -> [UInt8] {
            calls.append(.getReport(reportID, maxLength))
            guard var queue = reportResponses[reportID], !queue.isEmpty else {
                throw HandshakeError.unsupported
            }
            let next = queue.removeFirst()
            reportResponses[reportID] = queue
            return try next.get()
        }

        func getFeatureValue(usagePage: UInt16, usage: UInt16) throws -> Int {
            calls.append(.getValue(usagePage, usage))
            let k = key(usagePage, usage)
            guard var queue = valueResponses[k], !queue.isEmpty else {
                throw HandshakeError.unsupported
            }
            let next = queue.removeFirst()
            valueResponses[k] = queue
            return try next.get()
        }

        func setFeatureValue(usagePage: UInt16, usage: UInt16, value: Int) throws {
            calls.append(.setValue(usagePage, usage, value))
            let k = key(usagePage, usage)
            guard var queue = setResponses[k], !queue.isEmpty else {
                return
            }
            let next = queue.removeFirst()
            setResponses[k] = queue
            try next.get()
        }
    }

    @Test("Executes exact Windows enumeration sequence with THQA timeout retry")
    func executesExactWindowsSequenceWithRetry() {
        let descriptor = HIDDescriptorParser.parse(HIDDescriptorParserTests.makeWindows10PointWithTHQADescriptor())
        let transport = MockTransport()
        transport.reportResponses[0x0A] = [.success([0x0A, 10])]
        transport.reportResponses[0x44] = [
            .failure(.timeout),
            .success([UInt8](repeating: 0xAB, count: 257)),
        ]
        var sleptDelays: [Double] = []

        let result = WindowsHIDHandshake.perform(
            descriptor: descriptor,
            transport: transport,
            maxRetries: 3,
            retryDelaySeconds: 0.25,
            sleep: { sleptDelays.append($0) }
        )

        #expect(result.contactCountMax == 10)
        #expect(result.thqaBytesRead == 257)
        #expect(result.multiTouchModeSet == true)
        #expect(result.surfaceSwitchSet == true)
        #expect(result.buttonSwitchSet == true)
        #expect(sleptDelays == [0.25])

        #expect(transport.calls == [
            .getReport(0x0A, 16),
            .getReport(0x44, 257),
            .getReport(0x44, 257),
            .setValue(0x0D, 0x52, 2),
            .setValue(0x0D, 0x57, 1),
            .setValue(0x0D, 0x58, 1),
        ])
    }

    @Test("Handles panels without THQA gracefully while still reading max count")
    func handlesPanelWithoutTHQA() {
        let descriptor = HIDDescriptorParser.parse(HIDDescriptorParserTests.makeWCH5FingerDescriptor())
        let transport = MockTransport()
        transport.reportResponses[0x02] = [.success([0x02, 5])]

        let result = WindowsHIDHandshake.perform(
            descriptor: descriptor,
            transport: transport,
            sleep: { _ in }
        )

        #expect(result.contactCountMax == 5)
        #expect(result.thqaBytesRead == nil)
        #expect(transport.calls == [.getReport(0x02, 16)])
    }
}
