import SwiftUI

/// Where the page is a step of the welcome, and no page of its own to be closed: the way past it is
/// in the bar, and what shares it, and once that is done the way on, at the foot.
struct ShareStep {
    /// How far down the screen the marks of the way through reach.
    let marks: CGFloat
    /// It has been come to: until then it is made ready out of sight.
    let up: Bool
    /// Told once there is something to be seen.
    let ready: () -> Void
    let next: () -> Void
}

/// 分享, over the whole screen: the picture as it will go out, and what goes into it. On a wide
/// screen the two stand side by side; on a narrow one the picture is above. The way out is at one
/// end of the bar and the button that shares at the other.
struct SharePage<Controls: View>: View {
    let preview: UIImage?
    /// The picture is see-through where there is no ink.
    var clear = false
    var working = false
    /// How far along a clip is, while one is being made.
    var progress: Double?
    /// Gives up what is being made, where it can be.
    var cancel: (() -> Void)?
    var failed = false
    /// The pieces of a share or playback. A couplet comes already put together.
    var scene: PreviewScene?
    /// What goes on in the picture, where it is to be shared as a clip.
    var motion: ClipMotion?
    /// The bar under the picture that plays it.
    var transport: ReplayBar?
    /// The picture's shape, turned through under it, where it can be given one.
    var canShape = false
    var step: ShareStep?
    /// The share sheet has been up, where it is a step.
    var shared = false
    let anchor: ShareAnchor.Box
    let share: () -> Void
    @ViewBuilder let controls: Controls

    @Environment(\.dismiss) private var dismiss
    @State private var controlsHeight: CGFloat = 0
    @Environment(\.crease) private var crease

