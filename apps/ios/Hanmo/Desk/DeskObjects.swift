import SwiftUI

// MARK: - Surfaces

/// The desk top, in whichever material is chosen (or a given one, for swatches).
struct WoodSurface: View {
    @CurrentDesk private var current
    @Environment(\.displayScale) private var displayScale
    var material: DeskMaterial?
    /// How light the painted surface's picture is over all (`MATTE` in
    /// design/desk-surfaces/make.py prints it), and how wide one tile of it lies, in points.
    private static let matteLight = 0.9489
    private static let matteTile: CGFloat = 640
    /// How wide one tile of the linen's picture lies.
    private static let linenTile: CGFloat = 300

    var body: some View {
        let m = material ?? current
        GeometryReader { geo in
            if let name = m.picture, let picture = UIImage(named: name) {
                // A photograph of the wood, as large on every screen: its grain is as wide on a
                // phone as on a tablet.
                Rectangle()
                    .fill(ImagePaint(image: Image(uiImage: picture),
                                     scale: DeskMaterial.pictureTile / max(1, picture.size.width)))
                    // The room's light: it falls from the upper left and dies away across the top.
                    .overlay(LinearGradient(colors: [.white.opacity(0.07), .clear, .black.opacity(0.16)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing))
            } else if m.kind == 5, let picture = UIImage(named: "Desk-linen") {
                // Linen is a melange: pale yarns and dyed ones woven in at random. Its picture
                // says which yarn is where; the dyed one is the cloth's colour, deepened, the
                // pale one that colour bleached most of the way to white.
                let c = RGB((m.dark.r + m.light.r) / 2, (m.dark.g + m.light.g) / 2, (m.dark.b + m.light.b) / 2)
                let deep = Color(red: c.r * 0.74, green: c.g * 0.72, blue: c.b * 0.68)
                let pale: (Double) -> Double = { $0 + (1 - $0) * 0.45 + 0.1 * $0 }
                let tile = Rectangle().fill(ImagePaint(image: Image(uiImage: picture), scale: Self.linenTile / max(1, picture.size.width)))
                Group {
                    if #available(iOS 17, *), Compat.shaderEffects {
                        tile.colorEffect(ShaderLibrary.duotone(.color(deep), .color(Color(red: min(1, pale(c.r)), green: min(1, pale(c.g)), blue: min(1, pale(c.b))))))
                    } else {
                        tile.colorMultiply(Color(red: min(1, c.r / 0.5), green: min(1, c.g / 0.5), blue: min(1, c.b / 0.5)))
                    }
                }
                .overlay(LinearGradient(colors: [.white.opacity(0.04), .clear, .black.opacity(0.07)],
                                        startPoint: .topLeading, endPoint: .bottomTrailing))
            } else if m.kind == 3, let picture = UIImage(named: "Desk-matte") {
                // A plain top is painted: a photograph of a painted surface, in the top's colour.
                let c = RGB((m.dark.r + m.light.r) / 2, (m.dark.g + m.light.g) / 2, (m.dark.b + m.light.b) / 2)
                Rectangle()
                    .fill(ImagePaint(image: Image(uiImage: picture), scale: Self.matteTile / max(1, picture.size.width)))
                    .colorMultiply(Color(red: min(1, c.r / Self.matteLight), green: min(1, c.g / Self.matteLight),
                                         blue: min(1, c.b / Self.matteLight)))
                    .overlay(LinearGradient(colors: [.white.opacity(0.05), .clear, .black.opacity(0.07)],
                                            startPoint: .topLeading, endPoint: .bottomTrailing))
            } else if #available(iOS 17, *), Compat.shaderEffects {
                Rectangle()
                    .fill(m.dark.color)
                    .colorEffect(ShaderLibrary.deskSurface(.float2(geo.size), .float(m.kind), .color(m.dark.color), .color(m.light.color),
                                                           .float4(m.plank, m.rings, m.sheen, m.knots)))
            } else if let picture = SurfacePicture.desk(m, size: geo.size, scale: displayScale) {
                Image(uiImage: picture).resizable()
            } else {
                Rectangle().fill(m.light.color)
            }
        }
    }
}

/// 毛毡: a mat of felt a few points thick, cut by hand. Its ragged, frayed edge, where that
/// lifts off the desk and the shadow under it are a render of a mat (design/desk-tools/felt.py)
/// laid round this one, whatever its size.
struct FeltMat: View {
    @AppStorage("feltColor") private var feltID = FeltColor.automaticID
    @Environment(\.colorScheme) private var scheme

    /// The render's: the desk kept round the mat, the mat's side, and how much of a side is its
    /// corner (`MARGIN` and `SIDE` in felt.py).
    private static let margin: CGFloat = 30
    private static let side: CGFloat = 260
    private static let corner: CGFloat = 56

    var body: some View {
        let fill = FeltFill(color: FeltColor.find(feltID, dark: scheme == .dark).rgb)
        if #available(iOS 17, *), Compat.shaderEffects, UIImage(named: "Felt-mask") != nil {
            fill
                // The edge strays a little out past where the mat is taken to end.
                .padding(-4)
                .mask { edge("Felt-mask") }
                .overlay { edge("Felt-shade") }
        } else {
            let shape = RoundedRectangle(cornerRadius: 5)
            fill
                .clipShape(shape)
                // Thick enough to catch the light along its top edge and to shade its lower one.
                .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.2), .clear, .black.opacity(0.35)],
                                                           startPoint: .top, endPoint: .bottom), lineWidth: 1.5))
                .compositingGroup()
                .shadow(color: .black.opacity(0.5), radius: 10, x: 4, y: 8)
                .shadow(color: .black.opacity(0.5), radius: 1.5, x: 1, y: 2)
        }
    }

    @available(iOS 17, *)
    private func edge(_ picture: String) -> some View {
        GeometryReader { geo in
            Rectangle()
                .fill(.black)
                .colorEffect(ShaderLibrary.feltEdge(
                    .float2(geo.size.width - 2 * Self.margin, geo.size.height - 2 * Self.margin),
                    .float3(Self.margin, Self.side, Self.corner), .image(Image(picture))))
        }
        .padding(-Self.margin)
    }
}

