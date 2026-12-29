import SwiftUI
import UIKit

/// What a `GroupDial` turns through: numbered from 0 on, in the order they stand along it.
protocol DialGroup: RawRepresentable, CaseIterable, Identifiable, Hashable where RawValue == Int, AllCases == [Self] {
    var name: String { get }
}

extension DialGroup {
    var id: Int { rawValue }
}

/// The groups the desk's looks are chosen in, one shown at a time.
enum DeskGroup: Int, DialGroup {
    case desk, felt, tray, dishes

    var name: String {
        switch self {
        case .desk: localized("桌面")
        case .felt: localized("毛毡")
        case .tray: localized("托盘")
        case .dishes: localized("盘")
        }
    }
}

@MainActor
enum DialSize {
    /// How thick the capsule is: as the round buttons of the system's column are.
    static let thickness: CGFloat = 48

    private static var measured: [String: CGFloat] = [:]
    /// How long a name is, measured once: it is asked for all along a drag.
    static func width(_ name: String, size: CGFloat) -> CGFloat {
        let key = "\(size) \(name)"
        if let known = measured[key] { return known }
        let width = (name as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: .semibold)]).width
        measured[key] = width
        return width
    }
}

/// A capsule of glass, as the tabs are, that turns from one group to the next: the names slide
/// along it, the one in its middle, under a bead of clear glass, chosen, and fade out toward its ends.
/// Held down, it grows where it stands into a menu of them all, and the finger that held it
/// slides on to the one it wants. Let go where it was held, the menu stays, to be tapped.
///
/// It fills the room it is given and stands at `edge` of it: at the foot, or upright at the side.
struct GroupDial<Group: DialGroup>: View {
    @Binding var group: Group
    var edge: Edge = .bottom
    /// What is chosen with it, said aloud.
    var label: LocalizedStringKey = "书桌"
    /// Each name takes the room it needs, and not as much as the longest: the bead grows and
    /// shrinks on its way from one to the next. The capsule is as long either way.
    var fitted = false

    /// Where along the names the capsule's middle is, in names.
    @State private var position: CGFloat = 0
    @State private var turning = false
    @State private var open = false
    /// How wide the room it is given is: it is no longer than that.
    @State private var across = CGFloat.infinity
    /// The menu's row under the finger.
    @State private var pointed: Group?
    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme
    @State private var tick = UISelectionFeedbackGenerator()
    @State private var knock = UIImpactFeedbackGenerator(style: .light)

    private static var row: CGFloat { 44 }
    private static var margin: CGFloat { 6 }
    private static var spring: Animation { .spring(duration: 0.32, bounce: 0.16) }

    private var upright: Bool { edge != .bottom }
    private var groups: [Group] { Group.allCases }

