import Metal
import QuartzCore
import SwiftUI
import UIKit

/// The groups the desk's looks are chosen in, one shown at a time.
enum DeskGroup: Int, CaseIterable, Identifiable {
    case desk, felt, tray, dishes
    var id: Int { rawValue }

    var name: String {
        switch self {
        case .desk: localized("桌面")
        case .felt: localized("毛毡")
        case .tray: localized("托盘")
        case .dishes: localized("盘")
        }
    }
}

/// Cached layout measurements and localized labels for `GroupDial`, computed once per locale
/// rather than re-measured via CoreText on every frame.
private struct DialMetrics: Equatable {
    let localeID: String
    let names: [String]
    let pitch: CGFloat
    let menuSize: CGSize

    func dialSize(upright: Bool) -> CGSize {
        let length = pitch * 2.8
        return upright
            ? CGSize(width: GroupDial.thickness, height: length)
            : CGSize(width: length, height: GroupDial.thickness)
    }

    @MainActor private static var cached: DialMetrics?

    @MainActor static func current() -> DialMetrics {
        let id = Locale.current.identifier
        if let cached, cached.localeID == id { return cached }
        let made = build(localeID: id)
        cached = made
        return made
    }

    static func build(localeID: String = Locale.current.identifier) -> DialMetrics {
        let names = DeskGroup.allCases.map(\.name)
        func widest(_ size: CGFloat) -> CGFloat {
            let font = UIFont.systemFont(ofSize: size, weight: .semibold)
            return names.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        }
        let pitch = min(124, max(66, widest(15) + 38))
        let menuSize = CGSize(
            width: max(148, widest(17) + 76),
            height: CGFloat(names.count) * GroupDial.rowHeight + 2 * GroupDial.menuMargin
        )
        return DialMetrics(localeID: localeID, names: names, pitch: pitch, menuSize: menuSize)
    }
}

/// Shared Metal pipeline and pre-rasterized glyph strip for `GroupDial`, avoiding SwiftUI
/// `layerEffect`, `compositingGroup`, and gradient mask offscreen passes on every frame.
private final class DialGPU {
    static let shared = DialGPU()

    struct Uniforms {
        var size: SIMD2<Float>
        var beadSize: SIMD2<Float>
        var scale: Float
        var pitch: Float
        var thickness: Float
        var position: Float
        var ink: Float
        var ground: Float
        var count: Int32
        var upright: Int32
    }

    let device: MTLDevice?
    let queue: MTLCommandQueue?
    let pipeline: MTLRenderPipelineState?

    private let lock = NSLock()
    private var atlases: [String: MTLTexture] = [:]

    var available: Bool { device != nil && queue != nil && pipeline != nil }

    private init() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let vert = library.makeFunction(name: "surfaceVertex"),
              let frag = library.makeFunction(name: "dialTrackFragment") else {
            self.device = nil
            self.queue = nil
            self.pipeline = nil
            return
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vert
        desc.fragmentFunction = frag
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        desc.colorAttachments[0].isBlendingEnabled = false
        self.device = device
        self.queue = queue
        self.pipeline = try? device.makeRenderPipelineState(descriptor: desc)
    }

    func atlas(names: [String], pitch: CGFloat, scale: CGFloat) -> MTLTexture? {
        guard let device, scale > 0, !names.isEmpty else { return nil }
        let key = "\(names.joined(separator: "\u{1F}"))@\(Int((pitch * 10).rounded()))@\(Int((scale * 100).rounded()))"
        lock.lock()
        if let hit = atlases[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()

        let thickness = GroupDial.thickness
        let totalW = pitch * CGFloat(names.count)
        let pw = max(1, Int((totalW * scale).rounded()))
        let ph = max(1, Int((thickness * scale).rounded()))
        let bytesPerRow = pw * 4
        guard let data = NSMutableData(length: bytesPerRow * ph),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: data.mutableBytes,
                  width: pw,
                  height: ph,
                  bitsPerComponent: 8,
                  bytesPerRow: bytesPerRow,
                  space: space,
                  bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
              ) else { return nil }

        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: scale, y: -scale)

