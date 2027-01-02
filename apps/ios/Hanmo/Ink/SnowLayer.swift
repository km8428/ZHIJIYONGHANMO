import CoreGraphics
import Foundation
import Metal
import QuartzCore
import simd

/// 特效：雪. Flakes fall down the sheet and settle on the upper edges of whatever is written
/// there, piling up into drifts that lap a little way over the ink. The snow is a layer of its
/// own, drawn over the finished picture: the sheet's ink never knows about it, so it can be
/// switched off, left out of a shared picture, and is not saved with the work.
///
/// The sheet is divided into a coarse grid, a few cells to the depth of the deepest drift.
/// `ink` says which cells are written on (read back from the sheet when it changes), `snow`
/// how deep the snow lies on each cell that is the top of a stroke, and `mask` is the picture
/// of all that snow which the shader smooths, cuts out and lights. A sparse per-column ledge
/// index with cached `room` capacities keeps `fill()` O(1) and confines `dust`, `raise`, `read`,
/// and `repaint` to actual stroke ledges rather than empty paper.
final class SnowLayer {
    typealias Box = PaperRenderer.Box

    /// Layout must match `Speck` in Snow.metal.
    private struct Speck {
        var a: SIMD4<Float>
        var b: SIMD4<Float>
    }

    private struct Uniforms {
        var rect: SIMD4<Float>
        var view: SIMD4<Float>
        var grid: SIMD4<Float>
    }

    private struct Flake {
        var x: Float, y: Float
        var radius: Float
        var fall: Float
        var phase: Float, swing: Float, reach: Float
        var alpha: Float
        var seed: Float
        /// Over ink or snow it could not settle on: it falls on past.
        var passing = false
    }

    /// A flake between the lens and the sheet, out of focus: the sheet is what is in focus, so
    /// the nearer one comes the bigger, softer and fainter it is, and the faster it crosses the
    /// view. They never reach the sheet. Measured in view units (the short side of the view),
    /// from its top left, so they stay with the screen while the sheet is slid or zoomed.
    private struct Drift {
        var u: Float, v: Float
        /// 0 at the sheet, 1 at the lens.
        var z: Float
        var radius: Float
        var fall: Float
        var phase: Float, swing: Float, reach: Float
        var alpha: Float
        var soft: Float
        var defocus: Float
        var seed: Float
    }

    private let device: MTLDevice
    private let capPSO: MTLRenderPipelineState
    private let speckPSO: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private var speckBuffers: [MTLBuffer] = []
    private var speckTurn = 0
    private static let maxSpecks = 2048
    /// Grids are laid out here, off the main thread: reading a whole sheet's ink and heaping
    /// the snow on it again is too much to do between two frames.
    private static let builder = DispatchQueue(label: "so.oooo.hanmo.snow", qos: .userInitiated)

    /// 0…1: how big the flakes are and how deep the snow can lie.
    var size: Double {
        didSet {
            // Laid out again on a coming frame, not at every step of a slider.
            if size != oldValue, sheetW > 0 { resizing = true }
        }
    }
    /// Snowing, or stopped and melting away.
    var on = true
    private var opacity: Float = 0
    /// Still to be drawn: snowing, or not yet melted.
    var isLive: Bool { on || opacity > 0 }
    /// Falling snow keeps the view drawing, at a rate that shows it falling smoothly.
    var pace: Int? { 60 }
    /// True while an async grid build, ink sense, or urgent dirty-ink read is still pending.
    var hasPendingWork: Bool { building || sensing || (forceSense && inkDirty != nil) || awaiting != nil }

    private var sheetW: Float = 0, sheetH: Float = 0
    /// The deepest the snow lies, in sheet pixels.
    private var depthPx: Float = 0
    /// The snow as it lies, and the one drawn. While it is laid out again at another size
    /// this is still the old one, and goes on gathering snow, until the new one is ready:
    /// the drifts change depth without going away in between.
    private var grid: SnowGrid?
    /// Reusable same-dimension grid pooled across blank restarts.
    private var pooledGrid: SnowGrid?
    /// A sheet was laid out and has no grid yet: how full its drifts are to start.
    private var awaiting: Float?
    /// The size was changed and the grid is still the old size's.
    private var resizing = false
    private var lastResize: CFTimeInterval = 0
    /// A grid is being laid out, this full.
    private var building = false
    private var settling: Float = 0
    /// The ink changed while it was.
    private var stale = false
    /// Goes up when the sheet is laid out again; a grid for the old one is thrown away.
    private var generation = 0

    private var flakes: [Flake] = []
    /// Nearest last, so that they are drawn over the ones behind them.
    private var drifts: [Drift] = []
    /// The whole view, in sheet pixels, as of the last step: where the drifts are drawn.
    private var view: (min: SIMD2<Float>, max: SIMD2<Float>) = (.zero, .zero)
    private var clumps: [SnowClump] = []
    private var needsFlakes = true
    /// Fine snow too small to see falling, owed to the sheet.
    private var dust: Float = 0

    /// How many times as fast as it was written a playback goes: the snow keeps up with it.
    var times: Float = 1
    /// The seconds left until the drifts are to be full; nil where they take their time.
    var due: Double?
    /// More flakes the more there is to see round the sheet, as in a wide picture of a playback.
    /// Not on the desk, where that changes with every pinch.
    var wide = false
    /// The drifts are raised a strip of the sheet at a time, in turns.
    private static let strips = 8
    private var strip = 0
    private var sinceRaised: Float = 0

    /// Sheet pixels whose ink may have changed since it was last read.
    private var inkDirty: Box?
    private var forceSense = false
    private var sensing = false
    private var lastSense: CFTimeInterval = -.infinity

    private final class SnowPipelines {
        private static let lock = NSLock()
        private static var cache: [ObjectIdentifier: SnowPipelines] = [:]

        let capPSO: MTLRenderPipelineState
        let speckPSO: MTLRenderPipelineState
        let sampler: MTLSamplerState

        static func shared(for device: MTLDevice) -> SnowPipelines? {
            let key = ObjectIdentifier(device)
            lock.lock()
            if let hit = cache[key] {
                lock.unlock()
                return hit
            }
            lock.unlock()
            guard let made = SnowPipelines(device: device) else { return nil }
            lock.lock()
            cache[key] = made
            lock.unlock()
            return made
        }

