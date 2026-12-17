import CoreGraphics
import Foundation

/// Display auto-detection, coordinate transforms (calibration, axis flips, rotations),
/// and least-squares 2D affine calibration solver.
public enum CoordinateMapper {
    /// Scores how likely `display` is a Dasung Paperlike 103 (1872×1404, 4:3 external monitor).
    public static func scorePaperlike103(_ display: DisplayInfo) -> Int {
        var score = 0
        let lower = display.name.lowercased()
        if lower.contains("paperlike") || lower.contains("dasung") || lower.contains("pl103") {
            score += 100
        }

        let w = display.pixelWidth
        let h = display.pixelHeight
        let isNative103 = (w == 1872 && h == 1404) || (w == 1404 && h == 1872)
            || (w == 936 && h == 702) || (w == 702 && h == 936)
        if isNative103 {
            score += 80
        }

        if !display.isBuiltin {
            score += 20
        }

        if w > 0 && h > 0 {
            let major = Double(max(w, h))
            let minor = Double(min(w, h))
            let ratio = major / minor
            if abs(ratio - (4.0 / 3.0)) <= (4.0 / 3.0) * 0.03 {
                score += 15
            }
        }
        return score
    }

    /// Scores how likely `display` is any known E-Ink monitor (DASUNG, Onyx Boox Mira, Bigme, Modos, Waveshare, etc.).
    public static func scoreEinkDisplay(_ display: DisplayInfo) -> Int {
        let p103 = scorePaperlike103(display)
        if p103 >= 100 {
            return p103
        }

        var score = 0
        let lower = display.name.lowercased()
        let dasungKeywords = ["paperlike", "dasung", "pl103", "paperlike13k", "13k-", "dasung 253", "paperlike 253", "hd-f", "hd-ft"]
        let miraKeywords = ["mira", "boox", "onyx"]
        let bigmeKeywords = ["bigme", "bigme b13", "b251"]
        let modosKeywords = ["modos"]
        let waveshareKeywords = ["waveshare", "e-ink", "eink", "epaper", "e-paper", "hisense"]

        if dasungKeywords.contains(where: { lower.contains($0) }) ||
            miraKeywords.contains(where: { lower.contains($0) }) ||
            bigmeKeywords.contains(where: { lower.contains($0) }) ||
            modosKeywords.contains(where: { lower.contains($0) }) {
            score += 120
        } else if waveshareKeywords.contains(where: { lower.contains($0) }) {
            score += 110
        }

        let w = display.pixelWidth
        let h = display.pixelHeight
        let isNative103 = (w == 1872 && h == 1404) || (w == 1404 && h == 1872)
            || (w == 936 && h == 702) || (w == 702 && h == 936)
        if isNative103 {
            score += 80
        }

        if !display.isBuiltin {
            score += 20
        }

        if w > 0 && h > 0 {
            let major = Double(max(w, h))
            let minor = Double(min(w, h))
            let ratio = major / minor
            if abs(ratio - (4.0 / 3.0)) <= (4.0 / 3.0) * 0.03 {
                score += 15
            }
        }
        return score
    }

    public static func isKnownEinkDisplay(_ display: DisplayInfo) -> Bool {
        scoreEinkDisplay(display) >= 100
    }

    /// Picks the best target display when a profile has no explicit binding.
    public static func bestAutoDisplay(from displays: [DisplayInfo]) -> DisplayInfo? {
        let externals = displays.filter { !$0.isBuiltin }
        if externals.count == 1 {
            return externals[0]
        }
        if let bestExternal = externals.max(by: { scoreEinkDisplay($0) < scoreEinkDisplay($1) }) {
            return bestExternal
        }
        return displays.max(by: { scoreEinkDisplay($0) < scoreEinkDisplay($1) })
    }

    /// Resolves `preferredKey` against online `displays` (exact key or prefix match before `#`),
    /// falling back to `bestAutoDisplay(from: displays)`.
    public static func resolveTargetDisplay(preferredKey: String?, displays: [DisplayInfo]) -> DisplayInfo? {
        if let key = preferredKey, !key.isEmpty {
            if let exact = displays.first(where: { $0.key == key }) {
                return exact
            }
            let prefix = key.split(separator: "#").first.map(String.init) ?? key
            if let partial = displays.first(where: { $0.key.hasPrefix(prefix) }) {
                return partial
            }
        }
        return bestAutoDisplay(from: displays)
    }

