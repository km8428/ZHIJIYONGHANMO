import Metal
import QuartzCore
import UIKit
import simd

/// 特效：青苔. Moss takes hold on the upper edges of what is written, in a few places first, and
/// creeps out from there. It is drawn over the finished picture and is no part of the ink.
///
/// The ink is read back coarsely, a cell to a few sheet pixels, when it changes. Where a stroke
/// has an upper edge a `Clump` is planted: a few tufts that grow together. Where one stands, how
/// large it gets and when it comes up all follow from its place on the sheet, so the same writing
/// always grows the same moss, and only how far it has grown is kept with the work.
/// Once grown nothing moves, and the sheet is not drawn again on its account.
final class MossLayer {
    /// Layout must match `Blade` in Moss.metal.
    private struct Blade {
        var a: SIMD4<Float>
        var b: SIMD4<Float>
        var c: SIMD4<Float>
    }

    /// Layout must match `MossU` in Moss.metal.
    private struct Uniforms {
        var rect: SIMD4<Float>
        var view: SIMD4<Float>
        var sheet: SIMD4<Float>
        var timing: SIMD4<Float>
    }

    private struct Tuft {
        /// From the middle of the clump's foot, sheet pixels.
        var dx: Float, dy: Float
        var width: Float
        var tile: Float
        var lean: Float
        var mirror: Float
        var tint: SIMD3<Float>
        /// What is drawn over what: the ones behind first (0…3).
        var depth: UInt8
        /// When it comes up, 0…1 of the time all of it takes.
        var after: Float
    }

    /// 露珠.
    private struct Bead {
        var dx: Float, dy: Float
        var radius: Float
        var seed: Float
        var after: Float
    }

    private struct Clump {
        var id: Int32
        var column: Int32, row: Int32
        /// Where it stands, and where the edge under it is now: wet ink creeps.
        var y: Float, footing: Float
        /// How high the moss stands here, sheet pixels.
        var tall: Float
        /// `growthClock` value at which this clump had age 0.
        var birthClock: Float
        /// Frozen age captured when the clump loses its footing.
        var frozenAge: Float
        /// Seconds since what it stood on went; `< 0` while standing, `.infinity` once gone.
        var lost: Float
        /// Contiguous slice into `MossLayer.tufts` and `MossLayer.beads`.
        var tuftStart: Int32
        var tuftCount: UInt8
        var beadStart: Int32
        var beadCount: UInt8
        /// Bit 0: rich, Bit 1: falls, Bit 2: active (tracked in `activeIndices`).
        var flags: UInt8

        @inline(__always) var isRich: Bool { (flags & 1) != 0 }
        @inline(__always) var falls: Bool {
            get { (flags & 2) != 0 }
            set { if newValue { flags |= 2 } else { flags &= ~2 } }
        }
        @inline(__always) var isActive: Bool {
            get { (flags & 4) != 0 }
            set { if newValue { flags |= 4 } else { flags &= ~4 } }
        }
        @inline(__always) var isStanding: Bool { lost < 0 }
        @inline(__always) var isDead: Bool { lost == .infinity }
    }

    private final class Pipelines {
        let tuft: MTLRenderPipelineState, shadow: MTLRenderPipelineState, dew: MTLRenderPipelineState, cache: MTLRenderPipelineState
        let sampler: MTLSamplerState
        let atlas: MTLTexture

        private static let lock = NSLock()
        private static var made: [ObjectIdentifier: Pipelines] = [:]
        static func shared(for device: MTLDevice) -> Pipelines? {
            lock.lock()
            defer { lock.unlock() }
            let key = ObjectIdentifier(device)
            if let hit = made[key] { return hit }
            let new = Pipelines(device: device)
            made[key] = new
            return new
        }

        private init?(device: MTLDevice) {
            guard let library = device.makeDefaultLibrary() else { return nil }
            func pipeline(_ vertex: String, _ fragment: String) -> MTLRenderPipelineState? {
                EffectKit.pipeline(vertex, fragment, library: library, device: device)
            }
            guard let tuft = pipeline("moss_vert", "moss_frag"), let shadow = pipeline("moss_vert", "moss_shadow_frag"),
                  let dew = pipeline("dew_vert", "dew_frag"), let cache = pipeline("moss_cache_vert", "moss_cache_frag"),
                  let sampler = EffectKit.sampler(device), let atlas = EffectKit.atlas("MossAtlas", device: device) else { return nil }
            (self.tuft, self.shadow, self.dew, self.cache, self.sampler, self.atlas) = (tuft, shadow, dew, cache, sampler, atlas)
        }
    }

    static func prewarm() {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        _ = Pipelines.shared(for: device)
    }

    /// From bare to fully grown, on the clumps' own clock: how long that is in seconds, `look` says.
    private static let span: Float = 36
    /// How much of that one tuft takes, once it is up.
    private static let rise: Float = 0.3
    private static let falling: Float = 0.9
    private static let maxBlades = 9000
    /// A cell with this much ink over it is a stroke's.
    private static let solid: UInt8 = 90

    /// How it is set to grow.
    var look: MossEffect {
        didSet {
            if sheetW > 0, look.size != oldValue.size || look.flowers != oldValue.flowers { resized = true }
            // It comes up anew, to be seen at the pace it was given.
            if look.speed != oldValue.speed {
                growthClock = 0
                var hasStanding = false
                for i in clumps.indices where clumps[i].isStanding {
                    clumps[i].birthClock = 0
                    hasStanding = true
                }
                maxBirthClock = hasStanding ? 0 : -.infinity
                stale = true
                invalidateCache()
            }
        }
    }
    private var size: Double { look.size }
    /// 雪 that lies on it, 0…1.
    var frost: Float = 0
    private var frosting = false
    /// 露水, how much of it has gathered, 0…1.
    private var dew: Float = 0
    private var clock: Float = 0
    /// Monotonic clock in clump-age units; GPU shaders derive per-tuft growth from `growthClock - birthClock`.
    private var growthClock: Float = 0
    /// Largest `birthClock` among standing clumps; once `growthClock >= maxBirthClock + span`, all standing clumps are full.
    private var maxBirthClock: Float = -.infinity
    /// Reduce Motion: the dew does not glint.
    private let calm = UIAccessibility.isReduceMotionEnabled
    var on = true
    private var opacity: Float = 0
    var isLive: Bool { on || opacity > 0 }
    var hasPendingWork: Bool { sensing || awaiting != nil }

