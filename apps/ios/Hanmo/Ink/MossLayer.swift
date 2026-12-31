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

    private struct Uniforms {
        var rect: SIMD4<Float>
        var view: SIMD4<Float>
        var sheet: SIMD4<Float>
    }

    private struct Tuft {
        /// From the middle of the clump's foot, sheet pixels.
        var dx: Float, dy: Float
        var width: Float
        var tile: Float
        var lean: Float
        var mirror: Float
        var tint: SIMD3<Float>
        /// What is drawn over what: the ones behind first.
        var depth: Int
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
        var column: Int, row: Int
        /// Where it stands, and where the edge under it is now: wet ink creeps.
        var y: Float, footing: Float
        var tufts: [Tuft]
        var beads: [Bead]
        /// How high the moss stands here, sheet pixels, and whether it does well.
        var tall: Float, rich: Bool
        /// Seconds it has been growing.
        var age: Float
        /// Seconds since what it stood on went; nil while it stands.
        var lost: Float?
        /// Rubbed out from under it, so it drops; written over, it is only covered.
        var falls = false
    }

    private final class Pipelines {
        let tuft: MTLRenderPipelineState, shadow: MTLRenderPipelineState, dew: MTLRenderPipelineState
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
            guard let tuft = pipeline("moss_vert", "moss_frag"), let shadow = pipeline("moss_vert", "moss_shadow_frag"), let dew = pipeline("dew_vert", "dew_frag"),
                  let sampler = EffectKit.sampler(device), let atlas = EffectKit.atlas("MossAtlas", device: device) else { return nil }
            (self.tuft, self.shadow, self.dew, self.sampler, self.atlas) = (tuft, shadow, dew, sampler, atlas)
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
            if look.speed != oldValue.speed { for i in clumps.indices { clumps[i].age = 0 } }
        }
    }
    private var size: Double { look.size }
    /// 雪 that lies on it, 0…1.
    var frost: Float = 0
    private var frosting = false
    /// 露水, how much of it has gathered, 0…1.
    private var dew: Float = 0
    private var clock: Float = 0
    /// Reduce Motion: the dew does not glint.
    private let calm = UIAccessibility.isReduceMotionEnabled
    var on = true
    private var opacity: Float = 0
    var isLive: Bool { on || opacity > 0 }

    /// So many times faster than that clock it grows at the least.
    var haste: Float = 1

    private let device: MTLDevice
    private let pipes: Pipelines
    private var buffers: [MTLBuffer?] = [nil, nil, nil]
    private var turn = 0
    private var count = 0, dropCount = 0

    private var sheetW: Float = 0, sheetH: Float = 0
    private var cols = 0, rows = 0
    private var cell: Float = 1
    private var ink: [UInt8] = []
    private var cover: MTLTexture?
    private var clumps: [Clump] = []
    /// How far it had come on a sheet that has not been read yet.
    private var awaiting: Float?
    private var resized = false
    private var dirty: PaperRenderer.Box?
    private var sensing = false
    private var lastSense = -1.0
    /// Goes up when another sheet is laid out: a reading of the old one is of no use.
    private var generation = 0
    /// Something of it changes from one frame to the next.
    private var moving = false
    private var stale = true

    init?(device: MTLDevice, look: MossEffect) {
        guard let pipes = Pipelines.shared(for: device) else { return nil }
        self.device = device
        self.pipes = pipes
        self.look = look
    }

    var pace: Int? {
        if clumps.contains(where: { $0.lost != nil }) || opacity < 1 || !on { return 60 }
        return moving || frosting || dew != (look.dew ? 1 : 0) || dew > 0 && !calm && !clumps.isEmpty || resized || sensing || dirty != nil || awaiting != nil ? 30 : nil
    }

    var fill: Double {
        if let awaiting { return Double(awaiting) }
        let standing = clumps.filter { $0.lost == nil }
        guard !standing.isEmpty else { return 0 }
        return Double(standing.reduce(0) { $0 + min(1, $1.age / Self.span) } / Float(standing.count))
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
        clumps.removeAll()
        awaiting = max(0, min(1, settled))
        dirty = (0, 0, width, height)
        sensing = false
        resized = false
        lastSense = -1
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
        frost = frosting ? frost + off * Float(min(1, dt * 1.2)) : wanted
    }

    /// Where a butterfly may sit: on the moss that has come up well.
    var perches: [(id: Int, at: SIMD2<Float>)] {
        clumps.compactMap { c in
            guard c.lost == nil, c.rich, c.age > 0.75 * Self.span else { return nil }
            return (c.row * cols + c.column, SIMD2((Float(c.column) + 0.5) * cell, c.y - c.tall * 0.75))
        }
    }

    // MARK: Each frame

    func advance(dt: Double, now: Double, renderer: PaperRenderer, into cb: MTLCommandBuffer) {
        guard sheetW > 0 else { return }
        let step = Float(min(dt, 0.05))
        opacity = max(0, min(1, opacity + step / 0.6 * (on ? 1 : -1)))
        clock += step
        let damp: Float = look.dew ? 1 : 0
        if dew != damp {
            dew = damp > dew ? min(1, dew + step / 2.5) : max(0, dew - step / 0.8)
            stale = true
        }
        read(now: now, renderer: renderer, into: cb)
        if resized, awaiting == nil {
            // The same moss, larger or smaller, and as far along as it was.
            resized = false
            let age = Float(fill) * Self.span
            clumps.removeAll()
            tend((0, 0, cols, rows), age: age)
        }

        // Never slower than whoever plays it back has time for.
        let rate = max(haste, Self.span / Float(look.span))
        moving = false
        for i in clumps.indices {
            if let lost = clumps[i].lost {
                clumps[i].lost = lost + step
                moving = true
                continue
            }
            if clumps[i].age < Self.span {
                clumps[i].age += step * rate
                moving = true
            }
            let off = clumps[i].footing - clumps[i].y
            if abs(off) > 0.05 * cell {
                clumps[i].y += off * min(1, step * 4)
                moving = true
            }
        }
        if moving {
            clumps.removeAll { ($0.lost ?? 0) >= Self.falling }
            stale = true
        }
    }

    /// Reads the ink again where it has changed, and sees to the moss there.
    private func read(now: Double, renderer: PaperRenderer, into cb: MTLCommandBuffer) {
        guard let changed = dirty, let cover, !sensing, now < lastSense || now - lastSense > 0.1 else { return }
        dirty = nil
        let box: PaperRenderer.Box = (max(0, Int(Float(changed.x0) / cell) - 1), max(0, Int(Float(changed.y0) / cell) - 1),
                                      min(cols, Int(Float(changed.x1) / cell) + 2), min(rows, Int(Float(changed.y1) / cell) + 2))
        guard box.x1 > box.x0, box.y1 > box.y0 else { return }
        renderer.encodeInkCover(into: cb, target: cover,
                                scissor: MTLScissorRect(x: box.x0, y: box.y0, width: box.x1 - box.x0, height: box.y1 - box.y0))
        sensing = true
        lastSense = now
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
        var fresh = [UInt8](repeating: 0, count: w * h)
        cover.getBytes(&fresh, bytesPerRow: w, from: MTLRegionMake2D(box.x0, box.y0, w, h), mipmapLevel: 0)
        // Only where paper became ink or ink paper is there anything to see to.
        var x0 = Int.max, y0 = Int.max, x1 = -1, y1 = -1
        for r in 0..<h {
            let at = (box.y0 + r) * cols + box.x0
            for c in 0..<w {
                let new = fresh[r * w + c]
                if (new >= Self.solid) != (ink[at + c] >= Self.solid) {
                    x0 = min(x0, box.x0 + c)
                    x1 = max(x1, box.x0 + c + 1)
                    y0 = min(y0, box.y0 + r)
                    y1 = max(y1, box.y0 + r + 1)
                }
                ink[at + c] = new
            }
        }
        let age = (awaiting ?? 0) * Self.span
        awaiting = nil
        guard x1 > x0 else { return }
        tend((max(0, x0 - 4), max(0, y0 - 4), min(cols, x1 + 4), min(rows, y1 + 4)), age: age)
    }

    // MARK: The strokes

    @inline(__always)
    private func isInk(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < cols && y < rows && ink[y * cols + x] >= Self.solid }
    @inline(__always)
    private func isLedge(_ x: Int, _ y: Int) -> Bool { isInk(x, y) && !isInk(x, y - 1) }

    /// The upper edge in column `x` nearest to row `y`, no further than `reach` from it.
    private func ledge(_ x: Int, near y: Int, reach: Int) -> Int? {
        if isLedge(x, y) { return y }
        for d in 1...max(1, reach) {
            if isLedge(x, y - d) { return y - d }
            if isLedge(x, y + d) { return y + d }
        }
        return nil
    }

    /// How thick the stroke is under the edge at (x, y), in cells: down, or across if that is less.
    private func girth(_ x: Int, _ y: Int, upTo far: Int) -> Int {
        var down = 1
        while down < far, isInk(x, y + down) { down += 1 }
        let middle = y + down / 2
        var across = 1, l = x - 1, r = x + 1
        while across < far, isInk(l, middle) { across += 1; l -= 1 }
        while across < far, isInk(r, middle) { across += 1; r += 1 }
        return min(down, across)
    }

    /// The full height of a cushion, in sheet pixels.
    private var height: Float { min(sheetW, sheetH) * Float(0.011 + 0.021 * size) }
    /// Cells from one place a clump can stand to the next.
    private var gap: Int { max(1, Int((height * 0.42 / cell).rounded())) }

    /// Looks after the moss inside `box` (cells): what has lost its footing goes, and what has a
    /// place to stand and is not there yet is planted, `age` seconds old.
    private func tend(_ box: PaperRenderer.Box, age: Float) {
        var taken: [Int: [Int]] = [:]
        for i in clumps.indices where clumps[i].lost == nil {
            let c = clumps[i]
            if c.column >= box.x0, c.column < box.x1, c.row >= box.y0 - 3, c.row < box.y1 + 3 {
                if let y = ledge(c.column, near: c.row, reach: 3) {
                    clumps[i].row = y
                    clumps[i].footing = Float(y) * cell
                } else {
                    clumps[i].lost = 0
                    clumps[i].falls = !isInk(c.column, c.row)
                    continue
                }
            }
            taken[c.column, default: []].append(clumps[i].row)
        }
        let gap = gap
        for x in stride(from: (box.x0 + gap - 1) / gap * gap, to: box.x1, by: gap) {
            for y in box.y0..<box.y1 where isLedge(x, y) {
                if taken[x]?.contains(where: { abs($0 - y) <= 3 }) == true { continue }
                if let clump = plant(x, y, age: age) {
                    clumps.append(clump)
                    taken[x, default: []].append(y)
                }
            }
        }
        stale = true
        moving = true
    }

    private static func chance(_ i: Int, _ j: Int, _ k: Int) -> Float {
        var n = UInt32(truncatingIfNeeded: i &* 374_761_393 &+ j &* 668_265_263 &+ k &* 2_147_483_647 &+ k &* k &* 40_503)
        n = (n ^ (n >> 13)) &* 1_274_126_177
        n ^= n >> 16
        return Float(n & 0xffff) / 65535
    }

    /// A slow wave over the sheet, 0…1, `k` of them to the cell.
    private static func swell(_ x: Float, _ y: Float, _ seed: Int) -> Float {
        let ix = Int(x.rounded(.down)), iy = Int(y.rounded(.down))
        var tx = x - Float(ix), ty = y - Float(iy)
        tx = tx * tx * (3 - 2 * tx)
        ty = ty * ty * (3 - 2 * ty)
        let a = chance(ix, iy, seed), b = chance(ix + 1, iy, seed), c = chance(ix, iy + 1, seed), d = chance(ix + 1, iy + 1, seed)
        return (a + (b - a) * tx) * (1 - ty) + (c + (d - c) * tx) * ty
    }

    /// What grows on the edge at (x, y): nothing where it is too steep, or bare by chance.
    private func plant(_ x: Int, _ y: Int, age: Float) -> Clump? {
        // How the edge runs, from a little way to either side.
        let left = ledge(x - 3, near: y, reach: 7), right = ledge(x + 3, near: y, reach: 7)
        guard left != nil || right != nil else { return nil }
        let slope = Float((right ?? y) - (left ?? y)) / (left != nil && right != nil ? 6 : 3)
        guard abs(slope) < 1.7 else { return nil }

        // On a slope it holds here and there, and not in a row.
        guard Self.chance(x, y, 50) > 0.55 * (abs(slope) - 0.45) else { return nil }

        // It keeps to patches; with a thicker growth they run together. `vigour` is 1 in the
        // middle of one and nothing at its rim: there it comes up last, and stays small.
        // The patches go by the sheet and not by the size, so that they stay where they are.
        let fx = Float(x), fy = Float(y)
        let patch = 0.68 * Self.swell(fx / 24, fy / 24, 1) + 0.32 * Self.swell(fx / 8, fy / 8, 2)
        let vigour = min(1, (patch - Float(0.52 - 0.42 * size)) / 0.3)
        guard vigour > 0 else { return nil }

        let height = height
        let far = max(2, Int(height * 2.4 / cell))
        let thick = Float(girth(x, y, upTo: far)) * cell
        func chance(_ k: Int) -> Float { Self.chance(x, y, k) }
        // A thin stroke carries thin moss, so that fine writing can still be read.
        let full = min(height, thick * 0.45) * (1 - 0.3 * abs(slope) * (0.6 + 0.8 * chance(51))) * (left == nil || right == nil ? 0.7 : 1)
        guard full > cell * 0.5 else { return nil }
        // One is never quite the size of the next.
        let own = 0.72 + 0.5 * chance(52)
        let lean = atan(slope) * 0.9
        let late = 0.58 * (1 - vigour)
        // Emerald where it is old, and at the rim the yellow green of new shoots.
        let hue = Self.swell(fx / 15, fy / 15, 3)
        func tint(_ light: Float) -> SIMD3<Float> {
            (SIMD3(0.88, 1.0, 1.0) + (SIMD3(1.24, 1.1, 0.9) - SIMD3(0.88, 1.0, 1.0)) * (0.55 * hue + 0.45 * (1 - vigour))) * light
        }
        // In a tile a cushion is about a quarter of its width high.
        let whole = full / 0.25 * (0.34 + 0.66 * vigour) * own
        var tufts: [Tuft] = []
        func add(_ k: Int, dx: Float, dy: Float, scale: Float, tile: Float, light: Float, depth: Int, after: Float) {
            tufts.append(Tuft(dx: dx * whole, dy: dy * whole, width: whole * scale * (0.8 + 0.4 * chance(k)), tile: tile,
                              lean: lean + 0.3 * (chance(k + 1) - 0.5), mirror: chance(k + 2) < 0.5 ? -1 : 1,
                              tint: tint(light * (0.9 + 0.2 * chance(k + 3))), depth: depth,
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
        if look.flowers, vigour > 0.35, full > height * 0.28, chance(60) < 0.15 {
            // One kind to a place: they seed themselves round about.
            let kinds: [Float] = [12, 13, 14, 15]
            let kind = kinds[min(3, Int(max(0, min(0.999, (Self.swell(fx / 34, fy / 34, 4) - 0.2) / 0.6)) * 4))]
            let wide = min(height, full * 1.5) / 0.25 * (0.72 + 0.3 * chance(61))
            tufts.append(Tuft(dx: 0.2 * full * (chance(62) - 0.5), dy: 0.1 * full, width: wide, tile: kind, lean: 0.45 * lean + 0.24 * (chance(63) - 0.5),
                              mirror: chance(64) < 0.5 ? -1 : 1, tint: SIMD3(1, 1, 1), depth: 1, after: min(1 - Self.rise, late + 0.36 + 0.2 * chance(65))))
        }
        // Dew hangs in the tips of the leaves and along the foot, where it runs together: here and
        // there a full drop, and small ones about it.
        var beads: [Bead] = []
        for k in 0..<3 where chance(70 + 7 * k) < (k == 0 ? 0.3 : 0.2) {
            let low = chance(71 + 7 * k)
            let radius = min(height, full * 1.5) * (k == 0 ? 0.15 + 0.13 * chance(72 + 7 * k) : 0.07 + 0.06 * chance(72 + 7 * k)) * (0.85 + 0.35 * low)
            beads.append(Bead(dx: whole * 0.5 * (chance(74 + 7 * k) - 0.5), dy: full * own * (low * 1.05 - 0.8), radius: radius,
                              seed: chance(75 + 7 * k), after: 0.8 * chance(76 + 7 * k)))
        }
        return Clump(column: x, row: y, y: Float(y) * cell, footing: Float(y) * cell, tufts: tufts, beads: beads,
                     tall: full * own, rich: vigour > 0.45 && full > height * 0.45, age: age)
    }

    // MARK: Drawing

    private func blades() -> [Blade] {
        var made: [(key: Float, blade: Blade)] = []
        for clump in clumps {
            let gone = clump.lost.map { min(1, $0 / Self.falling) } ?? 0
            let drop = clump.falls ? gone * gone * height * 5 : 0
            let x = (Float(clump.column) + 0.5) * cell
            for (i, t) in clump.tufts.enumerated() {
                var g = max(0, min(1, (clump.age / Self.span - t.after) / Self.rise))
                g = g * g * (3 - 2 * g)
                guard g > 0 else { continue }
                let turn = clump.falls ? gone * (i % 2 == 0 ? 0.7 : -0.9) : 0
                let y = clump.y + t.dy + drop * (1 + 0.25 * Float(i))
                made.append((Float(t.depth) * 100_000 + clump.y + t.dy,
                             Blade(a: SIMD4(x + t.dx, y, t.width, g), b: SIMD4(t.tile, t.lean + turn, t.mirror, 1 - gone * gone),
                                   c: SIMD4(t.tint, 1))))
            }
        }
        made.sort { $0.key < $1.key }
        return made.prefix(Self.maxBlades).map(\.blade)
    }

    /// The dew: a drop is where it hangs, how large, and how much of it there is yet.
    private func drops() -> [Blade] {
        guard dew > 0 else { return [] }
        return clumps.flatMap { clump -> [Blade] in
            guard clump.lost == nil else { return [] }
            let x = (Float(clump.column) + 0.5) * cell
            return clump.beads.compactMap { b in
                // On moss that is up, each drop in its own time.
                let g = min(1, max(0, (clump.age / Self.span - 0.55) / 0.3)) * min(1, max(0, (dew - b.after) / 0.2))
                guard g > 0 else { return nil }
                return Blade(a: SIMD4(x + b.dx, clump.y + b.dy, b.radius, g), b: SIMD4(b.seed, 0, 1, 1), c: SIMD4(1, 1, 1, 1))
            }
        }
    }

    private func draw(_ buffer: MTLBuffer, _ enc: MTLRenderCommandEncoder, rect: SIMD4<Float>, target: MTLTexture, opacity: Float, still: Bool) {
        // Never past the sheet: moss at its edge does not grow onto the desk.
        let x0 = max(0, Int(rect.x.rounded(.down))), y0 = max(0, Int(rect.y.rounded(.down)))
        let x1 = min(target.width, Int((rect.x + rect.z).rounded(.up))), y1 = min(target.height, Int((rect.y + rect.w).rounded(.up)))
        guard x1 > x0, y1 > y0 else { return }
        enc.setScissorRect(MTLScissorRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
        enc.setFragmentTexture(pipes.atlas, index: 0)
        enc.setFragmentSamplerState(pipes.sampler, index: 0)
        for part in 0..<3 {
            let dewy = part == 2, shadow = part == 0
            if dewy, dropCount == 0 { break }
            var u = Uniforms(rect: rect, view: SIMD4(Float(target.width), Float(target.height), opacity, shadow ? 1 : 0),
                             sheet: SIMD4(sheetW, sheetH, frost, calm || still ? 0 : clock))
            enc.setRenderPipelineState(dewy ? pipes.dew : shadow ? pipes.shadow : pipes.tuft)
            enc.setVertexBuffer(buffer, offset: dewy ? count * MemoryLayout<Blade>.stride : 0, index: 0)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: dewy ? dropCount : count)
        }
    }

    /// `still` for a picture: as it is when it has all come in.
    func encode(into cb: MTLCommandBuffer, target: MTLTexture, rect: SIMD4<Float>, still: Bool = false) {
        guard sheetW > 0, opacity > 0 || still else { return }
        if stale {
            // The buffers take turns, so one the GPU is still reading is not written over.
            stale = false
            var blades = blades()
            count = blades.count
            let drops = drops()
            dropCount = drops.count
            blades += drops
            turn = (turn + 1) % buffers.count
            let length = blades.count * MemoryLayout<Blade>.stride
            if length > 0 {
                if (buffers[turn]?.length ?? 0) < length {
                    buffers[turn] = device.makeBuffer(length: length * 3 / 2, options: .storageModeShared)
                }
                blades.withUnsafeBytes { raw in buffers[turn]?.contents().copyMemory(from: raw.baseAddress!, byteCount: length) }
            }
        }
        guard count > 0, let buffer = buffers[turn] else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .load
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        draw(buffer, enc, rect: rect, target: target, opacity: still ? 1 : opacity, still: still)
        enc.endEncoding()
    }
}
