import AppKit
import CoreGraphics
import DasungTouchCore
import Foundation

/// Queries macOS online displays and observes topology/rotation changes.
final class DisplayManager {
    var onDisplaysChanged: (([DisplayInfo]) -> Void)?
    private var observer: NSObjectProtocol?

    func startObserving() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.onDisplaysChanged?(Self.onlineDisplays())
        }
    }

    func stopObserving() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
    }

    deinit {
        stopObserving()
    }

    static func onlineDisplays() -> [DisplayInfo] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else {
            return []
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else {
            return []
        }

        var screenNames: [CGDirectDisplayID: String] = [:]
        for screen in NSScreen.screens {
            if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                screenNames[CGDirectDisplayID(num.uint32Value)] = screen.localizedName
            }
        }

        var result: [DisplayInfo] = []
        var usedKeys: [String: Int] = [:]

        for did in ids.prefix(Int(count)) {
            let vendor = CGDisplayVendorNumber(did)
            let model = CGDisplayModelNumber(did)
            let serial = CGDisplaySerialNumber(did)
            let bounds = CGDisplayBounds(did)
            let mode = CGDisplayCopyDisplayMode(did)
            let pixelW = mode?.pixelWidth ?? CGDisplayPixelsWide(did)
            let pixelH = mode?.pixelHeight ?? CGDisplayPixelsHigh(did)
            let rotation = Int(CGDisplayRotation(did))
            let isBuiltin = CGDisplayIsBuiltin(did) != 0
            let isMain = CGDisplayIsMain(did) != 0
            let rawName = (screenNames[did] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let name = rawName.isEmpty ? (isBuiltin ? "Built-in Display" : "External Display \(did)") : rawName

            var baseKey: String
            if vendor != 0 || model != 0 {
                baseKey = String(format: "%04x:%04x:%u", vendor, model, serial)
            } else {
                baseKey = "id-\(did)"
            }
            let seen = usedKeys[baseKey, default: 0]
            usedKeys[baseKey] = seen + 1
            let uniqueKey = seen == 0 ? baseKey : "\(baseKey)#\(seen + 1)"

            result.append(DisplayInfo(
                id: did,
                key: uniqueKey,
                name: name,
                vendorID: vendor,
                modelID: model,
                serialNumber: serial,
                bounds: bounds,
                pixelWidth: pixelW,
                pixelHeight: pixelH,
                rotationDegrees: rotation,
                isBuiltin: isBuiltin,
                isMain: isMain
            ))
        }
        return result
    }

    static func resolveDisplay(
        for profile: DeviceProfile?,
        displays: [DisplayInfo] = onlineDisplays()
    ) -> DisplayInfo? {
        if let key = profile?.displayKey, !key.isEmpty {
            if let exact = displays.first(where: { $0.key == key }) {
                return exact
            }
            // Fallback match ignoring serial suffix if macOS changed port index
            let prefix = key.split(separator: "#").first.map(String.init) ?? key
            if let partial = displays.first(where: { $0.key.hasPrefix(prefix) }) {
                return partial
            }
        }
        return CoordinateMapper.bestAutoDisplay(from: displays)
    }

    static func isAsleep(_ displayID: UInt32) -> Bool {
        CGDisplayIsAsleep(displayID) != 0
    }
}
