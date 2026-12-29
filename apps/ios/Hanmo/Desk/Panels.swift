import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

private struct PanelSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: .serif))
                .foregroundStyle(.secondary)
            content
        }
    }
}

/// The half of a swatch below its diagonal, from the lower left corner to the upper right.
private struct LowerHalf: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

/// The swatch of a choice that follows light and dark mode: what it is in each, either side of
/// the diagonal. Any other choice is `plain`.
private struct ModeSwatch<Swatch: View>: View {
    let follows: Bool
    @ViewBuilder let swatch: (_ dark: Bool) -> Swatch
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if follows {
                swatch(false).overlay { swatch(true).clipShape(LowerHalf()) }
            } else {
                swatch(scheme == .dark)
            }
        }
        .environment(\.swatch, true)
    }
}

private struct ChoiceChip: View {
    let title: LocalizedStringKey
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .background(Capsule().fill(selected ? Color.primary.opacity(0.88) : Color.primary.opacity(0.07)))
                .foregroundStyle(selected ? Color(.systemBackground) : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Rubber

/// The rubber: a round one of a chosen size, or one that empties a guide cell at a touch.
struct EraserPanel: View {
    @ObservedObject var session: DeskSession
    /// The sheet has guides, so there are cells to empty.
    let hasGuides: Bool

    private var mode: EraserMode { hasGuides ? session.eraserMode : .free }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PanelSection(title: "擦除方式") {
                HStack(spacing: 8) {
                    ChoiceChip(title: "自由擦除", selected: mode == .free) { session.eraserMode = .free }
                    ChoiceChip(title: "整格擦除", selected: mode == .cell) { session.eraserMode = .cell }
                        .disabled(!hasGuides)
                        .opacity(hasGuides ? 1 : 0.4)
                }
                Text(hasGuides ? (mode == .cell ? "点一下或划过，整格的字迹一并擦去。" : "像橡皮一样，擦去笔尖划过的地方。")
                               : "整格擦除需要先在纸张设置里开启格线。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if mode == .free {
                PanelSection(title: "橡皮大小") {
                    HStack(spacing: 12) {
                        Slider(value: $session.eraserSize, in: 0.3...8)
                        // A hint of the size, not to scale.
                        ZStack {
                            Circle()
                                .strokeBorder(Color.primary.opacity(0.55), lineWidth: 1.5)
                                .background(Circle().fill(Color.primary.opacity(0.08)))
                                .frame(width: 5 + session.eraserSize * 7, height: 5 + session.eraserSize * 7)
                        }
                        .frame(width: 62, height: 62)
                    }
                    Text("\(String(format: "%.1f", session.eraserSize)) 厘米")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}

// MARK: - 特效

/// 特效: things that happen on the sheet without being part of the work. For now, snow.
/// A slider of the panels' own: its name and its reading above a broad track, which may be
/// painted with what it sets (色温: the colours of the light from one end to the other).
struct PanelSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    var reading: String?
    /// Symbols at the track's two ends, for what less and more of it is.
    var low: Icon?
    var high: Icon?
    /// What the track is painted with from end to end, in place of a fill up to the value.
    var colours: [Color]?
    /// Where the fill starts from: the middle, for a value that goes either way.
    var origin: Double?
    /// What it goes by, where it is not set to anything between: under the finger, at a tap,
    /// and stepped by VoiceOver alike.
    var step: Double?
    /// When the finger lets go.
    var ended: () -> Void = {}

    private static let knob: CGFloat = 26
    /// Where the value was (0…1) when the finger took the knob.
    @State private var held: Double?
    /// The finger is on the knob. It is the gesture's own, and so goes back by itself when the
    /// drag is taken away (the panel scrolled, the sheet pulled down) and never ends.
    @GestureState private var dragging = false

    /// Sets the value to `part` (0…1) of the way along, on a step where it has them.
    private func set(_ part: Double) {
        var to = range.lowerBound + min(1, max(0, part)) * (range.upperBound - range.lowerBound)
        if let step, step > 0 { to = range.lowerBound + ((to - range.lowerBound) / step).rounded() * step }
        value = min(range.upperBound, max(range.lowerBound, to))
    }
    private var part: Double { (min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / (range.upperBound - range.lowerBound) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 13))
                Spacer()
                if let reading {
                    Text(verbatim: reading).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            GeometryReader { geo in
                let run = max(1, geo.size.width - Self.knob - 4)
                let x = 2 + Self.knob / 2 + run * part
                let from = 2 + Self.knob / 2 + run * ((origin ?? range.lowerBound) - range.lowerBound) / (range.upperBound - range.lowerBound)
                ZStack(alignment: .leading) {
                    if let colours {
                        Capsule().fill(LinearGradient(colors: colours, startPoint: .leading, endPoint: .trailing))
                        Capsule().strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
                    } else {
                        Capsule().fill(.primary.opacity(0.1))
                        // Filled from where it starts to where it is, and on round the knob: its end
                        // is a ring about the knob, not an edge that shows from behind it.
                        let round = Self.knob / 2 + 2
                        Capsule()
                            .fill(.primary.opacity(0.55))
                            .frame(width: abs(x - from) + (origin == nil ? x - abs(x - from) + round : 2 * round))
                            .offset(x: origin == nil ? 0 : min(x, from) - round)
                        HStack {
                            // The near end is under the fill, unless the fill starts from the middle.
                            if let low { IconView(low, size: 15, inverted: origin == nil) }
                            Spacer()
                            if let high { IconView(high, size: 15) }
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                    }
                    Circle()
                        .fill(.white)
                        .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                        .overlay { Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5) }
                        .frame(width: Self.knob, height: Self.knob)
                        // Taken by the knob alone, a finger's width of it: anywhere else on the
                        // track a drag is the panel's to scroll with.
                        .padding(.horizontal, 10)
                        .contentShape(Rectangle())
                        // Measured against the screen, not the knob: the knob moves under the
                        // finger, and a drag measured by what moves chases itself back and forth.
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .updating($dragging) { _, on, _ in on = true }
                            .onChanged { drag in
                                let began = held ?? part
                                held = began
                                set(began + drag.translation.width / run)
                            })
                        .offset(x: x - Self.knob / 2 - 10)
                }
                .contentShape(Rectangle())
                // A tap on the track sends the knob there.
                .onTapGesture { at in
                    set((at.x - 2 - Self.knob / 2) / run)
                    ended()
                }
            }
            .frame(height: Self.knob + 4)
            // Less is to the left whichever way the language reads, as the finger's travel is.
            .environment(\.layoutDirection, .leftToRight)
            // Let go, or taken away: either way the drag is over.
            .onChanged(of: dragging) { on in
                guard !on else { return }
                held = nil
                ended()
            }
            .accessibilityElement()
            .accessibilityLabel(title)
            .accessibilityValue(Text(verbatim: reading ?? "\(Int((part * 100).rounded()))%"))
            .accessibilityAdjustableAction { way in
                let step = step ?? (range.upperBound - range.lowerBound) / 20
                value = min(range.upperBound, max(range.lowerBound, value + (way == .increment ? step : -step)))
                ended()
            }
        }
    }
}

/// What 光影 looks like, small: the shadow of `style` across a sheet on a desk.
struct LightThumb: View {
    let style: String

    var body: some View {
        ZStack {
            Color(red: 0.78, green: 0.74, blue: 0.68)
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(red: 0.97, green: 0.96, blue: 0.93))
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
            if let picture = UIImage(named: "Light-\(style)") {
                Color.clear.overlay { Image(uiImage: picture).resizable().scaledToFill() }
                    .blendMode(.multiply)
            }
        }
        .compositingGroup()
        .clipped()
    }
}

/// What 下雪 looks like, small: a stroke on red paper with snow lying on it and more coming down.
struct SnowThumb: View {
    private static let flakes: [(x: Double, y: Double, r: Double)] = [
        (0.1, 0.16, 1.6), (0.24, 0.34, 1.1), (0.36, 0.1, 1.9), (0.5, 0.26, 1.2), (0.63, 0.14, 1.5), (0.78, 0.3, 1.9),
        (0.9, 0.12, 1.2), (0.16, 0.72, 1.3), (0.44, 0.86, 1.7), (0.7, 0.8, 1.1), (0.88, 0.66, 1.6), (0.3, 0.6, 1.0),
    ]

    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.72, green: 0.13, blue: 0.1)))
            let stroke = CGRect(x: w * 0.2, y: h * 0.48, width: w * 0.6, height: h * 0.2)
            context.fill(Path(roundedRect: stroke, cornerRadius: stroke.height / 2), with: .color(.black.opacity(0.9)))
            // The snow lies along the top of the stroke, heaped a little in the middle.
            var snow = Path()
            snow.move(to: CGPoint(x: stroke.minX + 3, y: stroke.minY + stroke.height * 0.34))
            snow.addQuadCurve(to: CGPoint(x: stroke.maxX - 3, y: stroke.minY + stroke.height * 0.34),
                              control: CGPoint(x: stroke.midX, y: stroke.minY - stroke.height * 0.62))
            snow.addQuadCurve(to: CGPoint(x: stroke.minX + 3, y: stroke.minY + stroke.height * 0.34),
                              control: CGPoint(x: stroke.midX, y: stroke.minY + stroke.height * 0.2))
            context.fill(snow, with: .color(.white))
            for flake in Self.flakes {
                let at = CGRect(x: w * flake.x - flake.r, y: h * flake.y - flake.r, width: flake.r * 2, height: flake.r * 2)
                context.fill(Path(ellipseIn: at), with: .color(.white.opacity(0.9)))
            }
        }
    }
}