    /// Maps normalized panel touch coordinates `(0...1, 0...1)` to global Quartz display coordinates.
    public static func mapToDisplay(
        nx: Double,
        ny: Double,
        profile: DeviceProfile,
        display: DisplayInfo
    ) -> CGPoint {
        let calibrated = profile.calibration.isValid
            ? profile.calibration.apply(CGPoint(x: nx, y: ny))
            : CGPoint(x: nx, y: ny)

        var x = calibrated.x
        var y = calibrated.y
        if profile.swapXY {
            (x, y) = (y, x)
        }
        if profile.flipX {
            x = 1.0 - x
        }
        if profile.flipY {
            y = 1.0 - y
        }

        let rot = ((display.rotationDegrees % 360) + 360) % 360
        let rx: Double
        let ry: Double
        switch rot {
        case 90:
            rx = y
            ry = 1.0 - x
        case 180:
            rx = 1.0 - x
            ry = 1.0 - y
        case 270:
            rx = 1.0 - y
            ry = x
        default:
            rx = x
            ry = y
        }

        let clampedX = min(1.0, max(0.0, rx))
        let clampedY = min(1.0, max(0.0, ry))
        return CGPoint(
            x: display.bounds.origin.x + clampedX * display.bounds.width,
            y: display.bounds.origin.y + clampedY * display.bounds.height
        )
    }

    /// Converts a normalized display target `(0...1, 0...1)` in visual Quartz orientation
    /// back into pre-transform panel space (inverting `rotationDegrees`, `flipY`, `flipX`, and `swapXY`).
    public static func displayTargetToPanelSpace(
        _ target: CGPoint,
        profile: DeviceProfile,
        display: DisplayInfo
    ) -> CGPoint {
        let rx = Double(target.x)
        let ry = Double(target.y)
        let rot = ((display.rotationDegrees % 360) + 360) % 360

        var x: Double
        var y: Double
        switch rot {
        case 90:
            x = 1.0 - ry
            y = rx
        case 180:
            x = 1.0 - rx
            y = 1.0 - ry
        case 270:
            x = ry
            y = 1.0 - rx
        default:
            x = rx
            y = ry
        }

        if profile.flipY {
            y = 1.0 - y
        }
        if profile.flipX {
            x = 1.0 - x
        }
        if profile.swapXY {
            (x, y) = (y, x)
        }
        return CGPoint(x: x, y: y)
    }

    /// Fits a 2D affine transform `target = A * measured + t` via normal equations (`A^T A x = A^T b`).
    public static func solveAffineCalibration(
        measured: [CGPoint],
        targets: [CGPoint]
    ) -> PanelCalibration? {
        let n = min(measured.count, targets.count)
        guard n >= 3 else { return nil }

        // Build normal matrix M = X^T X (3x3) and RHS vectors for target.x and target.y
        var m = [[Double]](repeating: [Double](repeating: 0, count: 3), count: 3)
        var rhsX = [Double](repeating: 0, count: 3)
        var rhsY = [Double](repeating: 0, count: 3)

        for i in 0..<n {
            let row = [Double(measured[i].x), Double(measured[i].y), 1.0]
            let tx = Double(targets[i].x)
            let ty = Double(targets[i].y)
            for r in 0..<3 {
                rhsX[r] += row[r] * tx
                rhsY[r] += row[r] * ty
                for c in 0..<3 {
                    m[r][c] += row[r] * row[c]
                }
            }
        }

        guard let solX = solve3x3(m, rhsX), let solY = solve3x3(m, rhsY) else {
            return nil
        }

        let cal = PanelCalibration(
            a: solX[0],
            b: solX[1],
            c: solY[0],
            d: solY[1],
            tx: solX[2],
            ty: solY[2]
        )
        guard cal.isValid else { return nil }

        var maxResidual = 0.0
        for i in 0..<n {
            let mapped = cal.apply(measured[i])
            let err = hypot(Double(mapped.x - targets[i].x), Double(mapped.y - targets[i].y))
            maxResidual = max(maxResidual, err)
        }
        guard maxResidual < 0.08 else { return nil }
        return cal
    }

    private static func solve3x3(_ matrix: [[Double]], _ rhs: [Double]) -> [Double]? {
        var a = matrix
        var b = rhs

        for col in 0..<3 {
            var pivotRow = col
            var bestAbs = abs(a[col][col])
            for r in (col + 1)..<3 {
                let candidate = abs(a[r][col])
                if candidate > bestAbs {
                    bestAbs = candidate
                    pivotRow = r
                }
            }
            guard bestAbs > 1e-9 else { return nil }

            if pivotRow != col {
                a.swapAt(col, pivotRow)
                b.swapAt(col, pivotRow)
            }

            let diag = a[col][col]
            for c in col..<3 { a[col][c] /= diag }
            b[col] /= diag

            for r in 0..<3 where r != col {
                let factor = a[r][col]
                if factor == 0 { continue }
                for c in col..<3 {
                    a[r][c] -= factor * a[col][c]
                }
                b[r] -= factor * b[col]
            }
        }
        return b
    }
}
