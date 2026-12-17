import Foundation

/// Area of E-Ink display quality improved by an optimization step.
public enum OptimizationCategory: String, Codable, Sendable {
    case flicker
    case sharpness
    case contrast
    case ghosting
    case hardware

    public var label: String {
        switch self {
        case .flicker: return "Flicker"
        case .sharpness: return "Sharpness"
        case .contrast: return "Contrast"
        case .ghosting: return "Ghosting"
        case .hardware: return "Hardware"
        }
    }
}

/// Whether `DasungTouch` can apply/revert the step automatically or guides the user.
public enum OptimizationStepKind: String, Codable, Sendable {
    case automated
    case guided
}

/// One step in the 12-step Dasung macOS E-Ink Optimizer.
public struct OptimizationStep: Equatable, Identifiable, Sendable {
    public let id: String
    public let number: Int
    public let title: String
    public let category: OptimizationCategory
    public let kind: OptimizationStepKind
    public let whyItMatters: String
    public let manualAction: String

    public init(
        id: String,
        number: Int,
        title: String,
        category: OptimizationCategory,
        kind: OptimizationStepKind,
        whyItMatters: String,
        manualAction: String
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.category = category
        self.kind = kind
        self.whyItMatters = whyItMatters
        self.manualAction = manualAction
    }
}

/// Ordered catalog of the 12 Dasung macOS E-Ink optimization steps.
public enum OptimizerCatalog {
    public static let allSteps: [OptimizationStep] = [
        OptimizationStep(
            id: "gpu-dither",
            number: 1,
            title: "Disable GPU Temporal Dithering on Target Display",
            category: .flicker,
            kind: .automated,
            whyItMatters: "macOS temporal dithering rapidly alternates sub-pixel shades at 60 Hz, causing constant shimmering and ghosting on E-Ink.",
            manualAction: "Sets IOMobileFramebuffer enableDither=false and uniformity2D=false on the target external/E-Ink display."
        ),
        OptimizationStep(
            id: "font-smoothing",
            number: 2,
            title: "Disable Font Smoothing",
            category: .sharpness,
            kind: .automated,
            whyItMatters: "Sub-pixel grey anti-aliasing blurs text strokes on black-and-white E-Ink; disabling font smoothing makes text crisp.",
            manualAction: "Sets global AppleFontSmoothing = 0 (re-open apps for full effect)."
        ),
        OptimizationStep(
            id: "window-animations",
            number: 3,
            title: "Disable Window Open & Resize Animations",
            category: .ghosting,
            kind: .automated,
            whyItMatters: "Fading and zooming windows paint dozens of intermediate gray frames that leave ghost trails on E-Ink.",
            manualAction: "Sets NSAutomaticWindowAnimationsEnabled = false and NSWindowResizeTime = 0.001."
        ),
        OptimizationStep(
            id: "scroll-animation",
            number: 4,
            title: "Disable Smooth Scroll Animation",
            category: .ghosting,
            kind: .automated,
            whyItMatters: "Snapping page jumps cleanly beats slow easing animations that blur lines during E-Ink refreshes.",
            manualAction: "Sets NSScrollAnimationEnabled = false."
        ),
        OptimizationStep(
            id: "dock-animations",
            number: 5,
            title: "Snap Dock & Mission Control Animations",
            category: .ghosting,
            kind: .automated,
            whyItMatters: "Instant Dock show/hide, scale minimize, and zero Mission Control transition time cut full-screen ghosting.",
            manualAction: "Sets com.apple.dock expose-animation-duration=0, autohide-time-modifier=0, mineffect=scale."
        ),
        OptimizationStep(
            id: "show-scrollbars",
            number: 6,
            title: "Always Show Scrollbars",
            category: .contrast,
            kind: .automated,
            whyItMatters: "Persistent scrollbars prevent fade-in/fade-out ghosting and give clear tap targets for Paperlike touch.",
            manualAction: "Sets global AppleShowScrollBars = Always."
        ),
        OptimizationStep(
            id: "white-wallpaper",
            number: 7,
            title: "Set Pure White (#FFFFFF) Wallpaper on Target Display Only",
            category: .contrast,
            kind: .automated,
            whyItMatters: "A solid pure-white desktop minimizes dark background ghosting without changing your main Mac display wallpaper.",
            manualAction: "Sets a solid #FFFFFF PNG wallpaper exclusively on the target external/E-Ink NSScreen."
        ),
        OptimizationStep(
            id: "light-appearance",
            number: 8,
            title: "Use Light Appearance",
            category: .contrast,
            kind: .automated,
            whyItMatters: "Dark UI surfaces retain much stronger E-Ink ghosting and lower ambient readability than black text on white.",
            manualAction: "Clears AppleInterfaceStyle (or sets Light appearance)."
        ),
        OptimizationStep(
            id: "accessibility-contrast",
            number: 9,
            title: "Enable Increase Contrast, Reduce Transparency & Reduce Motion",
            category: .contrast,
            kind: .guided,
            whyItMatters: "Removes translucent blurred sidebars/menus, adds crisp 1px borders around buttons/inputs, and cuts cross-fades.",
            manualAction: "System Settings -> Accessibility -> Display: turn ON Increase contrast, Reduce transparency, and Reduce motion."
        ),
        OptimizationStep(
            id: "contrast-cursor",
            number: 10,
            title: "Boost Display Contrast Slider (+10-20%) & Enlarge Cursor",
            category: .contrast,
            kind: .guided,
            whyItMatters: "Slight OS display contrast washes out faint gray UI chrome into clean white while keeping black text dark, and a larger cursor stays visible.",
            manualAction: "System Settings -> Accessibility -> Display: nudge Display contrast up ~10-20%; -> Pointer: increase Pointer size."
        ),
        OptimizationStep(
            id: "disable-true-tone",
            number: 11,
            title: "Disable True Tone, Night Shift & Auto-Brightness",
            category: .flicker,
            kind: .guided,
            whyItMatters: "Warm color-temperature shifts lower gray-level separation on monochrome E-Ink and trigger unnecessary gamma changes.",
            manualAction: "System Settings -> Displays: turn OFF True Tone, Night Shift, and Automatically adjust brightness."
        ),
        OptimizationStep(
            id: "panel-tuning",
            number: 12,
            title: "Target Display Scaling & Hardware Mode / Contrast / Ghost-Clear Tuning",
            category: .hardware,
            kind: .guided,
            whyItMatters: "Integer/HiDPI scaling paired with E-Ink Text/Gray mode and hardware contrast gives maximum sharpness with minimal ghosting.",
            manualAction: "In Displays pick crisp HiDPI or native scaling; on E-Ink panels set Auto/Text/Gray mode, adjust contrast, and trigger C or software clear to flush ghosts."
        ),
    ]
}