    private func widest(_ size: CGFloat) -> CGFloat {
        groups.map { DialSize.width($0.name, size: size) }.max() ?? 0
    }
    /// The room of the longest name, and of them all if they are not fitted: at rest it is clear
    /// of the bead's rim, which bends it.
    private var pitch: CGFloat { min(124, max(66, widest(15) + 38)) }
    /// The room of one name along the capsule, and the bead's length on it.
    private func room(_ index: Int) -> CGFloat {
        fitted ? min(124, max(52, DialSize.width(groups[index].name, size: 15) + 34)) : pitch
    }
    /// How far along the names the middle of one is.
    private func middle(_ index: Int) -> CGFloat {
        (0..<index).reduce(room(index) / 2) { $0 + room($1) }
    }
    /// The names a place is between, and how far it is from the one to the other: less than 0 or
    /// more than 1 past the ends.
    private func between(_ place: CGFloat) -> (Int, Int, CGFloat) {
        let from = min(max(Int(place.rounded(.down)), 0), max(groups.count - 2, 0))
        return (from, min(from + 1, groups.count - 1), place - CGFloat(from))
    }
    private func length(at place: CGFloat) -> CGFloat {
        let (a, b, part) = between(place)
        return room(a) + (room(b) - room(a)) * min(1, max(0, part))
    }
    private func distance(at place: CGFloat) -> CGFloat {
        let (a, b, part) = between(place)
        return middle(a) + (middle(b) - middle(a)) * part
    }
    /// The place that is `distance` along the names.
    private func place(at distance: CGFloat) -> CGFloat {
        let a = groups.indices.dropLast().last { middle($0) <= distance } ?? 0
        let b = min(a + 1, groups.count - 1)
        guard b > a else { return 0 }
        return CGFloat(a) + (distance - middle(a)) / (middle(b) - middle(a))
    }
    private var size: CGSize {
        if open { return CGSize(width: max(148, widest(17) + 76), height: CGFloat(groups.count) * Self.row + 2 * Self.margin) }
        return upright ? CGSize(width: DialSize.thickness, height: pitch * 2.8) : CGSize(width: min(pitch * 2.8, across), height: DialSize.thickness)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DialSize.thickness / 2, style: .continuous)
        ZStack(alignment: upright ? .trailing : .bottom) {
            if open {
                Color.clear.contentShape(Rectangle()).onTapGesture { close() }
            }
            ZStack {
                bead { BeadGlass() }
                ZStack {
                    if open { menu.transition(.opacity) } else { names.transition(.opacity) }
                }
                .frame(width: size.width, height: size.height)
                .compositingGroup()
                .modifier(Lens(width: beadSize.width, height: beadSize.height, down: beadDown, ground: scheme == .dark ? 0.25 : 0.92))
                .animation(Self.slide, value: pointed)
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            // Behind them, and not on them: what is in the system's glass is made vibrant.
            .background { Color.clear.deskGlass(in: shape, interactive: false) }
            // The glass's own edge is faint over paper as light as itself, and gone in a panel that is
            // glass too.
            .overlay {
                GlassRim(shape: shape, light: scheme == .dark ? 0.24 : 0.8, glow: scheme == .dark ? 0.03 : 0.2)
                shape.inset(by: -0.5).strokeBorder(.black.opacity(scheme == .dark ? 0.4 : 0.24), lineWidth: 0.5)
            }
            .overlay { DialTouch(upright: upright, onTurn: turn, onHold: hold, onTap: tap) }
            .accessibilityRepresentation {
                Picker(label, selection: $group) { ForEach(groups) { Text(verbatim: $0.name).tag($0) } }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: upright ? .trailing : .bottom)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { across = $0 > 0 ? $0 : .infinity }
        // The names run and are dragged one way, whichever way the language does.
        .environment(\.layoutDirection, .leftToRight)
        .onAppear { position = CGFloat(group.rawValue) }
        .onChange(of: group) { chosen in
            guard !turning else { return }
            withAnimation(Self.spring) { position = CGFloat(chosen.rawValue) }
        }
    }

    // MARK: What is drawn

    /// What the names are written in: plain black or white. The text's own style, and the primary
    /// colour too, are vibrant in a popover's glass, and come out of the lens as nothing.
    private var ink: Color { scheme == .dark ? .white : .black }

    /// The glass that marks the one chosen: at rest in the capsule's middle, and in the menu on
    /// its row, or on the one under the finger.
    private var beadSize: CGSize {
        if open { return CGSize(width: size.width - 2 * Self.margin, height: Self.row - 2) }
        let across = DialSize.thickness - 6
        let along = length(at: position)
        return upright ? CGSize(width: across, height: along) : CGSize(width: along, height: across)
    }
    /// How far below the middle it is.
    private var beadDown: CGFloat {
        open ? (CGFloat((pointed ?? group).rawValue) - CGFloat(groups.count - 1) / 2) * Self.row : 0
    }
    private static var slide: Animation { .spring(duration: 0.22, bounce: 0.2) }

    private func bead<V: View>(@ViewBuilder _ part: () -> V) -> some View {
        part()
            .frame(width: beadSize.width, height: beadSize.height)
            .offset(y: beadDown)
            .animation(Self.slide, value: pointed)
    }

    private var names: some View {
        let here = distance(at: position), fade = fitted ? 0.2 : 0.32
        return ZStack {
            ZStack {
                ForEach(groups) { item in
                    let away = CGFloat(item.rawValue) - position, off = middle(item.rawValue) - here
                    Text(verbatim: item.name)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(ink.opacity(1 - 0.35 * min(1, abs(away))))
                        .frame(width: room(item.rawValue) - 28)
                        // Upright, the names lie along it, read from the top down.
                        .rotationEffect(.degrees(upright ? 90 : 0))
                        .offset(x: upright ? 0 : off, y: upright ? off : 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0.03), .init(color: .black, location: fade),
                                       .init(color: .black, location: 1 - fade), .init(color: .clear, location: 0.97)],
                               startPoint: upright ? .top : .leading, endPoint: upright ? .bottom : .trailing)
            }
        }
    }

