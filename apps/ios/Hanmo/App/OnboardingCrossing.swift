import SwiftUI

/// Where the things on the welcome's desk lie, in the window, on one of its two pages.
struct DeskPlaces: Equatable {
    var felt = CGRect.zero
    var sheet = CGRect.zero
    var tray = CGRect.zero
    var dishes: [Dish.Place: CGRect] = [:]
    /// The first page's own: its heading, and the choices.
    var words = CGRect.zero
    var panel = CGRect.zero
    /// The second page's own: the brush and the seal in the tray.
    var tools = CGRect.zero
}

/// The crossing from the desk being laid out to the sheet on it. Everything that goes over is
/// drawn once, before it sets off, and handed to Core Animation as pictures: the system moves
/// them by itself, and the app does nothing at all until they are there. Laid out again at every
/// frame, as SwiftUI would, the felt's edge, the tray's rim and the paper's were each a shader run
/// anew, and most of the frames came late.
///
/// Both pages lie finished under it: it covers them from the moment it sets off, and is faded
/// out once what it carries has come to lie where the second page has it.
@MainActor
final class CrossingStage: UIView, ObservableObject {
    /// What the things are made of, as the pages have it.
    struct Look: Equatable {
        var felt: RGB
        var tray: TrayMaterial
        var desk: DeskMaterial
        /// How round the tray is.
        var corner: CGFloat
        /// The pages are in the dark theme.
        var dark: Bool
        /// The sheet on the page come to. The one on the page left is always the first of them.
        var paper: PaperKind
        /// The corners the felt and the tray have on the page come to, where they lie in the screen's.
        var feltCorners: RectangleCornerRadii?
        var trayCorners: RectangleCornerRadii?
    }

    /// Where the page left and the page come to have their things. Told whenever that changes.
    var from = DeskPlaces() { didSet { if from != oldValue { drawSoon() } } }
    var to = DeskPlaces() { didSet { if to != oldValue { drawSoon() } } }
    var look: Look? { didSet { if look != oldValue { drawSoon() } } }
    /// The brush and the seal, as they lie in the tray there.
    var tools: (() -> AnyView)?

    /// How long until it has come down, and how long it then takes to fade.
    private static let takes = 0.75
    private static let lands = 0.7
    private static let fades = 0.22

    var ready: Bool {
        guard look != nil, from.panel.width > 1, from.panel.height > 1, to.tools.width > 1, to.tools.height > 1 else { return false }
        return Self.whole(from) && Self.whole(to)
    }

    private static func whole(_ places: DeskPlaces) -> Bool {
        guard places.felt.width > 1, places.felt.height > 1,
              places.sheet.width > 1, places.sheet.height > 1,
              places.tray.width > 1, places.tray.height > 1,
              let ink = places.dishes[.ink], ink.width > 1, ink.height > 1,
              let water = places.dishes[.water], water.width > 1, water.height > 1 else { return false }
        return true
    }

    // MARK: The pictures

    /// A picture whose edges are its own and whose middle gives: it is drawn `pad` larger all
    /// round than what it is of, for the shadow, and `cap` of each side is never stretched.
    private struct Plate {
        let image: CGImage
        let size: CGSize
        let pad: CGFloat
        let cap: CGFloat
    }
    private struct Kit {
        var fill: CGImage?
        var fillSize = CGSize.zero
        var mask: [Plate] = [], shade: [Plate] = [], tray: [Plate] = [], paper: [Plate] = []
        var cells: [Plate] = [], dish: Plate?, tools: Plate?
    }
    private struct Key: Equatable {
        var felts: [CGSize], sheets: [CGSize], trays: [CGSize]
        var bowl: CGFloat, tools: CGSize
        var look: Look
    }
    private var kit: (key: Key, kit: Kit)?
    private var asked: Task<Void, Never>?
    private var warmingKey: Key?
    private var warmingTask: Task<Void, Never>?

    private func currentKey() -> Key? {
        guard ready, let look, let bowl = to.dishes[.ink]?.width, bowl > 1 else { return nil }
        return Key(felts: [from.felt.size, to.felt.size], sheets: [from.sheet.size, to.sheet.size],
                   trays: [from.tray.size, to.tray.size], bowl: bowl, tools: to.tools.size, look: look)
    }

