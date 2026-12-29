import CoreGraphics
import Foundation

// The app's own icons, drawn here and nowhere else. Each is one flat shape, which is then either
// tinted like the text beside it, or carved into the surface it lies on: a hollow in shade, with
// the light catching its lower lip.
//
// Everything is CoreGraphics on a 100 × 100 canvas, y down, so the same file draws the icons in
// the app and the contact sheet in design/icons.

/// Every icon the app shows.
enum Icon: String, CaseIterable {
    // Marks: strokes of a pen.
    case chevronLeft, chevronRight, chevronDown, chevronUpDown
    case xmark, checkmark, plus, minus, ellipsis
    case arrowUpRight, arrowUpLeft
    case restore, undo, redo, swap, shrink, sync, rotateLeft, rotateRight
    case pause, play, forward, toStart
    case circle, checkCircle, checkCircleFill, nosign
    // Objects.
    case trash, pencil, brush, tray, playCircle
    case folder, folderPlus, newSheet, duplicate, photo
    case sparkles, desk, deskSwatches, deskGrain, deskTop, share, gear, warning
    case lock, lockOpen, grid, waterfall, inkDrop
    case cloud, cloudCheck, star, font, film, seal, proBadge
    case snowflake, cloudSnow, sunMin, sunMax, sunHorizon, zoomOut, zoomIn, wind
}

// MARK: - Painter

/// Paints an icon's parts as one flat shape, in black: what it is tinted with or carved into
/// comes after.
struct IconPainter {
    let context: CGContext
    /// Whether what is cut out of the object is cut: without it, the object's whole outline.
    var marks = true

    /// The whole object, as one layer: what is cut out of it cuts nothing behind it.
    func whole(_ content: () -> Void) {
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        content()
        context.endTransparencyLayer()
    }

    /// The object's own stuff.
    func body(_ path: CGPath) { solid(path, 1) }

    /// A part further back: fainter when tinted, shallower when carved.
    func deep(_ path: CGPath) { solid(path, 0.5) }

    /// A mark on the object: left standing, where the rest is cut.
    func mark(_ path: CGPath) {
        if marks { cut(path) }
    }

    private func cut(_ path: CGPath) {
        context.saveGState()
        context.setBlendMode(.destinationOut)
        context.addPath(path)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fillPath()
        context.restoreGState()
    }

    private func solid(_ path: CGPath, _ alpha: CGFloat) {
        // Cut first, so that a part further back does not darken where it lies under another.
        cut(path)
        context.addPath(path)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: alpha))
        context.fillPath()
    }
}

// MARK: - Shapes

private func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

private func unit(_ degrees: CGFloat) -> CGPoint {
    pt(cos(degrees * .pi / 180), sin(degrees * .pi / 180))
}

private func from(_ c: CGPoint, _ r: CGFloat, _ degrees: CGFloat) -> CGPoint {
    let u = unit(degrees)
    return pt(c.x + r * u.x, c.y + r * u.y)
}

/// A path's outline at a pen's width, round at the ends and the corners.
private func stroked(_ path: CGPath, _ width: CGFloat) -> CGPath {
    path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
}

private func line(_ points: [CGPoint], _ width: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.addLines(between: points)
    return stroked(path, width)
}

private func rr(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
    let r = min(r, min(w, h) / 2)
    return CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
}

private func disc(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: cx - r, y: cy - r, width: 2 * r, height: 2 * r), transform: nil)
}

private func ring(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ width: CGFloat) -> CGPath {
    stroked(disc(cx, cy, r), width)
}

/// Part of a circle, from one angle to another in degrees: 0 is to the right, 90 down.
private func arc(_ c: CGPoint, _ r: CGFloat, _ start: CGFloat, _ end: CGFloat) -> CGMutablePath {
    let path = CGMutablePath()
    path.addArc(center: c, radius: r, startAngle: start * .pi / 180, endAngle: end * .pi / 180, clockwise: end < start)
    return path
}

/// A closed shape through `points`, its corners rounded.
private func poly(_ points: [CGPoint], _ r: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let n = points.count
    path.move(to: pt((points[n - 1].x + points[0].x) / 2, (points[n - 1].y + points[0].y) / 2))
    for i in 0..<n {
        path.addArc(tangent1End: points[i], tangent2End: points[(i + 1) % n], radius: r)
    }
    path.closeSubpath()
    return path
}

