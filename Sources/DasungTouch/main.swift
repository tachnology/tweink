import AppKit
import Darwin
import DasungTouchCore
import Foundation

private let appVersion = "1.2.0"

private func printUsage() {
    print("""
    DasungTouch \(appVersion) (tweink) — Native macOS Universal E-Ink & Touch Control Suite

    Usage:
      DasungTouch                         Launch tweink GUI window + menu bar touch driver
      DasungTouch --background            Launch quietly into the menu bar only
      DasungTouch --inspect               List displays, USB devices, HID descriptors & TCC status
      DasungTouch --probe [--raw]         Read-only live touch contact & raw HID packet stream
      DasungTouch --capture=VID:PID[:IF]  Seize & capture raw USB interrupt-IN packets
      DasungTouch --seconds=N             Capture duration in seconds (default: 30)
      DasungTouch --panel-status          Query live CH340 panel registers (mode, contrast, light)
      DasungTouch --panel-clear           Trigger hardware CH340 screen ghost-clear (C)
      DasungTouch --panel-mode=N          Set CH340 refresh mode (2=Text, 3=Image, 5=Auto, 7=Active)
      DasungTouch --panel-contrast=N      Set CH340 hardware contrast (1..9)
      DasungTouch --export-support-bundle[=PATH]  Write PII-redacted hardware diagnostic JSON
      DasungTouch --optimize              Audit 12-step Mac E-Ink optimizations
      DasungTouch --optimize-status       Same as --optimize
      DasungTouch --optimize-apply        Apply automated E-Ink optimizations (steps 1-8, with backup)
      DasungTouch --optimize-step=N       Apply a single optimization step (1-8)
      DasungTouch --optimize-revert       Restore original Mac defaults from backup
      DasungTouch --optimize-dither-off   Disable GPU dithering on Paperlike display
      DasungTouch --optimize-dither-on    Re-enable GPU dithering on Paperlike display
      DasungTouch --self-test             Run built-in core verification suite
      DasungTouch --version               Print version
      DasungTouch --help                  Show this help
    """)
}

let args = Array(CommandLine.arguments.dropFirst())

if args.contains("--help") || args.contains("-h") {
    printUsage()
    exit(0)
}

if args.contains("--version") {
    print("DasungTouch \(appVersion)")
    exit(0)
}

if args.contains("--self-test") {
    exit(InspectorCLI.runSelfTest())
}

if args.contains("--optimize") || args.contains("--optimize-status") {
    exit(InspectorCLI.runOptimizeStatus())
}

if args.contains("--optimize-apply") {
    exit(InspectorCLI.runOptimizeApply())
}

if args.contains("--optimize-revert") {
    exit(InspectorCLI.runOptimizeRevert())
}

if args.contains("--optimize-dither-off") {
    exit(InspectorCLI.runOptimizeDither(disabled: true))
}

if args.contains("--optimize-dither-on") {
    exit(InspectorCLI.runOptimizeDither(disabled: false))
}

if let stepArg = args.first(where: { $0.hasPrefix("--optimize-step=") }) {
    guard let num = Int(stepArg.dropFirst("--optimize-step=".count)) else {
        fputs("Invalid --optimize-step argument. Expected integer 1..12.\n", stderr)
        exit(2)
    }
    exit(InspectorCLI.runOptimizeStep(num))
}

if let idx = args.firstIndex(of: "--optimize-step"), idx + 1 < args.count {
    guard let num = Int(args[idx + 1]) else {
        fputs("Invalid --optimize-step argument. Expected integer 1..12.\n", stderr)
        exit(2)
    }
    exit(InspectorCLI.runOptimizeStep(num))
}

if args.contains("--panel-status") {
    exit(InspectorCLI.runPanelStatus())
}

if args.contains("--panel-clear") {
    exit(InspectorCLI.runPanelClear())
}

if let mArg = args.first(where: { $0.hasPrefix("--panel-mode=") }),
   let num = Int(mArg.dropFirst("--panel-mode=".count)) {
    exit(InspectorCLI.runPanelMode(num))
}

if let cArg = args.first(where: { $0.hasPrefix("--panel-contrast=") }),
   let num = Int(cArg.dropFirst("--panel-contrast=".count)) {
    exit(InspectorCLI.runPanelContrast(num))
}

if let sbArg = args.first(where: { $0.hasPrefix("--export-support-bundle") }) {
    let customPath = sbArg.contains("=") ? String(sbArg.split(separator: "=", maxSplits: 1).dropFirst().first ?? "") : nil
    exit(InspectorCLI.runExportSupportBundle(outputPath: customPath))
}

if args.contains("--inspect") {
    exit(InspectorCLI.runInspect())
}

if args.contains("--probe") {
    exit(InspectorCLI.runProbe(rawHex: args.contains("--raw")))
}

if let capArg = args.first(where: { $0.hasPrefix("--capture=") }) {
    let spec = String(capArg.dropFirst("--capture=".count))
    let parts = spec.split(separator: ":")
    guard parts.count >= 2,
          let usbID = USBID(parsing: "\(parts[0]):\(parts[1])") else {
        fputs("Invalid --capture argument. Expected VID:PID[:IFACE], e.g. --capture=1a86:e5e3:0\n", stderr)
        exit(2)
    }
    let iface = parts.count >= 3 ? (Int(parts[2]) ?? 0) : 0
    let secondsArg = args.first(where: { $0.hasPrefix("--seconds=") })
        .flatMap { Double($0.dropFirst("--seconds=".count)) } ?? 30.0
    exit(RawUSBBackend.runCapture(target: usbID, interfaceNumber: iface, seconds: secondsArg))
}

/// Acquire a non-blocking single-instance advisory lock for the GUI/daemon process
/// so duplicate launches activate the running instance instead of double-seizing HID devices.
private func acquireSingleInstanceLockOrExit() -> Int32 {
    let cacheDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches", isDirectory: true)
    try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
    let lockPath = cacheDir.appendingPathComponent("local.dasungtouch.lock", isDirectory: false).path
    let fd = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { return -1 }
    if flock(fd, LOCK_EX | LOCK_NB) != 0 {
        let err = errno
        close(fd)
        if err == EWOULDBLOCK || err == EAGAIN {
            let myPID = getpid()
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: "local.dasungtouch")
                where app.processIdentifier != myPID {
                app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
                break
            }
            exit(0)
        }
        return -1
    }
    return fd
}

let instanceLockFD = acquireSingleInstanceLockOrExit()
defer { if instanceLockFD >= 0 { close(instanceLockFD) } }

let app = NSApplication.shared
let controller = MenuBarController()
controller.start(openWindow: !args.contains("--background"))
app.run()