        private init?(device: MTLDevice) {
            guard let library = device.makeDefaultLibrary() else { return nil }
            func pipeline(_ vertex: String, _ fragment: String) -> MTLRenderPipelineState? {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: vertex)
                d.fragmentFunction = library.makeFunction(name: fragment)
                let a = d.colorAttachments[0]!
                a.pixelFormat = .bgra8Unorm
                // Premultiplied, like the picture under it.
                a.isBlendingEnabled = true
                a.sourceRGBBlendFactor = .one
                a.sourceAlphaBlendFactor = .one
                a.destinationRGBBlendFactor = .oneMinusSourceAlpha
                a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                return try? device.makeRenderPipelineState(descriptor: d)
            }
            let sd = MTLSamplerDescriptor()
            sd.minFilter = .linear
            sd.magFilter = .linear
            sd.sAddressMode = .clampToEdge
            sd.tAddressMode = .clampToEdge
            guard let cap = pipeline("snow_fs_vert", "snow_cap_frag"),
                  let speck = pipeline("snow_speck_vert", "snow_speck_frag"),
                  let sampler = device.makeSamplerState(descriptor: sd) else { return nil }
            capPSO = cap
            speckPSO = speck
            self.sampler = sampler
        }
    }

    static func prewarm() {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        _ = SnowPipelines.shared(for: device)
    }

    init?(device: MTLDevice, size: Double) {
        guard let pipes = SnowPipelines.shared(for: device) else { return nil }
        self.device = device
        self.size = size
        capPSO = pipes.capPSO
        speckPSO = pipes.speckPSO
        sampler = pipes.sampler
        for _ in 0..<3 {
            guard let buffer = device.makeBuffer(length: Self.maxSpecks * MemoryLayout<Speck>.stride, options: .storageModeShared) else { return nil }
            speckBuffers.append(buffer)
        }
    }

    // MARK: Laying out

    /// A sheet of `width` by `height` sheet pixels. `settled` 0…1 is how full its drifts are
    /// to begin with: none on a fresh sheet, as they were left on one that was put away.
    /// When `blank` is true, the sheet is known to have no ink yet: the grid is initialized
    /// synchronously with zero GPU readback, reusing an existing same-size grid in-place.
    func layOut(width: Int, height: Int, settled: Float, blank: Bool = false) {
        sheetW = Float(width)
        sheetH = Float(height)
        generation += 1
        building = false
        resizing = false
        sensing = false
        stale = false
        inkDirty = nil
        forceSense = false
        lastSense = -.infinity
        flakes.removeAll(keepingCapacity: true)
        drifts.removeAll(keepingCapacity: true)
        clumps.removeAll(keepingCapacity: true)
        needsFlakes = true
        dust = 0
        sinceRaised = 0
        strip = 0
        depthPx = 0
        setDepth()
        guard width > 0, height > 0 else {
            grid = nil
            pooledGrid = nil
            awaiting = nil
            return
        }
        let clampedSettled = max(0, min(1, settled))
        let dims = SnowGrid.dimensions(sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)
        let existing = grid ?? pooledGrid
        let canReuse = existing != nil && existing!.cols == dims.cols && existing!.rows == dims.rows
        if blank {
            awaiting = nil
            pooledGrid = nil
            if canReuse, let existing {
                existing.reset(sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)
                grid = existing
            } else if let made = SnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx) {
                made.initBlank()
                grid = made
            } else {
                grid = nil
            }
        } else {
            awaiting = clampedSettled
            pooledGrid = canReuse ? existing : nil
            grid = nil
        }
    }

    /// Resets lying snow and clumps in-place when playback rewinds to a blank sheet or executes
    /// a `.clear` op. When `keepAir` is true, falling flakes and lens drifts continue seamlessly.
    func resetBlank(keepAir: Bool = true) {
        guard sheetW > 0, sheetH > 0 else { return }
        generation += 1
        building = false
        resizing = false
        sensing = false
        stale = false
        inkDirty = nil
        forceSense = false
        lastSense = -.infinity
        clumps.removeAll(keepingCapacity: true)
        dust = 0
        sinceRaised = 0
        strip = 0
        if !keepAir {
            flakes.removeAll(keepingCapacity: true)
            drifts.removeAll(keepingCapacity: true)
            needsFlakes = true
        }
        setDepth()
        let dims = SnowGrid.dimensions(sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)
        let existing = grid ?? pooledGrid
        awaiting = nil
        pooledGrid = nil
        if let existing, existing.cols == dims.cols, existing.rows == dims.rows {
            existing.reset(sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)
            grid = existing
        } else if let made = SnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx) {
            made.initBlank()
            grid = made
        } else {
            grid = nil
        }
    }

    /// Synchronously rewinds lying snow to match an undone sheet (timeline scrub back),
    /// clearing any shedding clumps and capping surviving drifts to `capFill` without
    /// spawning erase-clumps or ghost frames.
    func rewind(capFill: Float, renderer: PaperRenderer) {
        guard sheetW > 0, sheetH > 0 else { return }
        generation += 1
        building = false
        resizing = false
        sensing = false
        stale = false
        inkDirty = nil
        forceSense = false
        lastSense = -.infinity
        clumps.removeAll(keepingCapacity: true)
        dust = 0
        sinceRaised = 0
        setDepth()
        let dims = SnowGrid.dimensions(sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)
        let target: SnowGrid
        if let g = grid, g.cols == dims.cols, g.rows == dims.rows {
            target = g
        } else if let pooled = pooledGrid, pooled.cols == dims.cols, pooled.rows == dims.rows {
            pooledGrid = nil
            pooled.reset(sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)
            grid = pooled
            target = pooled
        } else if let fresh = SnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx) {
            fresh.initBlank()
            grid = fresh
            target = fresh
        } else {
            return
        }
        awaiting = nil
        if let senseCB = renderer.queue.makeCommandBuffer() {
            renderer.encodeInkCover(into: senseCB, target: target.coverTex,
                                    scissor: MTLScissorRect(x: 0, y: 0, width: target.cols, height: target.rows))
            senseCB.commit()
            senseCB.waitUntilCompleted()
            target.read((0, 0, target.cols, target.rows), allowCreepAndShed: false, capFill: capFill)
            target.flush()
        }
    }

    /// How full the drifts are, taken all together, 0…1. O(1).
    var fill: Double {
        // Laid out and not yet read: as full as it is about to be made.
        guard let grid else { return Double(awaiting ?? (building ? settling : 0)) }
        return Double(grid.fill())
    }

    /// Exact O(1) fill, same cost as `fill`.
    var roughFill: Double { fill }

    /// The depth for the size as it is now. Flakes in the air grow or shrink where they are.
    private func setDepth() {
        let was = depthPx
        depthPx = SnowLook.depth(short: min(sheetW, sheetH), size: size)
        guard was > 0, was != depthPx else { return }
        for i in flakes.indices {
            flakes[i].radius *= depthPx / was
            flakes[i].passing = false
        }
    }

    /// Starts on a grid for the sheet and the size as they are now, `settled` full. Its ink
    /// is read through `cb`; when `sync` is true (offline export), completes deterministically
    /// before returning. Otherwise reads off the main thread so the grid on screen stays live.
    private func build(settled: Float, now: CFTimeInterval, renderer: PaperRenderer, into cb: MTLCommandBuffer, sync: Bool) {
        setDepth()
        let dims = SnowGrid.dimensions(sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)
        let made: SnowGrid
        if let pooled = pooledGrid, pooled.cols == dims.cols, pooled.rows == dims.rows {
            pooledGrid = nil
            pooled.reset(sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)
            made = pooled
        } else if let fresh = SnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx) {
            made = fresh
        } else {
            return
        }
        lastResize = now
        if sync {
            if let senseCB = renderer.queue.makeCommandBuffer() {
                renderer.encodeInkCover(into: senseCB, target: made.coverTex,
                                        scissor: MTLScissorRect(x: 0, y: 0, width: made.cols, height: made.rows))
                senseCB.commit()
                senseCB.waitUntilCompleted()
            }
            made.fillIn(settled: settled)
            building = false
            grid = made
            sensing = false
            inkDirty = nil
            forceSense = false
            return
        }
        renderer.encodeInkCover(into: cb, target: made.coverTex,
                                scissor: MTLScissorRect(x: 0, y: 0, width: made.cols, height: made.rows))
        building = true
        settling = settled
        stale = false
        let generation = generation
        cb.addCompletedHandler { [weak self] _ in
            Self.builder.async {
                made.fillIn(settled: settled)
                DispatchQueue.main.async {
                    guard let self, self.generation == generation else { return }
                    self.building = false
                    self.grid = made
                    self.sensing = false
                    // Whatever was written or rubbed out meanwhile is looked at again.
                    if self.stale {
                        self.inkDirty = (0, 0, Int(self.sheetW), Int(self.sheetH))
                        self.forceSense = true
                    } else {
                        self.inkDirty = nil
                    }
                }
            }
        }
    }

    /// The ink inside `box` (sheet pixels) may have changed; nil for the whole sheet.
    /// When `urgent` is true (e.g. scrubbing backward), bypasses the 80ms sense throttle.
    func inkChanged(_ box: Box?, urgent: Bool = false) {
        guard sheetW > 0 else { return }
        if urgent { forceSense = true }
        if building { stale = true }
        guard grid != nil else { return }
        let b = box ?? (0, 0, Int(sheetW), Int(sheetH))
        guard let old = inkDirty else {
            inkDirty = b
            return
        }
        inkDirty = (min(old.x0, b.x0), min(old.y0, b.y0), max(old.x1, b.x1), max(old.y1, b.y1))
    }

    // MARK: Each frame

    private func newFlake(in lo: SIMD2<Float>, _ hi: SIMD2<Float>, anywhere: Bool) -> Flake {
        let short = min(sheetW, sheetH)
        let big = Float.random(in: 0...1)
        let radius = SnowLook.radius(depth: depthPx, big: big)
        let span = hi.y - lo.y
        return Flake(x: Float.random(in: (lo.x - 0.06 * short)...(hi.x + 0.06 * short)),
                     y: anywhere ? Float.random(in: (lo.y - span)...lo.y) : lo.y - radius - Float.random(in: 0...(0.05 * span)),
                     radius: radius,
                     fall: short * (0.075 + 0.085 * big + 0.03 * Float.random(in: 0...1)) * Float(SnowLook.haste(size: size)),
                     phase: Float.random(in: 0...(2 * .pi)),
                     swing: Float.random(in: 0.6...1.8),
                     reach: short * Float.random(in: 0.006...0.03),
                     alpha: 0.78 + 0.22 * big,
                     seed: Float.random(in: 0...1))
    }

    /// A flake out of focus, at depth `z`, somewhere in a view `w` by `h` view units.
    private func newDrift(z: Float, w: Float, h: Float, anywhere: Bool) -> Drift {
        let near = z * z
        let radius = (0.004 + 0.014 * z + 0.11 * near * z) * Float(0.75 + 0.5 * size) * Float.random(in: 0.8...1.2)
        // Blurred the more the further it is from the sheet it is focused on.
        let defocus = min(1, max(0, (z - 0.12) / 0.7))
        // Seen from closer, the same fall crosses more of the view: one by the lens is gone in
        // a blink.
        let pace = 1 / (1 - 0.9 * z)
        return Drift(u: Float.random(in: -0.1...(w + 0.1)),
                     v: anywhere ? Float.random(in: -radius...h) : -radius - Float.random(in: 0...(0.15 * h)),
                     z: z,
                     radius: radius,
                     fall: (0.11 + 0.05 * Float.random(in: 0...1)) * pace * Float(SnowLook.haste(size: size)),
                     phase: Float.random(in: 0...(2 * .pi)),
                     swing: Float.random(in: 0.5...1.5),
                     reach: Float.random(in: 0.008...0.03) * pace,
                     // A big blur spreads the same light thin.
                     alpha: (0.9 / (1 + 4.5 * defocus * defocus)) * Float.random(in: 0.85...1),
                     soft: 0.6 + 0.4 * defocus,
                     defocus: defocus,
                     seed: Float.random(in: 0...1))
    }

    /// Moves the flakes out of focus on by `step` seconds, in a view `w` by `h` view units.
    private func drift(step: Float, now: CFTimeInterval, w: Float, h: Float) {
        if on, drifts.isEmpty {
            let wanted = Int((42 - 14 * size).rounded())
            // Most of them far back, a few close to the lens.
            drifts = (0..<wanted).map { _ in newDrift(z: 0.14 + 0.86 * pow(Float.random(in: 0...1), 1.35), w: w, h: h, anywhere: true) }
            drifts.sort { $0.z < $1.z }
        }
        guard step > 0 else { return }
        let wind = 0.02 * sin(Float(now) * 0.23)
        var write = 0
        for read in 0..<drifts.count {
            var f = drifts[read]
            f.phase += f.swing * step
            f.u += (wind / (1 - 0.9 * f.z) + f.reach * sin(f.phase)) * step
            f.v += f.fall * step
            if f.v - f.radius > h || f.u < -0.3 || f.u > w + 0.3 {
                if !on { continue }
                // Back in at the top, as near as it was: the order they are drawn in holds.
                f = newDrift(z: f.z, w: w, h: h, anywhere: false)
            }
            drifts[write] = f
            write += 1
        }
        if write < drifts.count { drifts.removeLast(drifts.count - write) }
    }

    /// Moves the snow on by `dt` seconds. `visible` is the part of the sheet's plane on screen,
    /// in sheet pixels (it runs past the sheet where the desk shows): flakes fall through all
    /// of it. Reads the ink again through `cb` when it has changed (or synchronously when `sync`
    /// is true for deterministic offline export).
    func advance(dt: Double, now: CFTimeInterval, visible: (min: SIMD2<Float>, max: SIMD2<Float>),
                 renderer: PaperRenderer, into cb: MTLCommandBuffer, sync: Bool = false) {
        guard sheetW > 0, sheetH > 0 else { return }
        let step = Float(max(0, min(dt, 0.05)))
        // What is in the air hurries less than what lies: at a playback's full speed it would be a blur.
        let airy = step * min(2.5, max(1, times).squareRoot())
        if !building {
            if let settled = awaiting {
                awaiting = nil
                resizing = false
                build(settled: settled, now: now, renderer: renderer, into: cb, sync: sync)
            } else if resizing, sync || now - lastResize > 0.12 {
                resizing = false
                // What has fallen so far stays fallen, at the new depth: about as full as the
                // drifts are now, taken all together.
                build(settled: grid?.fill() ?? 0, now: now, renderer: renderer, into: cb, sync: sync)
            }
        }
        if step > 0 {
            opacity = max(0, min(1, opacity + step / (on ? 0.4 : 0.7) * (on ? 1 : -1)))
        } else if on, opacity == 0 {
            opacity = 1
        }

        if let g = grid, let dirty = inkDirty, !sensing, forceSense || now - lastSense > 0.08 {
            let box: Box = (max(0, Int(Float(dirty.x0) / g.cellW) - 1), max(0, Int(Float(dirty.y0) / g.cellH) - 1),
                            min(g.cols, Int((Float(dirty.x1) / g.cellW).rounded(.up)) + 1),
                            min(g.rows, Int((Float(dirty.y1) / g.cellH).rounded(.up)) + 1))
            inkDirty = nil
            forceSense = false
            if box.x1 > box.x0, box.y1 > box.y0 {
                lastSense = now
                if sync {
                    if let senseCB = renderer.queue.makeCommandBuffer() {
                        renderer.encodeInkCover(into: senseCB, target: g.coverTex,
                                                scissor: MTLScissorRect(x: box.x0, y: box.y0, width: box.x1 - box.x0, height: box.y1 - box.y0))
                        senseCB.commit()
                        senseCB.waitUntilCompleted()
                        g.read(box)
                        if !g.fallen.isEmpty {
                            let room = max(0, 900 - clumps.count)
                            if room > 0 { clumps.append(contentsOf: g.fallen.prefix(room)) }
                            g.fallen.removeAll(keepingCapacity: true)
                        }
                    }
                } else {
                    renderer.encodeInkCover(into: cb, target: g.coverTex,
                                            scissor: MTLScissorRect(x: box.x0, y: box.y0, width: box.x1 - box.x0, height: box.y1 - box.y0))
                    sensing = true
                    let gen = generation
                    cb.addCompletedHandler { [weak self] _ in
                        DispatchQueue.main.async {
                            // Another grid or a rewind/reset has superseded this reading.
                            guard let self, self.generation == gen, self.grid === g else { return }
                            self.sensing = false
                            g.read(box)
                            if !g.fallen.isEmpty {
                                let room = max(0, 900 - self.clumps.count)
                                if room > 0 { self.clumps.append(contentsOf: g.fallen.prefix(room)) }
                                g.fallen.removeAll(keepingCapacity: true)
                            }
                        }
                    }
                }
            }
        }

        let lo = visible.min, hi = visible.max
        guard hi.x > lo.x, hi.y > lo.y else {
            grid?.flush()
            return
        }
        let short = min(sheetW, sheetH)

        // The view is all that is visible here: the flakes out of focus fall through it.
        view = visible
        let unit = min(hi.x - lo.x, hi.y - lo.y)
        drift(step: airy, now: now, w: (hi.x - lo.x) / unit, h: (hi.y - lo.y) / unit)

        if on {
            let visibleArea = max(1, (hi.x - lo.x) * (hi.y - lo.y))
            let sheetArea = max(1, sheetW * sheetH)
            let areaScale = wide ? min(3.0, max(1.0, visibleArea / sheetArea)) : 1
            let wanted = min(Self.maxSpecks - 512, Int((Float(SnowLook.count(size: size)) * areaScale).rounded()))
            if needsFlakes {
                needsFlakes = false
                flakes = (0..<wanted).map { _ in newFlake(in: lo, hi, anywhere: true) }
            }
            let spreadAcross = flakes.count * 2 < wanted
            while flakes.count < wanted { flakes.append(newFlake(in: lo, hi, anywhere: spreadAcross)) }
            if flakes.count > wanted { flakes.removeLast(flakes.count - wanted) }

            // The fine snow nobody sees falling: it finds a ledge straight down from somewhere
            // on the sheet, so a stroke under open paper gathers more than one under another.
            // Past the bottom it comes round to the top again: none of it is lost while a
            // ledge in its column has room.
            if step > 0, let g = grid {
                dust += step * Float(g.cols) * 0.3 * min(4, max(1, times))
                while dust >= 1 {
                    dust -= 1
                    let x = Int.random(in: 0..<g.cols)
                    let y = Int.random(in: 0..<g.rows)
                    _ = g.dustAt(x, yStart: y, amount: g.depth * 0.075, spread: 3)
                }
                if let due { raise(g, step: step, due: Float(due)) }
            }
        }

        if step > 0 {
            let wind = short * 0.018 * sin(Float(now) * 0.23)
            var write = 0
            for read in 0..<flakes.count {
                var f = flakes[read]
                f.phase += f.swing * airy
                f.x += (wind + f.reach * sin(f.phase)) * airy
                f.y += f.fall * airy
                var gone = f.y - f.radius > hi.y
                // The sheet was slid or zoomed from under it.
                let astray = f.x < lo.x - 0.2 * short || f.x > hi.x + 0.2 * short || f.y < lo.y - 1.3 * (hi.y - lo.y)
                if !gone, on, let g = grid {
                    let cx = Int((f.x / g.cellW).rounded(.down)), cy = Int((f.y / g.cellH).rounded(.down))
                    if cx >= 0, cx < g.cols, cy >= 0, cy < g.rows {
                        let c = cy * g.cols + cx
                        let onInk = g.ink[c] >= SnowGrid.solid
                        if onInk || g.mask[c] > 128 {
                            if !f.passing {
                                // Up to the top of the stroke it fell into, or down through the
                                // snow to the stroke that holds it.
                                var y = cy
                                var tries = Int(g.depth) + 4
                                if onInk {
                                    while y > 0, g.ink[(y - 1) * g.cols + cx] >= SnowGrid.solid, tries > 0 { y -= 1; tries -= 1 }
                                } else {
                                    while y < g.rows - 1, g.ink[y * g.cols + cx] < SnowGrid.solid, tries > 0 { y += 1; tries -= 1 }
                                }
                                if g.isLedge(cx, y), g.settle(cx, y, amount: g.depth * 0.12, spread: max(2, Int(f.radius / g.cellW * 1.6 + 0.5))) {
                                    gone = true
                                } else {
                                    f.passing = true
                                }
                            }
                        } else {
                            f.passing = false
                        }
                    }
                }
                if gone || astray {
                    if on {
                        var fresh = newFlake(in: lo, hi, anywhere: false)
                        // One that strayed comes back anywhere, not in a row along the top.
                        if astray, !gone { fresh.y = Float.random(in: lo.y...hi.y) }
                        flakes[write] = fresh
                        write += 1
                    }
                } else {
                    flakes[write] = f
                    write += 1
                }
            }
            if write < flakes.count { flakes.removeLast(flakes.count - write) }

            if !clumps.isEmpty {
                let gravity = 2.6 * short
                let floorY = max(hi.y, sheetH)
                var w = 0
                for r in 0..<clumps.count {
                    var c = clumps[r]
                    if c.wait > 0 {
                        c.wait -= step
                        clumps[w] = c
                        w += 1
                        continue
                    }
                    c.vy += gravity * step
                    c.x += c.vx * step
                    c.y += c.vy * step
                    if c.y - c.radius <= floorY {
                        clumps[w] = c
                        w += 1
                    }
                }
                if w < clumps.count { clumps.removeLast(clumps.count - w) }
            }
        }
        grid?.flush()
    }

    /// Snow lands where it will, and some ledges would never be full: in a playback all of them
    /// rise besides, by as much as has them full when it is due.
    private func raise(_ g: SnowGrid, step: Float, due: Float) {
        sinceRaised += step
        // A round over the sheet: no more often than there is something to see of it.
        let round = max(0.1, min(0.8, due / 40))
        guard sinceRaised * Float(Self.strips) >= round else { return }
        let share = sinceRaised * Float(Self.strips) / max(0.3, due)
        sinceRaised = 0
        g.raise(from: g.cols * strip / Self.strips, to: g.cols * (strip + 1) / Self.strips, by: min(1, share))
        strip = (strip + 1) % Self.strips
    }

    private func uniforms(rect: SIMD4<Float>, targetWidth: Int, targetHeight: Int, opacity: Float) -> Uniforms {
        Uniforms(rect: rect, view: SIMD4(Float(targetWidth), Float(targetHeight), opacity, 0),
                 grid: SIMD4(Float(grid?.cols ?? 1), Float(grid?.rows ?? 1), sheetW, sheetH))
    }

    private func drawCaps(_ enc: MTLRenderCommandEncoder, rect: SIMD4<Float>, targetWidth: Int, targetHeight: Int, uniforms u: inout Uniforms) {
        guard let grid, let bounds = grid.snowBounds else { return }
        let maskTex = grid.maskTex
        let sx = rect.z / max(1, sheetW), sy = rect.w / max(1, sheetH)
        let x0 = max(0, Int(max(rect.x, rect.x + bounds.x0 * sx).rounded(.down)))
        let y0 = max(0, Int(max(rect.y, rect.y + bounds.y0 * sy).rounded(.down)))
        let x1 = min(targetWidth, Int(min(rect.x + rect.z, rect.x + bounds.x1 * sx).rounded(.up)))
        let y1 = min(targetHeight, Int(min(rect.y + rect.w, rect.y + bounds.y1 * sy).rounded(.up)))
        guard x1 > x0, y1 > y0 else { return }
        enc.setRenderPipelineState(capPSO)
        enc.setScissorRect(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
        enc.setFragmentTexture(maskTex, index: 0)
        enc.setFragmentSamplerState(sampler, index: 0)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.setScissorRect(MTLScissorRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
    }

    /// Draws the snow into an already-open `MTLRenderCommandEncoder`.
    func draw(into enc: MTLRenderCommandEncoder, targetWidth: Int, targetHeight: Int, rect: SIMD4<Float>, lying: Bool = true, air: Bool = true) {
        guard sheetW > 0, opacity > 0 else { return }
        let count = !air ? 0 : min(Self.maxSpecks, flakes.count + drifts.count + clumps.count)
        guard lying && grid?.hasSnow == true || count > 0 else { return }
        var u = uniforms(rect: rect, targetWidth: targetWidth, targetHeight: targetHeight, opacity: opacity)
        if lying { drawCaps(enc, rect: rect, targetWidth: targetWidth, targetHeight: targetHeight, uniforms: &u) }
        if count > 0 {
            // The buffers take turns, so one the GPU is still reading is not written over.
            speckTurn = (speckTurn + 1) % speckBuffers.count
            let buffer = speckBuffers[speckTurn]
            let specks = buffer.contents().bindMemory(to: Speck.self, capacity: Self.maxSpecks)
            var n = 0
            for c in clumps where n < count {
                specks[n] = Speck(a: SIMD4(c.x, c.y, c.radius, 1), b: SIMD4(0.3, c.seed, 0, 0))
                n += 1
            }
            for f in flakes where n < count {
                specks[n] = Speck(a: SIMD4(f.x, f.y, f.radius, f.alpha), b: SIMD4(0.45, f.seed, 0, 0))
                n += 1
            }
            // Out of focus, in front of the sheet: drawn last, the nearest over the rest.
            let o = view.min, unit = min(view.max.x - view.min.x, view.max.y - view.min.y)
            for f in drifts where n < count {
                specks[n] = Speck(a: SIMD4(o.x + f.u * unit, o.y + f.v * unit, f.radius * unit, f.alpha),
                                  b: SIMD4(f.soft, f.seed, f.defocus, 0))
                n += 1
            }
            enc.setRenderPipelineState(speckPSO)
            enc.setVertexBuffer(buffer, offset: 0, index: 0)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: n)
        }
    }

    /// Draws the snow over the picture already in `target`; `rect` is where the sheet lies in it.
    /// What lies and what is in the `air` can be drawn apart, for something to stand between them.
    func encode(into cb: MTLCommandBuffer, target: MTLTexture, rect: SIMD4<Float>, lying: Bool = true, air: Bool = true) {
        guard sheetW > 0, opacity > 0 else { return }
        let count = !air ? 0 : min(Self.maxSpecks, flakes.count + drifts.count + clumps.count)
        guard lying && grid?.hasSnow == true || count > 0 else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .load
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        draw(into: enc, targetWidth: target.width, targetHeight: target.height, rect: rect, lying: lying, air: air)
        enc.endEncoding()
    }

    /// The snow lying on the sheet, on a clear ground (premultiplied), `width` by `height`:
    /// to be laid over a picture of the sheet. Flakes in the air are left out.
    func still(width: Int, height: Int, queue: MTLCommandQueue) -> CGImage? {
        guard grid?.hasSnow == true, width > 0, height > 0, let cb = queue.makeCommandBuffer() else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        guard let target = device.makeTexture(descriptor: d) else { return nil }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return nil }
        let rect = SIMD4<Float>(0, 0, Float(width), Float(height))
        var u = uniforms(rect: rect, targetWidth: width, targetHeight: height, opacity: 1)
        drawCaps(enc, rect: rect, targetWidth: width, targetHeight: height, uniforms: &u)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: info),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Snow knocked off a stroke, on its way off the sheet.