    /// So many times faster than that clock it grows at the least.
    var haste: Float = 1
    /// How many times as fast as it was written a playback goes: the moss keeps up with it.
    var times: Float = 1
    /// The seconds left until all of it is to be up; nil where there is no hurry.
    var due: Double?
    /// Even then it is seen to grow: from bare to full in no less than this, by the playback's
    /// speed, and where it came up at the last moment.
    private static let briskest: Float = 1, hurried: Float = 0.4

    private let device: MTLDevice
    private let pipes: Pipelines
    private var buffers: [MTLBuffer?] = [nil, nil, nil]
    private var turn = 0
    private var count = 0, dropCount = 0

    /// Cached offscreen render of settled (static) moss shadows + tufts so snow/butterflies/dew
    /// frames composite 1 quad instead of re-drawing up to 18,000 overlapping instances.
    private var mossCache: MTLTexture?
    private var cacheValid = false
    private var cacheOriginX = 0, cacheOriginY = 0
    private var cachedRect = SIMD4<Float>(repeating: 0)
    private var cachedTargetW = 0, cachedTargetH = 0
    private var cachedFrost: Float = -1
    private var staticStreak = 0
    private var lastStaticRect = SIMD4<Float>(repeating: 0)
    private var lastStaticW = 0, lastStaticH = 0
    private var lastStaticFrost: Float = -1

    private var sheetW: Float = 0, sheetH: Float = 0
    private var cols = 0, rows = 0
    private var cell: Float = 1
    private var ink: [UInt8] = []
    private var fresh: [UInt8] = []
    private var cover: MTLTexture?

    /// Flat contiguous pools (zero per-clump heap allocations).
    private var clumps: [Clump] = []
    private var tufts: [Tuft] = []
    private var beads: [Bead] = []
    /// Per-column singly-linked list of clump indices for O(1) column lookup in `tend` and `perchPosition`.
    private var colHead: [Int32] = []
    private var clumpNextInCol: [Int32] = []
    /// Indices of rich clumps (candidates for butterfly perches).
    private var richClumps: [Int] = []
    /// Indices of clumps currently falling or creeping (`footing != y`).
    private var activeIndices: [Int] = []
    private var standingCount = 0
    private var fallingCount = 0
    private var deadCount = 0
    /// Reusable per-depth scratch buckets (depths 0…3) for linear-ish buffer builds.
    private var buckets: [[(y: Float, blade: Blade)]] = [[], [], [], []]

    /// How far it had come on a sheet that has not been read yet.
    private var awaiting: Float?
    private var resized = false
    private var lastResize = -1.0
    private var dirty: PaperRenderer.Box?
    private var sensing = false
    private var lastSense = -1.0
    /// Goes up when another sheet is laid out: a reading of the old one is of no use.
    private var generation = 0
    /// Something of it changes from one frame to the next.
    private var moving = false
    private var stale = true
    /// True when the last buffer rebuild hit `maxBlades` during growth and needs periodic sprout refreshes.
    private var overflowGrowing = false
    private var lastOverflowClock: Float = -.infinity
    /// Whether `dropCount` currently reflects `beads` for standing clumps.
    private var dropsBuilt = false

    init?(device: MTLDevice, look: MossEffect) {
        guard let pipes = Pipelines.shared(for: device) else { return nil }
        self.device = device
        self.pipes = pipes
        self.look = look
    }

    @inline(__always)
    private var isGrowing: Bool { maxBirthClock.isFinite && growthClock < maxBirthClock + Self.span }

    var pace: Int? {
        if fallingCount > 0 || opacity < 1 || !on { return 60 }
        return stale || moving || frosting || dew != (look.dew ? 1 : 0) || (dew > 0 && !calm && standingCount > 0) || resized || sensing || dirty != nil || awaiting != nil ? 30 : nil
    }

    var fill: Double {
        if let awaiting { return Double(awaiting) }
        guard standingCount > 0 else { return 0 }
        if !isGrowing { return 1 }
        var sum: Float = 0
        var n = 0
        let invSpan = 1 / Self.span
        for c in clumps where c.isStanding {
            sum += min(1, max(0, (growthClock - c.birthClock) * invSpan))
            n += 1
        }
        return n > 0 ? Double(sum / Float(n)) : 0
    }

    private func invalidateCache() {
        cacheValid = false
        staticStreak = 0
    }

    private func clearClumps() {
        clumps.removeAll(keepingCapacity: true)
        tufts.removeAll(keepingCapacity: true)
        beads.removeAll(keepingCapacity: true)
        clumpNextInCol.removeAll(keepingCapacity: true)
        richClumps.removeAll(keepingCapacity: true)
        activeIndices.removeAll(keepingCapacity: true)
        if colHead.count != cols {
            colHead = [Int32](repeating: -1, count: cols)
        } else if cols > 0 {
            colHead.withUnsafeMutableBufferPointer { $0.initialize(repeating: -1) }
        }
        standingCount = 0
        fallingCount = 0
        deadCount = 0
        maxBirthClock = -.infinity
        count = 0
        dropCount = 0
        overflowGrowing = false
        lastOverflowClock = -.infinity
        dropsBuilt = false
        stale = true
        invalidateCache()
    }

