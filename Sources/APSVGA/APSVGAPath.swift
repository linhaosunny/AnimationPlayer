import CoreGraphics

/// SVG path data (`d` strings) → CGPath. SVGA clips and vector shapes ship as compact
/// path data; the tokenizer supports the command set the format emits, including implicit
/// argument repetition ("M 0 0 10 10"), relative commands, and arcs converted to cubics.
enum APSVGAPath {
    static func parse(_ text: String) -> CGPath {
        let path = CGMutablePath()
        var tokens = Tokenizer(text: text)
        var command: Character = " "
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var lastControl: CGPoint?
        var pendingMove = true

        while let item = tokens.next() {
            if let letter = item.command {
                command = letter
                lastControl = nil
                if letter == "M" || letter == "m" { pendingMove = true }
                continue
            }
            guard let first = item.number else { continue }

            switch command {
            case "M", "m":
                guard let second = tokens.nextNumber() else { break }
                var target = CGPoint(x: first, y: second)
                if command == "m" { target.x += current.x; target.y += current.y }
                if pendingMove {
                    path.move(to: target)
                    subpathStart = target
                    pendingMove = false
                } else {
                    path.addLine(to: target)
                }
                current = target
            case "L", "l":
                guard let second = tokens.nextNumber() else { break }
                var target = CGPoint(x: first, y: second)
                if command == "l" { target.x += current.x; target.y += current.y }
                path.addLine(to: target)
                current = target
            case "H", "h":
                var x = first
                if command == "h" { x += Double(current.x) }
                current.x = CGFloat(x)
                path.addLine(to: current)
            case "V", "v":
                var y = first
                if command == "v" { y += Double(current.y) }
                current.y = CGFloat(y)
                path.addLine(to: current)
            case "C", "c":
                guard let c1y = tokens.nextNumber(), let c2x = tokens.nextNumber(),
                      let c2y = tokens.nextNumber(), let ex = tokens.nextNumber(),
                      let ey = tokens.nextNumber() else { break }
                var control1 = CGPoint(x: first, y: c1y)
                var control2 = CGPoint(x: c2x, y: c2y)
                var target = CGPoint(x: ex, y: ey)
                if command == "c" {
                    control1.x += current.x; control1.y += current.y
                    control2.x += current.x; control2.y += current.y
                    target.x += current.x; target.y += current.y
                }
                path.addCurve(to: target, control1: control1, control2: control2)
                lastControl = control2
                current = target
            case "S", "s":
                guard let c2y = tokens.nextNumber(), let ex = tokens.nextNumber(),
                      let ey = tokens.nextNumber() else { break }
                var control2 = CGPoint(x: first, y: c2y)
                var target = CGPoint(x: ex, y: ey)
                if command == "s" {
                    control2.x += current.x; control2.y += current.y
                    target.x += current.x; target.y += current.y
                }
                // Smooth cubic reflects the previous control point through current.
                let control1: CGPoint
                if let previous = lastControl {
                    control1 = CGPoint(x: 2 * current.x - previous.x, y: 2 * current.y - previous.y)
                } else {
                    control1 = current
                }
                path.addCurve(to: target, control1: control1, control2: control2)
                lastControl = control2
                current = target
            case "Q", "q":
                guard let qy = tokens.nextNumber(), let ex = tokens.nextNumber(),
                      let ey = tokens.nextNumber() else { break }
                var control = CGPoint(x: first, y: qy)
                var target = CGPoint(x: ex, y: ey)
                if command == "q" {
                    control.x += current.x; control.y += current.y
                    target.x += current.x; target.y += current.y
                }
                path.addQuadCurve(to: target, control: control)
                lastControl = control
                current = target
            case "T", "t":
                guard let ey = tokens.nextNumber() else { break }
                // Smooth quadratic reflects the previous control point through current.
                let control: CGPoint
                if let previous = lastControl {
                    control = CGPoint(x: 2 * current.x - previous.x, y: 2 * current.y - previous.y)
                } else {
                    control = current
                }
                var target = CGPoint(x: first, y: ey)
                if command == "t" { target.x += current.x; target.y += current.y }
                path.addQuadCurve(to: target, control: control)
                lastControl = control
                current = target
            case "A", "a":
                guard let ry = tokens.nextNumber(), let rotation = tokens.nextNumber(),
                      let largeArc = tokens.nextNumber(), let sweep = tokens.nextNumber(),
                      let ex = tokens.nextNumber(), let ey = tokens.nextNumber() else { break }
                var target = CGPoint(x: ex, y: ey)
                if command == "a" { target.x += current.x; target.y += current.y }
                appendArc(to: path, from: current, rx: first, ry: ry,
                          rotationDegrees: rotation, largeArc: largeArc != 0, sweep: sweep > 0, end: target)
                current = target
            case "Z", "z":
                path.closeSubpath()
                current = subpathStart
                pendingMove = true
            default:
                break
            }
        }
        return path
    }

    /// SVG arc endpoint parameterization → center parameterization → cubic segments,
    /// following the W3C SVG implementation notes (F.6).
    private static func appendArc(
        to path: CGMutablePath,
        from start: CGPoint,
        rx: Double, ry: Double,
        rotationDegrees: Double,
        largeArc: Bool, sweep: Bool,
        end: CGPoint
    ) {
        guard rx > 0, ry > 0, start != end else {
            path.addLine(to: end)
            return
        }

        let phi = rotationDegrees * Double.pi / 180
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)
        let halfX = Double(end.x - start.x) / 2
        let halfY = Double(end.y - start.y) / 2
        let x1 = cosPhi * halfX + sinPhi * halfY
        let y1 = -sinPhi * halfX + cosPhi * halfY