/// Measured status of one optimization step on the current Mac.
public enum OptimizationState: Equatable, Sendable {
    case applied
    case notApplied
    case guided
    case unavailable(String)

    public var marker: String {
        switch self {
        case .applied: return "[✓]"
        case .notApplied: return "[ ]"
        case .guided: return "[•]"
        case .unavailable: return "[!]"
        }
    }
}

/// Audit result for one step.
public struct OptimizationStepReport: Equatable, Sendable {
    public let step: OptimizationStep
    public let state: OptimizationState
    public let currentDetail: String

    public init(step: OptimizationStep, state: OptimizationState, currentDetail: String) {
        self.step = step
        self.state = state
        self.currentDetail = currentDetail
    }
}

/// Full 12-step audit snapshot with formatted CLI summary rendering.
public struct OptimizationAuditReport: Equatable, Sendable {
    public let reports: [OptimizationStepReport]
    public let hasBackup: Bool

    public init(reports: [OptimizationStepReport], hasBackup: Bool) {
        self.reports = reports
        self.hasBackup = hasBackup
    }

    public var appliedCount: Int {
        reports.filter { $0.state == .applied }.count
    }

    public var totalTrackedCount: Int {
        reports.count
    }

    public func renderText() -> String {
        var lines: [String] = []
        lines.append("tweink Mac E-Ink Optimizer (\(appliedCount)/\(totalTrackedCount) checks applied, backup=\(hasBackup ? "present" : "none"))")
        lines.append(String(repeating: "-", count: 78))
        for item in reports {
            let num = String(format: "%2d", item.step.number)
            let kindTag = item.step.kind == .automated ? "auto  " : "guided"
            lines.append("\(item.state.marker) Step \(num) [\(kindTag) | \(item.step.category.label.padding(toLength: 9, withPad: " ", startingAt: 0))] \(item.step.title)")
            lines.append("         Status: \(item.currentDetail)")
            if item.state == .notApplied || item.state == .guided {
                lines.append("         Action: \(item.step.manualAction)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// Preserves whether a macOS preference key originally existed and its stringified value.
public struct OptionalStringDefault: Codable, Equatable, Sendable {
    public let existed: Bool
    public let value: String?

    public init(existed: Bool, value: String?) {
        self.existed = existed
        self.value = value
    }

    public static let absent = OptionalStringDefault(existed: false, value: nil)
}

/// Snapshot of original macOS settings captured before applying automated optimizations.
public struct OptimizerBackup: Codable, Equatable, Sendable {
    public var createdAtISO8601: String
    public var globalDefaults: [String: OptionalStringDefault]
    public var dockDefaults: [String: OptionalStringDefault]
    public var paperlikeScreenKey: String?
    public var paperlikePreviousWallpaperURL: String?

    public init(
        createdAtISO8601: String = ISO8601DateFormatter().string(from: Date()),
        globalDefaults: [String: OptionalStringDefault] = [:],
        dockDefaults: [String: OptionalStringDefault] = [:],
        paperlikeScreenKey: String? = nil,
        paperlikePreviousWallpaperURL: String? = nil
    ) {
        self.createdAtISO8601 = createdAtISO8601
        self.globalDefaults = globalDefaults
        self.dockDefaults = dockDefaults
        self.paperlikeScreenKey = paperlikeScreenKey
        self.paperlikePreviousWallpaperURL = paperlikePreviousWallpaperURL
    }
}

/// Atomic JSON backup store so user macOS defaults can always be restored cleanly.
public final class OptimizerBackupStore {
    public let url: URL

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("dasung-touch", isDirectory: true)
            .appendingPathComponent("optimizer-backup.json", isDirectory: false)
    }

    public init(url: URL = OptimizerBackupStore.defaultURL) {
        self.url = url
    }

    public var hasBackup: Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    public func load() -> OptimizerBackup? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(OptimizerBackup.self, from: data)
    }

    /// Saves the initial pre-optimization defaults only if no backup already exists,
    /// ensuring repeated runs never overwrite the original Mac state.
    public func saveOriginalIfAbsent(_ createBackup: () -> OptimizerBackup) throws {
        if hasBackup { return }
        let backup = createBackup()
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(backup)
        try data.write(to: url, options: .atomic)
    }

    public func clear() throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