    private var scale: CGFloat { window?.screen.scale ?? traitCollection.displayScale }

    private func plate<V: View>(_ size: CGSize, pad: CGFloat = 0, cap: CGFloat = 0, @ViewBuilder _ view: () -> V) -> Plate? {
        let renderer = ImageRenderer(content: view()
            .frame(width: size.width, height: size.height)
            .padding(pad)
            .environment(\.colorScheme, look?.dark == true ? .dark : .light)
            .environment(\.displayScale, scale))
        renderer.scale = scale
        return renderer.cgImage.map { Plate(image: $0, size: size, pad: pad, cap: cap) }
    }

    private static func widest(_ radii: RectangleCornerRadii?) -> CGFloat {
        radii.map { max($0.topLeading, $0.topTrailing, $0.bottomLeading, $0.bottomTrailing) } ?? 0
    }

    /// Drawn while the choices are being looked at, once they have been left alone a moment, so
    /// that nothing is left to draw when it is time to go.
    private func drawSoon() {
        guard !flying, let key = currentKey() else { return }
        if kit?.key == key || warmingKey == key { return }
        asked?.cancel()
        warmingTask?.cancel()
        warmingKey = key
        asked = Task { [weak self] in
            defer {
                if let self, self.warmingKey == key { self.warmingKey = nil }
            }
            try? await Task.sleep(for: .seconds(0.35))
            guard let self, !Task.isCancelled, !self.flying, self.currentKey() == key else { return }
            let sizes = [self.from.tray.size, self.to.tray.size]
            let scale = self.scale
            let wood = key.look.tray.wood
            let work = Task.detached(priority: .userInitiated) {
                for size in sizes {
                    if Task.isCancelled { return }
                    _ = SurfacePicture.desk(wood, size: size, scale: scale)
                }
            }
            self.warmingTask = work
            await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled, !self.flying, self.currentKey() == key else { return }
            _ = self.pictures()
        }
    }

    private func pictures() -> Kit? {
        guard !flying, let key = currentKey(), let look else { return nil }
        if let kit, kit.key == key { return kit.kit }
        // What a change of one material leaves as it was is not drawn again.
        let old = kit?.key.look.dark == look.dark ? kit : nil
        var new = Kit()
        new.fillSize = CGSize(width: max(key.felts[0].width, key.felts[1].width) + 8, height: max(key.felts[0].height, key.felts[1].height) + 8)
        if let old, old.key.felts == key.felts, old.key.look.felt == look.felt {
            new.fill = old.kit.fill
        } else {
            new.fill = plate(new.fillSize) { FeltFill(color: look.felt) }?.image
        }
        if let old, old.key.felts == key.felts, old.key.look.feltCorners == look.feltCorners {
            new.mask = old.kit.mask
            new.shade = old.kit.shade
        } else {
            for (size, radii) in zip(key.felts, [nil, look.feltCorners]) {
                let cap = max(56, Self.widest(radii) + 12)
                if let p = plate(size, pad: 30, cap: cap, { RenderedEdge(picture: "Felt-mask", radii: radii) }) { new.mask.append(p) }
                if let p = plate(size, pad: 30, cap: cap, { RenderedEdge(picture: "Felt-shade", radii: radii) }) { new.shade.append(p) }
            }
        }
        if let old, old.key.trays == key.trays, old.key.look.tray == look.tray, old.key.look.corner == look.corner,
           old.key.look.trayCorners == look.trayCorners {
            new.tray = old.kit.tray
        } else {
            let r = look.corner
            let radii = RectangleCornerRadii(topLeading: r, bottomLeading: r, bottomTrailing: r, topTrailing: r)
            new.tray = zip(key.trays, [radii, look.trayCorners ?? radii]).compactMap { size, radii in
                // Kept from here on, for the plate to find: by itself it would only ask for it, and be
                // drawn without the light on the metal.
                _ = SurfacePicture.desk(look.tray.wood, size: size, scale: scale)
                return plate(size, pad: 44, cap: max(40, Self.widest(radii) + 12)) { TraySurface(tray: look.tray, radii: radii, reach: EdgeInsets()) }
            }
        }
        if let old, old.key.sheets == key.sheets, old.key.look.paper == look.paper {
            new.paper = old.kit.paper
            new.cells = old.kit.cells
        } else {
            new.paper = zip(key.sheets, [PaperKind.presets[0], look.paper]).compactMap { size, paper in
                plate(size, pad: 20, cap: 30) { TrialSheet(ruled: false, paper: paper) }
            }
            let side = TrialSheet.cell(in: key.sheets[1])
            new.cells = [PaperKind.presets[0], look.paper].compactMap { paper in
                plate(CGSize(width: side, height: side), pad: 4) { TrialSheet.Cell(paper: paper) }
            }
        }
        if let old, old.key.bowl == key.bowl {
            new.dish = old.kit.dish
        } else {
            new.dish = plate(CGSize(width: key.bowl, height: key.bowl), pad: 16) { Color.clear.dishShade() }
        }
        if let old, old.key.tools == key.tools, old.key.look.tray == look.tray, old.key.look.corner == look.corner,
                  old.key.look.paper == look.paper {
            new.tools = old.kit.tools
        } else if let tools {
            new.tools = plate(key.tools, pad: 8) { tools() }
        }
        kit = (key, new)
        // What is kept for going back has the sheet as it was come to with: another may lie there now.
        if kept {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (layer, plate) in zip(sheetThere, [new.paper.last, new.cells.last]) { if let plate { layer.contents = plate.image } }
            CATransaction.commit()
        }
        return new
    }