        let maxTextW = pitch - 28
        let baseFont = UIFont.systemFont(ofSize: 15, weight: .semibold)

        UIGraphicsPushContext(ctx)
        for (i, name) in names.enumerated() {
            let ns = name as NSString
            var font = baseFont
            var measured = ns.size(withAttributes: [.font: font])
            if measured.width > maxTextW, measured.width > 0 {
                let factor = max(0.6, maxTextW / measured.width)
                font = UIFont.systemFont(ofSize: 15 * factor, weight: .semibold)
                measured = ns.size(withAttributes: [.font: font])
            }
            let origin = CGPoint(
                x: (CGFloat(i) + 0.5) * pitch - measured.width * 0.5,
                y: (thickness - measured.height) * 0.5
            )
            ns.draw(at: origin, withAttributes: [.font: font, .foregroundColor: UIColor.white])
        }
        UIGraphicsPopContext()

        let texDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pw, height: ph, mipmapped: false)
        texDesc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: texDesc) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, pw, ph), mipmapLevel: 0, withBytes: data.bytes, bytesPerRow: bytesPerRow)

        lock.lock()
        atlases[key] = tex
        lock.unlock()
        return tex
    }
}

/// A capsule of glass, as the tabs are, that turns from one group to the next: the names slide
/// along it, the one in its middle, under a bead of clear glass, chosen, and fade out toward its ends.
/// Held down, it grows where it stands into a menu of them all, and the finger that held it
/// slides on to the one it wants. Let go where it was held, the menu stays, to be tapped.
///
/// It fills the room it is given and stands at `edge` of it: at the foot, or upright at the side.
struct GroupDial: View {
    @Binding var group: DeskGroup
    var edge: Edge = .bottom

    /// Fallback state used only when shader effects are disabled (`-legacyEffects`).
    @State private var fallbackPosition: CGFloat = 0
    @State private var fallbackTurning = false

    @State private var open = false
    @State private var morphing = false
    @State private var closeToken = 0
    /// The menu's row under the finger.
    @State private var pointed: DeskGroup?
    @StateObject private var controller = DialController()
    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme

    /// How thick the capsule is: as the round buttons of the system's column are.
    static let thickness: CGFloat = 48
    fileprivate static let rowHeight: CGFloat = 44
    fileprivate static let menuMargin: CGFloat = 6
    fileprivate static let spring = Animation.spring(duration: 0.32, bounce: 0.16)
    private static let slide = Animation.spring(duration: 0.22, bounce: 0.2)

    nonisolated static func prewarm(scale: CGFloat = 3) {
        let metrics = DialMetrics.build()
        _ = DialGPU.shared.atlas(names: metrics.names, pitch: metrics.pitch, scale: scale)
    }

    private var upright: Bool { edge != .bottom }
    private var groups: [DeskGroup] { DeskGroup.allCases }
    private var useMetalTrack: Bool { Compat.shaderEffects && DialGPU.shared.available }

    var body: some View {
        let metrics = DialMetrics.current()
        let dialSize = metrics.dialSize(upright: upright)
        let size = open ? metrics.menuSize : dialSize
        let currentBead = beadSize(metrics: metrics, size: size)
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: Self.thickness / 2, style: .continuous)

        let _ = controller.bind(
            group: group,
            isOpen: open,
            upright: upright,
            metrics: metrics,
            useMetalTrack: useMetalTrack,
            onChoose: { chosen in
                if chosen != group { group = chosen }
            },
            onFallbackMove: { place, started in
                if started { fallbackTurning = true }
                fallbackPosition = place
            },
            onFallbackEnd: { item in
                fallbackTurning = false
                withAnimation(Self.spring) { fallbackPosition = CGFloat(item.rawValue) }
            },
            onHold: hold,
            onTapOpenMenu: tapOpenMenu
        )