        var radiusX = abs(rx)
        var radiusY = abs(ry)
        let lambda = x1 * x1 / (radiusX * radiusX) + y1 * y1 / (radiusY * radiusY)
        if lambda > 1 {
            let scale = lambda.squareRoot()
            radiusX *= scale
            radiusY *= scale
        }

        let sign: Double = largeArc != sweep ? 1 : -1
        let numerator = radiusX * radiusX * radiusY * radiusY
            - radiusX * radiusX * y1 * y1
            - radiusY * radiusY * x1 * x1
        let denominator = radiusX * radiusX * y1 * y1 + radiusY * radiusY * x1 * x1
        let coefficient = sign * (max(0, numerator) / max(denominator, 1e-12)).squareRoot()
        let centerPrimeX = coefficient * radiusX * y1 / radiusY
        let centerPrimeY = -coefficient * radiusY * x1 / radiusX
        let centerX = cosPhi * centerPrimeX - sinPhi * centerPrimeY + Double(start.x + end.x) / 2
        let centerY = sinPhi * centerPrimeX + cosPhi * centerPrimeY + Double(start.y + end.y) / 2

        func vectorAngle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
            let dot = ux * vx + uy * vy
            let length = (ux * ux + uy * uy).squareRoot() * (vx * vx + vy * vy).squareRoot()
            let clamped = min(1.0, max(-1.0, dot / max(length, 1e-12)))
            return uy * vx - ux * vy < 0 ? -acos(clamped) : acos(clamped)
        }

        let theta1 = vectorAngle(1, 0, (x1 - centerPrimeX) / radiusX, (y1 - centerPrimeY) / radiusY)
        var sweepDelta = vectorAngle(
            (x1 - centerPrimeX) / radiusX, (y1 - centerPrimeY) / radiusY,
            (-x1 - centerPrimeX) / radiusX, (-y1 - centerPrimeY) / radiusY
        )
        if !sweep && sweepDelta > 0 { sweepDelta -= 2 * Double.pi }
        if sweep && sweepDelta < 0 { sweepDelta += 2 * Double.pi }

        func pointAt(_ angle: Double) -> CGPoint {
            let x = centerX + radiusX * cos(angle) * cosPhi - radiusY * sin(angle) * sinPhi
            let y = centerY + radiusX * cos(angle) * sinPhi + radiusY * sin(angle) * cosPhi
            return CGPoint(x: x, y: y)
        }
        func derivativeAt(_ angle: Double) -> CGPoint {
            let x = -radiusX * sin(angle) * cosPhi - radiusY * cos(angle) * sinPhi
            let y = -radiusX * sin(angle) * sinPhi + radiusY * cos(angle) * cosPhi
            return CGPoint(x: x, y: y)
        }

        let segments = max(1, Int(ceil(abs(sweepDelta) / (Double.pi / 2))))
        let delta = sweepDelta / Double(segments)
        let k = 4.0 / 3.0 * tan(delta / 4)

        var angle = theta1
        for index in 0..<segments {
            let angleStart = theta1 + delta * Double(index)
            let angleEnd = theta1 + delta * Double(index + 1)
            angle = angleEnd
            let startPoint = pointAt(angleStart)
            let endPoint = pointAt(angleEnd)
            let startDerivative = derivativeAt(angleStart)
            let endDerivative = derivativeAt(angleEnd)
            let control1 = CGPoint(
                x: Double(startPoint.x) + k * Double(startDerivative.x),
                y: Double(startPoint.y) + k * Double(startDerivative.y)
            )
            let control2 = CGPoint(
                x: Double(endPoint.x) - k * Double(endDerivative.x),
                y: Double(endPoint.y) - k * Double(endDerivative.y)
            )
            path.addCurve(to: endPoint, control1: control1, control2: control2)
        }
    }

    private struct Tokenizer {
        private let scalars: [Character]
        private var index = 0

        init(text: String) {
            scalars = Array(text)
        }

        struct Item {
            let command: Character?
            let number: Double?
        }

        mutating func next() -> Item? {
            skipSeparators()
            guard index < scalars.count else { return nil }
            let character = scalars[index]
            if character.isLetter {
                index += 1
                return Item(command: character, number: nil)
            }
            if let value = readNumber() {
                return Item(command: nil, number: value)
            }
            index += 1
            return nil
        }

        mutating func nextNumber() -> Double? {
            next()?.number
        }

        private mutating func skipSeparators() {
            while index < scalars.count {
                let character = scalars[index]
                if character.isWhitespace || character == "," || character == "|" { index += 1 } else { break }
            }
        }

        private mutating func readNumber() -> Double? {
            skipSeparators()
            let start = index
            if index < scalars.count, scalars[index] == "-" || scalars[index] == "+" { index += 1 }
            while index < scalars.count, scalars[index].isNumber { index += 1 }
            if index < scalars.count, scalars[index] == "." {
                index += 1
                while index < scalars.count, scalars[index].isNumber { index += 1 }
            }
            if index < scalars.count, scalars[index] == "e" || scalars[index] == "E" {
                let mark = index
                index += 1
                if index < scalars.count, scalars[index] == "-" || scalars[index] == "+" { index += 1 }
                if index < scalars.count, scalars[index].isNumber {
                    while index < scalars.count, scalars[index].isNumber { index += 1 }
                } else {
                    index = mark
                }
            }
            guard index > start else { return nil }
            return Double(String(scalars[start..<index]))
        }
    }
}