    var body: some View {
        NavigationStack {
            // Read as it is laid out, not kept from `onGeometryChange`: on iOS 17 that tells the
            // sizes the page is tried at as it comes up, and never the one it ends with.
            GeometryReader { room in
                let place = room.frame(in: .global)
                page(in: room.size, from: place.minX)
                    // Clear of the marks, which may be further down than the bar.
                    .padding(.top, step.map { max(0, $0.marks - place.minY) } ?? 0)
                    .frame(width: room.size.width, height: room.size.height)
            }
            // Under the share button, for the system's sheet to point at where it is a popover.
            .overlay(alignment: .topTrailing) {
                if step == nil { ShareAnchor(anchor: anchor).frame(width: 44, height: 1).padding(.trailing, 16) }
            }
            .background { Color(.systemGroupedBackground).ignoresSafeArea() }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                if step == nil {
                    BarGroup(placement: .topBarLeading, tint: .primary, single: true) {
                        Button { dismiss() } label: { Label("关闭", icon: .xmark) }
                    }
                }
                if let step {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: step.next) { Text("跳过") }.disabled(working)
                    }
                } else {
                    BarGroup(placement: .topBarTrailing, tint: .primary, single: true) {
                        // An icon whatever goes on: the Duo's column takes nothing else, and puts
                        // a button that turns into a spinner at the foot of the page.
                        Button(action: share) { Label("分享", icon: .share) }
                            .disabled(working || preview == nil)
                    }
                }
            }
        }
        .panelScheme()
    }

    /// `left` is where on the screen the page begins, which the crease is measured across.
    @ViewBuilder
    private func page(in size: CGSize, from left: CGFloat) -> some View {
        // The outside of a folded Duo is wide too, but has little to spare.
        let side: CGFloat = size.width < 700 ? 16 : 24
        if size.width >= 520, size.width > size.height {
            HStack(spacing: 0) {
                picture.padding(.leading, side).padding(.trailing, crease == nil ? 0 : side).padding(.vertical, 20)
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(spacing: 16) { controls }
                            .padding(.horizontal, side)
                            .padding(.vertical, 20)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .modifier(footed(wide: true, side: side))
                }
                .frame(width: crease.map { max(300, size.width - ($0 - left)) } ?? min(400, max(300, size.width * 0.36)))
            }
        } else {
            VStack(spacing: 0) {
                picture.padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 12)
                // As tall as what is in it, and no more than leaves the picture half the screen.
                ScrollView {
                    VStack(spacing: 16) { controls }
                        // No wider than the row of switches needs.
                        .frame(maxWidth: 380)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlsHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .modifier(footed(wide: false, side: side))
                .frame(height: min(controlsHeight, size.height * (step == nil ? 0.5 : 0.4)) + (step == nil ? 0 : Self.foot))
            }
        }
    }

    /// How much of the controls' foot the buttons there take up.
    private static var foot: CGFloat { 54 + 8 + 12 }

    private func footed(wide: Bool, side: CGFloat) -> Footed<some View> {
        Footed(shown: step != nil) {
            buttons
                .padding(.horizontal, wide ? side : 20)
                .frame(maxWidth: wide ? .infinity : 420)
                .padding(.top, 8)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
        }
    }

    /// Under a button at the foot, which is let through while it is pressed or cannot be: what scrolls
    /// behind is not to be read through it.
    private var ground: some View { Capsule().fill(Color(.systemGroupedBackground)) }

    /// Sharing it; and once the share sheet has been up, that again, and before it the way on.
    @ViewBuilder
    private var buttons: some View {
        if let step {
            HStack(spacing: 12) {
                Button(action: share) {
                    Text("分享")
                        .font(.system(size: 17, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(shared ? OnboardingView.fill : OnboardingView.onFill)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background {
                            if !shared { Capsule().fill(OnboardingView.fill) }
                            Capsule().strokeBorder(OnboardingView.fill, lineWidth: 1.5)
                        }
                        .contentShape(Capsule())
                }
                .disabled(working || preview == nil)
                .background { ground }
                .background { ShareAnchor(anchor: anchor) }
                if shared {
                    Button(action: step.next) {
                        Text("下一步")
                            .font(.system(size: 17, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .foregroundStyle(OnboardingView.onFill)
                            .padding(.horizontal, 12)
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .background(Capsule().fill(OnboardingView.fill))
                            .contentShape(Capsule())
                    }
                    .disabled(working)
                    .background { ground }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var picture: some View {
        WithRatio(setting: RatioSetting(welcome: step != nil)) { shaped in
            picture(canShape ? shaped : nil)
        }
    }

    private func picture(_ ratio: Binding<ShareRatio>?) -> some View {
        var scene = scene, motion = motion
        if let base = scene?.layout, let choice = ratio?.wrappedValue, choice != .automatic {
            let layout = base.withRatio(choice)
            scene?.selection = layout
            motion?.canvas = layout.canvas
        }
        return ZStack {
            if let preview {
                PictureScene(preview: preview, clear: clear, scene: scene, motion: motion, paused: working || step?.up == false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("预览")
                    .accessibilityAddTraits(.isImage)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) { status.padding(.bottom, 12) }
        // Clear of the picture; held down, its menu comes up over it.
        .padding(.bottom, (ratio == nil ? 0 : DialSize.thickness + 16) + (transport == nil ? 0 : ReplayBar.height + 10))
        .overlay(alignment: .bottom) {
            if let transport { transport.padding(.bottom, ratio == nil ? 0 : DialSize.thickness + 12) }
        }
        .overlay {
            if let ratio { GroupDial(group: ratio, label: "比例", fitted: true).transition(.opacity) }
        }
    }

    /// What is going on, on the picture it is about.
    @ViewBuilder
    private var status: some View {
        if let cancel {
            // A clip takes a while: a touch gives it up.
            Button(action: cancel) {
                HStack(spacing: 6) {
                    Text("取消")
                    if let progress { Text(verbatim: "· \(Int((progress * 100).rounded()))%").monospacedDigit() }
                }
                .modifier(StatusCapsule())
            }
            .buttonStyle(.plain)
        } else if working {
            HStack(spacing: 8) {
                ProgressView()
                Text("正在生成图片…")
            }
            .modifier(StatusCapsule())
        } else if failed {
            Text("图片生成失败，请再试一次。").foregroundStyle(.red).modifier(StatusCapsule())
        }
    }

    private struct StatusCapsule: ViewModifier {
        func body(content: Content) -> some View {
            content
                .font(.system(size: 14, weight: .medium))
                .padding(.horizontal, 16)
                .frame(minHeight: 40)
                .background(.regularMaterial, in: Capsule())
                .contentShape(Capsule())
        }
    }
}

/// The light and the snow of a clip, as its frames have them: for the preview to go as the clip will.
struct ClipMotion: Equatable {
    var light: Bool
    /// How large the snow is set, nil for none.
    var snow: Double?
    var seconds: Double
    var fps: Int
    /// The sheet's size in the scene, and the whole picture's.
    var sheet: CGSize
    var canvas: CGSize
    /// There is nothing round the sheet.
    var alone: Bool
    /// It stands still, as in a picture.
    var frozen = false
    /// It goes on as on the desk, and does not come round at the end of a clip.
    var endless = false
    /// The light is the one there is to try, whatever the desk's own is set to.
    var sample = false
}

/// Buttons over the foot of what scrolls, which runs on under them and goes out of focus there, more
/// the further down.
private struct Footed<Foot: View>: ViewModifier {
    let shown: Bool
    @ViewBuilder let foot: Foot

    func body(content: Content) -> some View {
        if !shown {
            content
        } else if #available(iOS 26, *) {
            content
                .safeAreaBar(edge: .bottom, spacing: 0) { foot }
                .scrollEdgeEffectStyle(.soft, for: .bottom)
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                foot.background {
                    Rectangle().fill(.ultraThinMaterial)
                        .mask(LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .center))
                        .ignoresSafeArea()
                }
            }
        }
    }
}

/// The picture's corners, and the shadow under it.
private enum PictureFrame {
    static let corner: CGFloat = 4
    static let shade: Float = 0.18
    static let blur: CGFloat = 10
    static let drop: CGFloat = 5
}

/// How far through its clip a preview is: it begins as the still picture is, and goes round.
private struct ClipClock<Content: View>: View {
    let motion: ClipMotion
    let began: Date
    let paused: Bool
    @ViewBuilder let content: (Double) -> Content
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / Double(max(1, motion.fps)), paused: paused || still || motion.frozen)) { time in
            content(still || motion.frozen ? 0 : (max(0, time.date.timeIntervalSince(began)) / motion.seconds).truncatingRemainder(dividingBy: 1))
        }
        .allowsHitTesting(false)
    }
}

/// The light of a clip, over a square: it falls the same on a picture of any shape, by its longer
/// side alone, so the square is laid over the picture's middle at the size of that side.
private struct LightPane: View {
    let motion: ClipMotion?
    let began: Date
    let paused: Bool

    var body: some View {
        if let motion, motion.light {
            if motion.endless {
                DeskLight(paused: paused, trial: motion.sample ? DeskLight.sample : nil)
            } else {
                ClipClock(motion: motion, began: began, paused: paused) { DeskLight(at: ($0, motion.seconds), trial: motion.sample ? DeskLight.sample : nil) }
            }
        }
    }
}

/// The snow of a clip, over a picture as large as `size`.
private struct SnowPane: View {
    let motion: ClipMotion?
    let size: CGSize
    let began: Date
    let paused: Bool

    var body: some View {
        if let motion, let snow = motion.snow {
            ClipClock(motion: motion, began: began, paused: paused) {
                SnowFall(part: $0, seconds: motion.seconds, size: snow,
                         short: min(motion.sheet.width, motion.sheet.height) * size.width / max(1, motion.canvas.width))
            }
        }
    }
}

/// Only the layout changes when another ratio is picked. The sheet image, its edge and the
/// things on the tray stay with the page. For playback the player writes over the blank sheet.
struct PreviewScene {
    let base: ExportScene.Layout
    var selection: ExportScene.Layout?
    var layout: ExportScene.Layout { selection ?? base }
    let desk: DeskMaterial?
    let things: TrayThings?
    let marked: Bool
    let scheme: ColorScheme
    let apron: CGFloat
    var player: ReplayPlayer?
    var effectArea: CGRect?

    /// Fit each destination first. Fitting an interpolated canvas would change which dimension
    /// limits it halfway through the move, making even a steadily shrinking sheet grow first.
    static func fitted(_ size: CGSize, in room: CGSize) -> CGRect {
        let k = min(room.width / max(1, size.width), room.height / max(1, size.height))
        let own = CGSize(width: size.width * k, height: size.height * k)
        return CGRect(x: (room.width - own.width) / 2, y: (room.height - own.height) / 2, width: own.width, height: own.height)
    }
}

@MainActor
extension ExportScene.Layout {
    /// Canvas relative to the sheet centre. The widest and tallest choices cover all the
    /// intermediate crops, including the change in tray thickness at either extreme.
    var crop: CGRect { CGRect(x: -middle.x, y: -middle.y, width: canvas.width, height: canvas.height) }

    func withRatio(_ ratio: ShareRatio) -> Self {
        ExportScene.layout(pixels: pixels, felt: felt, desk: desk, tray: tray?.side, ratio: ratio.value)
    }

    var effectArea: CGRect {
        guard desk || felt else { return crop }
        return withRatio(.nineSixteen).crop.union(withRatio(.sixteenNine).crop)
    }
}

private struct PictureScene: View {
    let preview: UIImage
    let clear: Bool
    let scene: PreviewScene?
    let motion: ClipMotion?
    let paused: Bool

    @Environment(\.accessibilityReduceMotion) private var still
    @AppStorage("feltColor") private var feltID = FeltColor.automaticID
    @AppStorage("trayMaterial") private var trayID = TrayMaterial.automaticID

    var body: some View {
        GeometryReader { room in
            let rect = PreviewScene.fitted(scene?.layout.canvas ?? preview.size, in: room.size)
            PictureBoard(preview: preview, clear: clear, scene: scene, room: room.size, rect: rect, motion: motion, paused: paused,
                         still: still, feltID: feltID, trayID: trayID)
                .background(alignment: .topLeading) {
                    if clear {
                        Checkerboard().frame(width: rect.width, height: rect.height)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .offset(x: rect.minX, y: rect.minY)
                    }
                }
        }
    }
}

/// One set of layers from opening the page to leaving it. Their model values always describe
/// the chosen picture. Only the compositor needs to know about the pictures in between.
private struct PictureBoard: UIViewRepresentable {
    let preview: UIImage
    let clear: Bool
    let scene: PreviewScene?
    let room: CGSize
    let rect: CGRect
    let motion: ClipMotion?
    let paused: Bool
    let still: Bool
    let feltID: String
    let trayID: String

    func makeUIView(context: Context) -> Board { Board() }
    func updateUIView(_ board: Board, context: Context) { board.show(self) }

    /// Each new destination replaces the previous animation on the same property. Read the
    /// presentation before writing the model, including for a turn before the next display.
    private struct Move {
        let animated: Bool

        private func animate(_ layer: CALayer, _ key: String, from: Any?, to: Any) {
            guard animated else { return layer.removeAnimation(forKey: key) }
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = from
            animation.toValue = to
            animation.duration = 0.4
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(animation, forKey: key)
        }

        func set(_ layer: CALayer, _ key: String, _ value: Any, from: Any? = nil) {
            let start = animated ? from ?? (layer.presentation() ?? layer).value(forKeyPath: key) : nil
            animate(layer, key, from: start, to: value)
            layer.setValue(value, forKeyPath: key)
        }

        // A reversal can agree with the presentation but disagree with the model, or vice
        // versa. Only skip a property that is already at rest at its new destination.
        func place(_ layer: CALayer, _ rect: CGRect, opacity: Float? = nil) {
            let live = animated ? layer.presentation() ?? layer : layer
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let bounds = CGRect(origin: .zero, size: rect.size)
            if !animated || live.position != center || layer.position != center {
                animate(layer, "position", from: live.position, to: center)
                layer.position = center
            }
            if !animated || live.bounds != bounds || layer.bounds != bounds {
                animate(layer, "bounds", from: live.bounds, to: bounds)
                layer.bounds = bounds
            }
            if let opacity, !animated || live.opacity != opacity || layer.opacity != opacity {
                animate(layer, "opacity", from: live.opacity, to: opacity)
                layer.opacity = opacity
            }
        }
    }

    /// The widest possible picture has a square sheet and a tray below it. Allow another
    /// band to keep the sample centred on the sheet even with the tray at one side.
    private static let extent: CGFloat = {
        let widest = ExportScene.layout(pixels: CGSize(width: 1, height: 1), felt: true, desk: true,
                                        tray: .bottom, ratio: ShareRatio.sixteenNine.value)
        return ceil(widest.canvas.width + widest.band)
    }()

    /// Keep the same pixel budget even when the sample covers more scene points.
    @MainActor
    private static func draw(_ view: some View, size: CGSize, padding: CGFloat = 0, cap: CGFloat = 0,
                             scheme: ColorScheme, scale: CGFloat = 1.5, on layer: CALayer) {
        let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height).padding(padding)
            .environment(\.colorScheme, scheme))
        renderer.scale = scale
        layer.contents = renderer.cgImage
        let dx = cap / (size.width + 2 * padding), dy = cap / (size.height + 2 * padding)
        layer.contentsCenter = CGRect(x: dx, y: dy, width: 1 - 2 * dx, height: 1 - 2 * dy)
    }

    /// The same corners and mirrored runs as feltAlong in Surfaces.metal. Only the four
    /// narrow strips need repeating. Reveal more of each strip as the mat grows, so a
    /// change in repeat count never swaps out a texture mid-flight.
    @MainActor
    private final class Border {
        let layer = CALayer()
        private let parts = (0..<9).map { _ in CALayer() }
        private static let cap = RenderedEdge.margin + RenderedEdge.feltCorner
        private static let unit = RenderedEdge.side - 2 * RenderedEdge.feltCorner
        private static let repeats = count(PictureBoard.extent - 2 * cap)

        private static func count(_ run: CGFloat) -> CGFloat {
            max(1, 2 * floor(run / unit * 0.5 + 0.25) + 1)
        }

        init(_ image: CGImage) {
            let cap = Self.cap, unit = Self.unit, side = 2 * cap + unit
            let cuts = [0, cap, cap + unit, side]
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.5
            let pixels = CGFloat(image.width) / side
            for (i, part) in parts.enumerated() {
                let x = i % 3, y = i / 3
                let rect = CGRect(x: cuts[x], y: cuts[y], width: cuts[x + 1] - cuts[x], height: cuts[y + 1] - cuts[y])
                let source = rect.applying(CGAffineTransform(scaleX: pixels, y: pixels))
                guard let tile = image.cropping(to: source) else { continue }
                layer.addSublayer(part)
                guard (x == 1) != (y == 1) else {
                    part.contents = tile
                    continue
                }
                let dx: CGFloat = x == 1 ? unit : 0, dy: CGFloat = y == 1 ? unit : 0
                let size = CGSize(width: rect.width + dx * (Self.repeats - 1), height: rect.height + dy * (Self.repeats - 1))
                part.contents = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    for index in 0..<Int(Self.repeats) {
                        let orientation: UIImage.Orientation = index.isMultiple(of: 2) ? .up : (x == 1 ? .upMirrored : .downMirrored)
                        let origin = CGPoint(x: CGFloat(index) * dx, y: CGFloat(index) * dy)
                        UIImage(cgImage: tile, scale: pixels, orientation: orientation).draw(in: CGRect(origin: origin, size: rect.size))
                    }
                }.cgImage
            }
        }

        func lay(in rect: CGRect, scale k: CGFloat, mask: Bool = false, move: Move) {
            move.place(layer, rect)
            let cap = Self.cap * k
            let xs = [0, cap, rect.width - cap, rect.width], ys = [0, cap, rect.height - cap, rect.height]
            for (i, part) in parts.enumerated() {
                let x = i % 3, y = i / 3
                // Separately antialiased tiles leave hairlines even at matching edges.
                // Felt-mask is solid from pixel 98 at 3×. Cover the joins from 33 pt
                // inward with its opaque centre, without doubling any of the shade.
                if mask && x == 1 && y == 1 {
                    let inset = (RenderedEdge.margin + 3) * k
                    move.place(part, CGRect(origin: .zero, size: rect.size).insetBy(dx: inset, dy: inset))
                    continue
                }
                let box = CGRect(x: xs[x], y: ys[y], width: xs[x + 1] - xs[x], height: ys[y + 1] - ys[y])
                move.place(part, box)
                if (x == 1) != (y == 1) {
                    let fraction = Self.count((x == 1 ? box.width : box.height) / k) / Self.repeats
                    let crop = CGRect(x: 0, y: 0, width: x == 1 ? fraction : 1, height: y == 1 ? fraction : 1)
                    move.set(part, "contentsRect", crop)
                }
            }
        }
    }

    @MainActor
    private final class Tray {
        let layer = CALayer()
        private let surface = CALayer(), well = CALayer()
        private var tools: [ExportTray.Item: (layer: CALayer, size: CGSize)] = [:]
        private static let shade: CGFloat = 40
        private static let pad: CGFloat = 16

        init(side: TraySide, things: TrayThings, material: TrayMaterial) {
            let scheme: ColorScheme = material.dark ? .dark : .light
            // Long enough to have every brush and the pile, including those a shorter tray lacks.
            let length: CGFloat = 1200, thickness = ExportTray.thickness(length, upright: side.upright)
            let size = side.upright ? CGSize(width: thickness, height: length) : CGSize(width: length, height: thickness)
            let source = ExportTray(side: side, size: size, things: things)
            ExportScene.ready(material.wood, size, 1.5)
            PictureBoard.draw(TraySurface(tray: material, radii: ExportTray.corners, reach: EdgeInsets()),
                              size: size, padding: Self.shade, cap: Self.shade + ExportTray.corner, scheme: scheme, on: surface)
            layer.addSublayer(surface)
            layer.addSublayer(well)
            well.masksToBounds = true
            for piece in source.pieces {
                let tool = CALayer()
                PictureBoard.draw(source.picture(piece), size: piece.rect.size, padding: Self.pad, scheme: scheme, on: tool)
                tools[piece.id] = (tool, piece.rect.size)
                well.addSublayer(tool)
            }
        }

        /// A tray leaving the picture still fits its edge as the canvas changes shape.
        func lay(_ side: TraySide, things: TrayThings, in layout: ExportScene.Layout, width: CGFloat, move: Move) {
            let k = width / layout.canvas.width, margin = layout.margin
            var box: CGRect
            if let target = layout.tray, target.side == side {
                box = side.rect(target.size, in: layout.canvas, margin: margin)
            } else {
                let length = (side.upright ? layout.canvas.height : layout.canvas.width) - 2 * margin
                let cross = ExportTray.thickness(length, upright: side.upright)
                let size = side.upright ? CGSize(width: cross, height: length) : CGSize(width: length, height: cross)
                box = side.rect(size, in: layout.canvas, margin: margin)
                let away = cross + margin + Self.shade
                switch side {
                case .top: box.origin.y -= away
                case .bottom: box.origin.y += away
                case .left: box.origin.x -= away
                case .right: box.origin.x += away
                }
            }
            let tray = ExportTray(side: side, size: box.size, things: things)
            let rect = box.applying(CGAffineTransform(scaleX: k, y: k))
            move.place(layer, rect)
            let inside = CGRect(origin: .zero, size: rect.size)
            let surfaceScale = k * ExportTray.rimScale(box.size)
            let shade = Self.shade * surfaceScale, rim = (TraySurface.rim + 1 / 3) * surfaceScale
            move.place(surface, inside.insetBy(dx: -shade, dy: -shade))
            move.set(surface, "contentsScale", 1.5 / surfaceScale)
            move.place(well, inside.insetBy(dx: rim, dy: rim))
            move.set(well, "cornerRadius", (ExportTray.corner - TraySurface.rim) * surfaceScale)
            for piece in tray.pieces {
                guard let (tool, source) = tools[piece.id] else { continue }
                let box = piece.padded(Self.pad, source: source)
                    .applying(CGAffineTransform(scaleX: k, y: k)).offsetBy(dx: -rim, dy: -rim)
                move.place(tool, box, opacity: piece.rect.isEmpty ? 0 : 1)
            }
        }
    }

    final class Board: UIView {
        private let shade = CALayer(), frame_ = UIView(), thrower = CALayer(), cut = CALayer()
        private let wood = CALayer(), felt = CALayer(), mark = CALayer(), sheet = CALayer()
        private let fibres = CALayer()
        private var outline: Border?, shadow: Border?
        private let writing = UIView(), rest = CALayer()
        private var trays: [TraySide: Tray] = [:]
        private let light = UIHostingController(rootView: LightPane(motion: nil, began: Date(), paused: true))
        private let snow = UIHostingController(rootView: SnowPane(motion: nil, size: .zero, began: Date(), paused: true))
        private let began = Date()
        private static var made = 0
        private let number: Int
        private var lit: (motion: ClipMotion?, paused: Bool)?
        private var snowed: (motion: ClipMotion?, paused: Bool, end: CGSize)?
        private var last: PictureBoard?
        private var leg = 0

        init() {
            Self.made += 1
            number = Self.made
            super.init(frame: .zero)
            #if DEBUG
            if number == 1, ProcessInfo.processInfo.arguments.contains("-shareLayoutProbe") { Self.probe() }
            #endif
            isUserInteractionEnabled = false
            backgroundColor = .clear
            shade.shadowColor = UIColor.black.cgColor
            shade.shadowRadius = PictureFrame.blur
            shade.shadowOffset = CGSize(width: 0, height: PictureFrame.drop)
            thrower.masksToBounds = true
            shade.addSublayer(thrower)
            layer.addSublayer(shade)
            frame_.clipsToBounds = true
            addSubview(frame_)
            felt.addSublayer(fibres)
            for layer in [wood, felt, mark, sheet] { frame_.layer.addSublayer(layer) }
            frame_.addSubview(writing)
            frame_.layer.addSublayer(rest)
            for host in [snow, light] as [UIViewController] {
                host.view.backgroundColor = .clear
                host.view.isUserInteractionEnabled = false
                frame_.addSubview(host.view)
            }
            snow.safeAreaRegions = []
            light.safeAreaRegions = []
            snow.view.isHidden = true
            snow.view.layer.anchorPoint = .zero
        }

        required init?(coder: NSCoder) { nil }

        func show(_ now: PictureBoard) {
            guard !now.rect.isEmpty else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            let previous = last
            last = now
            let before = previous?.scene, scene = now.scene
            let rect = now.rect, room = CGRect(origin: .zero, size: rect.size)
            let corner = now.clear ? 8 : PictureFrame.corner
            let alone = !now.clear && now.motion?.alone == true
            let sameGround = before?.desk == scene?.desk && before?.layout.felt == scene?.layout.felt &&
                before?.scheme == scene?.scheme && previous?.feltID == now.feltID
            let sameTray = previous?.trayID == now.trayID && before?.scheme == scene?.scheme
            let side = scene?.things == nil ? nil : scene?.layout.tray?.side
            let old = before?.things == nil ? nil : before?.layout.tray?.side
            let changed = before?.layout.canvas != scene?.layout.canvas || side != old
            let resize = previous?.room != now.room
            let stop = now.still || now.paused || window == nil
            let move = Move(animated: !stop && !resize && sameGround && sameTray && changed)
            if previous?.preview !== now.preview || before?.player !== scene?.player {
                sheet.contents = scene?.player == nil ? now.preview.cgImage : nil
            }
            if alone {
                cut.contents = now.preview.cgImage
                cut.frame = room
                frame_.layer.mask = cut
                thrower.contents = cut.contents
                thrower.frame = room.insetBy(dx: 0.5, dy: 0.5)
                thrower.cornerRadius = corner
            } else if frame_.layer.mask != nil {
                frame_.layer.mask = nil
                cut.contents = nil
                thrower.contents = nil
            }
            if let scene {
                if !sameGround { prepare(scene, feltID: now.feltID) }
                if !sameTray {
                    trays.values.forEach { $0.layer.removeFromSuperlayer() }
                    trays.removeAll()
                }
                if before?.marked != scene.marked {
                    mark.isHidden = !scene.marked
                    if scene.marked {
                        let k = rect.width / scene.layout.canvas.width
                        Move(animated: false).place(mark, scene.layout.mark.applying(CGAffineTransform(scaleX: k, y: k)))
                    }
                }
            }
            let relayout = changed || resize || !sameGround || !sameTray || previous?.rect != rect ||
                previous?.still != now.still || previous?.paused != now.paused ||
                previous?.clear != now.clear || before?.apron != scene?.apron || before?.effectArea != scene?.effectArea
            effects(now, move: move, relayout: relayout)
            // A player update or a new frame of the same material must not stop a move in flight.
            guard relayout else { return }
            leg += 1
            move.place(frame_.layer, rect)
            if previous?.clear != now.clear {
                frame_.layer.cornerRadius = corner
                shade.shadowOpacity = now.clear ? 0 : PictureFrame.shade
            }
            if !now.clear {
                move.place(shade, rect)
                if alone { shade.shadowPath = nil }
                else { move.set(shade, "shadowPath", UIBezierPath(roundedRect: room, cornerRadius: corner).cgPath) }
            }

            guard let scene else { return move.place(sheet, room) }
            let layout = scene.layout, k = rect.width / layout.canvas.width
            let fit = CGAffineTransform(scaleX: k, y: k)
            let center = layout.middle.applying(fit)
            // Fit the sheet once. The frame and the mat only crop the grain underneath.
            let span = PictureBoard.extent * k
            let sample = CGRect(x: center.x - span / 2, y: center.y - span / 2, width: span, height: span)
            if scene.desk != nil { move.place(wood, sample) }
            if layout.felt {
                let margin = RenderedEdge.margin
                let mat = felt.mask == nil ? room : layout.ground.insetBy(dx: -margin, dy: -margin).applying(fit)
                move.place(felt, mat)
                move.place(fibres, sample.offsetBy(dx: -mat.minX, dy: -mat.minY))
                if felt.mask != nil {
                    outline?.lay(in: CGRect(origin: .zero, size: mat.size), scale: k, mask: true, move: move)
                    shadow?.lay(in: mat, scale: k, move: move)
                }
            }
            if scene.marked { move.place(mark, layout.mark.applying(fit)) }

            let paper = CGRect(origin: .zero, size: layout.size).insetBy(dx: -scene.apron, dy: -scene.apron)
            if let player = scene.player {
                if player.lies(in: self, number: number) {
                    if player.sheet.superview !== writing {
                        player.sheet.layer.removeAllAnimations()
                        player.effect.layer.removeAllAnimations()
                        writing.addSubview(player.sheet)
                        writing.addSubview(player.effect)
                    }
                    play(player, scene, in: now.room)
                    move.set(writing.layer, "position", center)
                    move.set(writing.layer, "transform.scale", k)
                    let frame = paper.offsetBy(dx: -layout.size.width / 2, dy: -layout.size.height / 2)
                    if player.sheet.frame != frame { player.sheet.frame = frame }
                }
            } else {
                move.place(sheet, paper.offsetBy(dx: layout.middle.x - layout.size.width / 2,
                                                 dy: layout.middle.y - layout.size.height / 2).applying(fit))
            }

            guard let things = scene.things else { return }
            if let side, trays[side] == nil {
                let tray = Tray(side: side, things: things, material: TrayMaterial.find(now.trayID, dark: scene.scheme == .dark))
                trays[side] = tray
                rest.addSublayer(tray.layer)
                if move.animated, let previous, let before {
                    tray.lay(side, things: things, in: before.layout, width: previous.rect.width, move: Move(animated: false))
                }
            }
            // Keep the departing tray available for a reversal until its last move lands.
            if trays.keys.contains(where: { $0 != side }) {
                let mine = leg
                let remove = { [weak self] in
                    guard let self, self.leg == mine else { return }
                    for edge in self.trays.keys where edge != side {
                        self.trays.removeValue(forKey: edge)?.layer.removeFromSuperlayer()
                    }
                }
                if move.animated { CATransaction.setCompletionBlock(remove) } else { remove() }
            }
            for (edge, tray) in trays {
                tray.lay(edge, things: things, in: layout, width: rect.width, move: move)
            }
        }

        private func prepare(_ scene: PreviewScene, feltID: String) {
            let size = CGSize(width: PictureBoard.extent, height: PictureBoard.extent), scheme = scene.scheme
            let scale = 1620 / PictureBoard.extent
            if let desk = scene.desk {
                ExportScene.ready(desk, size, scale)
                PictureBoard.draw(WoodSurface(material: desk).environment(\.displayScale, scale),
                                  size: size, scheme: scheme, scale: scale, on: wood)
            } else {
                wood.contents = nil
            }
            if scene.layout.felt {
                let color = FeltColor.find(feltID, dark: scheme == .dark)
                PictureBoard.draw(FeltFill(color: color.rgb), size: size, scheme: scheme, scale: scale, on: fibres)
            } else {
                fibres.contents = nil
            }
            let bordered = scene.layout.felt && scene.desk != nil
            if bordered, outline == nil, let mask = UIImage(named: "Felt-mask")?.cgImage, let shade = UIImage(named: "Felt-shade")?.cgImage {
                outline = Border(mask)
                let edge = Border(shade)
                shadow = edge
                frame_.layer.insertSublayer(edge.layer, above: felt)
            }
            felt.mask = bordered ? outline?.layer : nil
            shadow?.layer.isHidden = !bordered
            mark.contents = ExportScene.markGround(felt: scene.layout.felt, desk: scene.desk, feltID: feltID, scheme: scheme)
                .flatMap { ExportMark.pressed($0, width: 360) }
        }

        /// Metal keeps one coordinate system through a ratio change, even if its next drawable
        /// is a frame late. The automatic crop is the largest the sheet will be on screen.
        private func play(_ player: ReplayPlayer, _ scene: PreviewScene, in room: CGSize) {
            let layout = scene.layout
            let base = scene.base
            let pixels = PreviewScene.fitted(base.canvas, in: room).width / base.canvas.width * traitCollection.displayScale
            let area = scene.effectArea ?? base.crop
            if player.effect.frame != area { player.effect.frame = area }
            let place = SIMD4(Float((-area.minX - layout.size.width / 2) / area.width),
                              Float((-area.minY - layout.size.height / 2) / area.height),
                              Float(layout.size.width / area.width), Float(layout.size.height / area.height))
            let scale = CGAffineTransform(scaleX: pixels, y: pixels)
            player.fit(sheet: layout.size.applying(scale), picture: area.size.applying(scale), place: place, inFrame: layout.place)
        }

        private func effects(_ now: PictureBoard, move: Move, relayout: Bool) {
            var plain = now.motion
            plain?.sheet = .zero
            plain?.canvas = .zero
            plain?.snow = nil
            let firstLight = lit?.motion?.light != true
            if lit == nil || lit?.motion != plain || lit?.paused != now.paused {
                lit = (plain, now.paused)
                light.rootView = LightPane(motion: plain, began: began, paused: now.paused)
                light.view.isHidden = plain?.light != true
            }
            if plain?.light == true, firstLight || relayout {
                let room = now.rect.size, length = max(now.room.width, now.room.height)
                let resize = firstLight ? Move(animated: false) : move
                if light.view.bounds.width != length {
                    light.view.bounds = CGRect(x: 0, y: 0, width: length, height: length)
                }
                resize.set(light.view.layer, "position", CGPoint(x: room.width / 2, y: room.height / 2))
                resize.set(light.view.layer, "transform.scale", max(room.width, room.height) / length)
            }
            let flakes = now.motion?.snow == nil ? nil : now.motion
            guard flakes != nil || snowed?.motion != nil else { return }
            if snowed?.motion != flakes || (flakes != nil && (snowed?.paused != now.paused || snowed?.end != now.rect.size)) {
                snowed = (flakes, now.paused, now.rect.size)
                snow.rootView = SnowPane(motion: flakes, size: now.rect.size, began: began, paused: now.paused)
            }
            let appearing = snow.view.isHidden
            snow.view.isHidden = flakes == nil
            guard flakes != nil, appearing || relayout else { return }
            let layer = snow.view.layer
            let start = (layer.presentation() ?? layer).frame.size
            snow.view.bounds = CGRect(origin: .zero, size: now.rect.size)
            snow.view.center = .zero
            let resize = appearing ? Move(animated: false) : move
            resize.set(layer, "transform.scale.x", 1, from: start.width / now.rect.width)
            resize.set(layer, "transform.scale.y", 1, from: start.height / now.rect.height)
        }
    }
}

