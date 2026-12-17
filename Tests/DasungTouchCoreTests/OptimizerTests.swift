import Foundation
import Testing
@testable import DasungTouchCore

@Suite("E-Ink Optimizer Model & Backup")
struct OptimizerTests {
    @Test("Catalog defines 12 ordered steps with unique IDs and non-empty fields")
    func catalogIsCompleteAndOrdered() {
        let steps = OptimizerCatalog.allSteps
        #expect(steps.count == 12)
        #expect(steps.map(\.number) == Array(1...12))
        #expect(Set(steps.map(\.id)).count == 12)
        for s in steps {
            #expect(!s.title.isEmpty)
            #expect(!s.whyItMatters.isEmpty)
            #expect(!s.manualAction.isEmpty)
        }
        #expect(steps.filter { $0.kind == .automated }.count == 8)
        #expect(steps.filter { $0.kind == .guided }.count == 4)
    }

    @Test("Backup store preserves original values across repeated saves and clears cleanly")
    func backupStorePreservesFirstSnapshot() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dasung-opt-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = OptimizerBackupStore(url: tmpDir.appendingPathComponent("optimizer-backup.json"))
        #expect(store.hasBackup == false)

        let first = OptimizerBackup(
            createdAtISO8601: "2026-12-17T12:00:00Z",
            globalDefaults: [
                "AppleFontSmoothing": .absent,
                "AppleShowScrollBars": OptionalStringDefault(existed: true, value: "str:WhenScrolling"),
            ],
            dockDefaults: [
                "mineffect": OptionalStringDefault(existed: true, value: "str:genie"),
            ],
            paperlikeScreenKey: "Paperlike103",
            paperlikePreviousWallpaperURL: "file:///System/Library/Desktop%20Pictures/Ventura.heic"
        )
        try store.saveOriginalIfAbsent { first }
        #expect(store.hasBackup == true)

        // Second save must NOT overwrite the first snapshot
        try store.saveOriginalIfAbsent {
            OptimizerBackup(globalDefaults: ["AppleFontSmoothing": OptionalStringDefault(existed: true, value: "int:0")])
        }
        let loaded = store.load()
        #expect(loaded == first)

        try store.clear()
        #expect(store.hasBackup == false)
        #expect(store.load() == nil)
    }

    @Test("Audit report renders summary counts and markers cleanly")
    func auditReportRendering() {
        let step1 = OptimizerCatalog.allSteps[0]
        let step2 = OptimizerCatalog.allSteps[1]
        let step9 = OptimizerCatalog.allSteps[8]
        let report = OptimizationAuditReport(
            reports: [
                OptimizationStepReport(step: step1, state: .applied, currentDetail: "enableDither=false"),
                OptimizationStepReport(step: step2, state: .notApplied, currentDetail: "system default"),
                OptimizationStepReport(step: step9, state: .guided, currentDetail: "reduceMotion=OFF"),
            ],
            hasBackup: true
        )
        let text = report.renderText()
        #expect(report.appliedCount == 1)
        #expect(report.totalTrackedCount == 3)
        #expect(text.contains("1/3 checks applied, backup=present"))
        #expect(text.contains("[✓] Step  1"))
        #expect(text.contains("[ ] Step  2"))
        #expect(text.contains("[•] Step  9"))
    }

    @Test("Legacy AppConfig JSON decodes cleanly with default disableDitherOnPaperlike")
    func legacyAppConfigDecodesSafely() throws {
        let legacyJSON = """
        {
          "debugOverlayEnabled": false,
          "enabled": true,
          "longPressDuration": 0.55,
          "pinchZoomEnabled": true,
          "profiles": {
            "1a86:e5e3": {
              "calibration": { "a": 1, "b": 0, "c": 0, "d": 1, "tx": 0, "ty": 0 },
              "displayKey": "1263:01bf:0000000000",
              "flipX": false,
              "flipY": false,
              "ignored": false,
              "interactionMode": "tabletScroll",
              "key": "1a86:e5e3",
              "name": "1a86:e5e3",
              "naturalScroll": true,
              "pid": 58851,
              "preferPolling": false,
              "serial": "",
              "swapXY": false,
              "vid": 6790
            }
          },
          "scrollMomentumEnabled": true,
          "threeFingerSwipesEnabled": true
        }
        """
        let decoded = try JSONDecoder().decode(AppConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.disableDitherOnPaperlike == false)
        #expect(decoded.profiles["1a86:e5e3"]?.displayKey == "1263:01bf:0000000000")
        #expect(decoded.profiles["1a86:e5e3"]?.interactionMode == .tabletScroll)
    }
}
