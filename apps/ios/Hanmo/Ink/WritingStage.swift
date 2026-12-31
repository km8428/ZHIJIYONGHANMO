import Metal
import QuartzCore

/// 回放: a recording written again on a sheet of its own, off the screen: a step of time after
/// another, forward, or back to where it was before. What it looks like is in `sheet`. The
/// preview and the clip each have one.
///
/// The writing goes by the recording's clock, as many times faster as it is asked to. The ink's
/// drying goes by the time of whoever watches, however fast the hand moves. The effects keep up
/// with the hand, and are all there soon after its last stroke.
final class WritingStage {
    typealias Box = PaperRenderer.Box

    let renderer: PaperRenderer
    let player: InkPlayer
    /// 特效, on what is written: snow settling, moss growing.
    private(set) var effect: SheetEffects?
    /// The sheet as it is now, as large as it was asked for.
    private(set) var sheet: MTLTexture?
    var guides = true { didSet { if guides != oldValue { whole = true } } }
    var copybook = true { didSet { if copybook != oldValue { whole = true } } }

    /// A brush of its own, so that playing back leaves the one on the desk as it was.
    private let engine = StrokeEngine(brush: BrushState())
    private let canGoBack: Bool
    /// Seconds that went by for whoever watches.
    private var now = 0.0
    /// How many times as fast as it was written it was last played.
    private var speed = 1.0
    /// The effects have come all the way this long after the writing is over: the finished sheet
    /// is seen for `ReplayPlayer.hold`, and most of that is to be with them full.
    private static let settling = 1.2
    /// Seconds since the writing was over.
    private var over = 0.0
    /// Where the sheet has changed since it was last drawn.
    private var boxes: [Box] = []
    /// Those of them where the hand itself has been, and not only the ink gone dry.
    private var touched: [Box] = []
    private var whole = true
    private var painted = 0
    /// So many steps are handed to the GPU ahead of what it has done, and no more.
    private let ahead = DispatchSemaphore(value: 16)
    #if DEBUG
    var probe: ReplayProbe?
    #endif

    /// `canGoBack` keeps what every stroke wrote over, to take it back by.
    init(renderer: PaperRenderer, pxPerCM: Float, recording: InkRecording, canGoBack: Bool) {
        self.renderer = renderer
        self.canGoBack = canGoBack
        player = InkPlayer(recording: recording)
        engine.paper = renderer.paper
        engine.pxPerCM = pxPerCM
        guard canGoBack else { return }
        renderer.maxUndoSteps = 4000
        renderer.undoBudget = 256 << 20
        player.willBegin = { [unowned renderer] index, op in
            renderer.beginUndoStep(wholeSheet: op.kind == .clear, tag: index)
        }
    }

    /// The sheet's picture is to be so many pixels.
    func resize(width: Int, height: Int) {
        guard width > 0, height > 0, sheet?.width != width || sheet?.height != height else { return }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        sheet = renderer.device.makeTexture(descriptor: d)
        whole = true
    }

    func setEffect(_ wanted: SheetEffect?) {
        guard let wanted else { return effect = nil }
        if effect == nil {
            effect = SheetEffects(device: renderer.device)
            // A playback is over in seconds: at the desk's pace the moss would hardly be up by then.
            effect?.haste = 7
            effect?.layOut(width: renderer.width, height: renderer.height)
            over = 0
        }
        effect?.set(wanted)
    }

    var isOver: Bool { player.isFinished && player.clock >= player.duration }

    // MARK: Time

    /// `dt` seconds go by, in which the hand writes `speed` times as much.
    func step(_ dt: Double, speed: Double) {
        now += dt
        self.speed = speed
        if !isOver {
            let changed = player.advance(dt: dt * speed, engine: engine, renderer: renderer, now: now)
            boxes += changed.rubbed
            touched += changed.rubbed
            if changed.cleared { whole = true }
        }
        guard let cb = renderer.queue.makeCommandBuffer() else { return }
        let box = engine.withPendingStamps { pending -> Box? in
            guard !pending.contact.isEmpty || !pending.seep.isEmpty else { return nil }
            renderer.encodeStamps(contact: pending.contact, seep: pending.seep, bounds: (pending.min, pending.max), into: cb, now: now)
            return (Int(pending.min.x) - 24, Int(pending.min.y) - 24, Int(pending.max.x) + 24, Int(pending.max.y) + 24)
        }
        if let box {
            boxes.append(box)
            touched.append(box)
        }
        renderer.encodeSimulation(into: cb, dt: dt, now: now)
        boxes += renderer.retiredRects
        ahead.wait()
        cb.addCompletedHandler { [ahead] _ in ahead.signal() }
        cb.commit()
    }

