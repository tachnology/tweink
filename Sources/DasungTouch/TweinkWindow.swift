import AppKit
import DasungTouchCore
import Foundation
import WebKit

// MARK: - Bridge DTOs

struct TweinkCalibrationDTO: Encodable {
    let scaleX: Double
    let scaleY: Double
    let offsetX: Double
    let offsetY: Double
    let isIdentity: Bool
}

struct TweinkProfileDTO: Encodable {
    let key: String
    let name: String
    let interactionMode: String
    let displayKey: String
    let flipX: Bool
    let flipY: Bool
    let swapXY: Bool
    let naturalScroll: Bool
    let calibration: TweinkCalibrationDTO
}

struct TweinkDeviceDTO: Encodable {
    let key: String
    let productName: String
    let vidPid: String
    let isSeized: Bool
    let handshakeSummary: String
}

struct TweinkDisplayDTO: Encodable {
    let key: String
    let name: String
    let boundsWidth: Int
    let boundsHeight: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let rotationDegrees: Int
    let isPaperlike: Bool
    let isEink: Bool
    let isBuiltin: Bool
    let isTarget: Bool
}

struct TweinkOptimizerStepDTO: Encodable {
    let id: String
    let number: Int
    let title: String
    let category: String
    let kind: String
    let state: String
    let whyItMatters: String
    let currentDetail: String
}

struct TweinkOptimizerDTO: Encodable {
    let appliedCount: Int
    let totalCount: Int
    let hasBackup: Bool
    let steps: [TweinkOptimizerStepDTO]
}

struct TweinkPanelModeDTO: Encodable {
    let id: UInt8
    let name: String
}

struct TweinkPanelDTO: Encodable {
    let connected: Bool
    let hardwareConnected: Bool
    let transport: String
    let driverLabel: String
    let portPath: String
    let mcuVersion: String
    let modelVersion: Int
    let displayMode: UInt8
    let contrast: Int
    let contrastMin: Int
    let contrastMax: Int
    let frontLight: String
    let brightness: Int
    let temperature: Int
    let hasFrontLight: Bool
    let miraConnected: Bool
    let modes: [TweinkPanelModeDTO]
}

struct TweinkStatePayload: Encodable {
    let enabled: Bool
    let targetDisplayKey: String
    let targetDisplayName: String
    let disableDitherOnPaperlike: Bool
    let pinchZoomEnabled: Bool
    let threeFingerSwipesEnabled: Bool
    let scrollMomentumEnabled: Bool
    let debugOverlayEnabled: Bool
    let loginItemEnabled: Bool
    let inputMonitoringGranted: Bool
    let accessibilityGranted: Bool
    let profile: TweinkProfileDTO
    let devices: [TweinkDeviceDTO]
    let displays: [TweinkDisplayDTO]
    let optimizer: TweinkOptimizerDTO
    let panel: TweinkPanelDTO
    let panelProfiles: [String]
    let logs: [String]
}

struct TweinkContactDTO: Encodable {
    let id: Int
    let x: Double
    let y: Double
    let tip: Bool
}

struct TweinkTouchFrameDTO: Encodable {
    let contacts: [TweinkContactDTO]
}

// MARK: - Weak WKScriptMessageHandler Proxy

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var owner: TweinkWindowController?

    init(owner: TweinkWindowController) {
        self.owner = owner
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.handleScriptMessage(message)
    }
}

// MARK: - TweinkWindowController

/// Native macOS desktop window hosting the `tweink` WKWebView interface and
/// bridging bidirectional state, actions, and ~60 Hz touch frames with `MenuBarController`.
final class TweinkWindowController: NSObject, NSWindowDelegate, WKNavigationDelegate {
    var onAction: ((_ action: String, _ payload: [String: Any]) -> Void)?

    private let window: NSWindow
    private let webView: WKWebView
    private var allowedFileURL: URL?
    private var isHTMLRequested = false
    private var isPageLoaded = false
    private var pendingState: TweinkStatePayload?
    private var lastTouchPushUptime: TimeInterval = 0
    private var lastTouchFrameWasEmpty = true
    private let jsonEncoder = JSONEncoder()

    var isVisible: Bool {
        window.isVisible
    }

