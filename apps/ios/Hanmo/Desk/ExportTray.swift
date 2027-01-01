import SwiftUI

/// The side of a shared picture the tray lies along.
enum TraySide: String, CaseIterable, Identifiable {
    case top, bottom, left, right
    var id: Self { self }
    var name: LocalizedStringKey {
        switch self {
        case .top: "上"
        case .bottom: "下"
        case .left: "左"
        case .right: "右"
        }
    }
    /// It stands down a side.
    var upright: Bool { self == .left || self == .right }
    var edge: Edge.Set {
        switch self {
        case .top: .top
        case .bottom: .bottom
        case .left: .leading
        case .right: .trailing
        }
    }

    /// A tray so long and so thick, along this side of a picture of `canvas`, `margin` in from its edges.
    func rect(_ tray: CGSize, in canvas: CGSize, margin: CGFloat) -> CGRect {
        CGRect(x: self == .right ? canvas.width - tray.width - margin : margin, y: self == .bottom ? canvas.height - tray.height - margin : margin,
               width: tray.width, height: tray.height)
    }
}

/// What lies in the tray as the picture is made: the dishes as they stand on the desk, still.
struct TrayThings {
    var ink: UIImage?
    var water: UIImage?
    var brush: BrushKind
    /// What the brush in use carries, and its colour.
    var load: Double
    var color: Color
    var paste: SealPaste? = nil
    var paper: PaperKind

    @MainActor
    init(session: DeskSession, paper: PaperKind) {
        func dish(_ place: Dish.Place) -> Dish { Dish.find(UserDefaults.standard.string(forKey: place.key) ?? place.standard) }
        ink = InkstoneView.still(brush: session.brushState, dish: dish(.ink), pixels: 720)
        water = InkstoneView.still(brush: session.brushState, water: true, dish: dish(.water), pixels: 720)
        brush = session.brush
        load = session.meter.value
        let rgb = session.meter.inkRGB
        color = Color(red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z))
        self.paper = paper
    }

    /// What the welcome's sheet was written with, whatever the desk's own ink and brush are set to.
    @MainActor
    init(trial state: BrushState, ink: InkSettings, load: Double = 0, paste: SealPaste? = nil, paper: PaperKind) {
        func dish(_ place: Dish.Place) -> Dish { Dish.find(UserDefaults.standard.string(forKey: place.key) ?? place.standard) }
        self.ink = InkstoneView.still(brush: state, dish: dish(.ink), pixels: 720)
        water = InkstoneView.still(brush: state, water: true, dish: dish(.water), pixels: 720)
        brush = state.kind
        self.load = load
        color = ink.color.rgb.color
        self.paste = paste
        self.paper = paper
    }
}

/// 导出: the tray along one side of the picture, with the things in it and nothing else: no names,
/// no gauge and no buttons, which are for using it by.
struct ExportTray: View {
    let side: TraySide
    let size: CGSize
    let things: TrayThings

    /// From the tray's edge to what lies in it, and between the things.
    private static let pad: CGFloat = 22
    private static let gap: CGFloat = 16
    private static let smallestDish: CGFloat = 56
    private static let rest: CGFloat = 130
    /// Rounder than the tray's own corners: it lies free on the desk here, with no screen to follow.
    static let corner: CGFloat = 46
    /// How far the handles of the tools at rest lie past the rim, at a scale of 1.
    private static let slide: CGFloat = 46
    /// The longest brush's length in sight, at a scale of 1.
    private static let longest = BrushKind.presets.map { kind -> CGFloat in
        let m = BrushHead.metrics(kind)
        return m.length + m.ferrule + 26
    }.max() ?? 156

    /// How wide the dishes are in a tray so long: with the least room for the tools left over.
    /// Lying flat it is a little thicker, for some of the brushes to lie one under another.
    private static func dish(_ length: CGFloat, upright: Bool) -> CGFloat {
        max(smallestDish, min(upright ? 160 : 184, max(112, length * (upright ? 0.18 : 0.19)), (length - 2 * pad - 2 * gap - rest) / 2))
    }
    /// How thick a tray so long is.
    static func thickness(_ length: CGFloat, upright: Bool) -> CGFloat { dish(length, upright: upright) + 2 * pad }

    static var corners: RectangleCornerRadii {
        RectangleCornerRadii(topLeading: corner, bottomLeading: corner, bottomTrailing: corner, topTrailing: corner)
    }

    enum Item: Hashable {
        case ink, water, paper, brush(Int), rubber, seal
    }

    /// A tool's frame before the quarter turn, and its centre after it. The brush's identity
    /// follows the brush, not its row: a shorter tray may lose brushes from either end.
    struct Piece: Identifiable {
        let id: Item
        let size: CGSize
        let center: CGPoint
        var scale: CGFloat = 1
        var turned = false