        ZStack(alignment: upright ? .trailing : .bottom) {
            if open {
                Color.clear.contentShape(Rectangle()).onTapGesture { close() }
            }
            ZStack {
                BeadGlass(size: currentBead)
                    .frame(width: currentBead.width, height: currentBead.height)
                    .offset(y: beadDown)
                    .animation(Self.slide, value: pointed)

                if useMetalTrack {
                    DialTrackRepresentable(
                        controller: controller,
                        initialGroup: group,
                        upright: upright,
                        dark: dark,
                        scale: scale,
                        metrics: metrics
                    )
                    .frame(width: dialSize.width, height: dialSize.height)
                    .opacity(open ? 0 : 1)
                    .animation(.easeOut(duration: 0.12), value: open)
                    .allowsHitTesting(false)

                    if open || morphing {
                        ZStack {
                            if open { menu(metrics: metrics, dark: dark).transition(.opacity) }
                        }
                        .frame(width: size.width, height: size.height)
                        .compositingGroup()
                        .modifier(Lens(width: currentBead.width, height: currentBead.height, down: beadDown, ground: dark ? 0.25 : 0.92))
                        .clipShape(shape)
                        .animation(Self.slide, value: pointed)
                        .allowsHitTesting(false)
                    }
                } else {
                    ZStack {
                        if open {
                            menu(metrics: metrics, dark: dark).transition(.opacity)
                        } else {
                            fallbackNames(metrics: metrics, dark: dark).transition(.opacity)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .clipShape(shape)
                    .allowsHitTesting(false)
                }
            }
            .frame(width: size.width, height: size.height)
            // Behind them, and not on them: what is in the system's glass is made vibrant.
            .background { Color.clear.deskGlass(in: shape, interactive: false) }
            // The glass's own edge is faint over paper as light as itself, and gone in a panel that is
            // glass too.
            .overlay {
                GlassRim(shape: shape, size: size, light: dark ? 0.24 : 0.8, glow: dark ? 0.03 : 0.2)
                shape.inset(by: -0.5).strokeBorder(.black.opacity(dark ? 0.4 : 0.24), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            .overlay { DialTouch(controller: controller) }
            .accessibilityRepresentation {
                Picker("书桌", selection: $group) {
                    ForEach(groups) { Text(verbatim: metrics.names[$0.rawValue]).tag($0) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: upright ? .trailing : .bottom)
        // The names run and are dragged one way, whichever way the language does.
        .environment(\.layoutDirection, .leftToRight)
        .onAppear {
            fallbackPosition = CGFloat(group.rawValue)
            controller.snap(to: group)
        }
        .onChanged(of: group) { chosen in
            controller.syncExternalGroup(chosen)
            if !useMetalTrack, !fallbackTurning {
                withAnimation(Self.spring) { fallbackPosition = CGFloat(chosen.rawValue) }
            }
        }
    }

    // MARK: What is drawn

    /// The glass that marks the one chosen: at rest in the capsule's middle, and in the menu on
    /// its row, or on the one under the finger.
    private func beadSize(metrics: DialMetrics, size: CGSize) -> CGSize {
        if open { return CGSize(width: size.width - 2 * Self.menuMargin, height: Self.rowHeight - 2) }
        let across = Self.thickness - 6
        return upright ? CGSize(width: across, height: metrics.pitch) : CGSize(width: metrics.pitch, height: across)
    }

    /// How far below the middle it is.
    private var beadDown: CGFloat {
        open ? (CGFloat((pointed ?? group).rawValue) - CGFloat(groups.count - 1) / 2) * Self.rowHeight : 0
    }

    private func fallbackNames(metrics: DialMetrics, dark: Bool) -> some View {
        let ink: Color = dark ? .white : .black
        let pitch = metrics.pitch
        return ZStack {
            ForEach(groups) { item in
                let away = CGFloat(item.rawValue) - fallbackPosition
                Text(verbatim: metrics.names[item.rawValue])
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(ink.opacity(1 - 0.35 * min(1, abs(away))))
                    .frame(width: pitch - 28)
                    .rotationEffect(.degrees(upright ? 90 : 0))
                    .offset(x: upright ? 0 : away * pitch, y: upright ? away * pitch : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.03),
                    .init(color: .black, location: 0.32),
                    .init(color: .black, location: 0.68),
                    .init(color: .clear, location: 0.97),
                ],
                startPoint: upright ? .top : .leading,
                endPoint: upright ? .bottom : .trailing
            )
        }
    }

    private func menu(metrics: DialMetrics, dark: Bool) -> some View {
        let checkmark = IconStore.flat(.checkmark, size: 16, scale: scale)
        return VStack(spacing: 0) {
            ForEach(groups) { item in
                HStack(spacing: 10) {
                    Image(uiImage: checkmark)
                        .frame(width: 16)
                        .opacity(item == group ? 1 : 0)
                    Text(verbatim: metrics.names[item.rawValue])
                        .font(.system(size: 17, weight: item == group ? .semibold : .regular))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(height: Self.rowHeight)
            }
        }
        .padding(Self.menuMargin)
        .frame(width: metrics.menuSize.width)
        .foregroundStyle(dark ? .white : .black)
    }

    // MARK: Menu hold & tap

    private func row(at point: CGPoint, menuWidth: CGFloat) -> DeskGroup? {
        guard open, point.x > -30, point.x < menuWidth + 30 else { return nil }
        let index = Int(((point.y - Self.menuMargin) / Self.rowHeight).rounded(.down))
        return groups.indices.contains(index) ? groups[index] : nil
    }

    private func hold(_ step: DialTouch.Hold) {
        let metrics = DialMetrics.current()
        switch step {
        case .began:
            guard !open else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            controller.prepareSelectionFeedback()
            controller.snap(to: group)
            pointed = group
            morphing = true
            closeToken += 1
            withAnimation(Self.spring) { open = true }
        case .moved(let point):
            let item = row(at: point, menuWidth: metrics.menuSize.width)
            if item != pointed {
                if item != nil { controller.selectionTick() }
                pointed = item
            }
        case .ended(let slid):
            // Held and let go without a slide: the menu is left up to be tapped.
            guard slid else { pointed = nil; return }
            if let pointed {
                if pointed != group { group = pointed }
                controller.snap(to: pointed)
            }
            close()
        }
    }

    private func tapOpenMenu(_ point: CGPoint) {
        let metrics = DialMetrics.current()
        if let item = row(at: point, menuWidth: metrics.menuSize.width) {
            if item != group {
                controller.selectionTick()
                group = item
            }
            controller.snap(to: item)
        }
        close()
    }

    private func close() {
        pointed = nil
        closeToken += 1
        let mine = closeToken
        withAnimation(Self.spring, lasting: 0.36) {
            open = false
        } completion: {
            if closeToken == mine, !open { morphing = false }
        }
    }
}

// MARK: - Direct UIKit / 120Hz Metal Track

/// Coordinates UIKit gestures directly with `DialTrackView` so panning and spring settling run at
/// 120Hz without invalidating SwiftUI's `GroupDial.body` on intermediate frames.
@MainActor
private final class DialController: ObservableObject {
    weak var trackView: DialTrackView?

    private(set) var currentGroup: DeskGroup = .desk
    private(set) var isOpen = false
    private(set) var upright = false
    private(set) var metrics = DialMetrics.build()
    private var useMetalTrack = true

    private var turning = false
    private var position: CGFloat = 0
    private var targetIndex: Int = 0
    private let tick = UISelectionFeedbackGenerator()

    private var onChoose: ((DeskGroup) -> Void)?
    private var onFallbackMove: ((CGFloat, Bool) -> Void)?
    private var onFallbackEnd: ((DeskGroup) -> Void)?
    private var onHoldCallback: ((DialTouch.Hold) -> Void)?
    private var onTapOpenMenu: ((CGPoint) -> Void)?

    func bind(
        group: DeskGroup,
        isOpen: Bool,
        upright: Bool,
        metrics: DialMetrics,
        useMetalTrack: Bool,
        onChoose: @escaping (DeskGroup) -> Void,
        onFallbackMove: @escaping (CGFloat, Bool) -> Void,
        onFallbackEnd: @escaping (DeskGroup) -> Void,
        onHold: @escaping (DialTouch.Hold) -> Void,
        onTapOpenMenu: @escaping (CGPoint) -> Void
    ) {
        self.currentGroup = group
        self.isOpen = isOpen
        self.upright = upright
        self.metrics = metrics
        self.useMetalTrack = useMetalTrack
        self.onChoose = onChoose
        self.onFallbackMove = onFallbackMove
        self.onFallbackEnd = onFallbackEnd
        self.onHoldCallback = onHold
        self.onTapOpenMenu = onTapOpenMenu
    }

    func prepareSelectionFeedback() { tick.prepare() }
    func selectionTick() { tick.selectionChanged() }

    private func nearest(_ place: CGFloat) -> DeskGroup {
        let all = DeskGroup.allCases
        return all[min(max(Int(place.rounded()), 0), all.count - 1)]
    }

    private func choose(_ item: DeskGroup) {
        guard item != currentGroup else { return }
        currentGroup = item
        tick.selectionChanged()
        onChoose?(item)
    }

    func snap(to item: DeskGroup) {
        turning = false
        position = CGFloat(item.rawValue)
        targetIndex = item.rawValue
        trackView?.snap(to: position)
    }

    func syncExternalGroup(_ item: DeskGroup) {
        currentGroup = item
        guard !turning, targetIndex != item.rawValue else { return }
        targetIndex = item.rawValue
        position = CGFloat(item.rawValue)
        trackView?.spring(to: position, initialVelocity: nil)
    }

    func panMoved(_ by: CGFloat) {
        guard !isOpen else { return }
        let started = !turning
        if started {
            turning = true
            tick.prepare()
            if let live = trackView?.currentPosition { position = live }
        }
        let pitch = metrics.pitch
        let maxIndex = CGFloat(DeskGroup.allCases.count - 1)
        var place = position - by / pitch
        // Past the ends it drags.
        if place < 0 || place > maxIndex {
            place = position - by / pitch * 0.35
        }
        position = place
        if useMetalTrack {
            trackView?.setDragPosition(place)
        } else {
            onFallbackMove?(place, started)
        }
        let picked = nearest(place)
        targetIndex = picked.rawValue
        choose(picked)
    }

    func panEnded(speed: CGFloat) {
        guard !isOpen else { turning = false; return }
        if let live = trackView?.currentPosition, useMetalTrack { position = live }
        let pitch = metrics.pitch
        let item = nearest(position - speed / pitch * 0.12)
        turning = false
        targetIndex = item.rawValue
        choose(item)
        let target = CGFloat(item.rawValue)
        if useMetalTrack {
            let v0 = min(8, max(-8, -speed / pitch))
            trackView?.spring(to: target, initialVelocity: v0)
        } else {
            position = target
            onFallbackEnd?(item)
        }
    }

    func hold(_ step: DialTouch.Hold) {
        onHoldCallback?(step)
    }

    func tap(_ point: CGPoint, in boundsSize: CGSize) {
        if isOpen {
            onTapOpenMenu?(point)
            return
        }
        let from = upright ? point.y - boundsSize.height / 2 : point.x - boundsSize.width / 2
        let base = turning ? position : CGFloat(targetIndex)
        let item = nearest(base + from / metrics.pitch)
        targetIndex = item.rawValue
        choose(item)
        let target = CGFloat(item.rawValue)
        position = target
        if useMetalTrack {
            trackView?.spring(to: target, initialVelocity: nil)
        } else {
            onFallbackEnd?(item)
        }
    }
}

private struct DialTrackRepresentable: UIViewRepresentable {
    let controller: DialController
    let initialGroup: DeskGroup
    let upright: Bool
    let dark: Bool
    let scale: CGFloat
    let metrics: DialMetrics

    func makeUIView(context: Context) -> DialTrackView {
        let view = DialTrackView(initialPosition: CGFloat(initialGroup.rawValue))
        controller.trackView = view
        view.configure(upright: upright, dark: dark, scale: scale, metrics: metrics)
        return view
    }

    func updateUIView(_ view: DialTrackView, context: Context) {
        if controller.trackView !== view { controller.trackView = view }
        view.configure(upright: upright, dark: dark, scale: scale, metrics: metrics)
    }
}

private final class DisplayLinkProxy: NSObject {
    weak var target: DialTrackView?
    init(_ target: DialTrackView) { self.target = target }
    @objc func tick(_ link: CADisplayLink) { target?.step(link) }
}

/// Renders the sliding group names and middle bead refraction in a single Metal fragment pass,
/// driven on-demand by a 120Hz `CADisplayLink` and paused at 0% CPU/GPU when at rest.
private final class DialTrackView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }

    private var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    private var displayLink: CADisplayLink?
    private var activeObserver: NSObjectProtocol?

    private(set) var currentPosition: CGFloat
    private var springTarget: CGFloat
    private var springVelocity: CGFloat = 0
    private var springing = false
    private var dirty = true
    private var hasPresented = false
    private var lastTimestamp: CFTimeInterval = 0

    private var upright = false
    private var dark = false
    private var renderScale: CGFloat = 3
    private var metrics = DialMetrics.build()

    // Exact closed-form parameters matching Animation.spring(duration: 0.32, bounce: 0.16).
    private static let omega0: CGFloat = 2 * .pi / 0.32
    private static let zeta: CGFloat = 1 - 0.16
    private static let omegaD: CGFloat = omega0 * sqrt(1 - zeta * zeta)

    init(initialPosition: CGFloat) {
        self.currentPosition = initialPosition
        self.springTarget = initialPosition
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false

        metalLayer.device = DialGPU.shared.device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.isOpaque = false
        metalLayer.framebufferOnly = true
        metalLayer.presentsWithTransaction = false

        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.renderImmediate()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        displayLink?.invalidate()
        if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            ensureDisplayLink()
            updateDrawableSize()
            if !hasPresented || dirty { renderImmediate() }
            if springing { wakeLink() }
        } else {
            pauseLink()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if updateDrawableSize() {
            renderImmediate()
        } else if !hasPresented, window != nil {
            renderImmediate()
        }
    }

    func configure(upright: Bool, dark: Bool, scale: CGFloat, metrics: DialMetrics) {
        let effectiveScale = max(scale, window?.screen.scale ?? UIScreen.main.scale)
        let changed = self.upright != upright
            || self.dark != dark
            || abs(self.renderScale - effectiveScale) > 0.01
            || self.metrics != metrics
        guard changed else { return }
        self.upright = upright
        self.dark = dark
        self.renderScale = effectiveScale
        self.metrics = metrics
        _ = updateDrawableSize()
        renderImmediate()
    }

    func snap(to place: CGFloat) {
        springing = false
        springVelocity = 0
        springTarget = place
        if abs(currentPosition - place) > 0.0001 {
            currentPosition = place
            dirty = true
            renderImmediate()
        }
        pauseLink()
    }

    func setDragPosition(_ place: CGFloat) {
        springing = false
        springVelocity = 0
        springTarget = place
        guard abs(currentPosition - place) > 0.00005 else { return }
        currentPosition = place
        dirty = true
        wakeLink()
    }

    func spring(to target: CGFloat, initialVelocity: CGFloat?) {
        springTarget = target
        if let initialVelocity {
            springVelocity = initialVelocity
        }
        if abs(currentPosition - target) < 0.0004, abs(springVelocity) < 0.002 {
            currentPosition = target
            springVelocity = 0
            springing = false
            dirty = true
            renderImmediate()
            pauseLink()
            return
        }
        springing = true
        wakeLink()
    }

    private func ensureDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.tick(_:)))
        if #available(iOS 15.0, *) {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        }
        link.isPaused = true
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func wakeLink() {
        ensureDisplayLink()
        guard let link = displayLink, link.isPaused else { return }
        lastTimestamp = 0
        link.isPaused = false
    }

    private func pauseLink() {
        lastTimestamp = 0
        displayLink?.isPaused = true
    }

    @discardableResult
    private func updateDrawableSize() -> Bool {
        let s = max(1, renderScale)
        if metalLayer.contentsScale != s { metalLayer.contentsScale = s }
        let w = max(0, (bounds.width * s).rounded())
        let h = max(0, (bounds.height * s).rounded())
        let wanted = CGSize(width: w, height: h)
        guard metalLayer.drawableSize != wanted else { return false }
        metalLayer.drawableSize = wanted
        dirty = true
        return true
    }

    fileprivate func step(_ link: CADisplayLink) {
        let now = link.targetTimestamp > 0 ? link.targetTimestamp : link.timestamp
        if springing {
            let dt = lastTimestamp > 0 ? min(1.0 / 20.0, max(1.0 / 240.0, now - lastTimestamp)) : (1.0 / 120.0)
            let x0 = currentPosition - springTarget
            let v0 = springVelocity
            let w0 = Self.omega0, z = Self.zeta, wd = Self.omegaD
            let decay = exp(-z * w0 * dt)
            let c = cos(wd * dt), s = sin(wd * dt)
            let b = (v0 + z * w0 * x0) / wd
            let x1 = decay * (x0 * c + b * s)
            let v1 = decay * (v0 * c - (w0 * (w0 * x0 + z * v0) / wd) * s)
            if abs(x1) < 0.0004, abs(v1) < 0.002 {
                currentPosition = springTarget
                springVelocity = 0
                springing = false
            } else {
                currentPosition = springTarget + x1
                springVelocity = v1
            }
            dirty = true
        }
        lastTimestamp = now

        if dirty {
            renderFrame()
        }
        if !springing && !dirty {
            pauseLink()
        }
    }

    private func renderImmediate() {
        guard window != nil, UIApplication.shared.applicationState != .background else {
            dirty = true
            return
        }
        renderFrame()
    }

    private func renderFrame() {
        let gpu = DialGPU.shared
        let dw = metalLayer.drawableSize.width, dh = metalLayer.drawableSize.height
        guard dw > 0, dh > 0,
              UIApplication.shared.applicationState != .background,
              let queue = gpu.queue,
              let pipeline = gpu.pipeline,
              let atlas = gpu.atlas(names: metrics.names, pitch: metrics.pitch, scale: renderScale),
              let drawable = metalLayer.nextDrawable(),
              let cb = queue.makeCommandBuffer() else { return }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store

        guard let enc = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        let across = GroupDial.thickness - 6
        let bead = upright
            ? SIMD2<Float>(Float(across), Float(metrics.pitch))
            : SIMD2<Float>(Float(metrics.pitch), Float(across))
        var uniforms = DialGPU.Uniforms(
            size: SIMD2<Float>(Float(bounds.width), Float(bounds.height)),
            beadSize: bead,
            scale: Float(renderScale),
            pitch: Float(metrics.pitch),
            thickness: Float(GroupDial.thickness),
            position: Float(currentPosition),
            ink: dark ? 1.0 : 0.0,
            ground: dark ? 0.25 : 0.92,
            count: Int32(metrics.names.count),
            upright: upright ? 1 : 0
        )
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<DialGPU.Uniforms>.stride, index: 0)
        enc.setFragmentTexture(atlas, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()

        cb.present(drawable)
        cb.commit()
        dirty = false
        hasPresented = true
    }
}

// MARK: - Glass Bead, Rim & Lens

/// The bead: a lens lying on the capsule's glass. As the tabs' own mark does, it deepens the glass
/// under it and keeps its colour; a second glass there would grey it. Its rim is the capsule's.
private struct BeadGlass: View {
    let size: CGSize
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            Capsule().fill(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.1))
            GlassRim(shape: Capsule(), size: size, light: dark ? 0.4 : 0.95, glow: dark ? 0.1 : 0.3, shade: dark ? 0.5 : 0.38)
        }
        .allowsHitTesting(false)
    }
}