    private var menu: some View {
        VStack(spacing: 0) {
            ForEach(groups) { item in
                HStack(spacing: 10) {
                    Image(uiImage: IconStore.flat(.checkmark, size: 16, scale: scale))
                        .frame(width: 16)
                        .opacity(item == group ? 1 : 0)
                    Text(verbatim: item.name)
                        .font(.system(size: 17, weight: item == group ? .semibold : .regular))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(height: Self.row)
            }
        }
        .padding(Self.margin)
        .frame(width: size.width)
        .foregroundStyle(ink)
    }

    // MARK: What the finger does

    private func choose(_ item: Group) {
        guard item != group else { return }
        if fitted { knock.impactOccurred(); knock.prepare() } else { tick.selectionChanged() }
        group = item
    }

    private func nearest(_ place: CGFloat) -> Group {
        groups[min(max(Int(place.rounded()), 0), groups.count - 1)]
    }

    private func turn(_ step: DialTouch.Turn) {
        guard !open else { return }
        switch step {
        case .moved(let by):
            if !turning { turning = true; tick.prepare(); knock.prepare() }
            var place = self.place(at: distance(at: position) - by)
            // Past the ends it drags.
            if place < 0 || place > CGFloat(groups.count - 1) { place = self.place(at: distance(at: position) - by * 0.35) }
            position = place
            choose(nearest(place))
        case .ended(let speed):
            let item = nearest(place(at: distance(at: position) - speed * 0.12))
            choose(item)
            turning = false
            withAnimation(Self.spring) { position = CGFloat(item.rawValue) }
        }
    }

    private func row(at point: CGPoint) -> Group? {
        guard open, point.x > -30, point.x < size.width + 30 else { return nil }
        let index = Int(((point.y - Self.margin) / Self.row).rounded(.down))
        return groups.indices.contains(index) ? groups[index] : nil
    }

    private func hold(_ step: DialTouch.Hold) {
        switch step {
        case .began:
            guard !open else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            tick.prepare()
            pointed = group
            withAnimation(Self.spring) { open = true }
        case .moved(let point):
            let item = row(at: point)
            if item != pointed {
                if item != nil { tick.selectionChanged() }
                pointed = item
            }
        case .ended(let slid):
            // Held and let go without a slide: the menu is left up to be tapped.
            guard slid else { pointed = nil; return }
            if let pointed { group = pointed }
            close()
        }
    }

    private func tap(_ point: CGPoint) {
        if open {
            if let item = row(at: point) { choose(item) }
            close()
        } else {
            // A name to either side of the middle one is brought to it.
            let from = upright ? point.y - size.height / 2 : point.x - size.width / 2
            let at = distance(at: position) + from
            if let item = groups.min(by: { reach($0, at) < reach($1, at) }) { choose(item) }
        }
    }

    /// How far outside a name's room a point along them is: less than 0 in it.
    private func reach(_ item: Group, _ at: CGFloat) -> CGFloat {
        abs(middle(item.rawValue) - at) - room(item.rawValue) / 2
    }

    private func close() {
        pointed = nil
        withAnimation(Self.spring) { open = false }
    }
}

/// The bead: a lens lying on the capsule's glass. As the tabs' own mark does, it deepens the glass
/// under it and keeps its colour; a second glass there would grey it. Its rim is the capsule's.
private struct BeadGlass: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            Capsule().fill(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.1))
            GlassRim(shape: Capsule(), light: dark ? 0.4 : 0.95, glow: dark ? 0.1 : 0.3, shade: dark ? 0.5 : 0.38)
        }
        .clipShape(Capsule())
    }
}

/// The rim of a piece of glass, as the system draws it: a bright line at the top and the foot, its
/// light falling a little way in, and a thin dark outline, darkest down the sides.
private struct GlassRim<S: InsettableShape>: View {
    let shape: S
    var light: Double
    var glow: Double
    var shade: Double = 0

