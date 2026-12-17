import CoreGraphics
import Testing
@testable import DasungTouchCore

@Suite("Coordinate Mapper & Calibration")
struct CoordinateMapperTests {
    private static let builtinDisplay = DisplayInfo(
        id: 1,
        key: "builtin",
        name: "Built-in Retina Display",
        bounds: CGRect(x: 0, y: 0, width: 1512, height: 982),
        pixelWidth: 3024,
        pixelHeight: 1964,
        rotationDegrees: 0,
        isBuiltin: true,
        isMain: true
    )

    private static let dellDisplay = DisplayInfo(
        id: 2,
        key: "dell",
        name: "DELL U2723QE",
        bounds: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
        pixelWidth: 3840,
        pixelHeight: 2160,
        rotationDegrees: 0,
        isBuiltin: false,
        isMain: false
    )

    private static let paperlike103 = DisplayInfo(
        id: 3,
        key: "pl103",
        name: "DASUNG Paperlike 103",
        bounds: CGRect(x: -1872, y: 0, width: 1872, height: 1404),
        pixelWidth: 1872,
        pixelHeight: 1404,
        rotationDegrees: 0,
        isBuiltin: false,
        isMain: false
    )

    @Test("Auto-scoring prefers Paperlike 103 over Dell and built-in displays")
    func autoScoresPaperlike103Highest() {
        let best = CoordinateMapper.bestAutoDisplay(from: [
            Self.builtinDisplay,
            Self.dellDisplay,
            Self.paperlike103,
        ])
        #expect(best?.id == Self.paperlike103.id)
        #expect(CoordinateMapper.scorePaperlike103(Self.paperlike103) == 215)
        #expect(CoordinateMapper.scorePaperlike103(Self.dellDisplay) == 20)
        #expect(CoordinateMapper.scorePaperlike103(Self.builtinDisplay) == 0)
    }

    @Test("Universal E-Ink scoring prefers Boox Mira, Bigme, Modos, Waveshare and honors explicit preference")
    func universalEinkAndExplicitPreference() {
        let mira = DisplayInfo(
            id: 10, key: "mira-pro", name: "BOOX Mira Pro",
            bounds: CGRect(x: 1512, y: 0, width: 3200, height: 2400),
            pixelWidth: 3200, pixelHeight: 2400, isBuiltin: false, isMain: false
        )
        let bigme = DisplayInfo(
            id: 11, key: "bigme-b251", name: "Bigme B251",
            bounds: CGRect(x: 0, y: 0, width: 3200, height: 2400),
            pixelWidth: 3200, pixelHeight: 2400, isBuiltin: false, isMain: false
        )
        let waveshare = DisplayInfo(
            id: 12, key: "ws-eink", name: "Waveshare E-Paper",
            bounds: CGRect(x: 0, y: 0, width: 1600, height: 1200),
            pixelWidth: 1600, pixelHeight: 1200, isBuiltin: false, isMain: false
        )
        let dellModel253 = DisplayInfo(
            id: 13, key: "dell-253", name: "DELL U2530D",
            bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            pixelWidth: 2560, pixelHeight: 1440, isBuiltin: false, isMain: false
        )
        let dasung253 = DisplayInfo(
            id: 14, key: "dasung-253", name: "DASUNG 253",
            bounds: CGRect(x: 0, y: 0, width: 3200, height: 1800),
            pixelWidth: 3200, pixelHeight: 1800, isBuiltin: false, isMain: false
        )
        #expect(CoordinateMapper.isKnownEinkDisplay(mira))
        #expect(CoordinateMapper.isKnownEinkDisplay(bigme))
        #expect(CoordinateMapper.isKnownEinkDisplay(waveshare))
        #expect(CoordinateMapper.isKnownEinkDisplay(dasung253))
        #expect(!CoordinateMapper.isKnownEinkDisplay(Self.dellDisplay))
        #expect(!CoordinateMapper.isKnownEinkDisplay(dellModel253))

        // Prefers Mira over Dell when auto-resolving
        let autoPicked = CoordinateMapper.resolveTargetDisplay(
            preferredKey: nil,
            displays: [Self.builtinDisplay, Self.dellDisplay, mira]
        )
        #expect(autoPicked?.id == mira.id)

        // Honors explicit user choice even over E-Ink auto-scoring
        let explicitPicked = CoordinateMapper.resolveTargetDisplay(
            preferredKey: Self.dellDisplay.key,
            displays: [Self.builtinDisplay, Self.dellDisplay, mira]
        )
        #expect(explicitPicked?.id == Self.dellDisplay.id)
    }