/// The felt under the sheet: it is zoomed and moved as the sheet is, about its own middle, which
/// is the middle of where the sheet lies at rest.
struct FeltUnderSheet: View {
    @ObservedObject var view: SheetView

    var body: some View {
        FeltMat()
            .scaleEffect(view.zoom)
            .offset(x: view.pan.x, y: view.pan.y)
    }
}

/// Felted wool of one colour, filling whatever it is given.
struct FeltFill: View {
    var color: RGB
    @Environment(\.displayScale) private var displayScale
    /// How light the felt's picture is over all (`FELT` in design/desk-surfaces/make.py): the
    /// colour is divided by it, for the felt to come out the colour chosen.
    private static let light = 0.8
    /// How wide one tile of the picture lies, in points.
    private static let tile: CGFloat = 460

    var body: some View {
        GeometryReader { geo in
            if let picture = UIImage(named: "Felt") {
                // A picture of grey felt, dyed.
                Rectangle()
                    .fill(ImagePaint(image: Image(uiImage: picture), scale: Self.tile / max(1, picture.size.width)))
                    .colorMultiply(Color(red: min(1, Double(color.r) / Self.light), green: min(1, Double(color.g) / Self.light),
                                         blue: min(1, Double(color.b) / Self.light)))
            } else if #available(iOS 17, *), Compat.shaderEffects {
                Rectangle()
                    .fill(color.color)
                    // The colour goes in as an argument: a shader whose arguments have not changed
                    // is not run again, so changing only the fill would leave the old felt showing.
                    .colorEffect(ShaderLibrary.feltWool(.float2(geo.size), .color(color.color)))
            } else if let picture = SurfacePicture.felt(color, size: geo.size, scale: displayScale) {
                Image(uiImage: picture).resizable()
            } else {
                Rectangle().fill(color.color)
            }
        }
    }
}

/// 特效：光影. Sunlight across the desk and all that lies on it: the shadow of a window's bars,
/// or of bamboo outside it. Only light: nothing of it is part of the work.
/// It is alive: the sun goes over, so a window's light creeps across the desk and back, and the
/// wind stirs the bamboo. How warm the light is, which way the window's falls and how fast it
/// goes, and how hard it blows are set in 特效.
struct DeskLight: View {
    @AppStorage("deskLight") private var kind = ""
    @AppStorage(Keys.warmth) private var warmth = DeskLight.daylight
    @AppStorage(Keys.angle) private var angle = 0.0
    @AppStorage(Keys.speed) private var speed = 0.3
    @AppStorage(Keys.wind) private var wind = 0.35
    @AppStorage(Keys.size) private var size = 1.0
    @AppStorage(Keys.slant) private var slant = 0.0
    /// 光照强度, 0…1: how deep the shade is, and how much brighter than the desk the sun on it.
    @AppStorage(Keys.power) private var power = 0.5
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var clock = Clock()
    /// 导出: the light as it is so many seconds on, and not as the clock has it: a clip's frames
    /// are drawn one by one, each at its own time.
    var at: Double?

    /// What throws the shadow: a window of one make or another, or a tree in leaf. Each is a
    /// picture, `Light-<id>` (design/desk-light/render.py).
    struct Style: Identifiable {
        let id: String
        let name: LocalizedStringKey
        let window: Bool
    }
    static let styles = [
        Style(id: "window", name: "格子窗", window: true), Style(id: "window-tian", name: "田字窗", window: true),
        Style(id: "blinds", name: "百叶窗", window: true), Style(id: "leaves", name: "竹叶", window: false),
        Style(id: "maple", name: "枫叶", window: false), Style(id: "broadleaf", name: "阔叶", window: false),
    ]
    static func isWindow(_ id: String) -> Bool { styles.first { $0.id == id }?.window ?? true }

    enum Keys {
        static let warmth = "deskLightWarmth", angle = "deskLightAngle", speed = "deskLightSpeed", wind = "deskLightWind"
        static let size = "deskLightSize", slant = "deskLightSlant", last = "deskLightLast", power = "deskLightPower"
    }
    static let sizes: ClosedRange<Double> = 0.5...2
    static let angles: ClosedRange<Double> = -45...45

    /// How far the sun has gone over and the wind has blown: each runs on at its own rate, and a
    /// change of rate carries on from where it is, without a jump.
    private final class Clock {
        var last: Date?
        var drift = 0.0, flutter = 0.0
        func run(to date: Date, drift: Double, flutter: Double) {
            let passed = last.map { min(0.1, max(0, date.timeIntervalSince($0))) } ?? 0
            last = date
            self.drift += passed * drift
            self.flutter += passed * flutter
        }
    }

    /// The light's colour temperature, in kelvin: from a low evening sun to an overcast sky.
    static let warmths: ClosedRange<Double> = 2800...7500
    static let daylight = 5200.0

    /// The colour of a black body at `kelvin`, its brightest channel 1 (Tanner Helland's fit).
    static func colour(kelvin: Double) -> (r: Double, g: Double, b: Double) {
        let t = kelvin / 100
        let r = t <= 66 ? 255 : 329.698727446 * pow(t - 60, -0.1332047592)
        let g = t <= 66 ? 99.4708025861 * log(t) - 161.1195681661 : 288.1221695283 * pow(t - 60, -0.0755148492)
        let b = t >= 66 ? 255 : t <= 19 ? 0 : 138.5177312231 * log(t - 10) - 305.0447927307
        let c = [r, g, b].map { min(255, max(0, $0)) / 255 }
        let top = c.max() ?? 1
        return (c[0] / top, c[1] / top, c[2] / top)
    }

    /// What the light multiplies the desk by where it falls, and what the shade takes from the
    /// sky: the one as warm as the sun is, half way from white, the other its opposite.
    private var tints: (lit: Color, shade: Color) {
        let c = Self.colour(kelvin: warmth), white = Self.colour(kelvin: 6600)
        func part(_ v: Double, _ w: Double) -> Double { min(1, 1 + 0.5 * (v / w - 1)) }
        let lit = (part(c.r, white.r), part(c.g, white.g), part(c.b, white.b))
        let top = max(lit.0, lit.1, lit.2)
        let sun = (lit.0 / top, lit.1 / top, lit.2 / top)
        // The shade is lit by the sky, bluer the warmer the sun.
        let sky = (1 / sun.0, 1 / sun.1, 1 / sun.2), most = max(sky.0, sky.1, sky.2)
        func half(_ v: Double) -> Double { 1 + 0.5 * (v / most - 1) }
        return (Color(red: sun.0, green: sun.1, blue: sun.2), Color(red: half(sky.0), green: half(sky.1), blue: half(sky.2)))
    }