/// The rim of a piece of glass, as the system draws it: a bright line at the top and the foot, its
/// light falling a little way in, and a thin dark outline, darkest down the sides.
///
/// Drawn with layered analytical inner strokes instead of `GeometryReader` + `.blur` + `.clipShape`,
/// eliminating two Gaussian blur `CAFilter`s and two offscreen mask passes per dial.
private struct GlassRim<S: InsettableShape>: View {
    let shape: S
    let size: CGSize
    var light: Double
    var glow: Double
    var shade: Double = 0

    var body: some View {
        let round = min(size.width, size.height, GroupDial.thickness) / 2
        let turn = min(0.42, round / max(size.height, 1) * 0.8)
        ZStack {
            shape.strokeBorder(rim(turn, .white.opacity(glow * 0.18), sides: false), lineWidth: 2.7)
            shape.inset(by: 0.25).strokeBorder(rim(turn, .white.opacity(glow * 0.22), sides: false), lineWidth: 1.8)
            shape.inset(by: 0.55).strokeBorder(rim(turn, .white.opacity(glow * 0.21), sides: false), lineWidth: 1.0)
            shape.inset(by: 0.4).strokeBorder(rim(turn, .white.opacity(light), sides: false), lineWidth: 0.5)
            if shade > 0 {
                shape.strokeBorder(rim(turn, .black.opacity(shade), sides: true), lineWidth: 0.5)
            }
        }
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
/// Used only while the held-open menu is on screen.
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
        if #available(iOS 17, *), Compat.shaderEffects {
            content.layerEffect(
                ShaderLibrary.beadLens(.boundingRect, .float2(width, height), .float(down), .float(ground)),
                maxSampleOffset: CGSize(width: 16, height: 16)
            )
        } else {
            content
        }
    }
}