private func all(_ paths: CGPath...) -> CGPath {
    let path = CGMutablePath()
    for p in paths { path.addPath(p) }
    return path
}

/// `path` turned about a point, clockwise as seen, and moved.
private func turned(_ path: CGPath, _ degrees: CGFloat, about c: CGPoint = pt(50, 50)) -> CGPath {
    var t = CGAffineTransform(translationX: c.x, y: c.y).rotated(by: degrees * .pi / 180)
    return path.copy(using: &t) ?? path
}

private func flipped(_ path: CGPath) -> CGPath {
    var t = CGAffineTransform(translationX: 100, y: 0).scaledBy(x: -1, y: 1)
    return path.copy(using: &t) ?? path
}

/// An arrow's head: two barbs back from `tip`, for an arrow travelling toward `heading` degrees.
private func head(_ tip: CGPoint, _ heading: CGFloat, _ size: CGFloat, _ width: CGFloat) -> CGPath {
    line([from(tip, size, heading + 135), tip, from(tip, size, heading - 135)], width)
}

/// An arrow round part of a circle, its head at the end.
private func arcArrow(_ c: CGPoint, _ r: CGFloat, _ start: CGFloat, _ end: CGFloat, _ width: CGFloat, head size: CGFloat) -> CGPath {
    let heading = end + (end > start ? 90 : -90)
    // The head leans out of the circle, so that its inner barb stands clear of the curve behind it.
    return all(stroked(arc(c, r, start, end), width), head(from(c, r, end), heading + (end > start ? -20 : 20), size, width))
}

private func star(_ c: CGPoint, points: Int, outer: CGFloat, inner: CGFloat, round: CGFloat) -> CGPath {
    var corners: [CGPoint] = []
    for i in 0..<(points * 2) {
        corners.append(from(c, i % 2 == 0 ? outer : inner, CGFloat(i) * 180 / CGFloat(points) - 90))
    }
    return poly(corners, round)
}

/// A four-pointed spark, its sides drawn in.
private func spark(_ c: CGPoint, _ r: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let k = r * 0.16
    path.move(to: pt(c.x, c.y - r))
    path.addQuadCurve(to: pt(c.x + r, c.y), control: pt(c.x + k, c.y - k))
    path.addQuadCurve(to: pt(c.x, c.y + r), control: pt(c.x + k, c.y + k))
    path.addQuadCurve(to: pt(c.x - r, c.y), control: pt(c.x - k, c.y + k))
    path.addQuadCurve(to: pt(c.x, c.y - r), control: pt(c.x - k, c.y - k))
    path.closeSubpath()
    return stroked(path, 3).union(path)
}

private func cloud(dy: CGFloat = 0) -> CGPath {
    all(disc(29, 60 + dy, 19), disc(52, 46 + dy, 24), disc(75, 61 + dy, 17), rr(10, 55 + dy, 82, 24, 12))
}

private func sun(_ c: CGPoint, disc r: CGFloat, rays inner: CGFloat, _ outer: CGFloat, _ width: CGFloat) -> CGPath {
    let path = CGMutablePath()
    path.addPath(disc(c.x, c.y, r))
    for i in 0..<8 {
        let a = CGFloat(i) * 45
        path.addPath(line([from(c, inner, a), from(c, outer, a)], width))
    }
    return path
}

// MARK: - Drawings

enum IconArt {
    /// The thickness of a mark's stroke.
    private static let pen: CGFloat = 8.2

    static func draw(_ icon: Icon, with p: IconPainter) {
        p.whole { paint(icon, p) }
    }