    @available(iOS 17, *)
    private func lit(_ picture: UIImage, window: Bool, drift: Double, flutter: Double, wind: Double) -> some View {
        let tints = tints
        return GeometryReader { geo in
            // Twice over: the shade laid on the desk, then the sun's own light lifted off it.
            ForEach([false, true], id: \.self) { lift in
                Rectangle()
                    .fill(.white)
                    .colorEffect(ShaderLibrary.deskLight(
                        .float2(geo.size),
                        .float4(angle * .pi / 180, drift, flutter, wind),
                        .float4(size, window ? slant : 0, window ? 1 : 0, lift ? -1 - power : power),
                        .color(tints.lit), .color(tints.shade), .image(Image(uiImage: picture))))
                    .blendMode(lift ? .colorDodge : .multiply)
            }
        }
    }

    var body: some View {
        if !kind.isEmpty, let picture = UIImage(named: "Light-\(kind)") {
            Group {
                if #available(iOS 17, *), Compat.shaderEffects {
                    let window = Self.isWindow(kind)
                    let moving = !still && (window ? speed > 0.01 : wind > 0.01)
                    if let at {
                        lit(picture, window: window, drift: window ? at * (0.03 + 0.5 * speed) : 0,
                            flutter: window ? 0 : at * (0.5 + 2.2 * wind), wind: window ? 0 : wind)
                    } else {
                        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moving)) { context in
                            let _ = clock.run(to: context.date, drift: moving && window ? 0.03 + 0.5 * speed : 0,
                                              flutter: moving && !window ? 0.5 + 2.2 * wind : 0)
                            lit(picture, window: window, drift: clock.drift, flutter: clock.flutter, wind: window || still ? 0 : wind)
                        }
                    }
                } else {
                    Color.clear.overlay {
                        Image(uiImage: picture).resizable().scaledToFill().scaleEffect(1.08)
                    }
                    .clipped()
                    .blendMode(.multiply)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Lettering on the tray, cut into its wood and filled with gold.
struct DeskLabel: View {
    @Environment(\.trayLettering) private var lettering
    let text: LocalizedStringKey
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .serif))
            .tracking(2)
            .foregroundStyle(lettering.color.opacity(0.85))
            .shadow(color: lettering.cut, radius: 0, y: 1)
    }
}

// MARK: - Brushes

/// The head of a brush lying on its side, tip to the left; the handle runs off the right edge.
struct BrushHead: View {
    let kind: BrushKind
    /// Ink on the tuft: colour and how much the brush is carrying (0…1).
    var ink: Color = .black
    var load: Double = 0
    var scale: CGFloat = 1
    /// Lying whole in the tray, from tip to end cap, and not run off its edge: how many points
    /// to a unit of the render it is drawn at.
    var whole: CGFloat?

    /// The whole brush as rendered, in the render's units (design/desk-tools/render.py): how
    /// long and how thick its picture is, and how far along it the tuft ends.
    private static let wholeUnits: [String: (width: CGFloat, height: CGFloat, tuft: CGFloat)] = [
        "xiaokai": (304.2, 19.5, 58), "zhongkai": (321.2, 22.7, 71), "dakai": (340, 27.3, 85), "dou": (291.5, 36, 103),
    ]
    /// The longest of them: what a row must have room for.
    static let wholeLength: CGFloat = 340

    /// The size the whole brush is drawn at, `per` points to a unit.
    static func wholeSize(_ kind: BrushKind, per: CGFloat) -> CGSize {
        let u = wholeUnits[kind.id] ?? (304.2, 19.5, 58)
        return CGSize(width: u.width * per, height: u.height * per)
    }

    private var picture: String { whole == nil ? "Brush-\(kind.id)" : "Brush-\(kind.id)-whole" }

    /// Drawn size of the tuft and ferrule, in points.
    static func metrics(_ kind: BrushKind, scale: CGFloat = 1) -> (length: CGFloat, diameter: CGFloat, ferrule: CGFloat) {
        let diameterCM = 0.35 + 0.45 * pow(kind.widthCM, 0.9)
        let d = (9 + 11 * diameterCM) * scale
        return ((30 + 11 * kind.tuftCM) * scale, d, kind.widthCM > 3 ? d * 0.9 : max(7, d * 0.5))
    }

    var body: some View {
        Image(decorative: picture)
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .overlay {
                if load > 0.02 {
                    wetTuft
                }
            }
    }

    /// The Ink render has the same framing as Dry. Its alpha stops at the horn, and
    /// mid-grey leaves the live ink colour unchanged while the wet hairs catch the light.
    private var wetTuft: some View {
        let relief = Image(decorative: picture + "-ink")
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
        let length = whole.map { (Self.wholeUnits[kind.id]?.tuft ?? 58) * $0 } ?? Self.metrics(kind, scale: scale).length
        let reach = min(1, 0.22 + 0.78 * load)
        let fade = 0.22
        return ink
            .overlay { relief.blendMode(.hardLight) }
            .compositingGroup()
            .mask { relief }
            .mask(alignment: .leading) {
                LinearGradient(colors: [.white, .clear],
                               startPoint: UnitPoint(x: reach / (reach + fade), y: 0.5),
                               endPoint: .trailing)
                    .frame(width: (reach + fade) * length)
            }
    }
}

/// Feeds the brush in use from `LoadMeter`, so dipping or writing does not re-evaluate `BrushDock`.
/// The brushes at rest are the same view, dry: were they another, a brush taken up or put back
/// would fade into itself on its way instead of just sliding.
private struct LiveBrushHead: View {
    let kind: BrushKind
    let inUse: Bool
    @ObservedObject var meter: LoadMeter
    let scale: CGFloat
    var whole: CGFloat?

    var body: some View {
        let rgb = meter.inkRGB
        BrushHead(kind: kind,
                  ink: Color(red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z)),
                  load: inUse ? meter.value : 0,
                  scale: scale, whole: whole)
    }
}