/// The dial's touches: a drag along it, a hold that goes on into a slide, a tap. UIKit's own
/// recognizers, which settle among themselves which of them it is.
private struct DialTouch: UIViewRepresentable {
    enum Hold { case began, moved(CGPoint), ended(slid: Bool) }

    let controller: DialController

    func makeCoordinator() -> Coordinator { Coordinator(controller) }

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

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.controller = controller
    }

    @MainActor
    final class Coordinator: NSObject {
        var controller: DialController
        /// In the window, where the view's growing does not move it.
        private var start = CGPoint.zero
        private var slid = false

        init(_ controller: DialController) { self.controller = controller }

        @objc func pan(_ g: UIPanGestureRecognizer) {
            switch g.state {
            case .began, .changed:
                let by = g.translation(in: g.view)
                g.setTranslation(.zero, in: g.view)
                controller.panMoved(controller.upright ? by.y : by.x)
            case .ended:
                let speed = g.velocity(in: g.view)
                controller.panEnded(speed: controller.upright ? speed.y : speed.x)
            case .cancelled, .failed:
                controller.panEnded(speed: 0)
            default: break
            }
        }

        @objc func hold(_ g: UILongPressGestureRecognizer) {
            let at = g.location(in: nil)
            switch g.state {
            case .began:
                start = at
                slid = false
                controller.hold(.began)
            case .changed:
                if !slid, hypot(at.x - start.x, at.y - start.y) > 8 { slid = true }
                if slid, let view = g.view { controller.hold(.moved(g.location(in: view))) }
            case .ended:
                controller.hold(.ended(slid: slid))
            case .cancelled, .failed:
                controller.hold(.ended(slid: false))
            default: break
            }
        }

        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let view = g.view else { return }
            controller.tap(g.location(in: view), in: view.bounds.size)
        }
    }
}