/// 特效: what there is, each with a picture of what it does and whether it is on; under them,
/// the settings of the one chosen.
struct EffectsPanel: View {
    @ObservedObject var session: DeskSession
    /// The work's snow, nil when it does not snow on it.
    @Binding var snow: SnowEffect?
    /// 光影: the light across the desk. The desk's, not the work's.
    @AppStorage("deskLight") private var light = ""
    @AppStorage(DeskLight.Keys.last) private var lastLight = "window"
    @AppStorage(DeskLight.Keys.warmth) private var warmth = DeskLight.daylight
    @AppStorage(DeskLight.Keys.angle) private var angle = 0.0
    @AppStorage(DeskLight.Keys.speed) private var speed = 0.3
    @AppStorage(DeskLight.Keys.wind) private var wind = 0.35
    @AppStorage(DeskLight.Keys.size) private var lightSize = 1.0
    @AppStorage(DeskLight.Keys.slant) private var slant = 0.0
    @AppStorage(DeskLight.Keys.power) private var power = 0.5

    private enum Effect: Hashable { case snow, light }
    /// The one whose settings are shown.
    @State private var shown: Effect?

    private var snowing: Binding<Bool> {
        Binding(get: { snow != nil }, set: { snow = $0 ? SnowEffect(size: session.snowSize) : nil })
    }
    private var lit: Binding<Bool> {
        Binding(get: { !light.isEmpty }, set: { light = $0 ? lastLight : "" })
    }