/// 印章: a jade seal lying after the brushes, its face to the left and red with paste. Along it:
/// the maker's lines and a spray of plum cut into its side, a band of scrolls round its shoulder,
/// and the bridge its cord runs through. The picture is rendered ahead of time.
struct SealStone: View {
    var scale: CGFloat = 1

    /// How far the paste has crept up the stone from its face, and the stone's thickness, in points.
    static func metrics(scale: CGFloat = 1) -> (bare: CGFloat, thickness: CGFloat) { (24 * scale, 30 * scale) }

    var body: some View {
        if let picture = SealArt.side {
            // The picture has a little room round the stone, for the tassel's spread.
            let height = Self.metrics(scale: scale).thickness * 1.24
            Color.clear.overlay(alignment: .leading) {
                Image(uiImage: picture)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: height * picture.size.width / max(picture.size.height, 1), height: height)
            }
        }
    }
}

/// A block rubber lying among the brushes, its rubbing end to the left; the paper sleeve runs off
/// the right edge.
struct RubberBlock: View {
    /// Drawn size of the bare end and the block's thickness, in points.
    static func metrics(scale: CGFloat = 1) -> (bare: CGFloat, thickness: CGFloat) { (24 * scale, 21 * scale) }
    /// The whole block, sleeve and all, as rendered: its picture's size in the render's units.
    static let wholeUnits = CGSize(width: 147.2, height: 26)
    var whole = false

    var body: some View {
        Image(decorative: whole ? "Eraser-whole" : "Eraser")
            .renderingMode(.original)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
    }
}

/// The brushes, laid so that only their heads reach in from the edge of the screen, and the rubber
/// and the seal after them. The one in use is drawn further out.
struct BrushDock: View {
    @Environment(\.trayLettering) private var lettering
    @CurrentDesk private var desk
    @ObservedObject var session: DeskSession
    let meter: LoadMeter
    var scale: CGFloat = 1.4
    /// How many of the brushes lie on the rest, where there is not the room for them all: the one
    /// in use is always among them, and the others are a touch away, in its panel.
    var count = BrushKind.presets.count
    /// The dock's left edge, in the window: the brush in use comes out no further than leaves
    /// its name on the dock, where the dock is narrower than the brush is long.
    var leading: CGFloat?
    /// 印章: the seal is in the hand, and everything else back on the rest.
    var sealing = false
    /// The tools lie whole across a tray this wide, end to end inside its well, and none runs
    /// off its edge: the upright iPhone's, where the tray is the width of the screen.
    var whole: CGFloat?
    /// Whether there is the room to write each tool's name beside it.
    var named = true
    /// How far the rest runs on past the tray's rim, out of sight: the brushes lose that much
    /// handle, the stone, short as it is, is not pushed out with them.
    var tucked: CGFloat = 0
    /// Lying whole: what lies to the left of the rubber and the seal, in the room they leave.
    var beside: AnyView?
    let onPick: (BrushKind) -> Void
    let onRubber: () -> Void
    let onSeal: () -> Void
    /// The settings of the brush in use and of the rubber, each shown level with its own row.
    var brushPanel: Binding<Bool> = .constant(false)
    var brushChoices: AnyView?
    var rubberPanel: Binding<Bool> = .constant(false)
    var rubberChoices: AnyView?
    /// The seals to choose from, shown from the seal itself.
    var sealPanel: Binding<Bool> = .constant(false)
    /// The side of these panels their arrow is on.
    var arrowEdge: Edge = .trailing
    /// Where the dock ends, in the window, for a panel that opens past it: see `restPopover`.
    var panelEnd: CGFloat?
    var sealChoices: AnyView?

    private var slide: CGFloat { 46 * scale }

    /// The first of the brushes shown, of those there are: it moves only when the brush in use
    /// would otherwise be left out.
    @State private var first: Int?
    /// Where each brush's row starts, in the window, drawn out as far as it goes.
    @State private var rowStart: [String: CGFloat] = [:]
    /// How far down the window each brush's row lies, and the rubber's.
    @State private var rowSpan: [String: ClosedRange<CGFloat>] = [:]
    private static let rubberRow = "rubber"
    /// The brush its panel was opened from: another picked there does not move the panel.
    @State private var panelBrush: String?

    private static func span(_ geo: GeometryProxy) -> ClosedRange<CGFloat> {
        let frame = geo.frame(in: .global)
        return frame.minY.rounded()...max(frame.minY, frame.maxY).rounded()
    }

    /// How far back the brush in use stays, for its name to keep clear of the dock's edge.
    private func held(_ id: String) -> CGFloat {
        guard let leading, let start = rowStart[id] else { return 0 }
        // Its name is set bolder, and so wider, than on the rest: on the narrowest dock it lies
        // a little further back than the others for that.
        return min(slide + 14, max(0, leading + 6 - start))
    }

    /// How tall the rest stands with `count` brushes on it, the rubber and the seal after them:
    /// with its thickest brushes, so that it is no taller whichever are shown.
    static func height(scale: CGFloat, count: Int) -> CGFloat {
        let brushes = BrushKind.presets.suffix(max(1, count)).map { max(30, BrushHead.metrics($0, scale: scale).diameter + 10) }
        let rows = brushes + [max(30, RubberBlock.metrics(scale: scale).thickness + 10), max(30, SealStone.metrics(scale: scale).thickness + 10)]
        return rows.reduce(0, +) + CGFloat(rows.count - 1) * 6 * scale
    }

    /// How many brushes a rest no taller than `room` holds: all of them where they fit, and one
    /// at the least.
    static func count(fitting room: CGFloat, scale: CGFloat) -> Int {
        (1...BrushKind.presets.count).last { height(scale: scale, count: $0) <= room } ?? 1
    }

    /// Where the brushes shown start, for the one in use to be among them.
    private var start: Int {
        let all = BrushKind.presets
        let shown = min(max(1, count), all.count)
        let current = all.firstIndex { $0.id == session.brush.id } ?? 0
        // Until one is picked: the brush in use and those around it.
        let from = min(max(0, first ?? current - shown / 2), all.count - shown)
        return min(max(from, current - shown + 1), current)
    }