struct SnowClump {
    var x: Float, y: Float
    var vx: Float, vy: Float
    var radius: Float
    /// Seconds before it lets go.
    var wait: Float
    var seed: Float
}

/// First index in sorted `ys` with `ys[i] >= target`, or `ys.count`.
@inline(__always)
private func findFirstGE(_ ys: UnsafeBufferPointer<Int32>, target: Int32) -> Int {
    let count = ys.count
    if count <= 16 {
        var i = 0
        while i < count && ys[i] < target { i += 1 }
        return i
    }
    var lo = 0, hi = count
    while lo < hi {
        let mid = (lo + hi) >> 1
        if ys[mid] < target { lo = mid + 1 } else { hi = mid }
    }
    return lo
}

@inline(__always)
private func findFirstGE(_ ys: [Int32], target: Int32) -> Int {
    ys.withUnsafeBufferPointer { findFirstGE($0, target: target) }
}

/// Merges overlapping or nearby dirty cell boxes into at most `maxBoxes` compact boxes using
/// minimum-area-growth pairing, avoiding full-sheet union collapse across distant strokes.
func mergeSnowDirtyBoxes(_ boxes: [PaperRenderer.Box], maxBoxes: Int = 16, pad: Int = 4) -> [PaperRenderer.Box] {
    guard boxes.count > 1 else { return boxes }
    var out = boxes
    var changed = true
    while changed && out.count > 1 {
        changed = false
        var i = 0
        outer: while i < out.count {
            let a = out[i]
            var j = i + 1
            while j < out.count {
                let b = out[j]
                if a.x0 - pad <= b.x1 && b.x0 - pad <= a.x1 && a.y0 - pad <= b.y1 && b.y0 - pad <= a.y1 {
                    out[i] = (min(a.x0, b.x0), min(a.y0, b.y0), max(a.x1, b.x1), max(a.y1, b.y1))
                    out.remove(at: j)
                    changed = true
                    break outer
                }
                j += 1
            }
            i += 1
        }
    }
    while out.count > maxBoxes {
        var bi = 0, bj = 1, best = Int.max
        for i in 0..<out.count {
            let a = out[i]
            let areaA = max(0, a.x1 - a.x0) * max(0, a.y1 - a.y0)
            for j in (i + 1)..<out.count {
                let b = out[j]
                let ux0 = min(a.x0, b.x0), uy0 = min(a.y0, b.y0)
                let ux1 = max(a.x1, b.x1), uy1 = max(a.y1, b.y1)
                let grow = (ux1 - ux0) * (uy1 - uy0) - areaA - max(0, b.x1 - b.x0) * max(0, b.y1 - b.y0)
                if grow < best {
                    best = grow
                    bi = i
                    bj = j
                }
            }
        }
        let a = out[bi], b = out[bj]
        out[bi] = (min(a.x0, b.x0), min(a.y0, b.y0), max(a.x1, b.x1), max(a.y1, b.y1))
        out.remove(at: bj)
    }
    return out
}