        var rect: CGRect {
            let w = turned ? size.height : size.width, h = turned ? size.width : size.height
            return CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
        }

        /// The shadow is in the source image. Scale its padding along with the item, so the
        /// unpadded dish is exactly one dish wide in even the shortest tray.
        func padded(_ padding: CGFloat, source: CGSize) -> CGRect {
            rect.insetBy(dx: -padding * rect.width / source.width, dy: -padding * rect.height / source.height)
        }
    }

    /// On very narrow paper even two corners would meet. Keep the outside size and
    /// scale the rim only as far as needed for a well to remain between them.
    static func rimScale(_ size: CGSize) -> CGFloat {
        min(1, min(size.width, size.height) / (smallestDish + 2 * pad))
    }

    var body: some View {
        let k = Self.rimScale(size)
        let span = k < 1 ? CGSize(width: size.width / k, height: size.height / k) : size
        let plate = ZStack {
            ForEach(pieces.filter { !$0.rect.isEmpty }) { piece in
                if k < 1 {
                    picture(piece).scaleEffect(1 / k).position(x: piece.center.x / k, y: piece.center.y / k)
                } else {
                    picture(piece).position(piece.center)
                }
            }
        }
        .frame(width: span.width, height: span.height)
        .traySurface(reach: EdgeInsets(), against: .all, screen: ScreenCorners(size: span, topLeft: Self.corner, topRight: Self.corner,
                                                                              bottomLeft: Self.corner, bottomRight: Self.corner))
        if k < 1 {
            plate.scaleEffect(k).frame(width: size.width, height: size.height)
        } else {
            plate
        }
    }

    @ViewBuilder
    func picture(_ piece: Piece) -> some View {
        switch piece.id {
        case .ink, .water:
            if let image = piece.id == .ink ? things.ink : things.water {
                Image(uiImage: image).resizable().interpolation(.high).dishShade()
                    .frame(width: piece.size.width, height: piece.size.height)
            }
        case .paper:
            PaperStack(paper: things.paper, lettering: false).frame(width: piece.size.width, height: piece.size.height)
        default:
            Group {
                switch piece.id {
                case let .brush(i):
                    let kind = BrushKind.presets[i]
                    BrushHead(kind: kind, ink: things.color, load: kind.id == things.brush.id ? things.load : 0, scale: piece.scale)
                case .rubber: RubberBlock()
                case .seal: SealStone(scale: piece.scale, paste: things.paste)
                default: EmptyView()
                }
            }
            .frame(width: piece.size.width, height: piece.size.height)
            .rotationEffect(.degrees(piece.turned ? 90 : 0))
            .frame(width: piece.rect.width, height: piece.rect.height)
            .shadow(color: .black.opacity(0.6), radius: 2.5, x: 2, y: 3)
        }
    }

    var pieces: [Piece] {
        var dishes: [Item] = []
        if things.ink != nil { dishes.append(.ink) }
        if things.water != nil { dishes.append(.water) }
        return Self.layout(size, upright: side.upright, dishes: dishes,
                           current: BrushKind.presets.firstIndex { $0.id == things.brush.id } ?? 0)
    }

    /// Shared by the still export and the moving preview, in points of the tray.
    static func layout(_ size: CGSize, upright: Bool, dishes: [Item], current: Int) -> [Piece] {
        let length = upright ? size.height : size.width
        let minimum = 2 * pad + CGFloat(dishes.count) * (smallestDish + gap) + rest
        guard length < minimum else {
            return arrange(size, upright: upright, dishes: dishes, current: current)
        }

        // Fit the shortest usable arrangement along the tray, leaving the handles free to
        // run under the rim as usual. Meet the regular layout at exactly its scale and centre.
        let cross = smallestDish + 2 * pad
        let source = upright ? CGSize(width: cross, height: minimum) : CGSize(width: minimum, height: cross)
        let items = arrange(source, upright: upright, dishes: dishes, current: current)
        let inset = (TraySurface.rim + 2) * rimScale(size)
        let fit = min(length / minimum, (length - 2 * inset) / (minimum - 2 * pad))
        return items.map { item in
            let center = CGPoint(x: size.width / 2 + (item.center.x - source.width / 2) * fit,
                                 y: size.height / 2 + (item.center.y - source.height / 2) * fit)
            return Piece(id: item.id, size: CGSize(width: item.size.width * fit, height: item.size.height * fit),
                         center: center, scale: item.scale * fit, turned: item.turned)
        }
    }