    private var shown: ArraySlice<BrushKind> {
        let all = BrushKind.presets
        return all[start..<start + min(max(1, count), all.count)]
    }

    var body: some View {
        Group {
            if let whole {
                wholeRest(width: whole)
            } else {
                offEdgeRest
            }
        }
        // Each on a view of its own: two popovers on one view do not both present.
        .restPopover(isPresented: brushPanel, arrowEdge: arrowEdge, end: panelEnd,
                     beside: rowSpan[panelBrush ?? session.brush.id]) { brushChoices }
        .restPopover(isPresented: rubberPanel, arrowEdge: arrowEdge, end: panelEnd,
                     beside: rowSpan[Self.rubberRow]) { rubberChoices }
        .onChanged(of: brushPanel.wrappedValue) { panelBrush = $0 ? session.brush.id : nil }
    }

    /// The names' column, where the tools lie whole.
    private static let names: CGFloat = 58

    /// A tool's name, cut into the tray beside it.
    private func name(_ text: Text, selected: Bool) -> some View {
        text
            .font(.system(size: 11, weight: selected ? .bold : .regular, design: .serif))
            .tracking(1)
            .foregroundStyle(selected ? lettering.bright : lettering.color.opacity(0.8))
            .shadow(color: lettering.cut, radius: 0, y: 1)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private func lifted(_ selected: Bool) -> (Color, CGFloat, CGFloat, CGFloat) {
        (.black.opacity(selected ? 0.45 : 0.5), selected ? 6 : 2, selected ? 4 : 1.5, selected ? 8 : 2.5)
    }

    /// The tools lying whole, one under another across the tray, tips to the left: the brushes,
    /// then the rubber and the seal side by side. The one in use is lifted off the tray.
    private func wholeRest(width: CGFloat) -> some View {
        let per = (width - (named ? Self.names + 9 : 0)) / BrushHead.wholeLength
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(shown) { kind in
                let selected = kind.id == session.brush.id && !session.erasing && !sealing
                let size = BrushHead.wholeSize(kind, per: per)
                let shade = lifted(selected)
                Button {
                    onPick(kind)
                } label: {
                    HStack(spacing: 9) {
                        if named {
                            HStack(spacing: 3) {
                                // The brush in use stands for the ones put away: a touch brings them up.
                                if selected, count < BrushKind.presets.count {
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(lettering.color.opacity(0.8))
                                }
                                name(Text(kind.localizedName), selected: selected)
                            }
                            .frame(width: Self.names, alignment: .trailing)
                        }
                        LiveBrushHead(kind: kind, inUse: selected, meter: meter, scale: scale, whole: per)
                            .frame(width: size.width, height: size.height)
                            .shadow(color: shade.0, radius: shade.1, x: shade.2, y: shade.3)
                            .offset(y: selected ? -2 : 0)
                    }
                    .frame(width: width, height: max(30, size.height + 8), alignment: .leading)
                    .contentShape(Rectangle())
                    .geometryGroup()
                }
                .buttonStyle(.plain)
                .onGeometryChange(for: ClosedRange<CGFloat>.self) { Self.span($0) } action: { rowSpan[kind.id] = $0 }
                .accessibilityLabel("毛笔 \(kind.localizedName)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .transition(.opacity)
            }
            // One under another, as on the iPad's rest: the brush, the rubber, the seal, their
            // ends level at the tray's right. What else the tray holds lies in the room the two
            // shorter ones leave to their left.
            HStack(alignment: .center, spacing: 12) {
                if let beside { beside.frame(maxWidth: .infinity) } else { Spacer(minLength: 0) }
                VStack(alignment: .trailing, spacing: 4) {
                    wholeRubber(per: per)
                    wholeSeal
                }
            }
            .frame(width: width)
        }
        .onAppear { first = start }
        .onChanged(of: session.brush.id) { _ in first = start }
        .onChanged(of: count) { _ in first = start }
        .animation(.spring(duration: 0.35, bounce: 0.25), value: count)
        .animation(.spring(duration: 0.35, bounce: 0.25), value: session.brush.id)
        .animation(.spring(duration: 0.35, bounce: 0.25), value: session.erasing)
        .animation(.spring(duration: 0.35, bounce: 0.25), value: sealing)
    }

    private func wholeRubber(per: CGFloat) -> some View {
        let selected = session.erasing && !sealing
        let shade = lifted(selected)
        return Button(action: onRubber) {
            HStack(spacing: 9) {
                if named { name(Text("橡皮"), selected: selected).frame(width: Self.names, alignment: .trailing) }
                RubberBlock(whole: true)
                    .frame(width: RubberBlock.wholeUnits.width * per, height: RubberBlock.wholeUnits.height * per)
                    .shadow(color: shade.0, radius: shade.1, x: shade.2, y: shade.3)
                    .offset(y: selected ? -2 : 0)
            }
            .frame(height: named ? 38 : 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: ClosedRange<CGFloat>.self) { Self.span($0) } action: { rowSpan[Self.rubberRow] = $0 }
        .accessibilityLabel(selected ? "橡皮：擦除方式、大小" : "橡皮")
    }

    private var wholeSeal: some View {
        let selected = sealing
        let shade = lifted(selected)
        // The stone's picture has room round it for the tassel: see `SealStone`.
        let height: CGFloat = named ? 34 : 40
        let aspect = SealArt.side.map { $0.size.width / max($0.size.height, 1) } ?? 2.27
        return Button(action: onSeal) {
            HStack(spacing: 9) {
                if named { name(Text("印章"), selected: selected) }
                SealStone(scale: height / 1.24 / 30)
                    .frame(width: height * aspect, height: height)
                    .shadow(color: shade.0, radius: shade.1, x: shade.2, y: shade.3)
                    .offset(y: selected ? -2 : 0)
            }
            .frame(height: named ? 38 : 44)
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("印章")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .restPopover(isPresented: sealPanel, arrowEdge: arrowEdge, end: panelEnd) { sealChoices }
    }

    private var offEdgeRest: some View {
        ZStack(alignment: .trailing) {
            // As wide as with every brush on it, so that the ones shown lie where they would
            // among the rest, whichever they are.
            ForEach(BrushKind.presets) { kind in
                let m = BrushHead.metrics(kind, scale: scale)
                HStack(spacing: 9) {
                    if named {
                        Text(kind.localizedName)
                            .font(.system(size: 11, weight: .bold, design: .serif))
                            .tracking(1)
                            .fixedSize()
                    }
                    Color.clear.frame(width: m.length + m.ferrule + 26 * scale + slide)
                }
                .padding(.leading, named ? 10 : 0)
                .frame(height: 0)
                .hidden()
                .accessibilityHidden(true)
            }
            rest
        }
    }

    private var rest: some View {
        VStack(alignment: .trailing, spacing: 6 * scale) {
            ForEach(shown) { kind in
                // With the rubber in the hand, every brush is back on the rest.
                let selected = kind.id == session.brush.id && !session.erasing && !sealing
                let m = BrushHead.metrics(kind, scale: scale)
                Button {
                    onPick(kind)
                } label: {
                    HStack(spacing: 9) {
                        if named {
                            Text(kind.localizedName)
                                .font(.system(size: 11, weight: selected ? .bold : .regular, design: .serif))
                                .tracking(1)
                                .foregroundStyle(selected ? lettering.bright : lettering.color.opacity(0.8))
                                .shadow(color: lettering.cut, radius: 0, y: 1)
                                .fixedSize()
                                // The brush in use stands for the ones put away: a touch brings them up.
                                .overlay(alignment: .leading) {
                                    if selected, count < BrushKind.presets.count {
                                        Image(systemName: "chevron.up.chevron.down")
                                            .font(.system(size: 8, weight: .bold))
                                            .foregroundStyle(lettering.color.opacity(0.8))
                                            .offset(x: -13)
                                            .transition(.opacity)
                                    }
                                }
                        }
                        LiveBrushHead(kind: kind, inUse: selected, meter: meter, scale: scale)
                            .frame(width: m.length + m.ferrule + 26 * scale + slide, height: m.diameter + 8)
                            .shadow(color: .black.opacity(selected ? 0.5 : 0.6), radius: selected ? 7 : 2.5, x: selected ? 5 : 2, y: selected ? 10 : 3)
                    }
                    .frame(height: max(30, m.diameter + 10))
                    .padding(.leading, named ? 10 : 0)
                    .fixedSize()
                    .contentShape(Rectangle())
                    // The ink fading off a brush put back goes along with it, not left hanging where it was.
                    .geometryGroup()
                    .offset(x: selected ? held(kind.id) : slide)
                }
                .buttonStyle(.plain)
                // The button's own frame: where the row lies before it is slid either way.
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minX.rounded() } action: { rowStart[kind.id] = $0 }
                .onGeometryChange(for: ClosedRange<CGFloat>.self) { Self.span($0) } action: { rowSpan[kind.id] = $0 }
                .accessibilityLabel("毛笔 \(kind.localizedName)")
                .transition(.opacity)
            }
            rubber
            seal
        }
        .onAppear { first = start }
        .onChanged(of: session.brush.id) { _ in first = start }
        .onChanged(of: count) { _ in first = start }
        .animation(.spring(duration: 0.35, bounce: 0.25), value: count)
        .animation(.spring(duration: 0.35, bounce: 0.25), value: session.brush.id)
        .animation(.spring(duration: 0.35, bounce: 0.25), value: session.erasing)
        .animation(.spring(duration: 0.35, bounce: 0.25), value: sealing)
    }
}

extension View {
    /// A popover for something on the brush rest, hung on a view behind it. What lies on the rest
    /// runs on past the dock's edge, unseen: `end` is where that edge is, in the window, so a
    /// panel opening that way stands against the dock and not off the end of a hidden handle.
    /// `beside`: how far down the window the row lies that the arrow points at; nil for all of it.
    func restPopover<Content: View>(isPresented: Binding<Bool>, arrowEdge: Edge, end: CGFloat?,
                                    beside: ClosedRange<CGFloat>? = nil,
                                    @ViewBuilder content: @escaping () -> Content) -> some View {
        background {
            GeometryReader { geo in
                let frame = geo.frame(in: .global)
                Color.clear
                    .frame(width: end.map { min(frame.width, max(1, $0 - frame.minX)) } ?? frame.width,
                           height: beside.map { max(1, $0.upperBound - $0.lowerBound) } ?? frame.height)
                    .popover(isPresented: isPresented, arrowEdge: arrowEdge, content: content)
                    .padding(.top, beside.map { $0.lowerBound - frame.minY } ?? 0)
            }
        }
    }
}

private extension BrushDock {
    var seal: some View {
        let selected = sealing
        let m = SealStone.metrics(scale: scale)
        // Where the tray's rim cuts the tools off, the stone at rest lies against it as they
        // do, its knob past the rim: drawn whole and short of the edge it looks taken up.
        let drawn = m.thickness * 1.24 * (SealArt.side.map { $0.size.width / max($0.size.height, 1) } ?? 2.27)
        let back = named ? slide * 0.55 : (m.bare + 43 * scale + slide) - drawn * 0.8 + 12 - tucked
        return Button(action: onSeal) {
            HStack(spacing: 9) {
                if named {
                    Text("印章")
                        .font(.system(size: 11, weight: selected ? .bold : .regular, design: .serif))
                        .tracking(1)
                        .foregroundStyle(selected ? lettering.bright : lettering.color.opacity(0.8))
                        .shadow(color: lettering.cut, radius: 0, y: 1)
                        .fixedSize()
                }
                SealStone(scale: scale)
                    // Its head runs off the end of the rest, as the brushes' handles do.
                    .frame(width: m.bare + 43 * scale + slide, height: m.thickness + 8)
                    .shadow(color: .black.opacity(selected ? 0.5 : 0.6), radius: selected ? 7 : 2.5, x: selected ? 5 : 2, y: selected ? 10 : 3)
            }
            .frame(height: max(30, m.thickness + 10))
            .padding(.leading, 10)
            .fixedSize()
            .contentShape(Rectangle())
            // Shorter than a brush, it has less far to go back to leave as much of itself showing.
            .offset(x: selected ? 0 : back)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("印章")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .restPopover(isPresented: sealPanel, arrowEdge: arrowEdge, end: panelEnd) { sealChoices }
    }

    var rubber: some View {
        let selected = session.erasing && !sealing
        let m = RubberBlock.metrics(scale: scale)
        return Button(action: onRubber) {
            HStack(spacing: 9) {
                if named {
                    Text("橡皮")
                        .font(.system(size: 11, weight: selected ? .bold : .regular, design: .serif))
                        .tracking(1)
                        .foregroundStyle(selected ? lettering.bright : lettering.color.opacity(0.8))
                        .shadow(color: lettering.cut, radius: 0, y: 1)
                        .fixedSize()
                }
                RubberBlock()
                    .frame(width: m.bare + 66 * scale + slide, height: m.thickness + 8)
                    .shadow(color: .black.opacity(selected ? 0.5 : 0.6), radius: selected ? 7 : 2.5, x: selected ? 5 : 2, y: selected ? 10 : 3)
            }
            .frame(height: max(30, m.thickness + 10))
            .padding(.leading, 10)
            .fixedSize()
            .contentShape(Rectangle())
            .offset(x: selected ? 0 : slide)
        }
        .buttonStyle(.plain)
        .onGeometryChange(for: ClosedRange<CGFloat>.self) { Self.span($0) } action: { rowSpan[Self.rubberRow] = $0 }
        .accessibilityLabel(selected ? "橡皮：擦除方式、大小" : "橡皮")
    }
}

// MARK: - Paper

/// 含墨: how much ink the brush is carrying, as a line round the rim of the ink dish, from the
/// bottom round by the left to the right. It is fed straight from the meter.
struct LoadRing: View {
    @Environment(\.trayLettering) private var lettering
    @ObservedObject var meter: LoadMeter
    let color: Color
    private static let sweep = 0.75

    var body: some View {
        ZStack {
            // A groove in the tray, for the line to lie in.
            Circle().trim(from: 0, to: Self.sweep)
                .stroke(Color.black.opacity(0.14), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            Circle().trim(from: 0, to: Self.sweep)
                .stroke(Color.white.opacity(0.35), style: StrokeStyle(lineWidth: 0.5, lineCap: .round))
                .padding(-2.2)
            Circle().trim(from: 0, to: Self.sweep * min(1, max(0, meter.value)))
                .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .opacity(meter.value > 0.01 ? 1 : 0)
            // Past this mark the brush is over-full and will blot.
            Circle().trim(from: Self.sweep * 0.8 - 0.002, to: Self.sweep * 0.8 + 0.002)
                .stroke(Color(red: 0.72, green: 0.15, blue: 0.11), lineWidth: 5.5)
        }
        .rotationEffect(.degrees(90))
        .animation(.easeOut(duration: 0.2), value: meter.value)
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("含墨")
        .accessibilityValue(Text(verbatim: "\(Int((meter.value * 100).rounded()))%"))
    }
}

// MARK: - Paper stack

/// 纸: the papers there are, laid one on another, each its own colour and tooth, the one in use
/// on top. The pile takes whatever room it is given, wide or tall: its sheets are that shape.
struct PaperStack: View {
    let paper: PaperKind
    /// Written on the top sheet under the paper's name: its size.
    var caption: String?

    /// How each sheet under the top one lies askew: its turn in degrees, and how far it is
    /// pushed off, as a share of the room left round the pile.
    private static let askew: [(turn: Double, x: CGFloat, y: CGFloat)] = [(-6.5, -0.7, 0.55), (5, 0.75, -0.5), (-3.2, -0.45, -0.6), (2.4, 0.5, 0.45)]

    var body: some View {
        GeometryReader { geo in
            // Room round the pile for the sheets that lie askew, and for their shadows.
            let room = min(16, min(geo.size.width, geo.size.height) * 0.16)
            let under = PaperKind.presets.filter { $0.id != paper.id }.suffix(Self.askew.count)
            ZStack {
                ForEach(Array(under.enumerated()), id: \.element.id) { i, kind in
                    let lie = Self.askew[i % Self.askew.count]
                    PaperSheet(paper: kind, variant: i + 1)
                        .rotationEffect(.degrees(lie.turn))
                        .offset(x: lie.x * room * 0.6, y: lie.y * room * 0.6)
                }
                PaperSheet(paper: paper, top: true)
                    .overlay {
                        VStack(spacing: 3) {
                            Text(paper.localizedName)
                                .font(.system(size: 13, weight: .medium, design: .serif))
                            if let caption {
                                Text(verbatim: caption)
                                    .font(.system(size: 10, weight: .regular, design: .serif))
                                    .tracking(1)
                                    .opacity(0.8)
                            }
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, 6)
                        .foregroundStyle(paper.flecks > 0 ? Color(red: 0.95, green: 0.8, blue: 0.4) : Color.black.opacity(0.45))
                    }
            }
            .padding(room)
            .animation(.spring(duration: 0.35, bounce: 0.2), value: paper.id)
        }
    }
}

/// One sheet of a paper: its colour, the tooth of its surface and the gold on it where it is
/// flecked. Its creases, its buckling, its lifted corners and the shadow under them are a render
/// of a sheet (design/desk-tools/paper.py), stretched to the sheet's shape and laid over.
private struct PaperSheet: View {
    let paper: PaperKind
    var top = false
    /// Which of the rendered sheets it is: no two in a pile lie creased alike.
    var variant = 0

    /// How much larger the render is than the sheet in it, for the shadow round it.
    private static let room: CGFloat = 124.0 / 100
    private static let renders = 3

    var body: some View {
        let name = "Sheet-\(variant % Self.renders)"
        // Every other one the other way up, so that more than three lie differently.
        let turned = (variant / Self.renders) % 2 == 1
        ZStack {
            Rectangle().fill(paper.tint.color)
            // The tooth: a photographed rough surface, stronger on the coarser papers.
            if UIImage(named: "Desk-matte") != nil {
                Rectangle()
                    .fill(ImagePaint(image: Image("Desk-matte"), scale: 0.22))
                    .blendMode(.multiply)
                    .opacity(0.35 + 0.6 * paper.grain)
            }
            if paper.flecks > 0 {
                Canvas { context, size in
                    var seed: UInt64 = 0x9E3779B97F4A7C15
                    func next() -> CGFloat {
                        seed = seed &* 6364136223846793005 &+ 1442695040888963407
                        return CGFloat(seed >> 40) / CGFloat(1 << 24)
                    }
                    let count = Int(size.width * size.height / 90)
                    for _ in 0..<count {
                        let r = 0.4 + 1.1 * next() * next()
                        let dot = CGRect(x: next() * size.width, y: next() * size.height, width: r * 2, height: r * 1.6)
                        context.fill(Path(ellipseIn: dot), with: .color(Color(red: 0.96, green: 0.8, blue: 0.42).opacity(0.5 + 0.5 * next())))
                    }
                }
            }
        }
        .compositingGroup()
        .mask { Image(decorative: name + "-mask").resizable().scaleEffect(Self.room) }
        .overlay {
            Image(decorative: name + "-shade").resizable().scaleEffect(Self.room)
                // The sheets under the top one lie in its shade a little.
                .opacity(top ? 1 : 0.85)
        }
        .scaleEffect(x: turned ? -1 : 1, y: turned ? -1 : 1)
    }
}

// MARK: - Ink stick, water bowl

/// 墨锭
struct InkStick: View {
    let color: Color

    /// Lying on its side: the maker's name along it, a seal of the ink's colour at the end.
    var body: some View {
        RoundedRectangle(cornerRadius: 4)
            .fill(LinearGradient(colors: [Color(white: 0.2), Color(white: 0.05), Color(white: 0.11)], startPoint: .top, endPoint: .bottom))
            .overlay(
                HStack(spacing: 4) {
                    Text(verbatim: "翰").font(.system(size: 13, weight: .bold, design: .serif))
                    Text(verbatim: "墨").font(.system(size: 13, weight: .bold, design: .serif))
                    Spacer(minLength: 2)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(color)
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color(red: 0.85, green: 0.7, blue: 0.35).opacity(0.8), lineWidth: 1))
                        .frame(width: 16, height: 16)
                }
                .foregroundStyle(Color(red: 0.86, green: 0.71, blue: 0.36))
                .padding(.horizontal, 10)
            )
            .shadow(color: .black.opacity(0.45), radius: 3, x: 2, y: 3)
    }
}

/// How much ink the brush is carrying.
/// The gauge fed straight from the meter, so only it follows the brush emptying.
struct LiveLoadGauge: View {
    @ObservedObject var meter: LoadMeter
    let color: Color
    var vertical = false

    var body: some View { LoadGauge(load: meter.value, color: color, vertical: vertical) }
}

struct LoadGauge: View {
    @CurrentDesk private var desk
    let load: Double
    let color: Color
    /// Standing up, filling from the bottom, with the label written down above it.
    var vertical = false

    var body: some View {
        if vertical { column } else { row }
    }

    private var column: some View {
        VStack(spacing: 6) {
            // Two characters stand one over the other; a word in another script lies across.
            VStack(spacing: 2) {
                let label = String(localized: "含墨")
                if label.count <= 2, label.unicodeScalars.allSatisfy({ $0.value >= 0x2E80 }) {
                    ForEach(Array(label.enumerated()), id: \.offset) { DeskLabel(text: LocalizedStringKey(String($0.element))) }
                } else {
                    DeskLabel(text: "含墨")
                }
            }
            .fixedSize()
            GeometryReader { geo in
                ZStack(alignment: .bottom) {
                    GaugeSlot()
                    Capsule()
                        .fill(color)
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
                        .frame(height: max(0, geo.size.height * load))
                    // Above this mark the brush is over-full and will blot.
                    Rectangle()
                        .fill(Color(red: 0.62, green: 0.13, blue: 0.1).opacity(0.9))
                        .frame(height: 1)
                        .offset(y: -geo.size.height * 0.8)
                }
            }
            .frame(width: 12)
        }
    }

    private var row: some View {
        HStack(spacing: 8) {
            // On one line however narrow the dock: the bar gives way instead.
            DeskLabel(text: "含墨").fixedSize()
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    GaugeSlot()
                    Capsule()
                        .fill(color)
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5))
                        .frame(width: max(0, geo.size.width * load))
                    // Above this mark the brush is over-full and will blot.
                    Rectangle()
                        .fill(Color(red: 0.62, green: 0.13, blue: 0.1).opacity(0.9))
                        .frame(width: 1)
                        .offset(x: geo.size.width * 0.8)
                }
            }
            .frame(height: 12)
        }
    }
}