    private static func paint(_ icon: Icon, _ p: IconPainter) {
        let w = pen
        switch icon {
        case .chevronLeft:
            p.body(line([pt(61, 21), pt(36, 50), pt(61, 79)], w))
        case .chevronRight:
            p.body(line([pt(39, 21), pt(64, 50), pt(39, 79)], w))
        case .chevronDown:
            p.body(line([pt(21, 38), pt(50, 63), pt(79, 38)], w))
        case .chevronUpDown:
            p.body(line([pt(31, 40), pt(50, 22), pt(69, 40)], w))
            p.body(line([pt(31, 60), pt(50, 78), pt(69, 60)], w))
        case .xmark:
            p.body(all(line([pt(25, 25), pt(75, 75)], w), line([pt(75, 25), pt(25, 75)], w)))
        case .checkmark:
            p.body(line([pt(19, 54), pt(40, 75), pt(81, 27)], w))
        case .plus:
            p.body(all(line([pt(50, 18), pt(50, 82)], w), line([pt(18, 50), pt(82, 50)], w)))
        case .minus:
            p.body(line([pt(18, 50), pt(82, 50)], w))
        case .ellipsis:
            for x in [21, 50, 79] as [CGFloat] { p.body(disc(x, 50, 8.5)) }
        case .arrowUpRight:
            p.body(all(line([pt(27, 73), pt(73, 27)], w), line([pt(37, 27), pt(73, 27), pt(73, 63)], w)))
        case .arrowUpLeft:
            p.body(flipped(all(line([pt(27, 73), pt(73, 27)], w), line([pt(37, 27), pt(73, 27), pt(73, 63)], w))))
        case .restore:
            p.body(arcArrow(pt(50, 54), 30, -140, -440, w, head: 17))
        case .undo:
            p.body(undoArrow)
        case .redo:
            p.body(flipped(undoArrow))
        case .swap:
            p.body(all(line([pt(18, 35), pt(82, 35)], 9), head(pt(82, 35), 0, 16, 9)))
            p.body(all(line([pt(18, 65), pt(82, 65)], 9), head(pt(18, 65), 180, 16, 9)))
        case .shrink:
            p.body(all(line([pt(16, 16), pt(42, 42)], 9), line([pt(21, 42), pt(42, 42), pt(42, 21)], 9)))
            p.body(all(line([pt(84, 84), pt(58, 58)], 9), line([pt(79, 58), pt(58, 58), pt(58, 79)], 9)))
        case .sync:
            p.body(arcArrow(pt(50, 50), 30, -170, -50, 9, head: 15))
            p.body(arcArrow(pt(50, 50), 30, 10, 130, 9, head: 15))
        case .rotateLeft:
            p.body(arcArrow(pt(50, 54), 30, -140, -440, w, head: 17))
            p.body(disc(50, 54, 7))
        case .rotateRight:
            p.body(flipped(arcArrow(pt(50, 54), 30, -140, -440, w, head: 17)))
            p.body(disc(50, 54, 7))
        case .pause:
            p.body(rr(25, 20, 18, 60, 6))
            p.body(rr(57, 20, 18, 60, 6))
        case .play:
            p.body(poly([pt(28, 15), pt(85, 50), pt(28, 85)], 8))
        case .forward:
            p.body(poly([pt(11, 23), pt(50, 50), pt(11, 77)], 5))
            p.body(poly([pt(50, 23), pt(89, 50), pt(50, 77)], 5))
        case .toStart:
            p.body(rr(16, 20, 12, 60, 5))
            p.body(poly([pt(85, 18), pt(36, 50), pt(85, 82)], 7))
        case .circle:
            p.body(ring(50, 50, 35, 9))
        case .checkCircle:
            p.body(ring(50, 50, 35, 9))
            p.body(line([pt(35, 52), pt(46, 63), pt(66, 39)], 9))
        case .checkCircleFill:
            p.body(disc(50, 50, 42))
            p.mark(line([pt(31, 52), pt(45, 66), pt(70, 36)], w))
        case .nosign:
            p.body(all(ring(50, 50, 35, 9), line([pt(26, 26), pt(74, 74)], 9)))

        case .trash:
            p.body(all(rr(36, 8, 28, 16, 6), rr(10, 17, 80, 14, 7)))
            p.body(poly([pt(19, 38), pt(81, 38), pt(75, 94), pt(25, 94)], 10))
            for x in [39, 61] as [CGFloat] { p.mark(rr(x - 3.5, 50, 7, 32, 3.5)) }
        case .pencil:
            // A writing brush, tip down to the left: a bamboo handle with a joint in it, a
            // ferrule set off from it by a cut, and a full tuft drawn to a point.
            let about = pt(52, 48)
            let tuft = CGMutablePath()
            tuft.move(to: pt(-10, 20))
            tuft.addCurve(to: pt(0, 64), control1: pt(-17, 38), control2: pt(-5, 52))
            tuft.addCurve(to: pt(10, 20), control1: pt(5, 52), control2: pt(17, 38))
            tuft.closeSubpath()
            p.body(turned(all(rr(-7.5, -60, 15, 70, 7.5), rr(-10.5, 2, 21, 20, 4), tuft), 45, about: about))
            p.mark(turned(rr(-12, -2.5, 24, 4.5, 0), 45, about: about))
            p.mark(turned(rr(-12, 19, 24, 4.5, 0), 45, about: about))
            p.mark(turned(rr(-9, -34, 18, 3.5, 0), 45, about: about))
        case .brush:
            let about = pt(51, 49)
            p.body(turned(rr(-6.5, -57, 13, 60, 6.5), 45, about: about))
            p.deep(turned(rr(-10, 6, 20, 14, 4), 45, about: about))
            let hair = CGMutablePath()
            hair.move(to: pt(-10, 24))
            hair.addCurve(to: pt(0, 60), control1: pt(-13, 40), control2: pt(-3, 49))
            hair.addCurve(to: pt(10, 24), control1: pt(3, 49), control2: pt(13, 40))
            hair.closeSubpath()
            p.body(turned(hair, 45, about: about))
        case .tray:
            p.body(poly([pt(25, 20), pt(75, 20), pt(92, 54), pt(92, 80), pt(8, 80), pt(8, 54)], 10))
            let slot = CGMutablePath()
            slot.move(to: pt(31, 31))
            slot.addLine(to: pt(69, 31))
            slot.addLine(to: pt(80, 53))
            slot.addLine(to: pt(64, 53))
            slot.addQuadCurve(to: pt(36, 53), control: pt(50, 69))
            slot.addLine(to: pt(20, 53))
            slot.closeSubpath()
            p.mark(stroked(slot, 3).union(slot))
        case .playCircle:
            p.body(disc(50, 50, 42))
            p.mark(poly([pt(40, 30), pt(72, 50), pt(40, 70)], 5))
        case .folder:
            p.deep(rr(8, 15, 46, 30, 9))
            p.body(rr(8, 28, 84, 58, 13))
        case .folderPlus:
            p.deep(rr(8, 15, 46, 30, 9))
            p.body(rr(8, 28, 84, 58, 13))
            p.mark(all(line([pt(50, 43), pt(50, 71)], 8), line([pt(36, 57), pt(64, 57)], 8)))
        case .newSheet:
            p.body(poly([pt(18, 6), pt(59, 6), pt(82, 29), pt(82, 94), pt(18, 94)], 10))
            p.deep(poly([pt(59, 6), pt(82, 29), pt(59, 29)], 3))
            p.mark(all(line([pt(50, 37), pt(50, 67)], 10), line([pt(35, 52), pt(65, 52)], 10)))
        case .duplicate:
            p.deep(rr(30, 6, 64, 64, 15))
            p.body(rr(6, 30, 64, 64, 15))
            p.mark(all(line([pt(38, 47), pt(38, 77)], 8), line([pt(23, 62), pt(53, 62)], 8)))
        case .photo:
            p.body(rr(6, 14, 88, 72, 16))
            p.mark(disc(32, 37, 9))
            p.mark(poly([pt(16, 76), pt(42, 45), pt(57, 62), pt(67, 52), pt(84, 76)], 4))
        case .sparkles:
            p.body(spark(pt(41, 57), 34))
            p.body(spark(pt(76, 24), 17))
        case .desk:
            // A table from the side: its top, and a leg under each end.
            p.body(rr(5, 30, 90, 16, 7))
            p.body(rr(15, 44, 12, 38, 5))
            p.body(rr(73, 44, 12, 38, 5))
        case .deskSwatches:
            // Two samples of what a desk can be made of, one lying on the other.
            p.deep(rr(8, 8, 58, 58, 14))
            p.body(rr(34, 34, 58, 58, 14))
        case .deskGrain:
            // A board, and the grain running along it.
            p.body(rr(6, 16, 88, 68, 15))
            for (y, bend) in [(34, -5), (50, 5), (66, -4)] as [(CGFloat, CGFloat)] {
                let grain = CGMutablePath()
                grain.move(to: pt(20, y))
                grain.addCurve(to: pt(80, y), control1: pt(40, y + bend * 2), control2: pt(60, y - bend * 2))
                p.mark(stroked(grain, 6))
            }
        case .deskTop:
            // A desk from above: the sheet lying on it, and a brush beside the sheet.
            p.body(rr(6, 12, 88, 76, 16))
            p.mark(rr(18, 24, 40, 52, 4))
            p.mark(rr(68, 24, 9, 52, 4.5))
        case .share:
            let box = CGMutablePath()
            box.move(to: pt(35, 42))
            box.addLine(to: pt(28, 42))
            box.addArc(tangent1End: pt(20, 42), tangent2End: pt(20, 50), radius: 8)
            box.addArc(tangent1End: pt(20, 86), tangent2End: pt(30, 86), radius: 10)
            box.addArc(tangent1End: pt(80, 86), tangent2End: pt(80, 76), radius: 10)
            box.addArc(tangent1End: pt(80, 42), tangent2End: pt(72, 42), radius: 8)
            box.addLine(to: pt(65, 42))
            p.body(stroked(box, w))
            p.body(all(line([pt(50, 12), pt(50, 60)], w), line([pt(35, 27), pt(50, 12), pt(65, 27)], w)))
        case .gear:
            // A gear of eight teeth, in the proportions of AirBuild's.
            let c = pt(50, 50), side: CGFloat = 88
            var corners: [CGPoint] = []
            for i in 0..<8 {
                let a = CGFloat(i) * 45 - 90, u = unit(a), v = unit(a + 90)
                let tip = pt(c.x + u.x * side * 0.5, c.y + u.y * side * 0.5), half = side * 0.0732
                corners += [from(c, side * 0.3729, a - 18.5), pt(tip.x - v.x * half, tip.y - v.y * half),
                            pt(tip.x + v.x * half, tip.y + v.y * half), from(c, side * 0.3729, a + 18.5)]
            }
            p.body(poly(corners, 2.6).subtracting(disc(50, 50, side * 0.169)))
            p.deep(disc(50, 50, 9.5))
        case .warning:
            p.body(poly([pt(50, 7), pt(95, 88), pt(5, 88)], 12))
            p.mark(rr(45.5, 34, 9, 28, 4.5))
            p.mark(disc(50, 73, 5.5))
        case .lock:
            let shackle = CGMutablePath()
            shackle.move(to: pt(32, 50))
            shackle.addLine(to: pt(32, 31))
            shackle.addArc(center: pt(50, 31), radius: 18, startAngle: .pi, endAngle: 0, clockwise: false)
            shackle.addLine(to: pt(68, 50))
            p.deep(stroked(shackle, 11))
            p.body(rr(15, 43, 70, 50, 14))
            p.mark(all(disc(50, 63, 7), rr(46.5, 63, 7, 16, 3.5)))
        case .lockOpen:
            let shackle = CGMutablePath()
            shackle.move(to: pt(32, 50))
            shackle.addLine(to: pt(32, 25))
            shackle.addArc(center: pt(50, 25), radius: 18, startAngle: .pi, endAngle: 0, clockwise: false)
            shackle.addLine(to: pt(68, 31))
            p.deep(stroked(shackle, 11))
            p.body(rr(15, 43, 70, 50, 14))
            p.mark(all(disc(50, 63, 7), rr(46.5, 63, 7, 16, 3.5)))
        case .grid:
            for (x, y) in [(10, 10), (54, 10), (10, 54), (54, 54)] as [(CGFloat, CGFloat)] { p.body(rr(x, y, 36, 36, 10)) }
        case .waterfall:
            p.body(rr(10, 10, 36, 80, 10))
            p.body(rr(54, 10, 36, 33, 10))
            p.body(rr(54, 51, 36, 39, 10))
        case .inkDrop:
            let drop = CGMutablePath()
            drop.move(to: pt(50, 6))
            drop.addCurve(to: pt(20, 62), control1: pt(42, 23), control2: pt(20, 42))
            drop.addArc(center: pt(50, 62), radius: 30, startAngle: .pi, endAngle: 0, clockwise: true)
            drop.addCurve(to: pt(50, 6), control1: pt(80, 42), control2: pt(58, 23))
            drop.closeSubpath()
            p.body(drop)
            p.mark(stroked(arc(pt(50, 62), 18, 115, 165), 6))
        case .cloud:
            p.body(cloud())
        case .cloudCheck:
            p.body(cloud())
            p.mark(line([pt(40, 59), pt(50, 69), pt(66, 49)], 8))
        case .star:
            p.body(star(pt(50, 54), points: 5, outer: 47, inner: 21, round: 5))
        case .font:
            p.body(rr(6, 6, 88, 88, 22))
            p.mark(all(line([pt(30, 74), pt(50, 26), pt(70, 74)], 9), line([pt(37, 59), pt(63, 59)], 9)))
        case .film:
            p.body(rr(6, 16, 88, 68, 13))
            for x in [15, 35.3, 55.6, 76] as [CGFloat] {
                p.mark(rr(x, 24, 9, 9, 3))
                p.mark(rr(x, 67, 9, 9, 3))
            }
            p.mark(poly([pt(41, 39), pt(62, 50), pt(41, 61)], 3))
        case .seal:
            p.body(rr(31, 6, 38, 52, 14))
            p.deep(rr(38, 50, 24, 12, 2))
            p.body(rr(15, 58, 70, 25, 9))
            p.body(rr(19, 86, 62, 8, 4))
        case .proBadge:
            let path = CGMutablePath()
            path.addPath(disc(50, 50, 35))
            for i in 0..<12 { let c = from(pt(50, 50), 34, CGFloat(i) * 30); path.addPath(disc(c.x, c.y, 10.5)) }
            p.body(path)
            p.mark(line([pt(32, 52), pt(45, 65), pt(69, 36)], w))
        case .snowflake:
            let c = pt(50, 50)
            let path = CGMutablePath()
            for i in 0..<6 {
                let a = CGFloat(i) * 60 - 90
                path.addPath(line([c, from(c, 40, a)], 7.5))
                let fork = from(c, 24, a)
                path.addPath(line([from(fork, 13, a - 52), fork, from(fork, 13, a + 52)], 6.5))
            }
            p.body(path)
        case .cloudSnow:
            p.body(cloud(dy: -16))
            for x in [30, 50, 70] as [CGFloat] { p.body(disc(x, 80, 6.5)) }
        case .sunMin:
            p.body(sun(pt(50, 50), disc: 15, rays: 31, 32, 9))
        case .sunMax:
            p.body(sun(pt(50, 50), disc: 19, rays: 32, 41, 8.5))
        case .sunHorizon:
            let c = pt(50, 62)
            let half = arc(c, 21, 180, 360)
            half.closeSubpath()
            p.body(stroked(half, 3).union(half))
            for a in [-150, -120, -90, -60, -30] as [CGFloat] { p.body(line([from(c, 34, a), from(c, 42, a)], 8)) }
            p.body(line([pt(11, 79), pt(89, 79)], 9))
        case .zoomOut:
            p.body(all(ring(42, 42, 27, 9), line([pt(64, 64), pt(84, 84)], 11)))
            p.body(line([pt(31, 42), pt(53, 42)], 8))
        case .zoomIn:
            p.body(all(ring(42, 42, 27, 9), line([pt(64, 64), pt(84, 84)], 11)))
            p.body(all(line([pt(31, 42), pt(53, 42)], 8), line([pt(42, 31), pt(42, 53)], 8)))
        case .wind:
            let a = CGMutablePath()
            a.move(to: pt(12, 37))
            a.addLine(to: pt(56, 37))
            a.addArc(center: pt(56, 26), radius: 11, startAngle: .pi / 2, endAngle: -.pi * 0.85, clockwise: true)
            let b = CGMutablePath()
            b.move(to: pt(12, 56))
            b.addLine(to: pt(74, 56))
            b.addArc(center: pt(74, 44), radius: 12, startAngle: .pi / 2, endAngle: -.pi * 0.85, clockwise: true)
            let c = CGMutablePath()
            c.move(to: pt(12, 75))
            c.addLine(to: pt(46, 75))
            c.addArc(center: pt(46, 83), radius: 8, startAngle: -.pi / 2, endAngle: .pi * 0.75, clockwise: false)
            p.body(stroked(a, 9))
            p.body(stroked(b, 9))
            p.body(stroked(c, 9))
        }
    }