/// The snow lying on one sheet at one size: the grid, what is written under it, sparse per-column
/// ledge index with cached `room` heights, and the mask the shader draws. Laid out and filled off
/// the main thread (or synchronously for blank sheets / offline export), then used on it alone.
final class SnowGrid {
    typealias Box = PaperRenderer.Box

    /// A cell with this much ink over it holds snow up.
    static let solid: UInt8 = 90
    private static let maxCells = 900_000.0
    private static let raiseBands = 16

    let cols: Int, rows: Int
    /// Sheet pixels to a cell.
    private(set) var cellW: Float, cellH: Float
    /// The deepest the snow lies, in cells.
    private(set) var depth: Float
    private var far: Int
    private var sheetW: Float, sheetH: Float
    let maskTex: MTLTexture
    /// The ink's cover is drawn into this, a cell to a pixel, and read from it.
    let coverTex: MTLTexture
    private(set) var ink: [UInt8] = []
    private(set) var snow: [Float] = []
    private(set) var mask: [UInt8] = []
    private(set) var hasSnow = false

    // Sparse per-column ledge index (sorted ascending by y) + cached single-precision `room`.
    private var colY: [[Int32]] = []
    private var colRoom: [[Float]] = []
    private var colFull: [UInt8] = []
    private var scratchY: [Int32] = []
    private(set) var ledgeTotal = 0
    private var snowLedgeCount = 0
    private var totalSnow: Double = 0
    private var totalRoom: Double = 0