    // MARK: The way over

    private(set) var flying = false
    private(set) var goingBack = false
    private var flight = 0
    private var wood: UIViewController?
    /// Set off together: what is asked of Core Animation, once everything is in its first place.
    private var moves: [() -> Void] = []
    /// The same the other way, for going back: everything it carried is kept, out of sight, where
    /// it came down.
    private var backs: [() -> Void] = []
    private var kept = false
    /// The sheet and its cell as the page come to has them.
    private var sheetThere: [CALayer] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Covers the page with the same things in the same places. False where it cannot.
    func cover() -> Bool {
        guard !flying, let window, let look, let key = currentKey(), let cached = kit, cached.key == key else { return false }
        let kit = cached.kit
        guard kit.mask.count == 2, kit.shade.count == 2, kit.tray.count == 2, kit.paper.count == 2, kit.fill != nil else { return false }
        resetLayers()
        flying = true
        goingBack = false
        flight += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        // Taken of the page as it stands, before anything is laid over it.
        func seen(_ rect: CGRect) -> UIView? {
            let rect = rect.intersection(window.bounds)
            guard rect.width > 1, rect.height > 1, let view = window.resizableSnapshotView(from: rect, afterScreenUpdates: false, withCapInsets: .zero) else { return nil }
            view.frame = convert(rect, from: nil)
            return view
        }
        let words = seen(from.words.insetBy(dx: -8, dy: -4)), choices = seen(from.panel)
        let paste = from.dishes[.paste].flatMap { seen($0.insetBy(dx: $0.width * 0.025, dy: $0.width * 0.025)) }
        let bowls = [Dish.Place.ink, .water].compactMap { place -> (UIView, CGRect, CGRect)? in
            guard let was = from.dishes[place], let will = to.dishes[place], will.width > 1,
                  let dish = (Self.dish(at: will, in: window) ?? Self.dish(at: was, in: window))?.snapshotView(afterScreenUpdates: false) else { return nil }
            return (dish, was, will)
        }

        let host = UIHostingController(rootView: WoodSurface(material: look.desk).ignoresSafeArea())
        host.view.frame = bounds
        host.view.backgroundColor = .clear
        host.view.overrideUserInterfaceStyle = look.dark ? .dark : .light
        addSubview(host.view)
        host.view.layoutIfNeeded()
        wood = host
        fade(host.view.layer, to: 0, after: 0.3, over: 0.35)

        if let words {
            addSubview(words)
            fade(words.layer, to: 0, after: 0, over: 0.2)
        }
        carry(felt: kit)
        sheetThere = carry(plates: kit.paper, from: from.sheet, to: to.sheet).suffix(1)
        for (i, cell) in kit.cells.enumerated() {
            // One square, larger or smaller: nothing in it changes but its size.
            let layer = Self.layer(cell)
            layer.bounds = CGRect(x: 0, y: 0, width: cell.size.width + 2 * cell.pad, height: cell.size.height + 2 * cell.pad)
            self.layer.addSublayer(layer)
            go(layer, from: from.sheet, to: to.sheet, scale: TrialSheet.cell(in: from.sheet.size) / cell.size.width)
            if i == 0 {
                fade(layer, to: 0, after: 0, over: 0.12)
            } else {
                layer.opacity = 0
                fade(layer, to: 1, after: 0, over: 0.12)
                sheetThere.append(layer)
            }
        }
        carry(plates: kit.tray, from: from.tray, to: to.tray)
        for (view, was, will) in bowls {
            let holder = UIView(frame: CGRect(origin: .zero, size: will.size))
            if let shade = kit.dish {
                let layer = Self.layer(shade)
                layer.frame = holder.bounds.insetBy(dx: -shade.pad, dy: -shade.pad)
                holder.layer.addSublayer(layer)
            }
            view.frame = holder.bounds
            holder.addSubview(view)
            addSubview(holder)
            go(holder.layer, from: was, to: will, scale: was.width / will.width)
        }
        if let paste, let was = from.dishes[.paste] {
            // Not on the tray there until the seal is taken up: it goes along with the tray, and out.
            paste.layer.cornerRadius = paste.bounds.width / 2
            paste.clipsToBounds = true
            addSubview(paste)
            go(paste.layer, from: was, to: CGRect(x: to.tools.midX, y: to.tools.midY, width: 0, height: 0), scale: 1, ends: 1)
            fade(paste.layer, to: 0, after: 0, over: 0.16)
        }
        if let tools = kit.tools {
            let layer = Self.layer(tools)
            layer.bounds = CGRect(x: 0, y: 0, width: tools.size.width + 2 * tools.pad, height: tools.size.height + 2 * tools.pad)
            layer.opacity = 0
            self.layer.addSublayer(layer)
            // Where they lie in the tray, from the tray's middle, all the way.
            let off = CGPoint(x: to.tools.midX - to.tray.midX, y: to.tools.midY - to.tray.midY)
            go(layer, from: from.tray.offsetBy(dx: off.x, dy: off.y), to: to.tools, scale: 1)
            fade(layer, to: 1, after: 0.3, over: 0.3)
        }
        if let choices { carry(choices: choices) }
        isHidden = false
        return true
    }