    func layOut(width: Int, height: Int, settled: Float) {
        generation += 1
        sheetW = Float(width)
        sheetH = Float(height)
        cell = max(1, min(sheetW, sheetH) / 300)
        // A long scroll is read no finer than this many cells.
        cell = max(cell, (sheetW * sheetH / 400_000).squareRoot())
        cols = max(1, Int((sheetW / cell).rounded(.up)))
        rows = max(1, Int((sheetH / cell).rounded(.up)))
        ink = [UInt8](repeating: 0, count: cols * rows)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: cols, height: rows, mipmapped: false)
        d.storageMode = .shared
        d.usage = [.shaderRead, .renderTarget]
        cover = device.makeTexture(descriptor: d)
        growthClock = 0
        mossCache = nil
        clearClumps()
        awaiting = max(0, min(1, settled))
        dirty = (0, 0, width, height)
        sensing = false
        resized = false
        lastSense = -1
        lastResize = -1
        stale = true
    }

    func inkChanged(_ box: PaperRenderer.Box?) {
        guard sheetW > 0 else { return }
        let b = box ?? (0, 0, Int(sheetW), Int(sheetH))
        dirty = dirty.map { (min($0.x0, b.x0), min($0.y0, b.y0), max($0.x1, b.x1), max($0.y1, b.y1)) } ?? b
    }

    /// Lets the snow on it come nearer to `wanted`.
    func dust(to wanted: Float, dt: Double) {
        let off = wanted - frost
        frosting = abs(off) > 0.005
        let next = frosting ? frost + off * Float(min(1, dt * 1.2)) : wanted
        if next != frost {
            frost = next
            invalidateCache()
        }
    }

    /// Fast check for whether at least one rich clump is standing and grown enough for a butterfly.
    var hasReadyPerches: Bool {
        guard on, !richClumps.isEmpty else { return false }
        let minAge = 0.75 * Self.span
        for idx in richClumps {
            let c = clumps[idx]
            if c.isStanding, growthClock - c.birthClock > minAge { return true }
        }
        return false
    }

    /// O(1) perch lookup by id (`row * cols + column`), zero allocations.
    func perchPosition(id: Int) -> SIMD2<Float>? {
        guard cols > 0, id >= 0 else { return nil }
        let col = id % cols
        var ci = colHead[col]
        let minAge = 0.75 * Self.span
        while ci >= 0 {
            let c = clumps[Int(ci)]
            if Int(c.id) == id {
                guard c.isStanding, c.isRich, growthClock - c.birthClock > minAge else { return nil }
                return SIMD2((Float(c.column) + 0.5) * cell, c.y - c.tall * 0.75)
            }
            ci = clumpNextInCol[Int(ci)]
        }
        return nil
    }

    /// Zero-allocation reservoir-sampled random visible perch for a butterfly.
    func randomPerch(in visible: (min: SIMD2<Float>, max: SIMD2<Float>),
                     accepts: (Int, SIMD2<Float>) -> Bool) -> (id: Int, at: SIMD2<Float>)? {
        guard !richClumps.isEmpty else { return nil }
        let minAge = 0.75 * Self.span
        var chosen: (id: Int, at: SIMD2<Float>)?
        var seen = 0
        for idx in richClumps {
            let c = clumps[idx]
            guard c.isStanding, growthClock - c.birthClock > minAge else { continue }
            let at = SIMD2((Float(c.column) + 0.5) * cell, c.y - c.tall * 0.75)
            guard at.x > visible.min.x, at.x < visible.max.x, at.y > visible.min.y, at.y < visible.max.y else { continue }
            let id = Int(c.id)
            guard accepts(id, at) else { continue }
            seen += 1
            if seen == 1 || Int.random(in: 0..<seen) == 0 {
                chosen = (id, at)
            }
        }
        return chosen
    }

    // MARK: Each frame

    /// Synchronously rebuilds moss for a rewound playback state without shedding clumps.
    func rewind(capFill: Float, renderer: PaperRenderer) {
        guard sheetW > 0, let cover else { return }
        generation += 1
        sensing = false
        dirty = nil
        lastSense = -1
        growthClock = 0
        clearClumps()
        ink.withUnsafeMutableBytes { _ = memset($0.baseAddress!, 0, $0.count) }
        awaiting = max(0, min(1, capFill))
        if let senseCB = renderer.queue.makeCommandBuffer() {
            renderer.encodeInkCover(into: senseCB, target: cover,
                                    scissor: MTLScissorRect(x: 0, y: 0, width: cols, height: rows))
            senseCB.commit()
            senseCB.waitUntilCompleted()
            take((0, 0, cols, rows), from: cover)
        }
    }

    func advance(dt: Double, now: Double, renderer: PaperRenderer, into cb: MTLCommandBuffer, sync: Bool = false) {
        guard sheetW > 0 else { return }
        let step = Float(max(0, min(dt, 0.05)))
        if step > 0 {
            opacity = max(0, min(1, opacity + step / 0.6 * (on ? 1 : -1)))
        } else if on, opacity == 0 {
            opacity = 1
        }
        if !isLive { mossCache = nil }
        clock += step
        let damp: Float = look.dew ? 1 : 0
        if dew != damp {
            dew = damp > dew ? min(1, dew + step / 2.5) : max(0, dew - step / 0.8)
            if dew > 0, !dropsBuilt { stale = true }
        }
        read(now: now, renderer: renderer, into: cb, sync: sync)
        if resized, awaiting == nil, now < lastResize || now - lastResize > 0.08 {
            // The same moss, larger or smaller, and as far along as it was.
            resized = false
            lastResize = now
            let age = Float(fill) * Self.span
            clearClumps()
            tend((0, 0, cols, rows), age: age)
        }

        // Never slower than whoever plays it back has time for.
        var rate = max(haste, Self.span / Float(look.span))
        if times > 1 { rate = max(rate, min(rate * times, Self.span / Self.briskest)) }
        let growing = isGrowing
        if growing, let due {
            // What came up last is full in time too: the nearer the end, the faster.
            let owed = maxBirthClock + Self.span - growthClock
            rate = max(rate, min(Self.span / Self.hurried, owed / max(0.01, Float(due))))
        }
        if growing {
            growthClock = min(maxBirthClock + Self.span, growthClock + step * rate)
            invalidateCache()
            if overflowGrowing, growthClock - lastOverflowClock >= 0.02 * Self.span || !isGrowing {
                stale = true
            }
        }

        var activeMoved = false
        if !activeIndices.isEmpty {
            var write = 0
            for read in 0..<activeIndices.count {
                let i = activeIndices[read]
                if clumps[i].lost >= 0 {
                    clumps[i].lost += step
                    activeMoved = true
                    if clumps[i].lost >= Self.falling {
                        clumps[i].lost = .infinity
                        clumps[i].isActive = false
                        fallingCount -= 1
                        deadCount += 1
                    } else {
                        activeIndices[write] = i
                        write += 1
                    }
                    continue
                }
                let off = clumps[i].footing - clumps[i].y
                if abs(off) > 0.05 * cell {
                    clumps[i].y += off * min(1, step * 4)
                    activeMoved = true
                    activeIndices[write] = i
                    write += 1
                } else {
                    if clumps[i].y != clumps[i].footing {
                        clumps[i].y = clumps[i].footing
                        activeMoved = true
                    }
                    clumps[i].isActive = false
                }
            }
            if write < activeIndices.count { activeIndices.removeLast(activeIndices.count - write) }
        }

        if activeMoved {
            stale = true
            invalidateCache()
        }
        if deadCount > 0, (fallingCount == 0 && deadCount >= 64) || deadCount * 2 >= clumps.count {
            compact()
        }
        moving = isGrowing || activeMoved || !activeIndices.isEmpty
    }

    private func compact() {
        var newClumps: [Clump] = []
        newClumps.reserveCapacity(clumps.count - deadCount)
        var newTufts: [Tuft] = []
        newTufts.reserveCapacity(tufts.count)
        var newBeads: [Bead] = []
        newBeads.reserveCapacity(beads.count)
        colHead.withUnsafeMutableBufferPointer { $0.initialize(repeating: -1) }
        clumpNextInCol.removeAll(keepingCapacity: true)
        richClumps.removeAll(keepingCapacity: true)
        activeIndices.removeAll(keepingCapacity: true)
        maxBirthClock = -.infinity
        standingCount = 0
        fallingCount = 0
        deadCount = 0

        for c in clumps where !c.isDead {
            var copy = c
            let tStart = Int(c.tuftStart), tCount = Int(c.tuftCount)
            copy.tuftStart = Int32(newTufts.count)
            if tCount > 0 { newTufts.append(contentsOf: tufts[tStart..<(tStart + tCount)]) }
            let bStart = Int(c.beadStart), bCount = Int(c.beadCount)
            copy.beadStart = Int32(newBeads.count)
            if bCount > 0 { newBeads.append(contentsOf: beads[bStart..<(bStart + bCount)]) }

            let idx = newClumps.count
            let col = Int(copy.column)
            clumpNextInCol.append(colHead[col])
            colHead[col] = Int32(idx)
            if copy.isStanding {
                standingCount += 1
                if copy.birthClock > maxBirthClock { maxBirthClock = copy.birthClock }
                if copy.isRich { richClumps.append(idx) }
            } else {
                fallingCount += 1
            }
            if copy.isActive { activeIndices.append(idx) }
            newClumps.append(copy)
        }
        clumps = newClumps
        tufts = newTufts
        beads = newBeads
        stale = true
        invalidateCache()
    }

    /// Reads the ink again where it has changed, and sees to the moss there.
    private func read(now: Double, renderer: PaperRenderer, into cb: MTLCommandBuffer, sync: Bool = false) {
        guard let changed = dirty, let cover, !sensing, sync || now < lastSense || now - lastSense > 0.1 else { return }
        dirty = nil
        let box: PaperRenderer.Box = (max(0, Int(Float(changed.x0) / cell) - 1), max(0, Int(Float(changed.y0) / cell) - 1),
                                      min(cols, Int(Float(changed.x1) / cell) + 2), min(rows, Int(Float(changed.y1) / cell) + 2))
        guard box.x1 > box.x0, box.y1 > box.y0 else { return }
        lastSense = now
        if sync {
            if let senseCB = renderer.queue.makeCommandBuffer() {
                renderer.encodeInkCover(into: senseCB, target: cover,
                                        scissor: MTLScissorRect(x: box.x0, y: box.y0, width: box.x1 - box.x0, height: box.y1 - box.y0))
                senseCB.commit()
                senseCB.waitUntilCompleted()
                take(box, from: cover)
            }
            return
        }
        renderer.encodeInkCover(into: cb, target: cover,
                                scissor: MTLScissorRect(x: box.x0, y: box.y0, width: box.x1 - box.x0, height: box.y1 - box.y0))
        sensing = true
        let generation = generation
        cb.addCompletedHandler { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                self.sensing = false
                self.take(box, from: cover)
            }
        }
    }

    private func take(_ box: PaperRenderer.Box, from cover: MTLTexture) {
        let w = box.x1 - box.x0, h = box.y1 - box.y0
        guard w > 0, h > 0 else { return }
        if fresh.count < w * h { fresh = [UInt8](repeating: 0, count: w * h) }
        fresh.withUnsafeMutableBytes { raw in
            cover.getBytes(raw.baseAddress!, bytesPerRow: w, from: MTLRegionMake2D(box.x0, box.y0, w, h), mipmapLevel: 0)
        }
        // Only where paper became ink or ink paper is there anything to see to.
        var x0 = Int.max, y0 = Int.max, x1 = -1, y1 = -1
        let solid = Self.solid, cols = cols
        ink.withUnsafeMutableBufferPointer { old in
            fresh.withUnsafeBufferPointer { new in
                for r in 0..<h {
                    let o = old.baseAddress! + (box.y0 + r) * cols + box.x0
                    let n = new.baseAddress! + r * w
                    guard memcmp(o, n, w) != 0 else { continue }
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
                    y1 = max(y1, box.y0 + r + 1)
                }
            }
        }
        let age = (awaiting ?? 0) * Self.span
        awaiting = nil
        guard x1 > x0 else { return }
        tend((max(0, x0 - 4), max(0, y0 - 4), min(cols, x1 + 4), min(rows, y1 + 4)), age: age)
    }

    // MARK: The strokes

    @inline(__always)
    private func isInk(_ base: UnsafePointer<UInt8>, _ x: Int, _ y: Int) -> Bool {
        x >= 0 && y >= 0 && x < cols && y < rows && base[y * cols + x] >= Self.solid
    }
    @inline(__always)
    private func isLedge(_ base: UnsafePointer<UInt8>, _ x: Int, _ y: Int) -> Bool {
        isInk(base, x, y) && !isInk(base, x, y - 1)
    }

    /// The upper edge in column `x` nearest to row `y`, no further than `reach` from it.
    private func ledge(_ base: UnsafePointer<UInt8>, _ x: Int, near y: Int, reach: Int) -> Int? {
        guard x >= 0, x < cols else { return nil }
        if isLedge(base, x, y) { return y }
        let limit = max(1, reach)
        for d in 1...limit {
            if isLedge(base, x, y - d) { return y - d }
            if isLedge(base, x, y + d) { return y + d }
        }
        return nil
    }

    /// How thick the stroke is under the edge at (x, y), in cells: down, or across if that is less.
    private func girth(_ base: UnsafePointer<UInt8>, _ x: Int, _ y: Int, upTo far: Int) -> Int {
        var down = 1
        while down < far, y + down < rows, base[(y + down) * cols + x] >= Self.solid { down += 1 }
        let middle = y + down / 2
        let rowOff = middle * cols
        var across = 1, l = x - 1, r = x + 1
        while across < far, l >= 0, base[rowOff + l] >= Self.solid { across += 1; l -= 1 }
        while across < far, r < cols, base[rowOff + r] >= Self.solid { across += 1; r += 1 }
        return min(down, across)
    }

    /// The full height of a cushion, in sheet pixels.
    private var height: Float { min(sheetW, sheetH) * Float(0.011 + 0.021 * size) }
    /// Cells from one place a clump can stand to the next.
    private var gap: Int { max(1, Int((height * 0.42 / cell).rounded())) }

    /// Looks after the moss inside `box` (cells): what has lost its footing goes, and what has a
    /// place to stand and is not there yet is planted, `age` seconds old.
    private func tend(_ box: PaperRenderer.Box, age: Float) {
        let bx0 = max(0, box.x0), by0 = max(0, box.y0), bx1 = min(cols, box.x1), by1 = min(rows, box.y1)
        guard bx1 > bx0, by1 > by0 else { return }
        let gap = gap
        let birthClock = growthClock - age
        let curHeight = height
        let far = max(2, Int(curHeight * 2.4 / cell))
        let threshold = Float(0.52 - 0.42 * size)
        let allowFlowers = look.flowers
        var changed = false
        var maxBirthDirty = false

        ink.withUnsafeBufferPointer { inkBuf in
            guard let base = inkBuf.baseAddress else { return }
            // Update only existing clumps whose columns fall inside `box`.
            for x in bx0..<bx1 {
                var ci = colHead[x]
                while ci >= 0 {
                    let i = Int(ci)
                    ci = clumpNextInCol[i]
                    guard clumps[i].isStanding else { continue }
                    let r = Int(clumps[i].row)
                    guard r >= by0 - 3, r < by1 + 3 else { continue }
                    if let y = ledge(base, x, near: r, reach: 3) {
                        if y != r {
                            clumps[i].row = Int32(y)
                            clumps[i].id = Int32(y * cols + x)
                            clumps[i].footing = Float(y) * cell
                            changed = true
                            if abs(clumps[i].footing - clumps[i].y) > 0.05 * cell, !clumps[i].isActive {
                                clumps[i].isActive = true
                                activeIndices.append(i)
                            }
                        }
                    } else {
                        if clumps[i].birthClock == maxBirthClock { maxBirthDirty = true }
                        clumps[i].frozenAge = min(Self.span, growthClock - clumps[i].birthClock)
                        clumps[i].lost = 0
                        clumps[i].falls = !isInk(base, x, r)
                        standingCount -= 1
                        fallingCount += 1
                        changed = true
                        if !clumps[i].isActive {
                            clumps[i].isActive = true
                            activeIndices.append(i)
                        }
                    }
                }
            }

            // Row-major scan over `ink` for contiguous L1 cache-line access.
            let startX = (bx0 + gap - 1) / gap * gap
            let solid = Self.solid
            for y in by0..<by1 {
                let rowOff = y * cols
                let prevOff = (y - 1) * cols
                var x = startX
                while x < bx1 {
                    if base[rowOff + x] >= solid && (y == 0 || base[prevOff + x] < solid) {
                        var occupied = false
                        var ci = colHead[x]
                        while ci >= 0 {
                            let c = clumps[Int(ci)]
                            if c.isStanding, abs(Int(c.row) - y) <= 3 {
                                occupied = true
                                break
                            }
                            ci = clumpNextInCol[Int(ci)]
                        }
                        if !occupied {
                            if plant(base, x, y, birthClock: birthClock, height: curHeight, far: far, threshold: threshold, flowers: allowFlowers) {
                                changed = true
                            }
                        }
                    }
                    x += gap
                }
            }
        }
        if maxBirthDirty {
            var latest: Float = -.infinity
            for c in clumps where c.isStanding && c.birthClock > latest { latest = c.birthClock }
            maxBirthClock = latest
        }
        if changed {
            stale = true
            moving = true
            invalidateCache()
        }
    }

    @inline(__always)
    private static func chance(_ i: Int, _ j: Int, _ k: Int) -> Float {
        var n = UInt32(truncatingIfNeeded: i &* 374_761_393 &+ j &* 668_265_263 &+ k &* 2_147_483_647 &+ k &* k &* 40_503)
        n = (n ^ (n >> 13)) &* 1_274_126_177
        n ^= n >> 16
        return Float(n & 0xffff) / 65535
    }

    /// A slow wave over the sheet, 0…1, `k` of them to the cell.
    @inline(__always)
    private static func swell(_ x: Float, _ y: Float, _ seed: Int) -> Float {
        let ix = Int(x.rounded(.down)), iy = Int(y.rounded(.down))
        var tx = x - Float(ix), ty = y - Float(iy)
        tx = tx * tx * (3 - 2 * tx)
        ty = ty * ty * (3 - 2 * ty)
        let a = chance(ix, iy, seed), b = chance(ix + 1, iy, seed), c = chance(ix, iy + 1, seed), d = chance(ix + 1, iy + 1, seed)
        return (a + (b - a) * tx) * (1 - ty) + (c + (d - c) * tx) * ty
    }

    /// What grows on the edge at (x, y): nothing where it is too steep, or bare by chance.
    /// Appends tufts/beads directly into the flat pools with zero per-clump heap allocations.
    @discardableResult
    private func plant(_ base: UnsafePointer<UInt8>, _ x: Int, _ y: Int, birthClock: Float,
                       height: Float, far: Int, threshold: Float, flowers: Bool) -> Bool {
        // How the edge runs, from a little way to either side.
        let left = ledge(base, x - 3, near: y, reach: 7), right = ledge(base, x + 3, near: y, reach: 7)
        guard left != nil || right != nil else { return false }
        let slope = Float((right ?? y) - (left ?? y)) / (left != nil && right != nil ? 6 : 3)
        guard abs(slope) < 1.7 else { return false }

        // On a slope it holds here and there, and not in a row.
        guard Self.chance(x, y, 50) > 0.55 * (abs(slope) - 0.45) else { return false }

        // It keeps to patches; with a thicker growth they run together. `vigour` is 1 in the
        // middle of one and nothing at its rim: there it comes up last, and stays small.
        // The patches go by the sheet and not by the size, so that they stay where they are.
        let fx = Float(x), fy = Float(y)
        let patch = 0.68 * Self.swell(fx / 24, fy / 24, 1) + 0.32 * Self.swell(fx / 8, fy / 8, 2)
        let vigour = min(1, (patch - threshold) / 0.3)
        guard vigour > 0 else { return false }

        let thick = Float(girth(base, x, y, upTo: far)) * cell
        @inline(__always) func chance(_ k: Int) -> Float { Self.chance(x, y, k) }
        // A thin stroke carries thin moss, so that fine writing can still be read.
        let full = min(height, thick * 0.45) * (1 - 0.3 * abs(slope) * (0.6 + 0.8 * chance(51))) * (left == nil || right == nil ? 0.7 : 1)
        guard full > cell * 0.5 else { return false }
        // One is never quite the size of the next.
        let own = 0.72 + 0.5 * chance(52)
        let lean = atan(slope) * 0.9
        let late = 0.58 * (1 - vigour)
        // Emerald where it is old, and at the rim the yellow green of new shoots.
        let hue = Self.swell(fx / 15, fy / 15, 3)
        let baseTint = SIMD3<Float>(0.88, 1.0, 1.0) + (SIMD3<Float>(1.24, 1.1, 0.9) - SIMD3<Float>(0.88, 1.0, 1.0)) * (0.55 * hue + 0.45 * (1 - vigour))
        // In a tile a cushion is about a quarter of its width high.
        let whole = full / 0.25 * (0.34 + 0.66 * vigour) * own

        let tuftStart = Int32(tufts.count)
        func add(_ k: Int, dx: Float, dy: Float, scale: Float, tile: Float, light: Float, depth: UInt8, after: Float) {
            tufts.append(Tuft(dx: dx * whole, dy: dy * whole, width: whole * scale * (0.8 + 0.4 * chance(k)), tile: tile,
                              lean: lean + 0.3 * (chance(k + 1) - 0.5), mirror: chance(k + 2) < 0.5 ? -1 : 1,
                              tint: baseTint * (light * (0.9 + 0.2 * chance(k + 3))), depth: depth,
                              after: min(1 - Self.rise, after + 0.1 * chance(k + 4))))
        }
        // One stands up behind; one lies low in front and laps over the ink.
        add(10, dx: 0.16 * (chance(5) - 0.5), dy: 0.02, scale: 0.92, tile: 4 + Float(Int(chance(6) * 3.99)), light: 0.94, depth: 0, after: late + 0.06)
        add(20, dx: 0.2 * (chance(7) - 0.5), dy: 0.07 + 0.05 * chance(8), scale: 0.74, tile: Float(Int(chance(9) * 3.99)), light: 1.06, depth: 2, after: late)
        // Where it does well it goes down over the stroke, if there is stroke enough.
        if vigour > 0.55, thick > full * 1.7, chance(30) < 0.34 {
            add(31, dx: 0.2 * (chance(36) - 0.5), dy: (0.2 + 0.2 * chance(37)) * min(1.4, thick / full / 2.4), scale: 0.44,
                tile: chance(38) < 0.5 ? 1 : 3, light: 0.98, depth: 3, after: late + 0.24)
        }
        // And now and then something stands over it: capsules, or a seedling.
        let rare = chance(40)
        if vigour > 0.5, full > height * 0.3, rare < 0.145 {
            let tile: Float = rare < 0.045 ? 8 : rare < 0.085 ? 9 : 10
            // These stand out larger than the moss round them, but not so as to hide small writing.
            add(41, dx: 0, dy: 0.05, scale: 0.95 * min(height, full * 1.35) / full / own, tile: tile, light: 1, depth: 1, after: late + 0.42)
        }
        if flowers, vigour > 0.35, full > height * 0.28, chance(60) < 0.15 {
            // One kind to a place: they seed themselves round about.
            let kind = Float(12 + min(3, Int(max(0, min(0.999, (Self.swell(fx / 34, fy / 34, 4) - 0.2) / 0.6)) * 4)))
            let wide = min(height, full * 1.5) / 0.25 * (0.72 + 0.3 * chance(61))
            tufts.append(Tuft(dx: 0.2 * full * (chance(62) - 0.5), dy: 0.1 * full, width: wide, tile: kind, lean: 0.45 * lean + 0.24 * (chance(63) - 0.5),
                              mirror: chance(64) < 0.5 ? -1 : 1, tint: SIMD3(1, 1, 1), depth: 1, after: min(1 - Self.rise, late + 0.36 + 0.2 * chance(65))))
        }
        let tuftCount = UInt8(tufts.count - Int(tuftStart))

        // Dew hangs in the tips of the leaves and along the foot, where it runs together: here and
        // there a full drop, and small ones about it.
        let beadStart = Int32(beads.count)
        for k in 0..<3 where chance(70 + 7 * k) < (k == 0 ? 0.3 : 0.2) {
            let low = chance(71 + 7 * k)
            let radius = min(height, full * 1.5) * (k == 0 ? 0.15 + 0.13 * chance(72 + 7 * k) : 0.07 + 0.06 * chance(72 + 7 * k)) * (0.85 + 0.35 * low)
            beads.append(Bead(dx: whole * 0.5 * (chance(74 + 7 * k) - 0.5), dy: full * own * (low * 1.05 - 0.8), radius: radius,
                              seed: chance(75 + 7 * k), after: 0.8 * chance(76 + 7 * k)))
        }
        let beadCount = UInt8(beads.count - Int(beadStart))

        let rich = vigour > 0.45 && full > height * 0.45
        let idx = clumps.count
        clumps.append(Clump(id: Int32(y * cols + x), column: Int32(x), row: Int32(y), y: Float(y) * cell, footing: Float(y) * cell,
                            tall: full * own, birthClock: birthClock, frozenAge: 0, lost: -1,
                            tuftStart: tuftStart, tuftCount: tuftCount, beadStart: beadStart, beadCount: beadCount,
                            flags: rich ? 1 : 0))
        clumpNextInCol.append(colHead[x])
        colHead[x] = Int32(idx)
        standingCount += 1
        if birthClock > maxBirthClock { maxBirthClock = birthClock }
        if rich { richClumps.append(idx) }
        return true
    }

    // MARK: Drawing

    /// Rebuilds the GPU instance buffer directly into `buffers[turn]` using 4-bucket depth sort
    /// (only called when topology, falling, or creeping changes — never during normal growth or dew fade).
    private func rebuildBuffer() {
        for d in 0..<4 { buckets[d].removeAll(keepingCapacity: true) }
        let invSpan = 1 / Self.span
        let invRise = 1 / Self.rise
        let fallDist = height * 5
        let wantDrops = look.dew || dew > 0
        let clockNorm = growthClock * invSpan
        // Only filter out unsprouted tufts when the sheet exceeds `maxBlades` during growth so
        // invisible tufts never crowd out already-sprouted ones in deeper buckets.
        let filterUnsprouted = tufts.count > Self.maxBlades && isGrowing
        var totalDrops = 0

        for clump in clumps where !clump.isDead {
            let x = (Float(clump.column) + 0.5) * cell
            let tStart = Int(clump.tuftStart), tEnd = tStart + Int(clump.tuftCount)
            if clump.isStanding {
                let birthNorm = clump.birthClock * invSpan
                if wantDrops { totalDrops += Int(clump.beadCount) }
                for ti in tStart..<tEnd {
                    let t = tufts[ti]
                    let startNorm = birthNorm + t.after
                    if filterUnsprouted, clockNorm <= startNorm { continue }
                    let y = clump.y + t.dy
                    buckets[Int(t.depth)].append((y: y, blade: Blade(
                        a: SIMD4(x + t.dx, y, t.width, startNorm),
                        b: SIMD4(t.tile, t.lean, t.mirror, 1),
                        c: SIMD4(t.tint, 1))))
                }
            } else {
                let gone = min(1, clump.lost / Self.falling)
                let drop = clump.falls ? gone * gone * fallDist : 0
                let frozenNorm = clump.frozenAge * invSpan
                let fade = 1 - gone * gone
                for ti in tStart..<tEnd {
                    let t = tufts[ti]
                    var g = max(0, min(1, (frozenNorm - t.after) * invRise))
                    g = g * g * (3 - 2 * g)
                    guard g > 0 else { continue }
                    let localIdx = ti - tStart
                    let turnAngle: Float = clump.falls ? gone * (localIdx % 2 == 0 ? 0.7 : -0.9) : 0
                    let y = clump.y + t.dy + drop * (1 + 0.25 * Float(localIdx))
                    buckets[Int(t.depth)].append((y: y, blade: Blade(
                        a: SIMD4(x + t.dx, y, t.width, g),
                        b: SIMD4(t.tile, t.lean + turnAngle, t.mirror, fade),
                        c: SIMD4(t.tint, -1))))
                }
            }
        }

        var totalBlades = 0
        for d in 0..<4 {
            if buckets[d].count > 1 { buckets[d].sort { $0.y < $1.y } }
            totalBlades += buckets[d].count
        }
        count = min(Self.maxBlades, totalBlades)
        dropCount = totalDrops
        dropsBuilt = wantDrops
        overflowGrowing = filterUnsprouted
        lastOverflowClock = growthClock
        let totalInstances = count + dropCount
        turn = (turn + 1) % buffers.count
        let length = totalInstances * MemoryLayout<Blade>.stride
        guard length > 0 else { return }
        if (buffers[turn]?.length ?? 0) < length {
            buffers[turn] = device.makeBuffer(length: max(length * 3 / 2, 4096), options: .storageModeShared)
        }
        guard let buffer = buffers[turn] else { return }
        let dst = buffer.contents().bindMemory(to: Blade.self, capacity: totalInstances)
        var written = 0
        for d in 0..<4 where written < count {
            let take = min(buckets[d].count, count - written)
            for i in 0..<take {
                dst[written] = buckets[d][i].blade
                written += 1
            }
        }
        if dropCount > 0 {
            var di = count
            for clump in clumps where clump.isStanding && clump.beadCount > 0 {
                let x = (Float(clump.column) + 0.5) * cell
                let birthNorm = clump.birthClock * invSpan
                let bStart = Int(clump.beadStart), bEnd = bStart + Int(clump.beadCount)
                for bi in bStart..<bEnd {
                    let b = beads[bi]
                    dst[di] = Blade(a: SIMD4(x + b.dx, clump.y + b.dy, b.radius, birthNorm),
                                    b: SIMD4(b.seed, b.after, 0, 0),
                                    c: SIMD4(1, 1, 1, 1))
                    di += 1
                }
            }
        }
    }

    @inline(__always)
    private func makeUniforms(rect: SIMD4<Float>, targetWidth: Int, targetHeight: Int, opacity: Float, shadow: Bool, still: Bool) -> Uniforms {
        Uniforms(rect: rect,
                 view: SIMD4(Float(targetWidth), Float(targetHeight), opacity, shadow ? 1 : 0),
                 sheet: SIMD4(sheetW, sheetH, frost, calm || still ? 0 : clock),
                 timing: SIMD4(growthClock / Self.span, dew, 1 / Self.rise, 0))
    }

    /// Updates the GPU buffer if `stale` and populates the settled moss texture cache when static.
    /// Call before opening the shared `MTLRenderCommandEncoder`.
    func prepare(into cb: MTLCommandBuffer, targetWidth: Int, targetHeight: Int, rect: SIMD4<Float>, still: Bool = false) {
        guard sheetW > 0, opacity > 0 || still else { return }
        if stale {
            stale = false
            rebuildBuffer()
        }
        guard count > 0, let buffer = buffers[turn] else { return }
        if still || opacity < 1 || isGrowing || fallingCount > 0 || !activeIndices.isEmpty || frosting {
            cacheValid = false
            staticStreak = 0
            return
        }
        if rect == lastStaticRect && targetWidth == lastStaticW && targetHeight == lastStaticH && frost == lastStaticFrost {
            staticStreak += 1
        } else {
            staticStreak = 0
            lastStaticRect = rect
            lastStaticW = targetWidth
            lastStaticH = targetHeight
            lastStaticFrost = frost
            cacheValid = false
        }
        // Only allocate and render into the offscreen cache once the moss has been static for >= 2 frames
        // at the same rect (e.g. while snow falls, butterflies fly, or dew glints).
        guard staticStreak >= 1, !cacheValid else { return }
        let x0 = max(0, Int(rect.x.rounded(.down))), y0 = max(0, Int(rect.y.rounded(.down)))
        let x1 = min(targetWidth, Int((rect.x + rect.z).rounded(.up))), y1 = min(targetHeight, Int((rect.y + rect.w).rounded(.up)))
        let cw = x1 - x0, ch = y1 - y0
        guard cw > 0, ch > 0 else { return }
        if mossCache == nil || mossCache?.width != cw || mossCache?.height != ch {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: cw, height: ch, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            mossCache = device.makeTexture(descriptor: d)
        }
        guard let cacheTex = mossCache else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = cacheTex
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        let localRect = SIMD4<Float>(rect.x - Float(x0), rect.y - Float(y0), rect.z, rect.w)
        enc.setFragmentTexture(pipes.atlas, index: 0)
        enc.setFragmentSamplerState(pipes.sampler, index: 0)
        for shadow in [true, false] {
            var u = makeUniforms(rect: localRect, targetWidth: cw, targetHeight: ch, opacity: 1, shadow: shadow, still: true)
            enc.setRenderPipelineState(shadow ? pipes.shadow : pipes.tuft)
            enc.setVertexBuffer(buffer, offset: 0, index: 0)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        enc.endEncoding()
        cacheOriginX = x0
        cacheOriginY = y0
        cachedRect = rect
        cachedTargetW = targetWidth
        cachedTargetH = targetHeight
        cachedFrost = frost
        cacheValid = true
    }

    /// Draws the moss into an already-open `MTLRenderCommandEncoder`.
    func draw(into enc: MTLRenderCommandEncoder, targetWidth: Int, targetHeight: Int, rect: SIMD4<Float>, still: Bool = false) {
        guard sheetW > 0, opacity > 0 || still, count > 0, let buffer = buffers[turn] else { return }
        // Never past the sheet: moss at its edge does not grow onto the desk.
        let x0 = max(0, Int(rect.x.rounded(.down))), y0 = max(0, Int(rect.y.rounded(.down)))
        let x1 = min(targetWidth, Int((rect.x + rect.z).rounded(.up))), y1 = min(targetHeight, Int((rect.y + rect.w).rounded(.up)))
        guard x1 > x0, y1 > y0 else { return }
        enc.setScissorRect(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
        let alpha = still ? 1 : opacity

        if !still, opacity >= 1, cacheValid, let cacheTex = mossCache,
           cachedRect == rect, cachedTargetW == targetWidth, cachedTargetH == targetHeight, cachedFrost == frost {
            let blitRect = SIMD4<Float>(Float(cacheOriginX), Float(cacheOriginY), Float(cacheTex.width), Float(cacheTex.height))
            var u = makeUniforms(rect: blitRect, targetWidth: targetWidth, targetHeight: targetHeight, opacity: alpha, shadow: false, still: false)
            enc.setRenderPipelineState(pipes.cache)
            enc.setFragmentTexture(cacheTex, index: 0)
            enc.setFragmentSamplerState(pipes.sampler, index: 0)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        } else {
            enc.setFragmentTexture(pipes.atlas, index: 0)
            enc.setFragmentSamplerState(pipes.sampler, index: 0)
            for shadow in [true, false] {
                var u = makeUniforms(rect: rect, targetWidth: targetWidth, targetHeight: targetHeight, opacity: alpha, shadow: shadow, still: still)
                enc.setRenderPipelineState(shadow ? pipes.shadow : pipes.tuft)
                enc.setVertexBuffer(buffer, offset: 0, index: 0)
                enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
            }
        }

        if dew > 0, dropCount > 0 {
            var u = makeUniforms(rect: rect, targetWidth: targetWidth, targetHeight: targetHeight, opacity: alpha, shadow: false, still: still)
            enc.setRenderPipelineState(pipes.dew)
            enc.setVertexBuffer(buffer, offset: count * MemoryLayout<Blade>.stride, index: 0)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: dropCount)
        }
        enc.setScissorRect(MTLScissorRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
    }

    /// `still` for a picture: as it is when it has all come in.
    func encode(into cb: MTLCommandBuffer, target: MTLTexture, rect: SIMD4<Float>, still: Bool = false) {
        prepare(into: cb, targetWidth: target.width, targetHeight: target.height, rect: rect, still: still)
        guard sheetW > 0, opacity > 0 || still, count > 0, buffers[turn] != nil else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .load
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        draw(into: enc, targetWidth: target.width, targetHeight: target.height, rect: rect, still: still)
        enc.endEncoding()
    }
}
