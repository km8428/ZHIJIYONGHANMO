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
    /// The picture on its way from one shape to another.
    var change: ShapeChange?
    /// What goes on in the picture, where it is to be shared as a clip.
    var motion: ClipMotion?
    /// The sheet as it is written again, over a picture without it.
    var live: LiveSheet?
    /// The bar under the picture that plays it.
    var transport: ReplayBar?
    /// The picture's shape, turned through under it, where it can be given one.
    var ratio: Binding<ShareRatio>?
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
        ZStack {
            if let preview {
                PictureScene(preview: preview, clear: clear, change: change, motion: motion, live: live, paused: working || step?.up == false)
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

/// The sheet of a playback, for the picture to be laid out about.
struct LiveSheet {
    let player: ReplayPlayer
    let layout: ExportScene.Layout
    /// How far past the sheet its edge and shadow go, in the scene's points.
    let apron: CGFloat
}

/// The picture as it goes from one shape to another: what is round the sheet grows or draws in,
/// and the sheet stays whole in the middle of it.
struct ShapeChange {
    struct Tray {
        /// With the shade round it.
        let picture: UIImage
        let side: TraySide
        let size: CGSize
        /// How far in from the picture's edges it lies.
        let margin: CGFloat
    }
    /// What is round the sheet, without it and unlit, how large that is in the scene, and where in
    /// it the middle of the sheet lies.
    struct Side {
        let ground: UIImage
        let canvas: CGSize
        let middle: CGPoint
        var tray: Tray?
    }
    let from: Side, to: Side
    /// How large it is as it sets out, and where the sheet is: not as in `from`, if that was itself
    /// on its way.
    let start: (canvas: CGSize, middle: CGPoint)
    /// The sheet, and its size in the scene.
    let picture: UIImage
    let sheet: CGSize
    /// How far past the sheet its picture goes, where its shadow is in it already.
    var apron: CGFloat = 0
    let clock = Clock()

    static let seconds = 0.45

    /// Runs from the first frame drawn, which waits for the new picture to be handed to the
    /// screen, and goes on a frame at a time: one that comes late is not skipped over.
    final class Clock {
        private var last: Date?
        private(set) var gone = 0.0
        var over: Bool { gone >= ShapeChange.seconds }
        func run(to date: Date) {
            if let last { gone += min(1.0 / 30, max(0, date.timeIntervalSince(last))) }
            last = max(date, last ?? date)
        }
    }

    /// How far along it is, setting out gently and slowing toward the end.
    func part(at date: Date) -> CGFloat {
        clock.run(to: date)
        let t = min(1, clock.gone / Self.seconds)
        return t * t * (3 - 2 * t)
    }
    func size(part t: CGFloat) -> CGSize {
        CGSize(width: start.canvas.width + (to.canvas.width - start.canvas.width) * t,
               height: start.canvas.height + (to.canvas.height - start.canvas.height) * t)
    }
    func middle(part t: CGFloat) -> CGPoint {
        CGPoint(x: start.middle.x + (to.middle.x - start.middle.x) * t, y: start.middle.y + (to.middle.y - start.middle.y) * t)
    }
    func size(at date: Date) -> CGSize { size(part: part(at: date)) }
    func middle(at date: Date) -> CGPoint { middle(part: part(at: date)) }
}

/// The picture in all the room there is for it, still or on its way from one shape to another.
/// Where it lies in that room is all that changes from frame to frame.
private struct PictureScene: View {
    let preview: UIImage
    let clear: Bool
    let change: ShapeChange?
    let motion: ClipMotion?
    let live: LiveSheet?
    let paused: Bool

    /// As large as fits, in the middle.
    private static func fitted(_ size: CGSize, in room: CGSize) -> CGRect {
        let k = min(room.width / max(1, size.width), room.height / max(1, size.height))
        let own = CGSize(width: size.width * k, height: size.height * k)
        return CGRect(x: (room.width - own.width) / 2, y: (room.height - own.height) / 2, width: own.width, height: own.height)
    }

    var body: some View {
        GeometryReader { room in
            TimelineView(.animation(paused: change == nil)) { time in
                let part = change?.part(at: time.date) ?? 1
                let rect = Self.fitted(change?.size(part: part) ?? preview.size, in: room.size)
                let end = change.map { Self.fitted($0.to.canvas, in: room.size).size } ?? rect.size
                PictureBoard(preview: preview, clear: clear, change: change, part: part, rect: rect, end: end, motion: motion, live: live, paused: paused)
                    .background(alignment: .topLeading) {
                        if clear, change == nil {
                            Checkerboard()
                                .frame(width: rect.width, height: rect.height)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .offset(x: rect.minX, y: rect.minY)
                        }
                    }
            }
        }
    }
}

/// The picture as layers, and none of it drawn anew from frame to frame: each piece is a picture
/// made beforehand that is only moved, cut and scaled, which is no work of the app's at all. A
/// picture that is drawn on anew at every size takes more than a frame to get what it draws on.
///
/// On its way to another shape, what is round the sheet is cut in four, and its corners go with
/// the corners of the frame: the felt's edge and the desk round it travel whole. Where one is too
/// small to reach the middle the other is there, and what is cut out of the middle lies under the
/// sheet. The light and the snow go over all of it, each drawn at one size and fitted to it.
private struct PictureBoard: UIViewRepresentable {
    let preview: UIImage
    let clear: Bool
    let change: ShapeChange?
    let part: CGFloat
    let rect: CGRect
    /// How large the picture is once it has the shape it is on its way to.
    let end: CGSize
    let motion: ClipMotion?
    let live: LiveSheet?
    let paused: Bool

    func makeUIView(context: Context) -> Board { Board() }
    func updateUIView(_ board: Board, context: Context) { board.show(self) }

    final class Board: UIView {
        /// The shadow under the picture, and the picture, which cuts its corners.
        private let shade = CALayer(), frame_ = UIView()
        /// What throws that shadow where it is not all of the frame: it has the picture's corners
        /// too, or its own would show past them.
        private let thrower = CALayer()
        private let still = CALayer(), pieces = CALayer(), cut = CALayer()
        /// The four corners of what it goes from, of what it goes to, and of the first again, to
        /// go over gently: the felt's fibres lie otherwise in the one than in the other.
        private var from: [CALayer] = [], to: [CALayer] = [], over: [CALayer] = []
        private let sheet = CALayer(), old = CALayer(), new = CALayer()
        private let light = UIHostingController(rootView: LightPane(motion: nil, began: Date(), paused: true))
        private let snow = UIHostingController(rootView: SnowPane(motion: nil, size: .zero, began: Date(), paused: true))
        private let began = Date()
        private static var made = 0
        private let number: Int
        /// What the light and the snow were last made for: the light goes by none of the sizes.
        private var lit: (motion: ClipMotion?, paused: Bool)?
        private var snowed: (motion: ClipMotion?, paused: Bool, end: CGSize)?
        private var going: ShapeChange.Clock?

        init() {
            Self.made += 1
            number = Self.made
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            shade.shadowColor = UIColor.black.cgColor
            shade.shadowRadius = PictureFrame.blur
            shade.shadowOffset = CGSize(width: 0, height: PictureFrame.drop)
            thrower.masksToBounds = true
            shade.addSublayer(thrower)
            layer.addSublayer(shade)
            frame_.clipsToBounds = true
            frame_.backgroundColor = .clear
            addSubview(frame_)
            frame_.layer.addSublayer(still)
            frame_.layer.addSublayer(pieces)
            sheet.shadowColor = UIColor.black.cgColor
            for host in [snow, light] as [UIViewController] {
                host.view.backgroundColor = .clear
                host.view.isUserInteractionEnabled = false
                frame_.addSubview(host.view)
            }
            snow.safeAreaRegions = []
            light.safeAreaRegions = []
            snow.view.layer.anchorPoint = .zero
        }

        required init?(coder: NSCoder) { nil }

        func show(_ now: PictureBoard) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            let rect = now.rect, room = CGRect(origin: .zero, size: rect.size)
            let corner = now.clear ? 8 : PictureFrame.corner
            // A sheet by itself in the light, and not all of the picture need be sheet: what is
            // not is not lit, and throws no shadow.
            let alone = now.change == nil && now.motion?.alone == true
            frame_.bounds = room
            frame_.center = CGPoint(x: rect.midX, y: rect.midY)
            frame_.layer.cornerRadius = corner
            if alone {
                cut.contents = now.preview.cgImage
                cut.frame = room
                if frame_.layer.mask !== cut { frame_.layer.mask = cut }
            } else if frame_.layer.mask != nil {
                frame_.layer.mask = nil
            }
            shade.frame = rect
            shade.shadowOpacity = now.clear ? 0 : PictureFrame.shade
            thrower.contents = alone ? now.preview.cgImage : nil
            // A hair smaller, for none of it to show along the edge.
            thrower.frame = room.insetBy(dx: 0.5, dy: 0.5)
            thrower.cornerRadius = corner
            shade.shadowPath = alone ? nil : UIBezierPath(roundedRect: room, cornerRadius: corner).cgPath

            // What goes over it, each made once and from then on only told what has changed.
            var plain = now.motion
            plain?.sheet = .zero
            plain?.canvas = .zero
            plain?.snow = nil
            if lit == nil || lit?.motion != plain || lit?.paused != now.paused {
                lit = (plain, now.paused)
                light.rootView = LightPane(motion: plain, began: began, paused: now.paused)
                light.view.isHidden = plain?.light != true
            }
            if snowed == nil || snowed?.motion != now.motion || snowed?.paused != now.paused || snowed?.end != now.end {
                snowed = (now.motion, now.paused, now.end)
                snow.rootView = SnowPane(motion: now.motion, size: now.end, began: began, paused: now.paused)
                snow.view.isHidden = now.motion?.snow == nil
            }
            layLight(over: room)
            snow.view.bounds = CGRect(origin: .zero, size: now.end)
            snow.view.center = .zero
            snow.view.transform = CGAffineTransform(scaleX: rect.width / max(1, now.end.width), y: rect.height / max(1, now.end.height))

            if let live = now.live { lay(live, now) }
            sheet.isHidden = now.live != nil

            guard let change = now.change else {
                if going != nil {
                    going = nil
                    pieces.sublayers?.forEach { $0.removeFromSuperlayer() }
                }
                pieces.isHidden = true
                still.isHidden = false
                still.contents = now.preview.cgImage
                still.frame = room
                return
            }
            if going !== change.clock {
                going = change.clock
                build(change)
            }
            still.isHidden = true
            pieces.isHidden = false
            pieces.frame = room
            lay(change, part: now.part, across: rect.width)
        }

        /// The light is made as large as the board, which may only be known once it is laid out:
        /// `show` can come before that, and not again after.
        override func layoutSubviews() {
            super.layoutSubviews()
            layLight(over: frame_.bounds)
        }

        private func layLight(over room: CGRect) {
            let side = max(1, bounds.width, bounds.height), long = max(room.width, room.height)
            light.view.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            light.view.center = CGPoint(x: room.midX, y: room.midY)
            light.view.transform = CGAffineTransform(scaleX: long / side, y: long / side)
        }

        /// The sheet that is being written on, and the snow, over what does not move and under the light.
        private func lay(_ live: LiveSheet, _ now: PictureBoard) {
            let player = live.player, layout = live.layout
            guard player.lies(in: self, number: number) else { return }
            if player.sheet.superview !== frame_ {
                // Told by the views they lie under: at the foot of them all they would be under the
                // layers of the picture too.
                frame_.insertSubview(player.sheet, belowSubview: snow.view)
                frame_.insertSubview(player.effect, belowSubview: snow.view)
            }
            let size = now.change?.size(part: now.part) ?? layout.canvas, middle = now.change?.middle(part: now.part) ?? layout.middle
            let k = now.rect.width / max(1, size.width)
            player.sheet.frame = CGRect(x: (middle.x - layout.size.width / 2) * k, y: (middle.y - layout.size.height / 2) * k,
                                        width: layout.size.width * k, height: layout.size.height * k).insetBy(dx: -live.apron * k, dy: -live.apron * k)
            player.effect.frame = CGRect(origin: .zero, size: now.rect.size)
            let own = now.end.width / max(1, layout.canvas.width) * traitCollection.displayScale
            player.fit(sheet: CGSize(width: layout.size.width * own, height: layout.size.height * own),
                       picture: CGSize(width: layout.canvas.width * own, height: layout.canvas.height * own), place: layout.place)
        }

        private func build(_ change: ShapeChange) {
            pieces.sublayers?.forEach { $0.removeFromSuperlayer() }
            func four(_ picture: UIImage) -> [CALayer] {
                (0..<4).map { _ in
                    let part = CALayer()
                    part.contents = picture.cgImage
                    pieces.addSublayer(part)
                    return part
                }
            }
            from = four(change.from.ground)
            to = four(change.to.ground)
            over = four(change.from.ground)
            sheet.contents = change.picture.cgImage
            old.contents = change.from.tray?.picture.cgImage
            new.contents = change.to.tray?.picture.cgImage
            [sheet, old, new].forEach { pieces.addSublayer($0) }
        }

        private func lay(_ change: ShapeChange, part: CGFloat, across width: CGFloat) {
            let size = change.size(part: part), middle = change.middle(part: part)
            let k = width / max(1, size.width)
            corners(from, change.from, in: size, about: middle, k)
            corners(to, change.to, in: size, about: middle, k)
            corners(over, change.from, in: size, about: middle, k)
            over.forEach { $0.opacity = Float(1 - part) }
            sheet.frame = CGRect(x: (middle.x - change.sheet.width / 2) * k, y: (middle.y - change.sheet.height / 2) * k,
                                 width: change.sheet.width * k, height: change.sheet.height * k).insetBy(dx: -change.apron * k, dy: -change.apron * k)
            sheet.shadowOpacity = change.apron > 0 ? 0 : 0.3
            sheet.shadowRadius = 5 * k
            sheet.shadowOffset = CGSize(width: 0, height: 3 * k)
            // A tray that stays where it is grows with its side, the one going over into the
            // other; one put elsewhere goes out over its edge, and comes in over the new one.
            let stays = change.from.tray?.side == change.to.tray?.side
            if let tray = change.from.tray {
                old.frame = Self.place(tray, in: size, out: stays ? 0 : part, k)
                old.opacity = Float(stays ? min(1, 2 - 2 * part) : 1)
            }
            if let tray = change.to.tray {
                new.frame = Self.place(tray, in: size, out: stays ? 0 : 1 - part, k)
                new.opacity = Float(stays ? min(1, 2 * part) : 1)
            }
        }

        private static func place(_ tray: ShapeChange.Tray, in size: CGSize, out: CGFloat, _ k: CGFloat) -> CGRect {
            let grown = tray.side.upright ? (size.height - 2 * tray.margin) / tray.size.height : (size.width - 2 * tray.margin) / tray.size.width
            let own = CGSize(width: tray.size.width * grown, height: tray.size.height * grown), shade = ExportScene.shade * grown
            var rect = tray.side.rect(own, in: size, margin: tray.margin)
            let away = (tray.side.upright ? own.width : own.height) + shade + tray.margin
            switch tray.side {
            case .top: rect.origin.y -= away * out
            case .bottom: rect.origin.y += away * out
            case .left: rect.origin.x -= away * out
            case .right: rect.origin.x += away * out
            }
            rect = rect.insetBy(dx: -shade, dy: -shade)
            return CGRect(x: rect.minX * k, y: rect.minY * k, width: rect.width * k, height: rect.height * k)
        }

        /// Each layer shows the corner of `own` that goes with it, no further than the middle
        /// is from that corner as the frame now is: a part of the one picture, and no copy.
        private func corners(_ layers: [CALayer], _ own: ShapeChange.Side, in size: CGSize, about middle: CGPoint, _ k: CGFloat) {
            for (i, layer) in layers.enumerated() {
                let right = i >= 2, low = i % 2 == 1
                // A little past the middle, for no seam to show there.
                let w = max(0, min(right ? own.canvas.width - own.middle.x : own.middle.x, right ? size.width - middle.x : middle.x) + 0.5)
                let h = max(0, min(low ? own.canvas.height - own.middle.y : own.middle.y, low ? size.height - middle.y : middle.y) + 0.5)
                layer.contentsRect = CGRect(x: right ? 1 - w / own.canvas.width : 0, y: low ? 1 - h / own.canvas.height : 0,
                                            width: w / own.canvas.width, height: h / own.canvas.height)
                layer.frame = CGRect(x: (right ? size.width - w : 0) * k, y: (low ? size.height - h : 0) * k, width: w * k, height: h * k)
            }
        }
    }
}

/// The shapes a picture can be given once there is felt or desk round the sheet to fill them: as
/// wide to as tall.
enum ShareRatio: Int, DialGroup {
    case automatic, square, threeFour, fourThree, nineSixteen, sixteenNine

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