    /// Sets off. `there` is told when all of it lies where the page come to has it, which is
    /// then to show its own; the stage is out of sight a moment after.
    func fly(there: @escaping () -> Void) {
        guard flying else { return }
        run(moves, there: there) {
            self.flying = false
            self.kept = true
            self.isHidden = true
            self.alpha = 1
        }
        moves = []
    }

    /// Back the way it came. It covers the page as that was come to, and says so (`covered`), then
    /// takes everything to where it was. False where it has nothing to take back.
    func back(covered: @escaping () -> Void, there: @escaping () -> Void) -> Bool {
        guard kept, !flying else { return false }
        kept = false
        flying = true
        goingBack = true
        flight += 1
        let mine = flight
        alpha = 0
        isHidden = false
        UIView.animate(withDuration: 0.14, delay: 0, options: .curveEaseOut) { self.alpha = 1 } completion: { _ in
            guard self.flight == mine, self.flying else { return }
            covered()
            self.run(self.backs, there: there) {
                // The desk's page takes no touches while this is under way, and has to be told
                // that it is over: `there` was a moment ago, and nothing else changes after it.
                self.objectWillChange.send()
                self.resetLayers()
            }
        }
        return true
    }

    private func run(_ moves: [() -> Void], there: @escaping () -> Void, gone: @escaping () -> Void) {
        let mine = flight
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        moves.forEach { $0() }
        CATransaction.commit()
        // Sent now: what the pages then do under it no longer holds it up.
        CATransaction.flush()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.lands) { [weak self] in
            guard let self, self.flight == mine, self.flying else { return }
            there()
            // Once the page has drawn it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                guard self.flight == mine, self.flying else { return }
                UIView.animate(withDuration: Self.fades, delay: 0, options: .curveEaseOut) { self.alpha = 0 } completion: { _ in
                    if self.flight == mine, self.flying { gone() }
                }
            }
        }
    }

    /// Taken away at once: the window has changed under it, or the crossing is no longer needed.
    func clear() {
        asked?.cancel()
        asked = nil
        warmingTask?.cancel()
        warmingTask = nil
        warmingKey = nil
        kit = nil
        resetLayers()
    }

    private func resetLayers() {
        flying = false
        goingBack = false
        kept = false
        moves = []
        backs = []
        wood?.view.removeFromSuperview()
        wood = nil
        sheetThere = []
        layer.removeAllAnimations()
        subviews.forEach { $0.removeFromSuperview() }
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        isHidden = true
        alpha = 1
    }

    // MARK: Its pieces

    /// The mat: its wool lies still and is only shown more of, so no fibre of it is stretched;
    /// round it its edge, and the shade that comes with that, give along their sides.
    private func carry(felt kit: Kit) {
        guard let fill = kit.fill else { return }
        let mat = CALayer(), wool = CALayer(), mask = CALayer()
        wool.contents = fill
        wool.contentsScale = scale
        wool.frame = CGRect(origin: CGPoint(x: -4, y: -4), size: kit.fillSize)
        mat.addSublayer(wool)
        for layer in [mat, mask] {
            layer.anchorPoint = .zero
        }
        let edges = kit.mask.map { Self.layer($0) }
        edges.forEach(mask.addSublayer)
        mat.mask = mask
        layer.addSublayer(mat)
        stretch(mat, from: from.felt, to: to.felt)
        for (edge, plate) in zip(edges, kit.mask) {
            stretch(edge, from: CGRect(origin: .zero, size: from.felt.size), to: CGRect(origin: .zero, size: to.felt.size), pad: plate.pad)
        }
        // One edge for the other, and never less than one of them.
        edges[1].opacity = 0
        fade(edges[1], to: 1, after: 0, over: 0.2)
        fade(edges[0], to: 0, after: 0.2, over: 0.2)
        carry(plates: kit.shade, from: from.felt, to: to.felt)
    }

    /// The same thing drawn for where it is and for where it goes: both give on the way, and the
    /// first gives way to the second.
    @discardableResult
    private func carry(plates: [Plate], from: CGRect, to: CGRect) -> [CALayer] {
        let layers = plates.map { Self.layer($0) }
        // The first over the second, so that what is under them never shows through.
        for (layer, plate) in zip(layers, plates).reversed() {
            self.layer.addSublayer(layer)
            stretch(layer, from: from, to: to, pad: plate.pad)
        }
        layers[1].opacity = 0
        fade(layers[1], to: 1, after: 0, over: 0.12)
        fade(layers[0], to: 0, after: 0.12, over: 0.28)
        return layers
    }

    /// The choices, off by the side of the screen they are at.
    private func carry(choices: UIView) {
        let frame = choices.frame
        let holder = UIView(frame: frame)
        choices.frame = holder.bounds
        choices.layer.cornerRadius = 28
        choices.layer.cornerCurve = .continuous
        choices.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        choices.clipsToBounds = true
        holder.layer.shadowOpacity = 0.18
        holder.layer.shadowRadius = 16
        holder.layer.shadowOffset = frame.minX > 1 ? CGSize(width: -3, height: 0) : CGSize(width: 0, height: -3)
        holder.layer.shadowPath = UIBezierPath(roundedRect: holder.bounds, byRoundingCorners: [.topLeft, .topRight], cornerRadii: CGSize(width: 28, height: 28)).cgPath
        holder.addSubview(choices)
        addSubview(holder)
        let aside = frame.minX > 1
        let off = (aside ? frame.width : frame.height) + 40
        func slide(from: CGFloat, to: CGFloat, after: Double, _ timing: CAMediaTimingFunction) {
            let slide = CABasicAnimation(keyPath: aside ? "transform.translation.x" : "transform.translation.y")
            slide.fromValue = from
            slide.toValue = to
            slide.beginTime = holder.layer.convertTime(CACurrentMediaTime(), from: nil) + after
            slide.duration = 0.42
            slide.timingFunction = timing
            slide.fillMode = .backwards
            holder.layer.transform = aside ? CATransform3DMakeTranslation(to, 0, 0) : CATransform3DMakeTranslation(0, to, 0)
            holder.layer.add(slide, forKey: "slide")
        }
        moves.append { slide(from: 0, to: off, after: 0, CAMediaTimingFunction(controlPoints: 0.5, 0, 0.75, 0.6)) }
        backs.append { slide(from: off, to: 0, after: 0.18, CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.3, 1)) }
    }

    private static func layer(_ plate: Plate) -> CALayer {
        let layer = CALayer()
        layer.contents = plate.image
        let whole = CGSize(width: plate.size.width + 2 * plate.pad, height: plate.size.height + 2 * plate.pad)
        layer.contentsScale = CGFloat(plate.image.width) / whole.width
        if plate.cap > 0 {
            let x = min(plate.pad + plate.cap, whole.width / 2 - 1) / whole.width, y = min(plate.pad + plate.cap, whole.height / 2 - 1) / whole.height
            layer.contentsCenter = CGRect(x: x, y: y, width: 1 - 2 * x, height: 1 - 2 * y)
        }
        return layer
    }

    private static func spring(_ key: String, _ from: Any, _ to: Any) -> CAAnimation {
        let spring = CASpringAnimation(perceptualDuration: takes, bounce: 0.1)
        spring.keyPath = key
        spring.fromValue = from
        spring.toValue = to
        spring.duration = spring.settlingDuration
        return spring
    }

    /// The last of the fades is over by then: going back they are run from there to the start.
    private static let faded = 0.65

    /// In or out on the way over, and the other way at the same place on the way back.
    private func fade(_ layer: CALayer, to: Float, after: Double, over: Double) {
        moves.append { Self.fade(layer, to: to, after: after, over: over) }
        backs.append { Self.fade(layer, to: 1 - to, after: Self.faded - after - over, over: over) }
    }

    private static func fade(_ layer: CALayer, to: Float, after: Double, over: Double) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.opacity
        fade.toValue = to
        fade.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + after
        fade.duration = over
        fade.fillMode = .backwards
        layer.opacity = to
        layer.add(fade, forKey: "fade")
    }

    /// From one frame to another, its size with it.
    private func stretch(_ layer: CALayer, from: CGRect, to: CGRect, pad: CGFloat = 0) {
        let a = from.insetBy(dx: -pad, dy: -pad), b = to.insetBy(dx: -pad, dy: -pad)
        layer.anchorPoint = .zero
        layer.position = a.origin
        layer.bounds.size = a.size
        moves.append {
            layer.position = b.origin
            layer.bounds.size = b.size
            layer.add(Self.spring("position", a.origin, b.origin), forKey: "position")
            layer.add(Self.spring("bounds.size", a.size, b.size), forKey: "size")
        }
        backs.append {
            layer.position = a.origin
            layer.bounds.size = a.size
            layer.add(Self.spring("position", b.origin, a.origin), forKey: "position")
            layer.add(Self.spring("bounds.size", b.size, a.size), forKey: "size")
        }
    }

    /// From the middle of one frame to the middle of another, begun at `scale` of its own size.
    private func go(_ layer: CALayer, from: CGRect, to: CGRect, scale: CGFloat, ends: CGFloat = 1) {
        let a = CGPoint(x: from.midX, y: from.midY), b = CGPoint(x: to.midX, y: to.midY)
        layer.position = a
        layer.transform = CATransform3DMakeScale(scale, scale, 1)
        moves.append {
            layer.position = b
            layer.transform = CATransform3DMakeScale(ends, ends, 1)
            layer.add(Self.spring("position", a, b), forKey: "position")
            if scale != ends { layer.add(Self.spring("transform.scale", scale, ends), forKey: "scale") }
        }
        backs.append {
            layer.position = a
            layer.transform = CATransform3DMakeScale(scale, scale, 1)
            layer.add(Self.spring("position", b, a), forKey: "position")
            if scale != ends { layer.add(Self.spring("transform.scale", ends, scale), forKey: "scale") }
        }
    }

    /// The dish of the page underneath that lies there.
    private static func dish(at frame: CGRect, in view: UIView) -> UIView? {
        if view is InkstoneView {
            let at = view.convert(view.bounds, to: nil)
            return abs(at.midX - frame.midX) < 2 && abs(at.midY - frame.midY) < 2 && abs(at.width - frame.width) < 2 ? view : nil
        }
        for child in view.subviews {
            if let found = dish(at: frame, in: child) { return found }
        }
        return nil
    }
}

/// The stage, laid over both pages.
struct Crossing: UIViewRepresentable {
    let stage: CrossingStage
    func makeUIView(context: Context) -> CrossingStage { stage }
    func updateUIView(_ view: CrossingStage, context: Context) {}
}