/// The slot the gauge's ink stands in: bone, rimmed in brass, let into the tray.
struct GaugeSlot: View {
    @Environment(\.trayLettering) private var lettering

    var body: some View {
        Capsule()
            .fill(lettering.slot.shadow(.inner(color: .black.opacity(lettering.plain ? 0.3 : 0.55), radius: 2, x: 1, y: 2)))
            // In wood the slot is lined with brass; in metal it is only milled.
            .overlay(Capsule().strokeBorder(Color(red: 0.69, green: 0.54, blue: 0.24).opacity(lettering.plain ? 0 : 1), lineWidth: 1.5).padding(-1.5))
            .shadow(color: lettering.plain ? .white.opacity(0.25) : .black.opacity(0.6), radius: 0.5, y: 1)
    }
}

struct DeskButton: View {
    @CurrentDesk private var desk
    let symbol: String
    let label: LocalizedStringKey
    var enabled = true
    /// Shown filled in: the tool this button stands for is the one in use.
    var active = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(active ? AnyShapeStyle(Color(.systemBackground)) : AnyShapeStyle(.primary.opacity(enabled ? 0.9 : 0.3)))
                .frame(width: 44, height: 44)
                .background { if active { Circle().fill(Color.primary.opacity(0.86)) } }
                .contentShape(Circle())
                .deskGlass(in: Circle(), interactive: enabled)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        // Glass picks its tone from the colour scheme: dark glass on a dark desk.
        .environment(\.colorScheme, desk.isLight ? .light : .dark)
        .accessibilityLabel(label)
    }
}

/// The look of a `DeskButton`, for controls that are not plain buttons (a share link, a menu).
struct DeskGlyph: View {
    @CurrentDesk private var desk
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.primary.opacity(0.9))
            .frame(width: 44, height: 44)
            .contentShape(Circle())
            .deskGlass(in: Circle())
            .environment(\.colorScheme, desk.isLight ? .light : .dark)
    }
}