    @Test("Maps across rotations 0, 90, 180, 270 and negative Quartz origins")
    func mapsAcrossRotationsAndNegativeBounds() {
        let profile = DeviceProfile(key: "p", name: "Paperlike", vid: 0x1A86, pid: 0xE5E3)
        // Touch near (0.25, 0.10)
        let nx = 0.25, ny = 0.10

        func rotated(_ deg: Int) -> CGPoint {
            let disp = DisplayInfo(
                id: 3, key: "pl103", name: "Paperlike 103",
                bounds: CGRect(x: -1000, y: -200, width: 1000, height: 800),
                pixelWidth: 1872, pixelHeight: 1404,
                rotationDegrees: deg, isBuiltin: false, isMain: false
            )
            return CoordinateMapper.mapToDisplay(nx: nx, ny: ny, profile: profile, display: disp)
        }

        let p0 = rotated(0)
        #expect(abs(p0.x - (-750)) < 0.01)
        #expect(abs(p0.y - (-120)) < 0.01)

        let p90 = rotated(90)
        #expect(abs(p90.x - (-900)) < 0.01)   // rx = ny = 0.10 -> -1000 + 100
        #expect(abs(p90.y - 400) < 0.01)      // ry = 1 - nx = 0.75 -> -200 + 600

        let p180 = rotated(180)
        #expect(abs(p180.x - (-250)) < 0.01)  // rx = 0.75 -> -1000 + 750
        #expect(abs(p180.y - 520) < 0.01)     // ry = 0.90 -> -200 + 720

        let p270 = rotated(270)
        #expect(abs(p270.x - (-100)) < 0.01)  // rx = 0.90 -> -1000 + 900
        #expect(abs(p270.y - 0) < 0.01)       // ry = 0.25 -> -200 + 200
    }

    @Test("Applies flipX, flipY, swapXY and clamps out-of-range values")
    func appliesAxisTransformsAndClamping() {
        var profile = DeviceProfile(
            key: "p", name: "Paperlike", vid: 0x1A86, pid: 0xE5E3,
            flipX: true, flipY: false, swapXY: true
        )
        let disp = DisplayInfo(
            id: 3, key: "pl103", name: "Paperlike 103",
            bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000),
            pixelWidth: 1872, pixelHeight: 1404,
            rotationDegrees: 0, isBuiltin: false, isMain: false
        )

        // swap(0.2, 0.8) -> (0.8, 0.2), flipX -> (0.2, 0.2)
        let pt = CoordinateMapper.mapToDisplay(nx: 0.2, ny: 0.8, profile: profile, display: disp)
        #expect(abs(pt.x - 200) < 0.01)
        #expect(abs(pt.y - 200) < 0.01)