    override init() {
        let contentController = WKUserContentController()
        let config = WKWebViewConfiguration()
        config.userContentController = contentController

        let rect = NSRect(x: 0, y: 0, width: 1200, height: 820)
        self.webView = WKWebView(frame: rect, configuration: config)
        self.window = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()

        let proxy = WeakScriptMessageHandler(owner: self)
        contentController.add(proxy, name: "tweink")

        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")

        window.title = "tweink: tweak eink"
        window.minSize = NSSize(width: 900, height: 640)
        window.isReleasedWhenClosed = false
        window.center()
        window.delegate = self
        window.contentView = webView
    }

    deinit {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "tweink")
    }

    func showWindow() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.showWindow() }
            return
        }
        loadHTMLIfNeeded()
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func pushState(_ snapshot: TweinkStatePayload) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.pushState(snapshot) }
            return
        }
        pendingState = snapshot
        guard isPageLoaded, window.isVisible else { return }
        guard let data = try? jsonEncoder.encode(snapshot),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.callAsyncJavaScript(
            "window.TweinkBridge && window.TweinkBridge.receiveState(JSON.parse(raw));",
            arguments: ["raw": json],
            in: nil,
            in: .page,
            completionHandler: nil
        )
    }

    func pushTouchFrame(_ frame: TweinkTouchFrameDTO) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.pushTouchFrame(frame) }
            return
        }
        guard isPageLoaded, window.isVisible else { return }
        let hasTip = frame.contacts.contains { $0.tip }
        if !hasTip && lastTouchFrameWasEmpty {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if hasTip && (now - lastTouchPushUptime) < 0.016 {
            return
        }
        lastTouchPushUptime = now
        lastTouchFrameWasEmpty = !hasTip

        guard let data = try? jsonEncoder.encode(frame),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.callAsyncJavaScript(
            "window.TweinkBridge && window.TweinkBridge.receiveTouchFrame(JSON.parse(raw));",
            arguments: ["raw": json],
            in: nil,
            in: .page,
            completionHandler: nil
        )
    }

    func pushToast(_ message: String) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.pushToast(message) }
            return
        }
        guard isPageLoaded else { return }
        webView.callAsyncJavaScript(
            "window.TweinkBridge && window.TweinkBridge.receiveToast(msg);",
            arguments: ["msg": message],
            in: nil,
            in: .page,
            completionHandler: nil
        )
    }

    // MARK: - HTML Loading

    private func loadHTMLIfNeeded() {
        guard !isHTMLRequested else { return }
        isHTMLRequested = true

        if let bundledURL = resolveHTMLURL() {
            allowedFileURL = bundledURL.standardizedFileURL
            webView.loadFileURL(bundledURL, allowingReadAccessTo: bundledURL.deletingLastPathComponent())
        } else {
            allowedFileURL = nil
            let fallback = """
            <!DOCTYPE html><html><body style="font-family:system-ui;padding:32px;background:#F8F4F1;color:#1D1614;">
            <h2>tweink UI resource missing</h2>
            <p>Expected Resources/tweink-ui/index.html inside the Tweink.app bundle.</p>
            </body></html>
            """
            webView.loadHTMLString(fallback, baseURL: nil)
        }
    }

    private func resolveHTMLURL() -> URL? {
        if let bundleURL = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "tweink-ui"),
           FileManager.default.fileExists(atPath: bundleURL.path) {
            return bundleURL
        }
        #if DEBUG
        let devURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/tweink-ui/index.html", isDirectory: false)
        if FileManager.default.fileExists(atPath: devURL.path) {
            return devURL
        }
        #endif
        return nil
    }

    // MARK: - WKScriptMessageHandler / WKNavigationDelegate / NSWindowDelegate

    func handleScriptMessage(_ message: WKScriptMessage) {
        guard message.name == "tweink",
              let body = message.body as? [String: Any],
              let action = body["action"] as? String else { return }
        let payload = body["payload"] as? [String: Any] ?? [:]
        onAction?(action, payload)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        if let allowed = allowedFileURL, url.isFileURL, url.standardizedFileURL == allowed {
            decisionHandler(.allow)
            return
        }
        if allowedFileURL == nil && url.absoluteString == "about:blank" {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isPageLoaded = true
        if let pendingState {
            pushState(pendingState)
        }
    }

    func windowWillClose(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }
}