    /// Shows a size on the sheet without it being the work's yet.
    var preview: (Double) -> Void = { _ in }
    /// The size under the finger. The work and the desk take it when the slider is let go:
    /// at every step of the way it would have the whole desk laid out again.
    @State private var dragged: Double?

    private var size: Binding<Double> {
        Binding(get: { dragged ?? snow?.size ?? session.snowSize }, set: {
            dragged = $0
            preview($0)
        })
    }

    private static let warmColours: [Color] = stride(from: DeskLight.warmths.lowerBound, through: DeskLight.warmths.upperBound, by: 470).map {
        let c = DeskLight.colour(kelvin: $0)
        return Color(red: c.r, green: c.g, blue: c.b)
    }

    private func card<Picture: View>(_ effect: Effect, _ name: LocalizedStringKey, on: Bool, @ViewBuilder picture: () -> Picture) -> some View {
        let chosen = (shown ?? .snow) == effect
        return Button { shown = effect } label: {
            VStack(alignment: .leading, spacing: 6) {
                picture()
                    .frame(height: 62)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(chosen ? AnyShapeStyle(.primary) : AnyShapeStyle(.primary.opacity(0.14)), lineWidth: chosen ? 2 : 0.5)
                    }
                Text(name)
                    .font(.system(size: 13, weight: chosen ? .semibold : .regular, design: .serif))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            // Whether it is on, to be seen without opening it.
            .overlay(alignment: .topTrailing) {
                Text(on ? "开" : "关")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .foregroundStyle(on ? .black : .white.opacity(0.85))
                    .background(on ? AnyShapeStyle(.white) : AnyShapeStyle(.black.opacity(0.4)), in: Capsule())
                    .padding(5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func heading(_ name: LocalizedStringKey, _ about: LocalizedStringKey, on: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: on) {
                Text(name).font(.system(size: 16, weight: .semibold, design: .serif))
            }
            Text(about)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var snowSettings: some View {
        heading("下雪", "雪从纸的上方落下，积在笔画上。擦掉笔画，上面的雪也会掉下去。", on: snowing)
        if snow != nil {
            PanelSlider(title: "雪的大小", value: size, range: 0...1, low: .snowflake, high: .cloudSnow) {
                guard let dragged else { return }
                snow?.size = dragged
                session.snowSize = dragged
                self.dragged = nil
            }
        }
    }

    @ViewBuilder
    private var lightSettings: some View {
        heading("光影", "阳光透过窗子或枝叶落在书案上。是书案上的光，不属于作品；分享时可以一并带上。", on: lit)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 3), spacing: 10) {
            ForEach(DeskLight.styles) { style in
                let chosen = light == style.id
                Button {
                    light = style.id
                    lastLight = style.id
                } label: {
                    VStack(spacing: 4) {
                        LightThumb(style: style.id)
                            .frame(height: 50)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(chosen ? AnyShapeStyle(.primary) : AnyShapeStyle(.primary.opacity(0.14)), lineWidth: chosen ? 2 : 0.5)
                            }
                        Text(style.name)
                            .font(.system(size: 11, weight: chosen ? .semibold : .regular, design: .serif))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        if !light.isEmpty {
            PanelSlider(title: "光照强度", value: $power, range: 0...1, reading: "\(Int((power * 100).rounded()))%",
                        low: .sunMin, high: .sunMax)
            PanelSlider(title: "色温", value: $warmth, range: DeskLight.warmths,
                        reading: "\(Int((warmth / 100).rounded()) * 100)K", colours: Self.warmColours)
            PanelSlider(title: "尺寸", value: $lightSize, range: DeskLight.sizes, reading: String(format: "%.1f×", lightSize),
                        low: .zoomOut, high: .zoomIn)
            PanelSlider(title: "角度", value: $angle, range: DeskLight.angles, reading: "\(Int(angle.rounded()))°",
                        low: .rotateLeft, high: .rotateRight, origin: 0)
            if DeskLight.isWindow(light) {
                PanelSlider(title: "影长", value: $slant, range: 0...1, low: .sunMax, high: .sunHorizon)
                PanelSlider(title: "移动速度", value: $speed, range: 0...1, low: .pause, high: .forward)
            } else {
                PanelSlider(title: "风速", value: $wind, range: 0...1, low: .pause, high: .wind)
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PanelSection(title: "特效") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3), spacing: 12) {
                        card(.snow, "下雪", on: snow != nil) { SnowThumb() }
                        card(.light, "光影", on: !light.isEmpty) { LightThumb(style: light.isEmpty ? lastLight : light) }
                    }
                }
                Rectangle().fill(.primary.opacity(0.1)).frame(height: 0.5)
                VStack(alignment: .leading, spacing: 14) {
                    if (shown ?? .snow) == .snow { snowSettings } else { lightSettings }
                }
            }
            .padding(20)
        }
        // A popover is as large as this would be; a sheet from the bottom is as wide as the screen.
        .frame(idealWidth: 340, maxWidth: Device.isPhone ? .infinity : 340)
        .frame(idealHeight: 580)
        .animation(.easeOut(duration: 0.2), value: snow != nil)
        .animation(.easeOut(duration: 0.2), value: light)
        .animation(.easeOut(duration: 0.2), value: shown)
        .onAppear {
            // It opens on what is on: the light, if only the light is.
            if shown == nil { shown = snow == nil && !light.isEmpty ? .light : .snow }
        }
    }
}

// MARK: - 字帖

/// 字帖: a picture under the ink to write over, how strongly it shows and where it lies.
struct CopybookPanel: View {
    @Binding var copybook: Copybook?
    /// The width at which the picture lies whole on the sheet.
    let fittingWidth: (Copybook) -> Double
    /// Called with a picture picked from the photo library or from files.
    let onPick: (UIImage) -> Void
    /// Moves it about by hand on the sheet.
    let onPlace: () -> Void
    let onRemove: () -> Void

    @State private var pickingPhoto = false
    @State private var pickingFile = false
    @State private var photo: PhotosPickerItem?
    @State private var reading = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let c = copybook {
                settings(c)
            } else {
                PanelSection(title: "字帖") {
                    Text("选一张图片铺在纸上，照着它写。图片可以随意移动、缩放、旋转，深浅可调。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        wideButton(reading ? "正在读取…" : "从相册选择", primary: true) { pickingPhoto = true }
                        wideButton("从文件选择", primary: false) { pickingFile = true }
                    }
                    .disabled(reading)
                }
            }
            if failed {
                Text("这张图片读不出来，换一张试试。")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }
        }
        .padding(20)
        .frame(width: 340)
        .photosPicker(isPresented: $pickingPhoto, selection: $photo, matching: .images)
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            take(try? Data(contentsOf: url))
        }
        .onChanged(of: photo) { item in
            guard let item else { return }
            reading = true
            failed = false
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                reading = false
                photo = nil
                take(data)
            }
        }
    }

    private func take(_ data: Data?) {
        if let data, let image = UIImage(data: data) {
            failed = false
            onPick(image)
        } else {
            failed = true
        }
    }

    private func wideButton(_ title: LocalizedStringKey, primary: Bool, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 12).fill(destructive ? Color.red : Color.primary.opacity(primary ? 0.88 : 0.1)))
                .foregroundStyle(destructive ? Color.white : primary ? Color(.systemBackground) : Color.primary)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func settings(_ c: Copybook) -> some View {
        // Each of these writes the whole copybook back, so the sheet follows the sliders.
        let opacity = Binding(get: { c.opacity }, set: { v in change { $0.opacity = v; $0.hidden = nil } })
        // Sizes are picked by ratio: each step along the slider grows it by the same share.
        let size = Binding(get: { log2(c.width) }, set: { v in change { $0.width = pow(2, v) } })
        let degrees = Binding(get: { c.rotation * 180 / .pi }, set: { v in
            // Upright and the quarter turns are easy to land on.
            let near = (v / 90).rounded() * 90
            let d = abs(v - near) < 3 ? near : v.rounded()
            change { $0.rotation = d * .pi / 180 }
        })
        PanelSection(title: "字帖") {
            Toggle("显示字帖", isOn: Binding(get: { !c.isHidden }, set: { v in change { $0.hidden = v ? nil : true } }))
                .font(.system(size: 15))
                .padding(.vertical, 6)
                .padding(.horizontal, 14)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
        }
        PanelSection(title: "深浅　\(Int((c.opacity * 100).rounded()))%") {
            HStack {
                Text("淡").font(.system(size: 13, design: .serif))
                Slider(value: opacity, in: 0.05...1)
                Text("浓").font(.system(size: 13, design: .serif))
            }
        }
        PanelSection(title: "大小　纸宽的 \(Int((c.width * 100).rounded()))%") {
            HStack {
                Text("小").font(.system(size: 13, design: .serif))
                Slider(value: size, in: -4...2)
                Text("大").font(.system(size: 13, design: .serif))
            }
        }
        PanelSection(title: "旋转　\(Int((c.rotation * 180 / .pi).rounded()))°") {
            HStack {
                Text("左").font(.system(size: 13, design: .serif))
                Slider(value: degrees, in: -180...180)
                Text("右").font(.system(size: 13, design: .serif))
            }
        }
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                wideButton("在纸上摆放", primary: true, action: onPlace)
                wideButton("放回正中", primary: false) {
                    change {
                        $0.cx = 0.5
                        $0.cy = 0.5
                        $0.rotation = 0
                        $0.hidden = nil
                        $0.width = fittingWidth($0)
                    }
                }
            }
            HStack(spacing: 10) {
                Menu {
                    Button("从相册选择") { pickingPhoto = true }
                    Button("从文件选择") { pickingFile = true }
                } label: {
                    Text(reading ? "正在读取…" : "换一张图片")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.1)))
                        .foregroundStyle(Color.primary)
                }
                .disabled(reading)
                wideButton("移除字帖", primary: false, destructive: true, action: onRemove)
            }
        }
        Text("字帖铺在纸面与墨迹之间。分享图片时可以选择不带字帖。")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func change(_ edit: (inout Copybook) -> Void) {
        guard var c = copybook else { return }
        edit(&c)
        copybook = c.clamped()
    }
}