    private static var undoArrow: CGPath {
        let path = CGMutablePath()
        path.move(to: pt(35, 79))
        path.addLine(to: pt(60, 79))
        path.addArc(center: pt(60, 60), radius: 19, startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: true)
        path.addLine(to: pt(21, 41))
        return all(stroked(path, pen), head(pt(19, 41), 180, 17, pen))
    }

    private static func bitmap(_ pixels: Int) -> CGContext? {
        guard pixels > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// The icon's shape alone, `pixels` on a side, black where it is: to be tinted, or carved.
    static func mask(_ icon: Icon, pixels: Int, marks: Bool = true) -> CGImage? {
        guard let context = bitmap(pixels) else { return nil }
        let px = CGFloat(pixels) / 100
        context.translateBy(x: 0, y: CGFloat(pixels))
        context.scaleBy(x: px, y: -px)
        draw(icon, with: IconPainter(context: context, marks: marks))
        return context.makeImage()
    }

    /// The icon carved into what it lies on: a hollow in shade, darkest under its upper edge where
    /// the light from above does not reach, with the light catching the lip below it. The hollow
    /// is a shade and not a colour, so that the surface shows through it: wood stays wood.
    static func engraved(_ icon: Icon, pixels: Int, on ground: IconGround) -> CGImage? {
        // The lit lip is the outline's alone: what is cut out of the icon is left open, the
        // surface showing through it, and not filled with light.
        guard let cut = mask(icon, pixels: pixels), let outline = mask(icon, pixels: pixels, marks: false) else { return nil }
        return carve(cut, outline: outline, pixels: pixels, on: ground)
    }

    /// A round well cut into the surface, `pixels` across with room for its lip: the seat of a
    /// button, shallower than what is carved in it.
    static func well(pixels: Int, on ground: IconGround, corner: CGFloat = 0.5) -> CGImage? {
        guard let context = bitmap(pixels) else { return nil }
        let inset = CGFloat(pixels) * 0.04
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        let seat = CGRect(x: 0, y: 0, width: pixels, height: pixels).insetBy(dx: inset, dy: inset)
        // Round, or a tile with its corners rounded by `corner` of its side.
        let outline = CGPath(roundedRect: seat, cornerWidth: seat.width * min(0.5, corner), cornerHeight: seat.width * min(0.5, corner), transform: nil)
        context.addPath(outline)
        context.fillPath()
        var shallow = ground
        shallow.hollow *= 0.5
        // A well is a hollow on any ground: only what is cut in its floor is the pale one.
        shallow.pale = 0
        // The far wall of a well is what says it is one: it catches the light on any ground.
        shallow.lip = max(shallow.lip, 0.6)
        shallow.lipDepth = 2
        // In a dark ground a well is a shallow one: little darker than what it is cut in, with a
        // quiet lip, or it is a black hole with a white rim.
        if ground.pale > 0 {
            shallow.hollow = 0.1
            shallow.shade = 0.4
            shallow.lip = 0.26
            shallow.lipDepth = 1.2
        }
        guard let round = context.makeImage(), let cut = carve(round, outline: round, pixels: pixels, on: shallow),
              let lit = bitmap(pixels) else { return nil }
        // The floor of the well is dished, and its lower half faces the light: on a dark ground,
        // where a hollow cannot be darker than what it is cut in, this is what shows it.
        let whole = CGRect(x: 0, y: 0, width: pixels, height: pixels)
        let glow = ground.floor
        if glow > 0, let ramp = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: glow), CGColor(srgbRed: 1, green: 1, blue: 1, alpha: glow * 0.25),
        ] as CFArray, locations: [0, 1]) {
            lit.saveGState()
            lit.addPath(outline)
            lit.clip()
            lit.drawLinearGradient(ramp, start: .zero, end: CGPoint(x: 0, y: CGFloat(pixels)), options: [])
            lit.restoreGState()
        }
        lit.draw(cut, in: whole)
        return lit.makeImage()
    }

    /// `mask`, black where something is, cut into a surface.
    private static func carve(_ mask: CGImage, outline: CGImage, pixels: Int, on ground: IconGround) -> CGImage? {
        guard let context = bitmap(pixels), let outside = bitmap(pixels) else { return nil }
        // The light and shade are sized with the drawing, but never smaller than can be seen:
        // on a small icon they take a larger share of it.
        let px = max(CGFloat(pixels) / 100, 1.3)
        let whole = CGRect(x: 0, y: 0, width: pixels, height: pixels)
        let black = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)

        // Everything but the icon: what throws the shade into the hollow.
        outside.setFillColor(black)
        outside.fill(whole)
        outside.setBlendMode(.destinationOut)
        outside.draw(mask, in: whole)
        guard let around = outside.makeImage() else { return nil }

        // The light comes from the upper left. The lip below and to the right, lit: the icon a
        // little lower and further right, less the icon itself.
        let lean: CGFloat = 0.75
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.draw(outline, in: whole.offsetBy(dx: lean * ground.lipDepth * px, dy: -ground.lipDepth * px))
        context.setBlendMode(.sourceIn)
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: ground.lip))
        context.fill(whole)
        context.setBlendMode(.destinationOut)
        context.draw(outline, in: whole)
        context.endTransparencyLayer()
        context.setBlendMode(.normal)

        // The hollow, and the shade its upper wall throws into it. What throws the shade is drawn
        // far to the side, and only the shade lands here.
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        // In a dark ground the floor of the cut is the pale one, and the shade falls on it.
        context.setFillColor(ground.pale > 0 ? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: ground.pale)
                                             : CGColor(srgbRed: 0, green: 0, blue: 0, alpha: ground.hollow))
        context.fill(whole)
        let far = CGFloat(pixels) * 3
        for (blur, depth, strength) in [(2.6, 2.0, ground.shade), (0.7, 0.7, ground.shade * 0.7)] as [(CGFloat, CGFloat, CGFloat)] {
            context.saveGState()
            context.setShadow(offset: CGSize(width: -far + lean * depth * ground.depth * px, height: -depth * ground.depth * px), blur: blur * ground.depth * px,
                              color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: strength))
            context.draw(around, in: whole.offsetBy(dx: far, dy: 0))
            context.restoreGState()
        }
        // The lower wall of the cut faces the light: a pale band along the inside of its lower
        // edges. It is this that shows a cut for one where the hollow is near black, and its
        // shade cannot be seen in it.
        if ground.bevel > 0 {
            context.saveGState()
            context.setShadow(offset: CGSize(width: -far, height: 2 * ground.depth * px), blur: 0.8 * px,
                              color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: ground.bevel))
            context.draw(around, in: whole.offsetBy(dx: far, dy: 0))
            context.restoreGState()
        }
        context.setBlendMode(.destinationIn)
        context.draw(mask, in: whole)
        context.endTransparencyLayer()
        return context.makeImage()
    }
}