    var body: some View {
        GeometryReader { room in
            // How far down the rim has turned from facing up to facing sideways.
            let round = min(room.size.width, room.size.height, DialSize.thickness) / 2
            let turn = min(0.42, round / max(room.size.height, 1) * 0.8)
            shape.inset(by: 0.4).strokeBorder(rim(turn, .white.opacity(glow), sides: false), lineWidth: 1.2)
                .blur(radius: 0.7)
            shape.inset(by: 0.4).strokeBorder(rim(turn, .white.opacity(light), sides: false), lineWidth: 0.5)
            shape.strokeBorder(rim(turn, .black.opacity(shade), sides: true), lineWidth: 0.5)
        }
        .clipShape(shape)
        .allowsHitTesting(false)
    }

    /// `color` down the sides of the rim and faint at its ends, or else at its ends alone.
    private func rim(_ turn: CGFloat, _ color: Color, sides: Bool) -> LinearGradient {
        let ends = sides ? color.opacity(0.35) : color, middle = sides ? color : color.opacity(0)
        return LinearGradient(stops: [
            .init(color: ends, location: turn * 0.3),
            .init(color: middle, location: turn),
            .init(color: middle, location: 1 - turn),
            .init(color: ends, location: 1 - turn * 0.3),
        ], startPoint: .top, endPoint: .bottom)
    }
}

/// Bends what it is put on as a bead of glass lying over its middle, `down` from it, would: about
/// the bead's rim, with a little colour there, and not in its middle, where the name chosen is read.
private struct Lens: ViewModifier, Animatable {
    var width: CGFloat
    var height: CGFloat
    var down: CGFloat
    /// How light the glass under the names is.
    var ground: CGFloat

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(width, .init(height, down)) }
        set { (width, height, down) = (newValue.first, newValue.second.first, newValue.second.second) }
    }

    func body(content: Content) -> some View {
        content.layerEffect(
            ShaderLibrary.beadLens(.boundingRect, .float2(width, height), .float(down), .float(ground)),
            maxSampleOffset: CGSize(width: 16, height: 16))
    }
}

/// The dial's touches: a drag along it, a hold that goes on into a slide, a tap. UIKit's own
/// recognizers, which settle among themselves which of them it is.
private struct DialTouch: UIViewRepresentable {
    enum Turn { case moved(CGFloat), ended(speed: CGFloat) }
    enum Hold { case began, moved(CGPoint), ended(slid: Bool) }

    let upright: Bool
    let onTurn: (Turn) -> Void
    let onHold: (Hold) -> Void
    let onTap: (CGPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(), c = context.coordinator
        view.backgroundColor = .clear
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 1
        let hold = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.hold(_:)))
        hold.minimumPressDuration = 0.3
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(hold)
        view.addGestureRecognizer(UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap(_:))))
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.dial = self }

    final class Coordinator: NSObject {
        var dial: DialTouch
        /// In the window, where the view's growing does not move it.
        private var start = CGPoint.zero
        private var slid = false

        init(_ dial: DialTouch) { self.dial = dial }

        @objc func pan(_ g: UIPanGestureRecognizer) {
            switch g.state {
            case .began, .changed:
                let by = g.translation(in: g.view)
                g.setTranslation(.zero, in: g.view)
                dial.onTurn(.moved(dial.upright ? by.y : by.x))
            case .ended:
                let speed = g.velocity(in: g.view)
                dial.onTurn(.ended(speed: dial.upright ? speed.y : speed.x))
            case .cancelled, .failed:
                dial.onTurn(.ended(speed: 0))
            default: break
            }
        }

        @objc func hold(_ g: UILongPressGestureRecognizer) {
            let at = g.location(in: nil)
            switch g.state {
            case .began:
                start = at
                slid = false
                dial.onHold(.began)
            case .changed:
                if !slid, hypot(at.x - start.x, at.y - start.y) > 8 { slid = true }
                if slid { dial.onHold(.moved(g.location(in: g.view))) }
            case .ended: dial.onHold(.ended(slid: slid))
            case .cancelled, .failed: dial.onHold(.ended(slid: false))
            default: break
            }
        }

        @objc func tap(_ g: UITapGestureRecognizer) { dial.onTap(g.location(in: g.view)) }
    }
}