// MARK: - Pencil

/// How the Pencil is read: pressure response and stabilising. Kept between launches. They are
/// the brush's, and are set where the brush is chosen.
struct PenSettings: View {
    @ObservedObject var session: DeskSession

    var body: some View {
        Group {
            PanelSection(title: "压感灵敏度") {
                HStack {
                    Text("沉稳").font(.system(size: 13, design: .serif))
                    Slider(value: $session.pressure, in: 0...1)
                    Text("灵敏").font(.system(size: 13, design: .serif))
                }
                Text("越灵敏，越轻的力就能把笔按开；偏沉稳时要用力才会写粗。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PanelSection(title: "防抖强度") {
                HStack {
                    Text("关").font(.system(size: 13, design: .serif))
                    Slider(value: $session.stabilizer, in: 0...1)
                    Text("强").font(.system(size: 13, design: .serif))
                }
                Text("越强，线条越平滑、手抖越不明显，但笔迹会略微慢于手；写小字或快速转折时宜调低。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - 笔

struct BrushPanel: View {
    @ObservedObject var session: DeskSession

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PanelSection(title: "毛笔") {
                ForEach(BrushKind.presets) { kind in
                    let selected = kind.id == session.brush.id
                    Button {
                        session.brush = kind
                    } label: {
                        HStack(spacing: 12) {
                            BrushHead(kind: kind)
                                .frame(width: 104, height: 38)
                                .shadow(color: .black.opacity(0.3), radius: 2, x: 1, y: 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kind.localizedName).font(.system(size: 16, weight: .semibold, design: .serif))
                                Text(kind.localizedDetail).font(.system(size: 12)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if selected { IconView(.checkmark, size: 18) }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(selected ? 0.08 : 0)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            PanelSection(title: "粗细　最宽约 \(String(format: "%.1f", session.brush.widthCM * session.brushScale)) 厘米") {
                HStack(spacing: 10) {
                    Circle().fill(.primary).frame(width: 5, height: 5)
                    Slider(value: $session.brushScale, in: 0.5...1.8)
                    Circle().fill(.primary).frame(width: 15, height: 15)
                }
            }
            Text("用力下压笔画变粗；放倒笔杆可出侧锋；行笔快、墨少时出飞白。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            PenSettings(session: session)
        }
        .padding(20)
        .frame(width: 340)
    }
}

// MARK: - 墨

/// Swirled liquid satin gold paste (泥金) with suspended gold-powder glints and meniscus light.
private struct GoldInkSwatch: View {
    @Environment(\.displayScale) private var displayScale
    let diameter: CGFloat

    var body: some View {
        let size = CGSize(width: diameter, height: diameter)
        Group {
            if #available(iOS 17, *), Compat.shaderEffects {
                Circle()
                    .fill(InkColor.gold.rgb.color)
                    .colorEffect(ShaderLibrary.goldInkSwatch(.float2(size)))
            } else if let picture = SurfacePicture.goldInk(size: size, scale: displayScale) {
                Image(uiImage: picture)
                    .resizable()
                    .interpolation(.high)
                    .clipShape(Circle())
            } else {
                Circle().fill(InkColor.gold.rgb.color)
            }
        }
        .overlay(
            Circle().strokeBorder(
                LinearGradient(colors: [Color(red: 1.0, green: 0.96, blue: 0.78).opacity(0.42),
                                        Color(red: 0.35, green: 0.20, blue: 0.02).opacity(0.22)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 0.75)
        )
    }
}

struct InkPanel: View {
    @ObservedObject var session: DeskSession

    private var custom: Binding<Color> {
        Binding(
            get: { session.ink.color.rgb.color },
            set: { session.ink.color = InkColor(id: "custom", name: "自调", rgb: RGB($0)) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PanelSection(title: "墨色") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 12) {
                    ForEach(InkColor.presets) { ink in
                        let selected = ink.id == session.ink.color.id
                        Button {
                            session.ink.color = ink
                        } label: {
                            VStack(spacing: 5) {
                                Group {
                                    if ink.isGold {
                                        GoldInkSwatch(diameter: 38)
                                    } else {
                                        Circle().fill(ink.rgb.color)
                                    }
                                }
                                    .frame(width: 38, height: 38)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.9 : 0.12), lineWidth: selected ? 2.5 : 1).padding(-4))
                                Text(ink.localizedName).font(.system(size: 12, design: .serif))
                            }
                            .frame(maxWidth: .infinity, minHeight: 64)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    VStack(spacing: 5) {
                        ColorPicker("自调墨色", selection: custom, supportsOpacity: false)
                            .labelsHidden()
                            .frame(width: 38, height: 38)
                        Text("自调").font(.system(size: 12, design: .serif))
                    }
                    .frame(maxWidth: .infinity, minHeight: 64)
                }
            }
            PanelSection(title: "浓淡") {
                HStack {
                    Text("淡").font(.system(size: 13, design: .serif))
                    Slider(value: $session.ink.concentration, in: 0...1)
                    Text("浓").font(.system(size: 13, design: .serif))
                }
            }
            PanelSection(title: "风干速度") {
                HStack {
                    Text("慢").font(.system(size: 13, design: .serif))
                    Slider(value: $session.ink.drying, in: 0...1)
                    Text("快").font(.system(size: 13, design: .serif))
                }
                Text("干得越慢，墨在纸上洇开的时间越长。换墨后需重新蘸墨，笔上旧墨会与新墨相混，可先在笔洗里洗笔。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}

// MARK: - 书桌

struct DeskPanel: View {
    @AppStorage("deskMaterial") private var materialID = DeskMaterial.automaticID
    @AppStorage("feltColor") private var feltID = FeltColor.automaticID
    @AppStorage("trayMaterial") private var trayID = TrayMaterial.automaticID
    @AppStorage(Dish.Place.ink.key) private var inkDish = Dish.standard.id
    @AppStorage(Dish.Place.water.key) private var waterDish = Dish.standard.id
    @AppStorage(Dish.Place.paste.key) private var pasteDish = Dish.standard.id
    /// Which of the three dishes is being chosen.
    @State private var place = Dish.Place.ink
    @Environment(\.colorScheme) private var scheme
    @Environment(\.systemScheme) private var system
    /// What 自动 comes to for the felt and the tray: they follow the system, not the desk.
    private var dark: Bool { (system ?? scheme) == .dark }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PanelSection(title: "桌面") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 4), spacing: 10) {
                    ForEach(DeskMaterial.presets) { material in
                        let selected = material.id == materialID
                        Button {
                            materialID = material.id
                        } label: {
                            VStack(spacing: 5) {
                                ModeSwatch(follows: DeskMaterial.follows(material.id)) { WoodSurface(material: DeskMaterial.find(material.id, dark: $0)) }
                                    .frame(height: 44)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(selected ? 0.9 : 0.12), lineWidth: selected ? 2.5 : 1))
                                Text(material.localizedName).font(.system(size: 11, weight: selected ? .semibold : .regular, design: .serif))
                                    // One line, smaller where the name is long: on two it pushed its swatch out of the row.
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.6)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            PanelSection(title: "毛毡") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], alignment: .leading, spacing: 4) {
                    ForEach(FeltColor.presets) { preset in
                        let felt = FeltColor.find(preset.id, dark: dark)
                        let selected = felt.id == feltID
                        Button {
                            feltID = felt.id
                        } label: {
                            ModeSwatch(follows: preset.id == FeltColor.automaticID) { FeltFill(color: FeltColor.find(preset.id, dark: $0).rgb) }
                                .frame(width: 36, height: 36)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                                .shadow(color: .black.opacity(0.35), radius: 1.5, x: 1, y: 2)
                                .padding(3)
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(selected ? 0.9 : 0), lineWidth: 2))
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: localized(felt.name)))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            PanelSection(title: "托盘") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3), spacing: 12) {
                    ForEach(TrayMaterial.presets) { preset in
                        let tray = TrayMaterial.find(preset.id, dark: dark)
                        let selected = tray.id == trayID
                        Button {
                            trayID = tray.id
                        } label: {
                            VStack(spacing: 5) {
                                ModeSwatch(follows: preset.id == TrayMaterial.automaticID) { WoodSurface(material: TrayMaterial.find(preset.id, dark: $0).wood) }
                                    .frame(height: 44)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(selected ? 0.9 : 0.12), lineWidth: selected ? 2.5 : 1))
                                Text(localized(tray.name)).font(.system(size: 12, weight: selected ? .semibold : .regular, design: .serif))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.6)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            PanelSection(title: "盘") {
                Picker("盘", selection: $place) {
                    ForEach(Dish.Place.allCases) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                let chosen = dishBinding(place)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6, alignment: .top), count: 6), spacing: 10) {
                    ForEach(Dish.presets) { dish in
                        let selected = dish.id == chosen.wrappedValue
                        Button {
                            chosen.wrappedValue = dish.id
                        } label: {
                            VStack(spacing: 4) {
                                DishPicture(dish: dish)
                                    .shadow(color: .black.opacity(0.3), radius: 1.5, x: 1, y: 2)
                                    .padding(3)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(selected ? 0.9 : 0), lineWidth: 2))
                                Text(localized(dish.name)).font(.system(size: 10, weight: selected ? .semibold : .regular, design: .serif))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.6)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: localized(dish.name)))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func dishBinding(_ place: Dish.Place) -> Binding<String> {
        switch place {
        case .ink: $inkDish
        case .water: $waterDish
        case .paste: $pasteDish
        }
    }
}