    /// Goes to `clock` on the recording's clock, back or on, for no longer than `budget` seconds.
    /// Returns whether it is there: if not, it is on its way, and wants to be asked again.
    func seek(to clock: Double, speed: Double, within budget: Double = .infinity) -> Bool {
        let clock = min(player.duration, max(0, clock)), until = CACurrentMediaTime() + budget
        if clock < player.clock - 1e-6 { goBack(to: clock) }
        while player.clock < clock - 1e-6 {
            // Longer steps than it is watched in: what is passed over is not seen drying.
            step(min(0.1, (clock - player.clock) / speed), speed: speed)
            if CACurrentMediaTime() > until { return player.clock >= clock - 1e-6 }
        }
        return true
    }

    /// Takes strokes back until it is before `clock`: from there it can be written on again.
    private func goBack(to clock: Double) {
        engine.cancel()
        var landed: Int?
        if clock > player.start(of: 0) {
            while let op = renderer.undo() {
                landed = op
                if player.start(of: op) <= clock { break }
            }
        }
        if let landed, player.start(of: landed) <= clock {
            player.jump(to: landed)
        } else {
            // To the bare sheet, or further than what was kept goes.
            renderer.forgetHistory()
            renderer.clear()
            player.jump(to: nil)
            if clock <= 0 { effect?.layOut(width: renderer.width, height: renderer.height) }
        }
        whole = true
        effect?.inkChanged()
    }

    // MARK: Pictures

    /// Moves the effect on by `dt` seconds. `visible` is what is seen of the sheet's plane, in sheet pixels.
    func advanceEffect(_ dt: Double, visible: (min: SIMD2<Float>, max: SIMD2<Float>), into cb: MTLCommandBuffer) {
        guard let effect else { return }
        for box in boxes { effect.inkChanged(box) }
        for box in touched { effect.inkChanged(box, byHand: true) }
        if whole { effect.inkChanged() }
        if painted % 15 == 0 { for box in renderer.wetRects { effect.inkChanged(box) } }
        effectClock += dt
        var left = dt
        while left > 1e-6 {
            // It takes no longer steps than this.
            let step = min(0.05, left)
            over = isOver ? over + step : 0
            effect.times = Float(speed)
            effect.due = max(0, player.duration - player.clock) / speed + max(0, Self.settling - over)
            effect.advance(dt: step, now: effectClock, visible: visible, renderer: renderer, into: cb)
            left -= step
        }
    }
    private var effectClock = 0.0

    /// Draws `sheet` where it has changed. Returns whether it has.
    @discardableResult
    func paint(into cb: MTLCommandBuffer, drying: Bool) -> Bool {
        guard let sheet else { return false }
        painted += 1
        var boxes = boxes
        if drying { boxes += renderer.wetRects }
        self.boxes.removeAll(keepingCapacity: true)
        touched.removeAll(keepingCapacity: true)
        guard whole || !boxes.isEmpty else { return false }
        let sx = Float(sheet.width) / Float(renderer.width), sy = Float(sheet.height) / Float(renderer.height)
        var scissors: [MTLScissorRect]? = boxes.compactMap { b in
            let x0 = max(0, Int((Float(b.x0) * sx).rounded(.down)) - 2), y0 = max(0, Int((Float(b.y0) * sy).rounded(.down)) - 2)
            let x1 = min(sheet.width, Int((Float(b.x1) * sx).rounded(.up)) + 2), y1 = min(sheet.height, Int((Float(b.y1) * sy).rounded(.up)) + 2)
            return x1 > x0 && y1 > y0 ? MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0) : nil
        }
        // Many small pieces, over each other for the most part, are more than the sheet itself.
        if whole || (scissors ?? []).reduce(0, { $0 + $1.width * $1.height }) >= sheet.width * sheet.height { scissors = nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = sheet
        pass.colorAttachments[0].loadAction = scissors == nil ? .clear : .load
        pass.colorAttachments[0].storeAction = .store
        let all = SIMD4<Float>(0, 0, Float(sheet.width), Float(sheet.height))
        renderer.encodeComposite(into: cb, pass: pass, rect: all, shadow: false, guides: guides, copybook: copybook, scissors: scissors)
        whole = false
        #if DEBUG
        probe?.capture(cb: cb, renderer: renderer, cache: sheet, rect: all, guides: guides, copybook: copybook)
        probe?.schedule(cb: cb, clock: player.clock, op: player.opIndex)
        #endif
        return true
    }
}