    // Tight cell-space bounding box of all ledges currently holding snow.
    private var snowX0 = Int.max, snowY0 = Int.max, snowX1 = -1, snowY1 = -1
    private var maskClean = true
    private var inkClean = true
    private var maskOnGpuNonZero = false

    private var pendingRepaint: [Box] = []
    private var dirtyMask: [Box] = []
    private var bandL = [Int](repeating: Int.max, count: raiseBands)
    private var bandR = [Int](repeating: -1, count: raiseBands)
    private var bandT = [Int](repeating: Int.max, count: raiseBands)
    private var bandB = [Int](repeating: -1, count: raiseBands)

    /// A lump being gathered from neighbouring cells that lost their footing.
    private var shedding: (x: Int, y: Int, first: Int, sum: Float, top: Float)?
    /// Lumps that have come off, for the layer to let fall.
    var fallen: [SnowClump] = []
    private var incoming: [UInt8] = []

    static func dimensions(sheetW: Float, sheetH: Float, depthPx: Float) -> (cols: Int, rows: Int) {
        guard sheetW > 0, sheetH > 0, depthPx > 0 else { return (0, 0) }
        // Eight cells to the deepest drift, or fewer on a sheet that would need too many.
        var cell = depthPx / 8
        let wanted = Double(sheetW / cell) * Double(sheetH / cell)
        if wanted > maxCells { cell *= Float((wanted / maxCells).squareRoot()) }
        return (max(8, Int((sheetW / cell).rounded())), max(8, Int((sheetH / cell).rounded())))
    }

