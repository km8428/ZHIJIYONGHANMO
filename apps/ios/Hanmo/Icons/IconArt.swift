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
    /// Slow and fast, at the two ends of a speed.
    case tortoise, hare
    case circle, checkCircleFill, nosign
    // Objects.
    case trash, pencil, brush, tray, playCircle
    case folder, folderPlus, newSheet, duplicate, photo
    case sparkles, desk, deskSwatches, deskGrain, deskTop, share, gear, warning
    case lock, lockOpen, grid, waterfall, inkDrop
    // The home's tabs: in outline at rest, solid for the one shown.
    case tabHome, tabHomeFill, tabFlow, tabFlowFill, tabDesk, tabDeskFill, tabGear, tabGearFill
    case cloud, cloudCheck, star, font, film, seal, noMark, proBadge
    /// The app's theme: as the system's, and dark; the sun is the light one.
    case halfDisc, moon
    case mail
    /// An offer code, as the ticket it stands for.
    case ticket
    case snowflake, cloudSnow, sprout, sproutLush, sunMin, sunMax, sunHorizon, zoomOut, zoomIn, wind
    // The two ends of a slider: thin ink and thick, a fine line and a broad one, a touch that
    // needs weight and one that answers to anything, a hand that shakes and one held steady.
    case dropOutline, dotSmall, dotLarge, touchFirm, touchLight, lineShaky, lineSteady
    /// A line whose ink gives out.
    case lineFading
    // What a shared picture may have in it: the guide lines of a character's cell, the paper, and
    // the felt under it.
    case guideCell, paper, felt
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
            // Solid, as the other objects in a menu are: the arrow turning back is cut in a disc.
            p.body(disc(50, 50, 42))
            p.mark(arcArrow(pt(50, 52), 19, -140, -440, 7.5, head: 11))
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
            // Solid, as the other objects in a menu are: the arrow turning back is cut in a disc.
            p.body(disc(50, 50, 42))
            p.mark(arcArrow(pt(50, 52), 19, -140, -440, 7.5, head: 11))
            p.body(disc(50, 54, 7))
        case .rotateRight:
            p.body(flipped(arcArrow(pt(50, 54), 30, -140, -440, w, head: 17)))
            p.body(disc(50, 54, 7))
        case .pause:
            p.body(rr(25, 20, 18, 60, 6))
            p.body(rr(57, 20, 18, 60, 6))
        case .tortoise:
            p.body(outline(tortoiseOutline))
        case .hare:
            p.body(outline(hareOutline))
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
        case .checkCircleFill:
            p.body(disc(50, 50, 42))
            p.mark(line([pt(31, 52), pt(45, 66), pt(70, 36)], w))
        case .nosign:
            p.body(all(ring(50, 50, 35, 9), line([pt(26, 26), pt(74, 74)], 9)))

        case .trash:
            // A thin lid with a loop to lift it by, and a pail that narrows to a rounded foot.
            p.body(stroked(arc(pt(50, 22), 11, 180, 360), 7.5).union(rr(14, 20, 72, 11.5, 5.75)))
            p.body(poly([pt(20, 36.5), pt(80, 36.5), pt(75, 94), pt(25, 94)], 13))
            p.mark(line([pt(35.5, 50), pt(37.2, 79)], 5.5))
            p.mark(line([pt(50, 50), pt(50, 79)], 5.5))
            p.mark(line([pt(64.5, 50), pt(62.8, 79)], 5.5))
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
        case .mail:
            p.body(rr(6, 17, 88, 66, 15))
            p.mark(line([pt(23, 36), pt(50, 57), pt(77, 36)], w))
        case .ticket:
            p.body(rr(6, 19, 88, 62, 13))
            // Notched at both ends, and perforated where the stub tears off.
            p.mark(disc(6, 50, 11))
            p.mark(disc(94, 50, 11))
            for y in [34, 50, 66] as [CGFloat] { p.mark(disc(64, y, 4.5)) }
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
        case .tabHome, .tabHomeFill, .tabFlow, .tabFlowFill:
            // The works as they are laid out, a grid or a waterfall: the same sheets as the
            // layout's own icon, in outline or solid.
            let sheets: [CGRect] = icon == .tabHome || icon == .tabHomeFill
                ? [(10, 10), (54, 10), (10, 54), (54, 54)].map { CGRect(x: $0.0, y: $0.1, width: 36, height: 36) }
                : [CGRect(x: 10, y: 10, width: 36, height: 80), CGRect(x: 54, y: 10, width: 36, height: 33),
                   CGRect(x: 54, y: 51, width: 36, height: 39)]
            let solid = icon == .tabHomeFill || icon == .tabFlowFill
            for r in sheets {
                let inner = r.insetBy(dx: 3.5, dy: 3.5)
                p.body(solid ? rr(r.minX, r.minY, r.width, r.height, 10)
                             : stroked(rr(inner.minX, inner.minY, inner.width, inner.height, 6.5), 7))
            }
        case .desk, .tabDesk, .tabDeskFill:
            // A table seen from a little above: its top a slab running away from us, a leg
            // splayed under each end, and the rail between them.
            if icon == .tabDesk {
                p.body(stroked(poly([pt(24, 19.5), pt(76, 19.5), pt(86, 43.5), pt(14, 43.5)], 4), 7))
            } else {
                p.body(poly([pt(21, 16), pt(79, 16), pt(92, 47), pt(8, 47)], 7))
            }
            p.body(line([pt(24, 48), pt(19, 85)], 8))
            p.body(line([pt(76, 48), pt(81, 85)], 8))
            p.body(line([pt(23, 63), pt(77, 63)], 7))
        case .tabGear, .tabGearFill:
            // The gear of eight teeth, drawn with a pen or cut from the solid.
            let c = pt(50, 50), fill = icon == .tabGearFill, side: CGFloat = fill ? 90 : 83
            var corners: [CGPoint] = []
            for i in 0..<8 {
                let a = CGFloat(i) * 45 - 90, u = unit(a), v = unit(a + 90)
                let tip = pt(c.x + u.x * side * 0.5, c.y + u.y * side * 0.5), half = side * 0.085
                corners += [from(c, side * 0.38, a - 19), pt(tip.x - v.x * half, tip.y - v.y * half),
                            pt(tip.x + v.x * half, tip.y + v.y * half), from(c, side * 0.38, a + 19)]
            }
            if fill {
                p.body(poly(corners, 3).subtracting(disc(50, 50, 15)))
            } else {
                p.body(stroked(poly(corners, 3), 7))
                p.body(ring(50, 50, 13, 7))
            }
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
        case .dropOutline:
            let drop = CGMutablePath()
            drop.move(to: pt(50, 11))
            drop.addCurve(to: pt(24, 62), control1: pt(43, 26), control2: pt(24, 44))
            drop.addArc(center: pt(50, 62), radius: 26, startAngle: .pi, endAngle: 0, clockwise: true)
            drop.addCurve(to: pt(50, 11), control1: pt(76, 44), control2: pt(57, 26))
            drop.closeSubpath()
            p.body(stroked(drop, 9))
        case .dotSmall:
            p.body(disc(50, 50, 13))
        case .dotLarge:
            p.body(disc(50, 50, 36))
        case .touchFirm:
            // A weight coming down on the sheet.
            p.body(line([pt(50, 10), pt(50, 62)], 11))
            p.body(line([pt(28, 42), pt(50, 64), pt(72, 42)], 11))
            p.body(line([pt(16, 86), pt(84, 86)], 11))
        case .touchLight:
            // The lightest touch, and what spreads from it.
            p.body(disc(50, 50, 11))
            p.body(ring(50, 50, 26, 7))
            p.body(stroked(arc(pt(50, 50), 41, -55, 55), 7))
            p.body(stroked(arc(pt(50, 50), 41, 125, 235), 7))
        case .lineShaky:
            p.body(line([pt(8, 60), pt(22, 34), pt(36, 62), pt(50, 36), pt(64, 64), pt(78, 38), pt(92, 58)], 9))
        case .guideCell:
            p.body(stroked(rr(11, 11, 78, 78, 9), 8))
            p.body(all(line([pt(50, 15), pt(50, 85)], 5), line([pt(15, 50), pt(85, 50)], 5)))
            for (a, b) in [(pt(24, 24), pt(39, 39)), (pt(61, 61), pt(76, 76)), (pt(76, 24), pt(61, 39)), (pt(39, 61), pt(24, 76))] {
                p.body(line([a, b], 5))
            }
        case .paper:
            p.body(poly([pt(18, 6), pt(59, 6), pt(82, 29), pt(82, 94), pt(18, 94)], 10))
            p.deep(poly([pt(59, 6), pt(82, 29), pt(59, 29)], 3))
        case .felt:
            // A mat, with the loose fibres it is made of.
            p.body(rr(7, 15, 86, 70, 15))
            for (x, y, a) in [(27, 34, 25), (50, 31, -40), (73, 37, 60), (36, 52, -65), (61, 53, 15), (26, 68, -20), (49, 70, 50), (74, 67, -35)] as [(CGFloat, CGFloat, CGFloat)] {
                let dx = 7 * cos(a * .pi / 180), dy = 7 * sin(a * .pi / 180)
                p.mark(line([pt(x - dx, y - dy), pt(x + dx, y + dy)], 4.5))
            }
        case .lineFading:
            p.body(line([pt(12, 50), pt(38, 50)], 20))
            p.body(disc(65, 50, 8.5))
            p.body(disc(88, 50, 6))
        case .lineSteady:
            let l = CGMutablePath()
            l.move(to: pt(8, 62))
            l.addCurve(to: pt(92, 38), control1: pt(36, 62), control2: pt(64, 38))
            p.body(stroked(l, 10))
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
        case .noMark:
            // The water of a watermark, struck through.
            let drop = CGMutablePath()
            drop.move(to: pt(50, 10))
            drop.addCurve(to: pt(79, 61), control1: pt(57, 24), control2: pt(79, 42))
            drop.addArc(center: pt(50, 61), radius: 29, startAngle: 0, endAngle: .pi, clockwise: false)
            drop.addCurve(to: pt(50, 10), control1: pt(21, 42), control2: pt(43, 24))
            drop.closeSubpath()
            let strike = [pt(14, 20), pt(86, 92)]
            p.body(drop.union(stroked(drop, 6)).subtracting(line(strike, 20)).union(line(strike, 8.5)))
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
        case .sprout, .sproutLush:
            // A seedling of two leaves, and one with a pair more.
            func leaf(_ x: CGFloat, _ y: CGFloat, _ long: CGFloat, _ side: CGFloat) -> CGPath {
                let path = CGMutablePath(), tip = pt(x + side * long, y - long * 0.62)
                path.move(to: pt(x, y))
                path.addQuadCurve(to: tip, control: pt(x + side * long * 0.12, y - long * 0.78))
                path.addQuadCurve(to: pt(x, y), control: pt(x + side * long * 0.94, y + long * 0.16))
                path.closeSubpath()
                return path
            }
            let lush = icon == .sproutLush, path = CGMutablePath()
            path.addPath(line([pt(50, 86), pt(50, lush ? 34 : 52)], 7.5))
            path.addPath(leaf(50, lush ? 76 : 62, lush ? 36 : 32, -1))
            path.addPath(leaf(50, lush ? 76 : 62, lush ? 36 : 32, 1))
            if lush {
                path.addPath(leaf(50, 46, 32, -1))
                path.addPath(leaf(50, 46, 32, 1))
            }
            p.body(path)
        case .sunMin:
            p.body(sun(pt(50, 50), disc: 15, rays: 31, 32, 9))
        case .sunMax:
            p.body(sun(pt(50, 50), disc: 19, rays: 32, 41, 8.5))
        case .halfDisc:
            p.body(ring(50, 50, 35, 9))
            let half = arc(pt(50, 50), 35, -90, 90)
            half.closeSubpath()
            p.body(half)
        case .moon:
            // Two circles, one bitten out of the other, its horns rounded.
            let whole = disc(47, 53, 35), bite = disc(66, 35, 29)
            let moon = whole.subtracting(bite)
            p.body(stroked(moon, 5).union(moon))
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

    /// Outlines carved the same way, in the middle of a square `pixels` across. `outlines` are in
    /// a measure of their own, y growing downwards; `box` is what of it the square takes in.
    static func engraved(_ outlines: [CGPath], box: CGRect, pixels: Int, on ground: IconGround) -> CGImage? {
        guard let context = bitmap(pixels) else { return nil }
        let k = CGFloat(pixels) / max(box.width, box.height)
        context.translateBy(x: CGFloat(pixels) / 2, y: CGFloat(pixels) / 2)
        context.scaleBy(x: k, y: -k)
        context.translateBy(x: -box.midX, y: -box.midY)
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        for path in outlines {
            context.addPath(path)
            context.fillPath()
        }
        guard let cut = context.makeImage() else { return nil }
        return carve(cut, outline: cut, pixels: pixels, on: ground)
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
    /// 翰墨 pressed into the home's felt. The wool is rough, and swallows a shallow cut: it is
    /// deeper than an icon's in something light, or in something dark.
    static let feltLight = IconGround(hollow: 0.5, shade: 0.6, lip: 0.65, lipDepth: 0.9, depth: 0.9)
    static let feltDark = IconGround(hollow: 0.6, shade: 0.78, lip: 0.32, lipDepth: 0.8, depth: 0.9, pale: 0.4)
    /// A switch that is on, all but black: the cut is paler than in other dark things, to be told
    /// at a glance, yet leaves its lit lip the brightest. Its shade is short, or it blurs the edge.
    static let ink = IconGround(hollow: 0.6, shade: 0.7, lip: 0.95, lipDepth: 1, depth: 0.8, pale: 0.66)
}