        profile.flipY = true
        let clamped = CoordinateMapper.mapToDisplay(nx: -0.5, ny: 2.0, profile: profile, display: disp)
        #expect(clamped.x >= 0 && clamped.x <= 1000)
        #expect(clamped.y >= 0 && clamped.y <= 1000)
    }

    @Test("Solves 4-corner affine calibration and rejects degenerate taps")
    func solvesAffineCalibration() {
        let targets = [
            CGPoint(x: 0.1, y: 0.1),
            CGPoint(x: 0.9, y: 0.1),
            CGPoint(x: 0.9, y: 0.9),
            CGPoint(x: 0.1, y: 0.9),
        ]

        // Ground-truth forward distortion: measured -> target inverse
        let trueCal = PanelCalibration(a: 1.04, b: 0.02, c: -0.015, d: 0.96, tx: -0.02, ty: 0.015)
        // Generate measured points such that trueCal.apply(measured) == target
        // Approximate inverse via known linear solve or construct targets from synthetic measured:
        let measured = [
            CGPoint(x: 0.115, y: 0.088),
            CGPoint(x: 0.885, y: 0.102),
            CGPoint(x: 0.870, y: 0.935),
            CGPoint(x: 0.100, y: 0.920),
        ]
        let expectedTargets = measured.map { trueCal.apply($0) }
        let solved = CoordinateMapper.solveAffineCalibration(measured: measured, targets: expectedTargets)

        #expect(solved != nil)
        if let solved {
            for (m, t) in zip(measured, expectedTargets) {
                let recovered = solved.apply(m)
                #expect(abs(recovered.x - t.x) < 1e-6)
                #expect(abs(recovered.y - t.y) < 1e-6)
            }
        }

        // Collinear taps must fail cleanly
        let collinear = [
            CGPoint(x: 0.1, y: 0.1),
            CGPoint(x: 0.5, y: 0.5),
            CGPoint(x: 0.9, y: 0.9),
            CGPoint(x: 0.3, y: 0.3),
        ]
        #expect(CoordinateMapper.solveAffineCalibration(measured: collinear, targets: targets) == nil)
    }

    @Test("Round-trips displayTargetToPanelSpace and calibrates cleanly in 90° portrait rotation")
    func roundTripsDisplayTargetAndPortraitCalibration() {
        for rot in [0, 90, 180, 270] {
            let display = DisplayInfo(
                id: 3, key: "pl103", name: "Paperlike 103",
                bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000),
                pixelWidth: 1404, pixelHeight: 1872,
                rotationDegrees: rot, isBuiltin: false, isMain: false
            )
            let profile = DeviceProfile(
                key: "p", name: "Paperlike 103", vid: 0x1A86, pid: 0xE5E3,
                flipX: rot == 90, flipY: rot == 180, swapXY: rot == 270
            )
            let target = CGPoint(x: 0.15, y: 0.85)
            let panelPt = CoordinateMapper.displayTargetToPanelSpace(target, profile: profile, display: display)
            let mapped = CoordinateMapper.mapToDisplay(nx: panelPt.x, ny: panelPt.y, profile: profile, display: display)
            #expect(abs(mapped.x - target.x * 1000.0) < 1e-6)
            #expect(abs(mapped.y - target.y * 1000.0) < 1e-6)
        }

        // Portrait 90° 4-corner calibration test
        let portraitDisplay = DisplayInfo(
            id: 4, key: "pl103p", name: "Paperlike 103",
            bounds: CGRect(x: 0, y: 0, width: 1404, height: 1872),
            pixelWidth: 1404, pixelHeight: 1872,
            rotationDegrees: 90, isBuiltin: false, isMain: false
        )
        var profile = DeviceProfile(key: "p", name: "Paperlike 103", vid: 0x1A86, pid: 0xE5E3)
        let displayTargets = [
            CGPoint(x: 0.10, y: 0.10),
            CGPoint(x: 0.90, y: 0.10),
            CGPoint(x: 0.90, y: 0.90),
            CGPoint(x: 0.10, y: 0.90),
        ]
        // Suppose panel sensor is slightly scaled/shifted before 90° display rotation
        let rawSensor = displayTargets.map { target in
            let idealPanel = CoordinateMapper.displayTargetToPanelSpace(target, profile: profile, display: portraitDisplay)
            return CGPoint(x: idealPanel.x * 0.96 + 0.02, y: idealPanel.y * 0.98 + 0.01)
        }
        let panelTargets = displayTargets.map {
            CoordinateMapper.displayTargetToPanelSpace($0, profile: profile, display: portraitDisplay)
        }
        let cal = CoordinateMapper.solveAffineCalibration(measured: rawSensor, targets: panelTargets)
        #expect(cal != nil)
        if let cal {
            profile.calibration = cal
            for (sensor, dispTarget) in zip(rawSensor, displayTargets) {
                let pt = CoordinateMapper.mapToDisplay(nx: sensor.x, ny: sensor.y, profile: profile, display: portraitDisplay)
                #expect(abs(pt.x - dispTarget.x * 1404.0) < 0.01)
                #expect(abs(pt.y - dispTarget.y * 1872.0) < 0.01)
            }
        }
    }
}