#if DEBUG
/// Launch with -shareLayoutProbe and open any picture or replay. Checks the real export geometry,
/// including short trays, the change in brush count, and the padding on the preview images.
private extension PictureBoard.Board {
    static func probe() {
        func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.00001 }
        let room = CGSize(width: 350, height: 280)
        var layouts = 0, trays = 0
        let sides: [TraySide?] = [nil, .bottom, .top, .right, .left]
        for pixels in [CGSize(width: 4800, height: 6000), CGSize(width: 10, height: 300), CGSize(width: 300, height: 10)] {
            for (felt, desk) in [(true, true), (false, true), (true, false)] {
                for side in sides {
                    for ratio in ShareRatio.allCases {
                        let layout = ExportScene.layout(pixels: pixels, felt: felt, desk: desk, tray: side, ratio: ratio.value)
                        let base = ExportScene.layout(pixels: pixels, felt: felt, desk: desk, tray: side, ratio: nil)
                        precondition(near(base.withRatio(ratio).scale, layout.scale))
                        let extent = PictureBoard.extent
                        precondition(CGRect(x: -extent / 2, y: -extent / 2, width: extent, height: extent).contains(layout.crop))
                        let frame = PreviewScene.fitted(layout.canvas, in: room)
                        if let ratio = ratio.value { precondition(near(frame.width / frame.height, ratio)) }
                        precondition(near(frame.midX, room.width / 2) && near(frame.midY, room.height / 2))
                        precondition(near(frame.width, room.width) || near(frame.height, room.height))
                        precondition(near(layout.middle.x, layout.ground.midX) && near(layout.middle.y, layout.ground.midY))
                        precondition(layout.size.width <= layout.ground.width && layout.size.height <= layout.ground.height)
                        precondition(layout.effectArea.insetBy(dx: -0.001, dy: -0.001).contains(layout.crop))
                        layouts += 1
                        if let (edge, size) = layout.tray {
                            let tray = edge.rect(size, in: layout.canvas, margin: layout.margin)
                            precondition(!tray.intersects(layout.ground.insetBy(dx: 0.001, dy: 0.001)))
                        }
                    }
                }
            }
        }