    init?(device: MTLDevice, sheetW: Float, sheetH: Float, depthPx: Float) {
        let dims = Self.dimensions(sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)
        guard dims.cols > 0, dims.rows > 0 else { return nil }
        cols = dims.cols
        rows = dims.rows
        cellW = sheetW / Float(cols)
        cellH = sheetH / Float(rows)
        depth = depthPx / cellH
        far = Int(depth / 0.68) + 2
        self.sheetW = sheetW
        self.sheetH = sheetH
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: cols, height: rows, mipmapped: false)
        d.storageMode = .shared
        d.usage = [.shaderRead]
        guard let maskTex = device.makeTexture(descriptor: d) else { return nil }
        d.usage = [.shaderRead, .renderTarget]
        guard let coverTex = device.makeTexture(descriptor: d) else { return nil }
        self.maskTex = maskTex
        self.coverTex = coverTex
    }

    /// Tight bounding box covering all lying snow and its shader shadow (sheet px), or nil.
    var snowBounds: (x0: Float, y0: Float, x1: Float, y1: Float)? {
        guard hasSnow, snowX1 >= snowX0, snowY1 >= snowY0 else { return nil }
        // Covers ±2 smoothing, ±1 bilinear sample tap, and (0.9, 1.5) cell右下 shadow offset.
        let padTop = Int((depth * 1.2).rounded(.up)) + 5
        let padBot = Int((0.3 * depth).rounded(.up)) + 6
        let x0 = Float(max(0, snowX0 - 5)) * cellW
        let y0 = Float(max(0, snowY0 - padTop)) * cellH
        let x1 = Float(min(cols, snowX1 + 6)) * cellW
        let y1 = Float(min(rows, snowY1 + padBot)) * cellH
        return x1 > x0 && y1 > y0 ? (x0, y0, x1, y1) : nil
    }

    private func ensureAllocated() {
        let n = cols * rows
        if ink.count != n {
            ink = [UInt8](repeating: 0, count: n)
            snow = [Float](repeating: 0, count: n)
            mask = [UInt8](repeating: 0, count: n)
            colY = [[Int32]](repeating: [], count: cols)
            colRoom = [[Float]](repeating: [], count: cols)
            colFull = [UInt8](repeating: 0, count: cols)
            scratchY = [Int32](repeating: 0, count: rows)
            inkClean = true
            maskClean = true
        }
    }

    @inline(__always)
    private func resetSnowBounds() {
        snowX0 = Int.max
        snowY0 = Int.max
        snowX1 = -1
        snowY1 = -1
    }

    @inline(__always)
    private func setSnow(_ x: Int, _ y: Int, _ idx: Int, to value: Float) {
        let prev = snow[idx]
        guard value != prev else { return }
        snow[idx] = value
        totalSnow += Double(value) - Double(prev)
        if prev == 0 && value > 0 {
            snowLedgeCount += 1
            hasSnow = true
            if x < snowX0 { snowX0 = x }
            if x > snowX1 { snowX1 = x }
            if y < snowY0 { snowY0 = y }
            if y > snowY1 { snowY1 = y }
        } else if prev > 0 && value == 0 {
            snowLedgeCount -= 1
            if snowLedgeCount <= 0 {
                snowLedgeCount = 0
                totalSnow = 0
                hasSnow = false
                resetSnowBounds()
            }
        }
    }

    /// Synchronously initializes an empty grid with zero GPU ink readback.
    func initBlank() {
        ensureAllocated()
        reset(sheetW: sheetW, sheetH: sheetH, depthPx: depth * cellH)
        mask.withUnsafeBytes { raw in
            maskTex.replace(region: MTLRegionMake2D(0, 0, cols, rows), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: cols)
        }
        maskOnGpuNonZero = false
    }

    /// Resets all ink, snow, mask, and sparse indices in-place for zero-allocation blank restarts.
    func reset(sheetW: Float, sheetH: Float, depthPx: Float) {
        ensureAllocated()
        self.sheetW = sheetW
        self.sheetH = sheetH
        cellW = sheetW / Float(cols)
        cellH = sheetH / Float(rows)
        depth = depthPx / cellH
        far = Int(depth / 0.68) + 2

        if !inkClean || ledgeTotal > 0 {
            ink.withUnsafeMutableBytes { _ = memset($0.baseAddress!, 0, $0.count) }
            for x in 0..<cols where !colY[x].isEmpty {
                colY[x].removeAll(keepingCapacity: true)
                colRoom[x].removeAll(keepingCapacity: true)
            }
            colFull.withUnsafeMutableBytes { _ = memset($0.baseAddress!, 0, $0.count) }
            inkClean = true
        } else {
            colFull.withUnsafeMutableBytes { _ = memset($0.baseAddress!, 0, $0.count) }
        }

        let hadMask = !maskClean || hasSnow || snowLedgeCount > 0 || maskOnGpuNonZero
        if !maskClean || hasSnow || snowLedgeCount > 0 {
            snow.withUnsafeMutableBytes { _ = memset($0.baseAddress!, 0, $0.count) }
            mask.withUnsafeMutableBytes { _ = memset($0.baseAddress!, 0, $0.count) }
            maskClean = true
        }
        ledgeTotal = 0
        snowLedgeCount = 0
        totalRoom = 0
        totalSnow = 0
        hasSnow = false
        resetSnowBounds()
        pendingRepaint.removeAll(keepingCapacity: true)
        dirtyMask.removeAll(keepingCapacity: true)
        shedding = nil
        fallen.removeAll(keepingCapacity: true)

        if hadMask {
            mask.withUnsafeBytes { raw in
                maskTex.replace(region: MTLRegionMake2D(0, 0, cols, rows), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: cols)
            }
            maskOnGpuNonZero = false
        }
    }

    /// Takes the whole sheet's ink as just drawn into `coverTex` and heaps the drifts
    /// `settled` full on it. Off the main thread (or sync in export), before anything else is asked.
    func fillIn(settled: Float) {
        ensureAllocated()
        ink.withUnsafeMutableBytes { raw in
            coverTex.getBytes(raw.baseAddress!, bytesPerRow: cols, from: MTLRegionMake2D(0, 0, cols, rows), mipmapLevel: 0)
        }
        rebuildFromInk(settled: settled)
        mask.withUnsafeBytes { raw in
            maskTex.replace(region: MTLRegionMake2D(0, 0, cols, rows), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: cols)
        }
        maskOnGpuNonZero = hasSnow
    }

    /// Rebuilds the sparse index, cached `room`, and optional initial snow from current `ink`.
    func rebuildFromInk(settled: Float) {
        ensureAllocated()
        if !maskClean || hasSnow || snowLedgeCount > 0 {
            snow.withUnsafeMutableBytes { _ = memset($0.baseAddress!, 0, $0.count) }
            mask.withUnsafeMutableBytes { _ = memset($0.baseAddress!, 0, $0.count) }
            maskClean = true
        }
        for x in 0..<cols {
            if !colY[x].isEmpty {
                colY[x].removeAll(keepingCapacity: true)
                colRoom[x].removeAll(keepingCapacity: true)
            }
            colFull[x] = 0
        }
        inkClean = false
        ledgeTotal = 0
        snowLedgeCount = 0
        totalRoom = 0
        totalSnow = 0
        hasSnow = false
        resetSnowBounds()
        pendingRepaint.removeAll(keepingCapacity: true)
        dirtyMask.removeAll(keepingCapacity: true)
        shedding = nil
        fallen.removeAll(keepingCapacity: true)

        // Row-major single pass builds all sparse column ledge lists with sequential memory access.
        let solid = Self.solid
        for y in 0..<rows {
            let row = y * cols
            let prev = (y - 1) * cols
            let y32 = Int32(y)
            for x in 0..<cols {
                if ink[row + x] >= solid && (y == 0 || ink[prev + x] < solid) {
                    colY[x].append(y32)
                    ledgeTotal += 1
                }
            }
        }

        // Populate cached rooms and optionally settle initial drifts.
        for x in 0..<cols {
            let count = colY[x].count
            if count == 0 {
                colFull[x] = 1
                continue
            }
            var rooms = [Float](repeating: 0, count: count)
            var anyNeed = false
            for k in 0..<count {
                let y = Int(colY[x][k])
                let r = computeRoom(x, y)
                rooms[k] = r
                totalRoom += Double(r)
                if settled > 0, r > 0 {
                    let h = r * settled
                    setSnow(x, y, y * cols + x, to: h)
                    if h < r { anyNeed = true }
                } else if r > 0 {
                    anyNeed = true
                }
            }
            colRoom[x] = rooms
            if !anyNeed { colFull[x] = 1 }
        }

        if hasSnow {
            queueRepaint((0, 0, cols, rows))
            flushMask()
        }
        dirtyMask.removeAll(keepingCapacity: true)
    }

    /// How full the drifts are, taken all together, 0…1. O(1).
    func fill(every step: Int = 1) -> Float {
        guard hasSnow, totalRoom > 0 else { return 0 }
        return Float(min(1.0, max(0.0, totalSnow / totalRoom)))
    }

    // MARK: The grid

    @inline(__always)
    func isLedge(_ x: Int, _ y: Int) -> Bool {
        ink[y * cols + x] >= Self.solid && (y == 0 || ink[(y - 1) * cols + x] < Self.solid)
    }

    /// Index in `colY[x]` of the ledge at `y` or within `reach` cells of it; nil if none.
    /// Uses `withUnsafeBufferPointer` to borrow `colY[x]` with zero ARC retain/release traffic.
    @inline(__always)
    private func ledgeIndex(near y: Int, column x: Int, reach: Int) -> Int? {
        guard x >= 0, x < cols else { return nil }
        return colY[x].withUnsafeBufferPointer { ys in
            let count = ys.count
            guard count > 0 else { return nil }
            let target = Int32(y)
            let k = findFirstGE(ys, target: target)
            if k < count && ys[k] == target { return k }
            guard reach > 0 else { return nil }
            let dLo = k > 0 ? y - Int(ys[k - 1]) : reach + 1
            let dHi = k < count ? Int(ys[k]) - y : reach + 1
            // Tie-break matches the reference scan order: y - d is checked before y + d.
            if dLo <= dHi { return dLo <= reach ? k - 1 : nil }
            return dHi <= reach ? k : nil
        }
    }

    /// The top of a stroke in column `x`, at `y` or within `reach` cells of it.
    @inline(__always)
    private func ledge(near y: Int, column x: Int, reach: Int) -> Int? {
        guard x >= 0, x < cols else { return nil }
        return colY[x].withUnsafeBufferPointer { ys in
            let count = ys.count
            guard count > 0 else { return nil }
            let target = Int32(y)
            let k = findFirstGE(ys, target: target)
            if k < count && ys[k] == target { return y }
            guard reach > 0 else { return nil }
            let dLo = k > 0 ? y - Int(ys[k - 1]) : reach + 1
            let dHi = k < count ? Int(ys[k]) - y : reach + 1
            if dLo <= dHi { return dLo <= reach ? Int(ys[k - 1]) : nil }
            return dHi <= reach ? Int(ys[k]) : nil
        }
    }

    @inline(__always)
    private func lattice(_ i: Int, _ j: Int) -> Float {
        var n = UInt32(truncatingIfNeeded: i &* 374_761_393 &+ j &* 668_265_263)
        n = (n ^ (n >> 13)) &* 1_274_126_177
        return Float((n ^ (n >> 16)) & 0xffff) / 65535
    }

    /// A slow wave over the sheet, 0…1: drifts are deeper in some places than in others.
    private func swell(_ x: Int, _ y: Int) -> Float {
        let k = 1 / (depth * 1.7)
        let fx = Float(x) * k, fy = Float(y) * k
        let ix = Int(fx.rounded(.down)), iy = Int(fy.rounded(.down))
        var tx = fx - Float(ix), ty = fy - Float(iy)
        tx = tx * tx * (3 - 2 * tx)
        ty = ty * ty * (3 - 2 * ty)
        let a = lattice(ix, iy), b = lattice(ix + 1, iy), c = lattice(ix, iy + 1), d = lattice(ix + 1, iy + 1)
        return (a + (b - a) * tx) + ((c + (d - c) * tx) - (a + (b - a) * tx)) * ty
    }

    /// How thick the stroke is under the ledge at (x, y), in cells: the lesser of how far it
    /// runs down from there and how far across, half way down. Only looked into as far as
    /// matters to the deepest drift.
    private func girth(_ x: Int, _ y: Int) -> Float {
        let far = self.far
        var down = 1
        while down < far, y + down < rows, ink[(y + down) * cols + x] >= Self.solid { down += 1 }
        guard down < far else {
            // Deep enough: it is as thick as it is wide.
            return Float(min(far, across(x, y + far / 2, far)))
        }
        return Float(min(down, across(x, y + down / 2, far)))
    }

    /// How many cells of ink lie in a row through (x, y), counted no further than `far`.
    private func across(_ x: Int, _ y: Int, _ far: Int) -> Int {
        guard y < rows else { return far }
        let row = y * cols
        var n = 1, l = x - 1, r = x + 1
        while n < far, l >= 0, ink[row + l] >= Self.solid { n += 1; l -= 1 }
        while n < far, r < cols, ink[row + r] >= Self.solid { n += 1; r += 1 }
        return n
    }

    /// How deep the snow can lie on the ledge at (x, y), in cells: the full depth on a level
    /// top, less the steeper the edge runs and towards the end of a stroke.
    private func computeRoom(_ x: Int, _ y: Int) -> Float {
        func steep(_ dx: Int) -> Float {
            guard let other = ledge(near: y, column: x + dx, reach: 7) else { return 3 }
            return Float(abs(other - y)) / 2
        }
        let flat = min(1, 1 - 0.26 * (steep(-2) + steep(2)) / 2)
        // Nothing stays on an edge that is all but upright.
        guard flat >= 0.3 else { return 0 }
        // A thin stroke carries a thin drift: about two thirds of its own width, so that heavy
        // snow does not bury fine writing.
        return min(depth * flat * (0.66 + 0.5 * swell(x, y)), max(1.3, 0.68 * girth(x, y)))
    }

    /// Drops one fine-snow grain into column `x` starting from `yStart` (wrapping to 0), settling on
    /// the first ledge with room. Exact equivalent of scanning all `rows`, in O(log K + K).
    func dustAt(_ x: Int, yStart: Int, amount: Float, spread: Int) -> Bool {
        guard x >= 0, x < cols, colFull[x] == 0 else { return false }
        var hit: (y: Int, most: Float)?
        colY[x].withUnsafeBufferPointer { ys in
            let count = ys.count
            guard count > 0 else { return }
            colRoom[x].withUnsafeBufferPointer { rooms in
                snow.withUnsafeBufferPointer { sBuf in
                    let start = findFirstGE(ys, target: Int32(yStart))
                    for n in 0..<count {
                        let k = start + n < count ? start + n : start + n - count
                        let y = Int(ys[k])
                        let most = rooms[k]
                        if most > 0, sBuf[y * cols + x] < most * 0.97 {
                            hit = (y, most)
                            return
                        }
                    }
                }
            }
        }
        guard let hit else { return false }
        return settleAt(x, hit.y, most: hit.most, amount: amount, spread: spread)
    }

    /// Lays `amount` cells of snow on the ledge at (x, y) and, thinning out, on the ledges
    /// beside it. False when the ledge is full or not a ledge.
    func settle(_ x: Int, _ y: Int, amount: Float, spread: Int) -> Bool {
        guard let idx = ledgeIndex(near: y, column: x, reach: 0) else { return false }
        let most = colRoom[x][idx]
        guard most > 0, snow[y * cols + x] < most * 0.97 else { return false }
        return settleAt(x, y, most: most, amount: amount, spread: spread)
    }

    private func settleAt(_ x: Int, _ y: Int, most: Float, amount: Float, spread: Int) -> Bool {
        var lowest = y, highest = y
        for side in [-1, 1] {
            var at = y
            for step in (side == -1 ? 0 : 1)...spread {
                let xx = x + side * step
                guard let lIdx = ledgeIndex(near: at, column: xx, reach: 2) else { break }
                let yy = Int(colY[xx][lIdx])
                at = yy
                let t = Float(step) / Float(spread + 1)
                let j = yy * cols + xx
                let full = colRoom[xx][lIdx]
                let cur = snow[j]
                if cur < full {
                    setSnow(xx, yy, j, to: min(full, cur + amount * (0.5 + 0.5 * cos(t * .pi))))
                }
                lowest = max(lowest, yy)
                highest = min(highest, yy)
            }
        }
        queueRepaint((x - spread - 2, highest - Int(depth) - 3, x + spread + 3, lowest + 5))
        return true
    }

    /// Brings the snow on every ledge in the columns `x0..<x1` nearer to full, by `share` of what is missing.
    func raise(from x0: Int, to x1: Int, by share: Float) {
        let loX = max(0, x0), hiX = min(cols, x1)
        guard hiX > loX else { return }
        let bands = Self.raiseBands
        for b in 0..<bands {
            bandL[b] = Int.max
            bandR[b] = -1
            bandT[b] = Int.max
            bandB[b] = -1
        }
        var anyChanged = false
        for x in loX..<hiX {
            if colFull[x] != 0 { continue }
            let ys = colY[x]
            let count = ys.count
            if count == 0 {
                colFull[x] = 1
                continue
            }
            let rooms = colRoom[x]
            var anyMissing = false
            for k in 0..<count {
                let full = rooms[k]
                guard full > 0 else { continue }
                let y = Int(ys[k])
                let i = y * cols + x
                let cur = snow[i]
                let missing = full - cur
                guard missing > 0 else { continue }
                let next = missing < 0.03 * full ? full : cur + missing * share
                setSnow(x, y, i, to: next)
                if next < full { anyMissing = true }
                anyChanged = true
                let b = min(bands - 1, (y * bands) / rows)
                if x < bandL[b] { bandL[b] = x }
                if x > bandR[b] { bandR[b] = x }
                if y < bandT[b] { bandT[b] = y }
                if y > bandB[b] { bandB[b] = y }
            }
            if !anyMissing { colFull[x] = 1 }
        }
        guard anyChanged else { return }
        let padTop = Int(depth) + 3
        var open = false
        var curX0 = 0, curY0 = 0, curX1 = 0, curY1 = 0
        for b in 0..<bands {
            guard bandR[b] >= 0 else { continue }
            let bx0 = bandL[b] - 2, by0 = bandT[b] - padTop
            let bx1 = bandR[b] + 3, by1 = bandB[b] + 5
            if open && by0 <= curY1 + 4 {
                curX0 = min(curX0, bx0)
                curY0 = min(curY0, by0)
                curX1 = max(curX1, bx1)
                curY1 = max(curY1, by1)
            } else {
                if open { queueRepaint((curX0, curY0, curX1, curY1)) }
                curX0 = bx0; curY0 = by0; curX1 = bx1; curY1 = by1
                open = true
            }
        }
        if open { queueRepaint((curX0, curY0, curX1, curY1)) }
    }

    private func queueRepaint(_ box: Box) {
        let x0 = max(0, box.x0), y0 = max(0, box.y0), x1 = min(cols, box.x1), y1 = min(rows, box.y1)
        guard x1 > x0, y1 > y0 else { return }
        pendingRepaint.append((x0, y0, x1, y1))
    }

    /// Coalesces all queued repaint regions and rasterizes them into `mask` once per disjoint box.
    func flushMask() {
        guard !pendingRepaint.isEmpty else { return }
        let boxes = pendingRepaint.count > 1 ? mergeSnowDirtyBoxes(pendingRepaint, maxBoxes: 16, pad: 4) : pendingRepaint
        pendingRepaint.removeAll(keepingCapacity: true)
        for b in boxes { repaintBox(b) }
    }

    /// Draws the snow inside the clamped `box` (cells) into the mask again using sparse ledges.
    private func repaintBox(_ box: Box) {
        let x0 = box.x0, y0 = box.y0, x1 = box.x1, y1 = box.y1
        guard x1 > x0, y1 > y0 else { return }
        maskClean = false
        let lap = 0.3 * depth
        let width = x1 - x0
        if width >= 32 {
            let cols = self.cols
            mask.withUnsafeMutableBytes { raw in
                let base = raw.baseAddress!
                for y in y0..<y1 { _ = memset(base + y * cols + x0, 0, width) }
            }
        } else {
            for y in y0..<y1 {
                let row = y * cols
                for x in x0..<x1 { mask[row + x] = 0 }
            }
        }
        // Ledges outside the box whose snow reaches into it.
        let from = max(0, y0 - Int(lap) - 3), to = min(rows, y1 + Int(depth * 1.2) + 4)
        //let cols = self.cols
        snow.withUnsafeBufferPointer { sBuf in
            mask.withUnsafeMutableBufferPointer { mBuf in
                for x in x0..<x1 {
                    let count = colY[x].count
                    guard count > 0 else { continue }
                    colY[x].withUnsafeBufferPointer { ys in
                        var k = findFirstGE(ys, target: Int32(from))
                        while k < count {
                            let y = Int(ys[k])
                            if y >= to { break }
                            k += 1
                            let h = sBuf[y * cols + x]
                            guard h > 0 else { continue }
                            // From the top of the drift down to a little way over the ink. Both run with
                            // their neighbours': a stroke's edge climbs a cell at a time, the snow on it
                            // does not.
                            var top = (Float(y) - h) * 2, base = Float(y) * 2, weight: Float = 2
                            var left = y, right = y
                            for d in 1...2 {
                                let kw: Float = d == 1 ? 1.5 : 0.75
                                if let yy = ledge(near: left, column: x - d, reach: 2) {
                                    let hs = sBuf[yy * cols + x - d]
                                    if hs > 0 {
                                        left = yy
                                        top += (Float(yy) - hs) * kw
                                        base += Float(yy) * kw
                                        weight += kw
                                    }
                                }
                                if let yy = ledge(near: right, column: x + d, reach: 2) {
                                    let hs = sBuf[yy * cols + x + d]
                                    if hs > 0 {
                                        right = yy
                                        top += (Float(yy) - hs) * kw
                                        base += Float(yy) * kw
                                        weight += kw
                                    }
                                }
                            }
                            top /= weight
                            let bottom = max(base / weight, Float(y)) + min(0.3 * h + 0.2, lap)
                            let a = max(y0, Int(top.rounded(.down))), b = min(y1, Int(bottom.rounded(.up)))
                            guard b > a else { continue }
                            for c in a..<b {
                                let covered = min(bottom, Float(c + 1)) - max(top, Float(c))
                                let value = UInt8(max(0, min(255, covered * 255)))
                                let idx = c * cols + x
                                if value > mBuf[idx] { mBuf[idx] = value }
                            }
                        }
                    }
                }
            }
        }
        dirtyMask.append((x0, y0, x1, y1))
    }

    /// Coalesces pending repaints, bakes the mask, and sends dirty mask boxes to the GPU.
    func flush() {
        flushMask()
        guard !dirtyMask.isEmpty else { return }
        let boxes = dirtyMask.count > 16 ? mergeSnowDirtyBoxes(dirtyMask, maxBoxes: 16, pad: 4) : dirtyMask
        dirtyMask.removeAll(keepingCapacity: true)
        mask.withUnsafeBytes { raw in
            let base = raw.baseAddress!
            for b in boxes {
                maskTex.replace(region: MTLRegionMake2D(b.x0, b.y0, b.x1 - b.x0, b.y1 - b.y0), mipmapLevel: 0,
                                withBytes: base + b.y0 * cols + b.x0, bytesPerRow: cols)
            }
        }
        maskOnGpuNonZero = true
    }

    // MARK: Reading the ink

    /// Splices column `x`'s sparse ledge list over `[y0, y1)` to match updated `ink`.
    /// Returns true if any ledge in the column changed.
    private func spliceColumn(_ x: Int, _ y0: Int, _ y1: Int) -> Bool {
        let solid = Self.solid
        var newLen = 0
        for y in y0..<y1 {
            if ink[y * cols + x] >= solid && (y == 0 || ink[(y - 1) * cols + x] < solid) {
                scratchY[newLen] = Int32(y)
                newLen += 1
            }
        }
        let oldCount = colY[x].count
        if oldCount == 0 && newLen == 0 { return false }
        let lo = findFirstGE(colY[x], target: Int32(y0))
        let hi = findFirstGE(colY[x], target: Int32(y1))
        let oldSlice = hi - lo
        if oldSlice == 0 && newLen == 0 { return false }

        if oldSlice > 0 {
            let rooms = colRoom[x]
            for k in lo..<hi { totalRoom -= Double(rooms[k]) }
        }
        ledgeTotal += newLen - oldSlice
        if ledgeTotal == 0 { totalRoom = 0 }

        if newLen == 0 {
            colY[x].removeSubrange(lo..<hi)
            colRoom[x].removeSubrange(lo..<hi)
        } else {
            colY[x].replaceSubrange(lo..<hi, with: scratchY[0..<newLen])
            colRoom[x].replaceSubrange(lo..<hi, with: repeatElement(Float(0), count: newLen))
        }
        return true
    }

    /// Takes the ink's cover inside `box` (cells) as just drawn into `coverTex`.
    func read(_ box: Box, allowCreepAndShed: Bool = true, capFill: Float? = nil) {
        let w = box.x1 - box.x0, h = box.y1 - box.y0
        guard w > 0, h > 0, !ink.isEmpty else { return }
        if incoming.count < w * h { incoming = [UInt8](repeating: 0, count: w * h) }
        incoming.withUnsafeMutableBytes { raw in
            coverTex.getBytes(raw.baseAddress!, bytesPerRow: w, from: MTLRegionMake2D(box.x0, box.y0, w, h), mipmapLevel: 0)
        }
        incoming.withUnsafeBufferPointer { buf in
            read(box, coverBytes: buf.baseAddress!, bytesPerRow: w, allowCreepAndShed: allowCreepAndShed, capFill: capFill)
        }
    }

    /// Updates ink, sparse ledge index, cached `room` heights, and lost snow from `coverBytes`
    /// covering `box` (row stride `bytesPerRow`). Shared by GPU readback and deterministic tests.
    /// When `allowCreepAndShed` is false (timeline rewind), removed ledges clear directly without
    /// spawning falling `SnowClump`s or migrating snow onto neighbouring strokes; optional `capFill`
    /// clamps surviving snow heights to `room * capFill`.
    func read(_ box: Box, coverBytes: UnsafePointer<UInt8>, bytesPerRow: Int,
              allowCreepAndShed: Bool = true, capFill: Float? = nil) {
        let w = box.x1 - box.x0, h = box.y1 - box.y0
        guard w > 0, h > 0, !ink.isEmpty else { return }
        var x0 = Int.max, x1 = -1, y0 = Int.max, bottom = -1
        let solid = Self.solid, cols = cols
        var anyInkChanged = false
        ink.withUnsafeMutableBufferPointer { old in
            for r in 0..<h {
                let o = old.baseAddress! + (box.y0 + r) * cols + box.x0
                let n = coverBytes + r * bytesPerRow
                guard memcmp(o, n, w) != 0 else { continue }
                anyInkChanged = true
                var first = -1, last = -1
                for c in 0..<w where (o[c] >= solid) != (n[c] >= solid) {
                    if first < 0 { first = c }
                    last = c
                }
                memcpy(o, n, w)
                guard first >= 0 else { continue }
                x0 = min(x0, box.x0 + first)
                x1 = max(x1, box.x0 + last + 1)
                y0 = min(y0, box.y0 + r)
                bottom = box.y0 + r + 1
            }
        }
        if anyInkChanged { inkClean = false }
        var lost = false
        if bottom > y0 {
            // A cell is a ledge by the cell above it, so the row under the change may have changed too.
            let y1 = min(rows, bottom + 1)

            // Pass 1: handle snow on old ledges that ceased to be ledges before splicing them out.
            if hasSnow {
                for x in x0..<x1 {
                    let ys = colY[x]
                    let count = ys.count
                    guard count > 0 else { continue }
                    var k = findFirstGE(ys, target: Int32(y0))
                    while k < count {
                        let y = Int(ys[k])
                        if y >= y1 { break }
                        k += 1
                        let i = y * cols + x
                        let height = snow[i]
                        guard height > 0, !isLedge(x, y) else { continue }
                        setSnow(x, y, i, to: 0)
                        lost = true
                        if allowCreepAndShed {
                            // Wet ink creeps: an edge that moved by a cell or two keeps its snow.
                            var kept = false
                            for dy in [-1, 1, -2, 2] {
                                let ny = y + dy
                                guard ny >= 0, ny < rows else { continue }
                                let j = ny * cols + x
                                if isLedge(x, ny), snow[j] == 0 {
                                    setSnow(x, ny, j, to: height)
                                    kept = true
                                    break
                                }
                            }
                            if !kept { shed(x, y, height) }
                        }
                    }
                }
                if allowCreepAndShed { dropShed() }
            }

            // Pass 2: splice sparse ledge lists in changed columns.
            for x in x0..<x1 {
                if spliceColumn(x, y0, y1) { colFull[x] = 0 }
            }

            // Pass 3: recompute cached `room` in the affected neighbourhood.
            // `girth`/`across` reach ±far horizontally and [y0-far, y1) vertically;
            // `steep(±2)` reaches ±2 horizontally and ±7 vertically (note `far` may be < 7 on small size).
            let far = self.far
            let rx0 = max(0, x0 - far), rx1 = min(cols, x1 + far)
            let sx0 = max(0, x0 - 2), sx1 = min(cols, x1 + 2)
            let ry0 = max(0, y0 - far)
            let sy0 = max(0, y0 - max(far, 7))
            let sy1 = min(rows, y1 + 8)
            for x in rx0..<rx1 {
                let ys = colY[x]
                let count = ys.count
                guard count > 0 else { continue }
                let inSteep = x >= sx0 && x < sx1
                let startY = inSteep ? sy0 : ry0
                let endY = inSteep ? sy1 : y1
                var k = findFirstGE(ys, target: Int32(startY))
                while k < count {
                    let y = Int(ys[k])
                    if y >= endY { break }
                    let prev = colRoom[x][k]
                    let next = computeRoom(x, y)
                    if next != prev {
                        colRoom[x][k] = next
                        totalRoom += Double(next) - Double(prev)
                        if next > prev { colFull[x] = 0 }
                    }
                    k += 1
                }
            }
            if lost { queueRepaint((x0 - 2, y0 - Int(depth * 1.2) - 3, x1 + 2, y1 + Int(0.3 * depth) + 3)) }
        }

        // Pass 4 (timeline rewind): cap surviving snow to `room * capFill` so scrubbing back
        // never leaves finished 100% drifts sitting on early strokes.
        if let rawCap = capFill, hasSnow {
            let cap = max(0, min(1, rawCap))
            var cx0 = Int.max, cy0 = Int.max, cx1 = -1, cy1 = -1
            for x in 0..<cols {
                let count = colY[x].count
                guard count > 0 else { continue }
                var anyUncapped = false
                for k in 0..<count {
                    let y = Int(colY[x][k])
                    let full = colRoom[x][k]
                    let limit = full * cap
                    let i = y * cols + x
                    let cur = snow[i]
                    if cur > limit {
                        setSnow(x, y, i, to: limit)
                        if x < cx0 { cx0 = x }
                        if x > cx1 { cx1 = x }
                        if y < cy0 { cy0 = y }
                        if y > cy1 { cy1 = y }
                    }
                    if snow[i] < full { anyUncapped = true }
                }
                if anyUncapped { colFull[x] = 0 }
            }
            if cx1 >= cx0 {
                queueRepaint((cx0 - 2, cy0 - Int(depth * 1.2) - 3, cx1 + 3, cy1 + Int(0.3 * depth) + 4))
            }
        }

        if ledgeTotal == 0 {
            totalRoom = 0
            totalSnow = 0
            snowLedgeCount = 0
            hasSnow = false
            resetSnowBounds()
        } else if snowLedgeCount == 0 {
            totalSnow = 0
            hasSnow = false
            resetSnowBounds()
        }
    }

    /// The snow on (x, y) has nothing under it any more: it goes into a lump with its
    /// neighbours' and falls.
    private func shed(_ x: Int, _ y: Int, _ height: Float) {
        if let s = shedding, x - s.x <= 1, abs(y - s.y) <= 3, x - s.first < 3 {
            shedding = (x, y, s.first, s.sum + height, min(s.top, Float(y) - height))
        } else {
            dropShed()
            shedding = (x, y, x, height, Float(y) - height)
        }
    }

    private func dropShed() {
        guard let s = shedding else { return }
        shedding = nil
        let radius = max(1.1, min(depth * 0.9, (s.sum / .pi).squareRoot() * 1.5))
        fallen.append(SnowClump(x: (Float(s.first + s.x) / 2 + 0.5) * cellW,
                                y: (s.top + Float(s.y)) / 2 * cellH,
                                vx: Float.random(in: -0.035...0.035) * min(sheetW, sheetH),
                                vy: 0,
                                radius: radius * cellW * Float.random(in: 0.8...1.1),
                                wait: Float.random(in: 0...0.18),
                                seed: Float.random(in: 0...1)))
    }
}

/// What the snow is like for the size (0…1) it is set to in 特效: the desk's snow and the snow
/// drawn over a clip of it go by the same.
enum SnowLook {
    /// How deep it can lie on a sheet `short` across its shorter side.
    static func depth(short: Float, size: Double) -> Float { short * Float(0.005 + 0.023 * size) }
    /// A flake's radius; `big` (0…1) is how large it is among the others.
    static func radius(depth: Float, big: Float) -> Float { depth * (0.17 + 0.23 * big * big) }
    /// How many are in the air: fewer, the larger they are.
    static func count(size: Double) -> Int { Int(240 - 110 * size) }
    /// How much faster the larger ones come down.
    static func haste(size: Double) -> Double { 0.85 + 0.5 * size }
}