    private static func arrange(_ size: CGSize, upright: Bool, dishes: [Item], current: Int) -> [Piece] {
        let dish = Self.dish(upright ? size.height : size.width, upright: upright)
        var pieces: [Piece] = []
        var next = pad
        for item in dishes {
            let along = next + dish / 2
            let point = upright ? CGPoint(x: size.width / 2, y: along) : CGPoint(x: along, y: size.height / 2)
            pieces.append(Piece(id: item, size: CGSize(width: dish, height: dish), center: point))
            next += dish + gap
        }

        let occupied = CGFloat(dishes.count)
        let room = (upright ? size.height : size.width) - 2 * pad - occupied * dish - occupied * gap
        let scale: CGFloat, count: Int, middle: CGFloat, apart: CGFloat, out: CGFloat
        if upright {
            scale = min(1.25, max(0.55, (size.width - 26) / longest))
            let below = room - 8
            let paper = dish * 0.95
            let papered = below - paper - gap >= BrushDock.height(scale: scale, count: 2)
            count = BrushDock.count(fitting: papered ? below - paper - gap : below, scale: scale)
            let pile = CGSize(width: dish, height: papered ? paper : 0)
            pieces.append(Piece(id: .paper, size: pile, center: CGPoint(x: size.width / 2, y: size.height - pad - pile.height / 2)))
            middle = (next + size.height - pad - (papered ? paper + gap : 0)) / 2
            apart = 0
            out = 0
        } else {
            let left = room
            let tall = size.height - 14
            scale = min(1.25, max(0.55, tall / longest))
            count = BrushDock.count(fitting: left - gap, scale: scale)
            let close = BrushDock.height(scale: scale, count: count), between = CGFloat(count + 1)
            let spare = left - close - 2 * gap - dish * 1.6
            apart = max(0, min(max(6 * scale, min(22 * scale, spare / between)), (left - gap - close) / between))
            let tools = close + apart * between
            out = min(slide * scale * 0.9, max(0, tall - longest * scale))
            middle = size.width - pad - tools / 2
            let paper = left - tools - 2 * gap
            // Even an absent pile has a position between the dishes and tools to fold into.
            let pile = CGSize(width: paper >= 110 ? min(paper, dish * 2.4) : 0, height: dish * 1.3 + 2 * pad)
            pieces.append(Piece(id: .paper, size: pile, center: CGPoint(x: (next + size.width - pad - tools - gap) / 2,
                                                                       y: size.height / 2 - dish / 2 - 8 + pile.height / 2)))
        }

        let all = BrushKind.presets, start = min(max(0, current - count / 2), all.count - count)
        let slide = Self.slide * scale
        let shown = start..<start + count
        var rows = all.indices.map { i -> (Item, CGSize) in
            let m = BrushHead.metrics(all[i], scale: scale)
            return (.brush(i), CGSize(width: m.length + m.ferrule + 26 * scale + slide, height: shown.contains(i) ? m.diameter + 8 : 0))
        }
        let r = RubberBlock.metrics(scale: scale), s = SealStone.metrics(scale: scale)
        let stone = s.thickness * 1.24 * (SealArt.side.map { $0.size.width / max($0.size.height, 1) } ?? 2.27)
        rows.append((.rubber, CGSize(width: r.bare + 66 * scale + slide, height: r.thickness + 8)))
        rows.append((.seal, CGSize(width: stone, height: s.thickness + 8)))

        // The fixed-size rest is centred where it overflows the tray. The rotated rest
        // reserves the longest brush even on a short tray, the upright one only visible tools.
        let cross = upright ? size.width : size.height
        let span = upright ? rows.reduce(CGFloat(0)) { max($0, $1.1.height == 0 ? 0 : $1.1.width) } : longest * scale + slide
        let end = cross + max(0, span - cross) / 2
        let spacing = 6 * scale + apart
        func rowHeight(_ size: CGSize) -> CGFloat { size.height == 0 ? 0 : max(30, size.height + 2) }
        let height = rows.reduce(CGFloat(0)) { $0 + rowHeight($1.1) } + CGFloat(count + 1) * spacing
        var offset = -height / 2
        for (item, frame) in rows {
            // Missing brushes meet in the adjacent gap, keeping their order on a turn.
            let row = rowHeight(frame)
            let along = offset + (frame.height == 0 ? -spacing / 2 : row / 2)
            let reach = (item == .seal ? max(0, stone * 0.2 - out) : slide - out) - frame.width / 2
            let center = upright ? CGPoint(x: end + reach, y: middle + along)
                                 : CGPoint(x: middle - along, y: end + reach)
            pieces.append(Piece(id: item, size: frame, center: center, scale: scale, turned: !upright))
            if frame.height > 0 { offset += row + spacing }
        }
        return pieces
    }
}