        typealias Item = ExportTray.Item
        let dishes: [Item] = [.ink, .water]
        for upright in [false, true] {
            func pieces(_ length: CGFloat, _ available: [Item], _ current: Int) -> [ExportTray.Piece] {
                let cross = ExportTray.thickness(length, upright: upright)
                let size = upright ? CGSize(width: cross, height: length) : CGSize(width: length, height: cross)
                return ExportTray.layout(size, upright: upright, dishes: available, current: current)
            }
            let source = Dictionary(uniqueKeysWithValues: pieces(1200, dishes, 0).map { ($0.id, $0.rect.size) })
            for current in BrushKind.presets.indices {
                for available in [dishes, [.ink], [.water], []] {
                    let threshold = CGFloat(318 - (2 - available.count) * 72)
                    for (a, b) in zip(pieces(threshold - 0.001, available, current), pieces(threshold, available, current)) {
                        precondition(a.id == b.id && abs(a.rect.width - b.rect.width) < 0.01 && abs(a.rect.height - b.rect.height) < 0.01)
                        precondition(abs(a.center.x - b.center.x) < 0.01 && abs(a.center.y - b.center.y) < 0.01)
                    }
                    for length: CGFloat in [1200, 412, 318, 740, 122, 30, 2300] {
                        let items = pieces(length, available, current)
                        let visible = items.filter { !$0.rect.isEmpty }
                        let ids = Set(visible.map(\.id))
                        precondition(ids.count == visible.count && ids.contains(.brush(current)))
                        precondition(items.count == source.count - dishes.count + available.count)
                        if length >= 1200 || length <= 412 && available == dishes {
                            precondition(ids.contains(.paper) == (length >= 1200))
                        }
                        if upright && length == 412 && available.isEmpty { precondition(ids.contains(.paper)) }
                        if length <= 122 {
                            let cross = ExportTray.thickness(length, upright: upright)
                            let size = upright ? CGSize(width: cross, height: length) : CGSize(width: length, height: cross)
                            let inset = (TraySurface.rim + 1 / 3) * ExportTray.rimScale(size)
                            let well = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
                            for (i, item) in visible.enumerated() {
                                let shown = item.rect.intersection(well)
                                precondition(!shown.isEmpty)
                                precondition(near(upright ? shown.height : shown.width, upright ? item.rect.height : item.rect.width))
                                if length == 30 || dishes.contains(item.id) { precondition(well.contains(item.rect)) }
                                precondition(!visible.dropFirst(i + 1).contains { item.rect.intersects($0.rect) })
                            }
                        }
                        for id in dishes { precondition(ids.contains(id) == available.contains(id)) }
                        for item in items {
                            let rect = item.rect, base = source[item.id]!
                            let image = item.padded(16, source: base)
                            precondition(near(rect.width, image.width * base.width / (base.width + 32)))
                            precondition(near(rect.height, image.height * base.height / (base.height + 32)))
                            if dishes.contains(item.id) { precondition(rect.width == rect.height) }
                            if item.id == .seal {
                                precondition(near(upright ? rect.width : rect.height, 30 * 1.24 * item.scale * 572 / 252))
                            }
                        }
                        trays += 1
                    }
                }
            }
        }
        print("SHARELAYOUT PASS \(layouts) canvas layouts, \(trays) tray layouts")
    }
}
#endif