/// A shape from its outlines, each a ring of x, y pairs rounded off from one to the next. A
/// ring that runs the other way round is a hole.
private func outline(_ rings: [[CGFloat]]) -> CGPath {
    let path = CGMutablePath()
    for ring in rings {
        let n = ring.count / 2
        func at(_ i: Int) -> CGPoint { pt(ring[2 * (i % n)], ring[2 * (i % n) + 1]) }
        func mid(_ i: Int) -> CGPoint { pt((at(i).x + at(i + 1).x) / 2, (at(i).y + at(i + 1).y) / 2) }
        path.move(to: mid(0))
        for i in 1...n { path.addQuadCurve(to: mid(i), control: at(i)) }
        path.closeSubpath()
    }
    return path
}

// The tortoise and the hare, from the side and facing right, as the system's own symbols have them.
private let tortoiseOutline: [[CGFloat]] = [
    [10.9, 50.3, 10.6, 50.9, 10.1, 51.3, 10.1, 51.5, 5.7, 55.8, 5.7, 56.1, 5.3, 56.5, 5.0, 57.3, 5.1, 58.9, 5.9, 59.8, 7.0, 60.3, 8.2, 60.6, 15.8, 60.7, 20.0, 61.8, 23.1, 58.5, 23.1, 58.2, 24.7, 56.1, 25.4, 54.6, 26.8, 51.7, 27.8, 48.6, 28.0, 46.7, 27.0, 46.2, 26.6, 46.2, 26.0, 45.8, 25.6, 45.8, 24.0, 45.0, 23.9, 44.7, 23.1, 44.5, 22.3, 43.8, 21.8, 43.7, 20.7, 42.7, 20.0, 42.5, 19.8, 42.1, 19.5, 42.1, 19.0, 41.4, 18.7, 41.4, 17.4, 39.9, 17.0, 40.1, 17.0, 40.3, 16.2, 41.3, 16.1, 41.8, 15.8, 41.9, 15.7, 42.5, 15.4, 42.6, 15.3, 43.1, 14.6, 43.9, 14.1, 45.3, 13.8, 45.4, 12.5, 48.2],
    [84.7, 44.5, 83.8, 45.0, 82.5, 45.0, 81.3, 44.3, 80.8, 43.4, 80.6, 42.2, 81.0, 41.1, 81.6, 40.7, 82.2, 40.2, 83.6, 40.1, 84.3, 40.3, 85.1, 41.0, 85.5, 41.8, 85.5, 43.3, 85.3, 43.9],
    [71.7, 58.2, 74.1, 57.1, 74.2, 56.9, 76.6, 55.7, 77.0, 55.7, 77.6, 55.3, 78.8, 54.9, 81.6, 54.3, 86.3, 54.2, 89.9, 53.4, 92.2, 52.3, 94.1, 50.6, 94.9, 48.9, 95.0, 46.6, 94.6, 43.1, 93.9, 40.6, 93.7, 40.3, 93.7, 39.9, 92.7, 38.0, 92.5, 37.8, 92.3, 37.3, 91.7, 36.6, 91.7, 36.4, 89.5, 34.2, 88.2, 33.6, 86.9, 32.8, 84.3, 32.1, 79.7, 32.2, 77.8, 32.8, 75.7, 33.8, 75.0, 34.5, 74.8, 34.5, 72.5, 37.0, 71.2, 39.5, 70.1, 43.3, 69.8, 43.5, 69.7, 44.3, 68.9, 45.9, 68.0, 47.0, 68.0, 47.3, 66.8, 48.5, 66.4, 48.6, 66.8, 49.8, 67.0, 49.9, 67.4, 51.0, 67.7, 51.1, 68.1, 52.2, 68.4, 52.3, 68.8, 53.4, 69.0, 53.5, 69.6, 54.9, 69.8, 55.0, 71.2, 57.7],
    [21.4, 34.5, 20.3, 35.6, 20.3, 35.8, 19.8, 36.2, 19.8, 36.5, 19.4, 36.9, 20.7, 38.4, 21.0, 38.4, 22.4, 39.8, 22.7, 39.8, 23.0, 40.2, 23.2, 40.2, 23.5, 40.6, 24.8, 41.3, 25.0, 41.5, 27.9, 43.0, 32.3, 44.3, 35.0, 44.7, 40.4, 44.7, 45.2, 43.8, 47.5, 43.0, 48.0, 42.6, 48.4, 42.6, 49.7, 41.9, 49.9, 41.7, 50.7, 41.4, 50.8, 41.1, 52.3, 40.3, 52.5, 39.9, 52.8, 39.9, 54.5, 38.4, 56.0, 37.0, 56.1, 36.6, 54.9, 35.4, 54.9, 35.2, 52.0, 32.4, 51.7, 32.4, 51.3, 31.8, 51.1, 31.8, 50.8, 31.4, 50.5, 31.4, 49.6, 30.6, 47.3, 29.4, 46.9, 29.4, 46.7, 29.2, 46.3, 29.2, 44.8, 28.5, 41.5, 27.8, 35.2, 27.7, 33.1, 28.0, 30.3, 28.6, 29.2, 29.2, 28.8, 29.2, 28.3, 29.6, 27.9, 29.6, 26.8, 30.1, 26.7, 30.4, 26.2, 30.5, 26.0, 30.8, 24.6, 31.6, 23.5, 32.6, 23.2, 32.6],
    [26.0, 60.6, 25.4, 61.2, 25.4, 61.5, 23.8, 63.0, 23.9, 63.4, 24.3, 63.4, 29.8, 66.2, 33.4, 67.4, 35.6, 67.8, 39.9, 67.8, 42.7, 67.2, 45.9, 66.2, 51.7, 63.2, 51.9, 63.0, 50.0, 61.2, 50.0, 61.0, 49.3, 60.5, 48.8, 59.5, 48.5, 59.4, 48.5, 59.1, 47.7, 58.2, 47.6, 57.7, 47.3, 57.5, 45.7, 54.2, 44.7, 50.6, 44.3, 47.7, 40.0, 48.5, 35.5, 48.5, 31.2, 47.8, 30.6, 51.8, 29.6, 54.5, 29.4, 54.7, 29.4, 55.1, 28.3, 57.3, 28.0, 57.4, 27.8, 58.2, 27.5, 58.3, 27.5, 58.6, 27.2, 58.7, 27.2, 59.0],
    [68.6, 59.1, 68.4, 59.0, 67.2, 56.6, 66.9, 56.5, 66.1, 54.6, 65.8, 54.5, 60.7, 43.8, 60.4, 43.7, 59.6, 41.8, 59.3, 41.7, 58.3, 39.5, 54.8, 42.6, 54.5, 42.6, 52.7, 44.1, 50.7, 45.1, 49.1, 46.1, 48.7, 46.1, 47.6, 46.6, 48.3, 50.3, 49.2, 53.0, 51.1, 56.6, 51.3, 56.7, 52.1, 58.2, 52.5, 58.5, 52.5, 58.7, 52.9, 59.0, 52.9, 59.3, 55.2, 61.6, 59.5, 60.7, 66.6, 60.2, 68.6, 59.5],
    [19.9, 70.7, 21.6, 69.9, 22.7, 69.0, 23.0, 69.0, 23.4, 68.4, 23.6, 68.4, 24.6, 67.4, 24.2, 67.0, 19.5, 64.7, 15.3, 63.5, 14.5, 63.5, 13.9, 63.8, 10.1, 64.4, 9.1, 64.6, 7.5, 65.2, 6.5, 66.2, 6.1, 67.1, 6.1, 68.7, 6.3, 69.5, 6.7, 69.9, 6.7, 70.2, 8.2, 71.4, 10.6, 72.2, 13.7, 72.3, 17.1, 71.8],
    [67.2, 64.7, 65.3, 63.9, 60.5, 63.5, 58.5, 63.8, 55.5, 64.7, 50.4, 67.2, 50.4, 67.5, 51.9, 69.0, 52.1, 69.0, 52.4, 69.4, 53.5, 69.9, 54.3, 70.3, 54.4, 70.6, 54.8, 70.6, 56.0, 71.2, 59.6, 72.2, 63.8, 72.3, 66.1, 71.8, 67.6, 71.0, 68.4, 70.2, 69.0, 68.7, 68.9, 66.7, 68.4, 65.8],
]
private let hareOutline: [[CGFloat]] = [
    [71.3, 26.5, 70.2, 25.3, 70.2, 25.0, 69.4, 24.3, 69.4, 24.1, 67.9, 22.6, 67.6, 22.6, 67.0, 21.8, 66.7, 21.8, 66.4, 21.4, 66.2, 21.4, 65.1, 20.4, 61.2, 18.5, 58.2, 17.9, 54.0, 17.9, 49.9, 18.9, 49.3, 19.3, 48.1, 19.8, 48.0, 20.0, 47.4, 20.2, 46.8, 20.8, 46.5, 20.8, 45.4, 22.0, 44.9, 23.4, 45.0, 24.5, 45.7, 25.7, 47.8, 27.8, 48.1, 27.8, 48.5, 28.4, 48.8, 28.4, 50.1, 29.6, 50.4, 29.6, 50.5, 29.9, 50.8, 29.9, 53.0, 31.5, 53.5, 31.6, 54.4, 32.4, 55.7, 33.0, 56.2, 33.5, 56.7, 33.6, 57.3, 34.2, 57.8, 34.3, 58.4, 34.8, 58.9, 35.0, 59.4, 35.5, 60.0, 35.7, 60.5, 36.2, 61.0, 36.3, 61.6, 36.9, 62.1, 37.0, 62.7, 37.5, 63.2, 37.7, 63.7, 38.2, 64.3, 38.3, 64.8, 38.9, 65.4, 39.0, 65.9, 39.6, 66.4, 39.7, 67.0, 40.2, 67.5, 40.4, 68.1, 40.9, 68.6, 41.0, 69.1, 41.6, 70.1, 42.0, 70.2, 42.4, 69.7, 42.9, 67.8, 44.0, 65.4, 44.1, 63.7, 43.7, 62.3, 42.9, 61.9, 42.9, 61.7, 42.7, 60.1, 42.0, 60.0, 41.7, 57.3, 40.4, 57.1, 40.1, 56.6, 40.0, 56.5, 39.7, 55.9, 39.6, 55.8, 39.3, 55.3, 39.2, 55.1, 38.9, 54.6, 38.8, 54.4, 38.5, 53.9, 38.3, 53.8, 38.1, 53.2, 37.9, 53.1, 37.7, 52.6, 37.5, 52.4, 37.3, 51.9, 37.1, 51.1, 36.5, 50.3, 36.2, 50.1, 35.9, 49.3, 35.7, 49.2, 35.4, 47.8, 34.8, 47.7, 34.6, 45.3, 33.4, 44.9, 33.4, 44.1, 32.8, 43.7, 32.8, 42.1, 32.0, 38.4, 30.9, 35.3, 30.4, 29.3, 30.4, 26.3, 30.9, 23.2, 32.0, 21.3, 33.0, 21.2, 33.2, 19.3, 34.3, 19.0, 34.7, 18.7, 34.7, 16.3, 37.0, 16.3, 37.3, 15.5, 37.9, 15.5, 38.2, 15.1, 38.5, 15.1, 38.8, 14.7, 39.0, 14.7, 39.3, 13.8, 40.4, 13.6, 40.9, 13.4, 41.0, 13.1, 41.8, 12.8, 42.0, 11.7, 44.1, 11.7, 44.5, 11.3, 45.1, 10.7, 47.1, 9.0, 47.2, 7.6, 47.8, 5.9, 49.1, 5.1, 50.7, 5.0, 53.2, 5.4, 54.5, 5.9, 55.5, 6.9, 56.4, 7.2, 56.4, 8.2, 57.2, 9.6, 57.6, 11.5, 57.7, 11.7, 58.3, 12.1, 58.6, 12.1, 58.8, 12.7, 59.2, 12.7, 59.5, 15.1, 61.9, 15.4, 61.9, 15.8, 62.5, 16.0, 62.5, 17.4, 63.5, 20.1, 64.9, 23.5, 66.0, 27.6, 66.6, 32.9, 66.8, 34.5, 68.3, 34.8, 68.3, 35.3, 68.9, 35.6, 68.9, 36.1, 69.6, 36.4, 69.6, 36.9, 70.3, 37.2, 70.3, 37.7, 71.0, 38.0, 71.0, 38.5, 71.6, 38.8, 71.6, 39.4, 72.3, 39.6, 72.3, 40.2, 73.0, 40.4, 73.0, 41.0, 73.6, 41.2, 73.6, 41.8, 74.3, 42.1, 74.3, 42.6, 75.0, 42.9, 75.0, 43.4, 75.7, 43.7, 75.7, 44.2, 76.3, 44.5, 76.3, 45.0, 77.0, 45.3, 77.0, 45.7, 77.6, 46.0, 77.6, 47.0, 78.5, 48.9, 79.4, 50.7, 79.8, 53.4, 79.8, 54.2, 79.6, 58.2, 78.9, 61.9, 78.9, 66.4, 79.8, 69.7, 79.8, 71.0, 79.6, 72.9, 78.8, 74.1, 77.6, 74.8, 75.7, 74.7, 73.2, 74.0, 71.5, 72.9, 70.3, 72.9, 70.0, 71.7, 68.9, 71.4, 68.9, 71.3, 68.7, 69.4, 67.6, 69.0, 67.6, 67.6, 66.9, 63.6, 66.1, 56.5, 66.1, 51.3, 67.0, 47.0, 57.5, 46.8, 57.3, 46.6, 56.8, 46.4, 56.7, 45.8, 55.6, 45.0, 54.8, 45.0, 54.5, 43.1, 52.5, 42.9, 52.5, 42.2, 51.7, 41.9, 51.7, 41.6, 51.3, 41.4, 51.3, 40.4, 50.5, 36.7, 48.9, 33.4, 48.3, 27.5, 48.2, 26.7, 47.4, 26.7, 45.8, 27.5, 44.8, 28.4, 44.4, 30.9, 44.0, 33.2, 44.0, 35.7, 44.3, 38.5, 44.9, 42.6, 46.8, 42.7, 47.1, 43.8, 47.6, 44.1, 48.0, 44.3, 48.0, 44.9, 48.7, 45.1, 48.7, 47.0, 50.6, 47.0, 50.9, 47.7, 51.4, 47.7, 51.7, 48.2, 52.1, 48.8, 53.2, 49.2, 53.4, 49.3, 54.0, 49.6, 54.1, 49.7, 54.6, 50.0, 54.8, 50.3, 55.6, 50.5, 55.7, 51.2, 57.1, 51.2, 57.5, 51.8, 58.3, 51.8, 58.7, 52.2, 59.2, 52.2, 59.6, 52.6, 60.2, 52.6, 60.6, 52.8, 60.8, 52.8, 61.3, 53.2, 61.8, 53.2, 62.2, 53.8, 63.3, 57.1, 62.7, 63.1, 62.7, 65.4, 63.0, 65.8, 62.6, 66.7, 62.2, 66.8, 61.9, 68.1, 61.4, 68.2, 61.1, 69.3, 60.7, 69.4, 60.4, 71.6, 59.4, 72.2, 59.5, 73.4, 60.4, 76.4, 61.9, 78.8, 62.7, 80.9, 63.1, 87.2, 63.1, 90.8, 62.2, 91.9, 61.4, 92.2, 61.4, 93.4, 60.2, 94.5, 58.0, 94.9, 56.3, 94.9, 50.7, 94.5, 48.7, 93.0, 44.9, 92.7, 44.8, 92.6, 44.3, 92.3, 44.1, 91.8, 43.1, 91.4, 42.8, 91.4, 42.5, 90.6, 41.8, 90.6, 41.6, 90.0, 41.0, 89.7, 41.0, 89.1, 40.2, 88.8, 40.2, 88.5, 39.8, 88.3, 39.8, 87.3, 39.0, 86.5, 38.8, 86.1, 38.3, 85.7, 38.3, 85.2, 37.9, 83.5, 37.4, 81.5, 37.0, 78.8, 36.9],
    [82.9, 47.0, 83.7, 47.2, 84.4, 47.8, 84.4, 48.0, 84.8, 48.5, 84.9, 49.9, 84.5, 51.0, 83.7, 51.8, 82.7, 52.2, 81.7, 52.2, 80.2, 51.3, 79.8, 50.5, 79.6, 49.3, 79.9, 48.3, 80.7, 47.4, 81.5, 47.0],
    [38.7, 76.5, 36.9, 74.9, 36.7, 74.9, 36.1, 74.2, 35.9, 74.2, 35.3, 73.5, 35.0, 73.5, 34.5, 72.8, 34.2, 72.8, 33.7, 72.2, 33.4, 72.2, 33.0, 71.6, 30.5, 71.8, 27.5, 71.4, 23.7, 71.4, 22.6, 71.6, 21.2, 72.4, 20.6, 73.0, 20.0, 74.2, 19.8, 76.7, 20.1, 77.7, 21.0, 79.2, 22.8, 80.7, 24.1, 81.3, 25.9, 81.9, 28.7, 82.3, 32.1, 82.3, 34.9, 82.0, 39.1, 80.9, 42.1, 79.3],
]