/// What an icon is carved into, as far as the carving needs to know.
struct IconGround: Equatable {
    /// How dark the hollow is, the shade under its upper edge, and how bright the lip below.
    var hollow: CGFloat
    var shade: CGFloat
    var lip: CGFloat
    /// How far below the hollow the lit lip shows, in the canvas's units.
    var lipDepth: CGFloat = 1.5
    /// How deep the cut is: how far down its upper wall's shade reaches, 1 being a shallow one.
    var depth: CGFloat = 1
    /// How much light the floor of a well cut in it gives back.
    var floor: CGFloat = 0
    /// How pale the cut itself shows. In a dark ground a hollow cannot be darker than what it is
    /// cut in, and is lost: there the cut is the pale one, as raw wood or bare metal under a
    /// dark finish is, and keeps only the shade under its upper edge.
    var pale: CGFloat = 0
    /// How bright the lower wall of the cut is, seen along the inside of its lower edges.
    var bevel: CGFloat = 0

    /// Something light: felt, silver, pale wood.
    static let light = IconGround(hollow: 0.34, shade: 0.5, lip: 0.85)
    /// Light glass or a menu, where the icon is read beside black text: cut deeper, so darker.
    static let glass = IconGround(hollow: 0.56, shade: 1, lip: 0.7, lipDepth: 0.9, depth: 1.15)
    /// A menu's row, beside black text on a ground all but white: cut deeper still, near black.
    static let menu = IconGround(hollow: 0.6, shade: 1, lip: 0.7, lipDepth: 0.9, depth: 1.15)
    /// Something dark: graphite, rosewood, ebony.
    static let dark = IconGround(hollow: 0.6, shade: 0.68, lip: 0.62, lipDepth: 1.1, depth: 1, floor: 0.2, pale: 0.5)
}