/// Only the picture, its dial and the GIF readout subscribe. Export takes a fresh
/// reading of the same setting without making either page depend on the dial.
struct RatioSetting {
    let key: String
    init(welcome: Bool = false) { key = welcome ? "welcome.shareRatio" : "shareRatio" }

    var current: ShareRatio { ShareRatio(stored: UserDefaults.standard.string(forKey: key)) }
}

struct WithRatio<Content: View>: View {
    @AppStorage private var stored: String
    let content: (Binding<ShareRatio>) -> Content

    init(setting: RatioSetting, content: @escaping (Binding<ShareRatio>) -> Content) {
        _stored = AppStorage(wrappedValue: "", setting.key)
        self.content = content
    }

    private var shaped: Binding<ShareRatio> {
        Binding(get: { ShareRatio(stored: stored) }, set: { stored = $0.key })
    }

    var body: some View { content(shaped) }
}

/// The shapes a picture can be given once there is felt or desk round the sheet to fill them: as
/// wide to as tall.
enum ShareRatio: Int, DialGroup {
    case automatic, square, threeFour, fourThree, nineSixteen, sixteenNine

    init(stored: String?) { self = Self.allCases.first { $0.key == stored } ?? .automatic }

    /// What it is kept as.
    var key: String { self == .automatic ? "" : name }
    var name: String {
        switch self {
        case .automatic: localized("自动")
        case .square: "1:1"
        case .threeFour: "3:4"
        case .fourThree: "4:3"
        case .nineSixteen: "9:16"
        case .sixteenNine: "16:9"
        }
    }
    /// Nil for as the sheet itself is.
    var value: Double? {
        switch self {
        case .automatic: nil
        case .square: 1
        case .threeFour: 3.0 / 4
        case .fourThree: 4.0 / 3
        case .nineSixteen: 9.0 / 16
        case .sixteenNine: 16.0 / 9
        }
    }
}

/// A group of the page's settings, on a card.
struct ShareCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .font(.system(size: 15))
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// Squares in a row from one edge to the other, all of a size: as large as there is room for up
/// to `most`, and what is left over goes evenly between them.
struct SquareRow: Layout {
    var most: CGFloat = 60
    var gap: CGFloat = 8

    private func side(_ width: CGFloat, _ count: Int) -> CGFloat {
        max(0, min(most, (width - gap * CGFloat(count - 1)) / CGFloat(max(1, count))))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let count = subviews.count, all = most * CGFloat(count) + gap * CGFloat(max(0, count - 1))
        let width = proposal.width.map { $0.isFinite ? $0 : all } ?? all
        return CGSize(width: width, height: side(width, count))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let count = subviews.count, side = side(bounds.width, count)
        let step = count > 1 ? (bounds.width - side) / CGFloat(count - 1) : 0
        for (i, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + step * CGFloat(i), y: bounds.minY), proposal: ProposedViewSize(width: side, height: side))
        }
    }
}

/// One thing that can be in the picture or left out of it: an icon, filled in while it is in.
struct ShareSwitch: View {
    let icon: Icon
    let name: LocalizedStringKey
    @Binding var on: Bool

    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    init(_ name: LocalizedStringKey, icon: Icon, on: Binding<Bool>) {
        self.name = name
        self.icon = icon
        _on = on
    }

    var body: some View {
        Button { on.toggle() } label: {
            // On, it lies on the colour of the text: black, or in the dark white.
            IconView(icon, size: 26, carved: on ? (scheme == .dark ? .glass : .ink) : nil)
                // The tile alone goes faint when it is out of use, or the icon is lost on it.
                .environment(\.isEnabled, on || enabled)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.primary.opacity(!on ? 0.06 : enabled ? 0.88 : 0.3), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .sensoryFeedback(.selection, trigger: on)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? [.isToggle, .isSelected] : .isToggle)
    }
}
