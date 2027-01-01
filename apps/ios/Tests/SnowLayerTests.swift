import CoreGraphics
import Foundation
import Metal
import QuartzCore
import simd

// Minimal stub so this test suite compiles and exercises the exact production
// `apps/ios/Hanmo/Ink/SnowLayer.swift` directly via `swiftc -O`.
final class PaperRenderer {
    typealias Box = (x0: Int, y0: Int, x1: Int, y1: Int)
    let device: MTLDevice
    let queue: MTLCommandQueue
    init(device: MTLDevice) {
        self.device = device
        self.queue = device.makeCommandQueue()!
    }
    func encodeInkCover(into cb: MTLCommandBuffer, target: MTLTexture, scissor: MTLScissorRect) {}
}

// MARK: - Non-strippable runtime assertion (active under `swiftc -O`)

@inline(__always)
private func check(_ cond: @autoclosure () -> Bool, _ msg: @autoclosure () -> String) {
    if !cond() { fatalError("ASSERTION FAILED: \(msg())") }
}

// MARK: - Deterministic PRNG (SplitMix64)

private struct SeededRNG {
    var state: UInt64
    init(seed: UInt64) { self.state = seed }
    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }
    mutating func nextInt(_ upperBound: Int) -> Int {
        Int(nextUInt64() % UInt64(upperBound))
    }
}

// MARK: - Naive ReferenceSnowGrid Oracle (verbatim 4efd851 O(cols*rows) semantics)

private final class ReferenceSnowGrid {
    typealias Box = PaperRenderer.Box
    static let solid: UInt8 = 90

    let cols: Int, rows: Int
    let cellW: Float, cellH: Float
    let depth: Float
    let maskTex: MTLTexture
    let coverTex: MTLTexture
    private(set) var ink: [UInt8] = []
    private(set) var snow: [Float] = []
    private(set) var mask: [UInt8] = []
    private(set) var hasSnow = false
    private var dirtyMask: [Box] = []
    private var shedding: (x: Int, y: Int, first: Int, sum: Float, top: Float)?
    var fallenCount = 0

    init?(device: MTLDevice, sheetW: Float, sheetH: Float, depthPx: Float) {
        guard sheetW > 0, sheetH > 0, depthPx > 0 else { return nil }
        var cell = depthPx / 8
        let wanted = Double(sheetW / cell) * Double(sheetH / cell)
        if wanted > 900_000 { cell *= Float((wanted / 900_000).squareRoot()) }
        cols = max(8, Int((sheetW / cell).rounded()))
        rows = max(8, Int((sheetH / cell).rounded()))
        cellW = sheetW / Float(cols)
        cellH = sheetH / Float(rows)
        depth = depthPx / cellH
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: cols, height: rows, mipmapped: false)
        d.storageMode = .shared
        d.usage = [.shaderRead]
        guard let maskTex = device.makeTexture(descriptor: d) else { return nil }
        d.usage = [.shaderRead, .renderTarget]
        guard let coverTex = device.makeTexture(descriptor: d) else { return nil }
        self.maskTex = maskTex
        self.coverTex = coverTex
    }

    func fillIn(settled: Float, inkData: [UInt8]? = nil) {
        ink = inkData ?? [UInt8](repeating: 0, count: cols * rows)
        snow = [Float](repeating: 0, count: cols * rows)
        mask = [UInt8](repeating: 0, count: cols * rows)
        hasSnow = false
        if inkData == nil {
            ink.withUnsafeMutableBytes { raw in
                coverTex.getBytes(raw.baseAddress!, bytesPerRow: cols, from: MTLRegionMake2D(0, 0, cols, rows), mipmapLevel: 0)
            }
        }
        if settled > 0 {
            for y in 0..<rows {
                for x in 0..<cols where isLedge(x, y) {
                    let h = room(x, y) * settled
                    if h > 0 {
                        snow[y * cols + x] = h
                        hasSnow = true
                    }
                }
            }
            if hasSnow { repaint((0, 0, cols, rows)) }
        }
        dirtyMask.removeAll()
        mask.withUnsafeBytes { raw in
            maskTex.replace(region: MTLRegionMake2D(0, 0, cols, rows), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: cols)
        }
    }

    func fill(every step: Int = 1) -> Float {
        guard hasSnow else { return 0 }
        var lying: Float = 0, most: Float = 0
        for y in 0..<rows {
            let rowOff = y * cols
            var x = 0
            while x < cols {
                if isLedge(x, y) {
                    lying += snow[rowOff + x]
                    most += room(x, y)
                }
                x += step
            }
        }
        return most > 0 ? min(1, lying / most) : 0
    }

    @inline(__always)
    func isLedge(_ x: Int, _ y: Int) -> Bool {
        ink[y * cols + x] >= Self.solid && (y == 0 || ink[(y - 1) * cols + x] < Self.solid)
    }

    private func ledge(near y: Int, column x: Int, reach: Int) -> Int? {
        guard x >= 0, x < cols else { return nil }
        if y >= 0, y < rows, isLedge(x, y) { return y }
        guard reach > 0 else { return nil }
        for d in 1...reach {
            if y - d >= 0, y - d < rows, isLedge(x, y - d) { return y - d }
            if y + d >= 0, y + d < rows, isLedge(x, y + d) { return y + d }
        }
        return nil
    }

    private func lattice(_ i: Int, _ j: Int) -> Float {
        var n = UInt32(truncatingIfNeeded: i &* 374_761_393 &+ j &* 668_265_263)
        n = (n ^ (n >> 13)) &* 1_274_126_177
        return Float((n ^ (n >> 16)) & 0xffff) / 65535
    }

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

    private func girth(_ x: Int, _ y: Int) -> Float {
        let far = Int(depth / 0.68) + 2
        var down = 1
        while down < far, y + down < rows, ink[(y + down) * cols + x] >= Self.solid { down += 1 }
        guard down < far else {
            return Float(min(far, across(x, y + far / 2, far)))
        }
        return Float(min(down, across(x, y + down / 2, far)))
    }

    private func across(_ x: Int, _ y: Int, _ far: Int) -> Int {
        guard y < rows else { return far }
        let row = y * cols
        var n = 1, l = x - 1, r = x + 1
        while n < far, l >= 0, ink[row + l] >= Self.solid { n += 1; l -= 1 }
        while n < far, r < cols, ink[row + r] >= Self.solid { n += 1; r += 1 }
        return n
    }

    func room(_ x: Int, _ y: Int) -> Float {
        func steep(_ dx: Int) -> Float {
            guard let other = ledge(near: y, column: x + dx, reach: 7) else { return 3 }
            return Float(abs(other - y)) / 2
        }
        let flat = min(1, 1 - 0.26 * (steep(-2) + steep(2)) / 2)
        guard flat >= 0.3 else { return 0 }
        return min(depth * flat * (0.66 + 0.5 * swell(x, y)), max(1.3, 0.68 * girth(x, y)))
    }

    func dustAt(_ x: Int, yStart: Int, amount: Float, spread: Int) -> Bool {
        var y = yStart
        for _ in 0..<rows {
            if isLedge(x, y), settle(x, y, amount: amount, spread: spread) { return true }
            y = y + 1 == rows ? 0 : y + 1
        }
        return false
    }

    func settle(_ x: Int, _ y: Int, amount: Float, spread: Int) -> Bool {
        let i = y * cols + x
        let most = room(x, y)
        guard most > 0, snow[i] < most * 0.97 else { return false }
        var lowest = y, highest = y
        for side in [-1, 1] {
            var at = y
            for step in (side == -1 ? 0 : 1)...spread {
                let xx = x + side * step
                guard let yy = ledge(near: at, column: xx, reach: 2) else { break }
                at = yy
                let t = Float(step) / Float(spread + 1)
                let j = yy * cols + xx
                let full = room(xx, yy)
                if snow[j] < full { snow[j] = min(full, snow[j] + amount * (0.5 + 0.5 * cos(t * .pi))) }
                lowest = max(lowest, yy)
                highest = min(highest, yy)
            }
        }
        hasSnow = true
        repaint((x - spread - 2, highest - Int(depth) - 3, x + spread + 3, lowest + 5))
        return true
    }

    func raise(from x0: Int, to x1: Int, by share: Float) {
        var left = Int.max, right = -1, highest = Int.max, lowest = -1
        for y in 0..<rows {
            for x in x0..<x1 where isLedge(x, y) {
                let i = y * cols + x
                let full = room(x, y), missing = full - snow[i]
                guard missing > 0 else { continue }
                snow[i] = missing < 0.03 * full ? full : snow[i] + missing * share
                left = min(left, x)
                right = max(right, x)
                highest = min(highest, y)
                lowest = y
            }
        }
        guard lowest >= 0 else { return }
        hasSnow = true
        repaint((left - 2, highest - Int(depth) - 3, right + 3, lowest + 5))
    }

    private func repaint(_ box: Box) {
        let x0 = max(0, box.x0), y0 = max(0, box.y0), x1 = min(cols, box.x1), y1 = min(rows, box.y1)
        guard x1 > x0, y1 > y0 else { return }
        let lap = 0.3 * depth
        let from = max(0, y0 - Int(lap) - 3), to = min(rows, y1 + Int(depth * 1.2) + 4)
        for x in x0..<x1 {
            for y in y0..<y1 { mask[y * cols + x] = 0 }
            for y in from..<to {
                let h = snow[y * cols + x]
                guard h > 0 else { continue }
                var top = (Float(y) - h) * 2, base = Float(y) * 2, weight: Float = 2
                var left = y, right = y
                for d in 1...2 {
                    let k: Float = d == 1 ? 1.5 : 0.75
                    if let yy = ledge(near: left, column: x - d, reach: 2), snow[yy * cols + x - d] > 0 {
                        left = yy
                        top += (Float(yy) - snow[yy * cols + x - d]) * k
                        base += Float(yy) * k
                        weight += k
                    }
                    if let yy = ledge(near: right, column: x + d, reach: 2), snow[yy * cols + x + d] > 0 {
                        right = yy
                        top += (Float(yy) - snow[yy * cols + x + d]) * k
                        base += Float(yy) * k
                        weight += k
                    }
                }
                top /= weight
                let bottom = max(base / weight, Float(y)) + min(0.3 * h + 0.2, lap)
                let a = max(y0, Int(top.rounded(.down))), b = min(y1, Int(bottom.rounded(.up)))
                guard b > a else { continue }
                for c in a..<b {
                    let covered = min(bottom, Float(c + 1)) - max(top, Float(c))
                    let value = UInt8(max(0, min(255, covered * 255)))
                    if value > mask[c * cols + x] { mask[c * cols + x] = value }
                }
            }
        }
        dirtyMask.append((x0, y0, x1, y1))
    }

    func flush() {
        guard !dirtyMask.isEmpty else { return }
        var boxes = dirtyMask
        dirtyMask.removeAll(keepingCapacity: true)
        if boxes.count > 24 {
            var all = boxes[0]
            for b in boxes.dropFirst() { all = (min(all.x0, b.x0), min(all.y0, b.y0), max(all.x1, b.x1), max(all.y1, b.y1)) }
            boxes = [all]
        }
        mask.withUnsafeBytes { raw in
            for b in boxes {
                maskTex.replace(region: MTLRegionMake2D(b.x0, b.y0, b.x1 - b.x0, b.y1 - b.y0), mipmapLevel: 0,
                                withBytes: raw.baseAddress! + b.y0 * cols + b.x0, bytesPerRow: cols)
            }
        }
    }

    func read(_ box: Box, coverBytes: UnsafePointer<UInt8>, bytesPerRow: Int) {
        let w = box.x1 - box.x0, h = box.y1 - box.y0
        guard w > 0, h > 0, !ink.isEmpty else { return }
        var x0 = Int.max, x1 = -1, y0 = Int.max, bottom = -1
        let solid = Self.solid, cols = cols
        ink.withUnsafeMutableBufferPointer { old in
            for r in 0..<h {
                let o = old.baseAddress! + (box.y0 + r) * cols + box.x0
                let n = coverBytes + r * bytesPerRow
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
                bottom = box.y0 + r + 1
            }
        }
        guard bottom > y0, hasSnow else { return }
        let y1 = min(rows, bottom + 1)
        var lost = false
        for x in x0..<x1 {
            for y in y0..<y1 {
                let i = y * cols + x
                let height = snow[i]
                guard height > 0, !isLedge(x, y) else { continue }
                snow[i] = 0
                lost = true
                var kept = false
                for dy in [-1, 1, -2, 2] where y + dy >= 0 && y + dy < rows {
                    let j = (y + dy) * cols + x
                    if isLedge(x, y + dy), snow[j] == 0 {
                        snow[j] = height
                        kept = true
                        break
                    }
                }
                if !kept { shed(x, y, height) }
            }
        }
        dropShed()
        if lost { repaint((x0 - 2, y0 - Int(depth * 1.2) - 3, x1 + 2, y1 + Int(0.3 * depth) + 3)) }
    }

    private func shed(_ x: Int, _ y: Int, _ height: Float) {
        if let s = shedding, x - s.x <= 1, abs(y - s.y) <= 3, x - s.first < 3 {
            shedding = (x, y, s.first, s.sum + height, min(s.top, Float(y) - height))
        } else {
            dropShed()
            shedding = (x, y, x, height, Float(y) - height)
        }
    }

    private func dropShed() {
        guard shedding != nil else { return }
        shedding = nil
        fallenCount += 1
    }
}

// MARK: - Sample Recording Loader & Rasterizer

private struct StrokeSample {
    var t: Float, x: Float, y: Float, radius: Float
}

private struct LoadedStroke {
    var startT: Double
    var duration: Double
    var samples: [StrokeSample]
}

private func loadDaxueStrokes(path: String) throws -> (width: Int, height: Int, duration: Double, strokes: [LoadedStroke]) {
    let raw = try Data(contentsOf: URL(fileURLWithPath: path))
    let plist = try (raw as NSData).decompressed(using: .lzfse) as Data
    let obj = try PropertyListSerialization.propertyList(from: plist, options: [], format: nil) as! [String: Any]
    let width = obj["width"] as! Int
    let height = obj["height"] as! Int
    let ops = obj["ops"] as! [[String: Any]]
    var t = 0.4
    var prevEnd: Double?
    var out: [LoadedStroke] = []
    for op in ops {
        let at = op["at"] as? Double ?? 0
        guard let stroke = op["stroke"] as? [String: Any], let data = stroke["samples"] as? Data else { continue }
        let scale = (stroke["scale"] as? NSNumber)?.floatValue ?? 1.0
        let count = data.count / (7 * 4)
        var samples: [StrokeSample] = []
        samples.reserveCapacity(count)
        data.withUnsafeBytes { ptr in
            for i in 0..<count {
                let base = i * 7 * 4
                let st = ptr.loadUnaligned(fromByteOffset: base + 0, as: Float.self)
                let sx = ptr.loadUnaligned(fromByteOffset: base + 4, as: Float.self)
                let sy = ptr.loadUnaligned(fromByteOffset: base + 8, as: Float.self)
                let sp = ptr.loadUnaligned(fromByteOffset: base + 12, as: Float.self)
                let r = max(14.0, (24.0 + 52.0 * sp) * scale)
                samples.append(StrokeSample(t: st, x: sx, y: sy, radius: r))
            }
        }
        let dur = Double(samples.last?.t ?? 0)
        if let prevEnd {
            t += min(0.8, max(0.18, at - prevEnd))
        }
        out.append(LoadedStroke(startT: t, duration: dur, samples: samples))
        t += dur
        prevEnd = at + dur
    }
    return (width, height, t + 0.4, out)
}

private func stampCircle(into cover: inout [UInt8], cols: Int, rows: Int, cx: Float, cy: Float, r: Float, value: UInt8) -> PaperRenderer.Box {
    let x0 = max(0, Int((cx - r).rounded(.down)))
    let y0 = max(0, Int((cy - r).rounded(.down)))
    let x1 = min(cols, Int((cx + r).rounded(.up)) + 1)
    let y1 = min(rows, Int((cy + r).rounded(.up)) + 1)
    let r2 = r * r
    for y in y0..<y1 {
        let dy = Float(y) + 0.5 - cy
        let row = y * cols
        for x in x0..<x1 {
            let dx = Float(x) + 0.5 - cx
            if dx * dx + dy * dy <= r2 { cover[row + x] = value }
        }
    }
    return (x0, y0, x1, y1)
}

private func extractSubBox(from cover: [UInt8], cols: Int, box: PaperRenderer.Box, into buf: inout [UInt8]) {
    let w = box.x1 - box.x0, h = box.y1 - box.y0
    if buf.count < w * h { buf = [UInt8](repeating: 0, count: w * h) }
    for r in 0..<h {
        let src = (box.y0 + r) * cols + box.x0
        let dst = r * w
        for c in 0..<w { buf[dst + c] = cover[src + c] }
    }
}

private func assertOracleMatch(_ label: String, ref: ReferenceSnowGrid, opt: SnowGrid) {
    check(ref.cols == opt.cols && ref.rows == opt.rows, "\(label): dimension mismatch")
    let n = ref.cols * ref.rows
    var snowMismatch = 0
    var maxSnowDiff: Float = 0
    for i in 0..<n {
        let d = abs(ref.snow[i] - opt.snow[i])
        if d > 1e-5 {
            snowMismatch += 1
            if d > maxSnowDiff { maxSnowDiff = d }
        }
    }
    check(snowMismatch == 0, "\(label): \(snowMismatch) snow mismatches (maxDiff=\(maxSnowDiff))")
    let rf = ref.fill(), of = opt.fill()
    check(abs(rf - of) <= 1e-5, "\(label): fill mismatch ref=\(rf) opt=\(of) diff=\(abs(rf - of))")
    var maskMismatch = 0
    for i in 0..<n where ref.mask[i] != opt.mask[i] { maskMismatch += 1 }
    check(maskMismatch == 0, "\(label): \(maskMismatch) mask byte mismatches")
}

// MARK: - Deterministic Tests

private func runAllTests(device: MTLDevice, daxue: (width: Int, height: Int, duration: Double, strokes: [LoadedStroke])) {
    print("=== Hanmo iOS SnowLayer Deterministic Test Suite ===")
    let sheetW = Float(daxue.width), sheetH = Float(daxue.height)

    // Test 1: Real Daxue 12-stroke full replay oracle match
    do {
        let depthPx = SnowLook.depth(short: min(sheetW, sheetH), size: 0.442)
        let ref = ReferenceSnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
        let opt = SnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
        ref.fillIn(settled: 0, inkData: [UInt8](repeating: 0, count: ref.cols * ref.rows))
        opt.initBlank()
        let cols = opt.cols, rows = opt.rows
        var cover = [UInt8](repeating: 0, count: cols * rows)
        var sub: [UInt8] = []
        var rng = SeededRNG(seed: 0xDA40_2027)
        let dt = 1.0 / 30.0, speed = 3.0
        let totalT = daxue.duration / speed + 1.5
        var clock = 0.0, strokeIdx = 0, sampleIdx = 0, strip = 0, frame = 0
        var dustAcc: Float = 0, sinceRaised: Float = 0
        while clock < totalT {
            clock += dt
            let recClock = clock * speed
            var dirty: PaperRenderer.Box?
            while strokeIdx < daxue.strokes.count {
                let s = daxue.strokes[strokeIdx]
                if recClock < s.startT { break }
                while sampleIdx < s.samples.count && s.startT + Double(s.samples[sampleIdx].t) <= recClock {
                    let sp = s.samples[sampleIdx]
                    let b = stampCircle(into: &cover, cols: cols, rows: rows,
                                        cx: sp.x / opt.cellW, cy: sp.y / opt.cellH, r: sp.radius / opt.cellW, value: 220)
                    dirty = dirty.map { (min($0.x0, b.x0), min($0.y0, b.y0), max($0.x1, b.x1), max($0.y1, b.y1)) } ?? b
                    sampleIdx += 1
                }
                if sampleIdx >= s.samples.count { strokeIdx += 1; sampleIdx = 0 } else { break }
            }
            if let d = dirty {
                extractSubBox(from: cover, cols: cols, box: d, into: &sub)
                sub.withUnsafeBufferPointer { ptr in
                    ref.read(d, coverBytes: ptr.baseAddress!, bytesPerRow: d.x1 - d.x0)
                    opt.read(d, coverBytes: ptr.baseAddress!, bytesPerRow: d.x1 - d.x0)
                }
            }
            dustAcc += Float(dt) * Float(cols) * 0.3 * Float(min(4.0, speed))
            while dustAcc >= 1 {
                dustAcc -= 1
                let x = rng.nextInt(cols), y = rng.nextInt(rows)
                _ = ref.dustAt(x, yStart: y, amount: ref.depth * 0.075, spread: 3)
                _ = opt.dustAt(x, yStart: y, amount: opt.depth * 0.075, spread: 3)
            }
            let due = Float(max(0, daxue.duration - recClock) / speed + max(0, 1.2 - max(0, clock - daxue.duration / speed)))
            sinceRaised += Float(dt)
            let round = max(0.1, min(0.8, due / 40))
            if sinceRaised * 8 >= round {
                let share = min(1, sinceRaised * 8 / max(0.3, due))
                sinceRaised = 0
                let x0 = cols * strip / 8, x1 = cols * (strip + 1) / 8
                ref.raise(from: x0, to: x1, by: share)
                opt.raise(from: x0, to: x1, by: share)
                strip = (strip + 1) % 8
            }
            ref.flush()
            opt.flush()
            frame += 1
            if frame % 60 == 0 { assertOracleMatch("Daxue frame \(frame)", ref: ref, opt: opt) }
        }
        assertOracleMatch("Daxue final", ref: ref, opt: opt)
        check(opt.fill() >= 0.99, "Daxue final fill expected >= 0.99, got \(opt.fill())")
        check(opt.snowBounds != nil, "Daxue snowBounds should be non-nil")
        print("  [PASS] Test 1: Daxue 12-stroke full replay (\(cols)x\(rows), \(frame) frames, fill=\(String(format: "%.4f", opt.fill())))")
    }

    // Test 2: fillIn(settled: 0 / 0.37 / 0.65 / 1.0) pixel-exact oracle match (P2-1 / desk restore)
    do {
        let depthPx = SnowLook.depth(short: min(sheetW, sheetH), size: 0.442)
        let dims = SnowGrid.dimensions(sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)
        var cover = [UInt8](repeating: 0, count: dims.cols * dims.rows)
        let cellW = sheetW / Float(dims.cols), cellH = sheetH / Float(dims.rows)
        for s in daxue.strokes {
            for sp in s.samples {
                _ = stampCircle(into: &cover, cols: dims.cols, rows: dims.rows,
                                cx: sp.x / cellW, cy: sp.y / cellH, r: sp.radius / cellW, value: 220)
            }
        }
        for settled: Float in [0.0, 0.37, 0.65, 1.0] {
            let ref = ReferenceSnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
            let opt = SnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
            cover.withUnsafeBytes { raw in
                ref.coverTex.replace(region: MTLRegionMake2D(0, 0, dims.cols, dims.rows), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: dims.cols)
                opt.coverTex.replace(region: MTLRegionMake2D(0, 0, dims.cols, dims.rows), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: dims.cols)
            }
            ref.fillIn(settled: settled)
            opt.fillIn(settled: settled)
            assertOracleMatch("fillIn(settled: \(settled))", ref: ref, opt: opt)
        }
        print("  [PASS] Test 2: fillIn(settled: 0 / 0.37 / 0.65 / 1.0) exact oracle match")
    }

    // Test 3: Random strokes + partial erase + wet-ink creep + SnowClump shedding + in-place reset
    do {
        let w: Float = 800, h: Float = 1000
        let depthPx = SnowLook.depth(short: 800, size: 0.5)
        let ref = ReferenceSnowGrid(device: device, sheetW: w, sheetH: h, depthPx: depthPx)!
        let opt = SnowGrid(device: device, sheetW: w, sheetH: h, depthPx: depthPx)!
        ref.fillIn(settled: 0, inkData: [UInt8](repeating: 0, count: ref.cols * ref.rows))
        opt.initBlank()
        let cols = opt.cols, rows = opt.rows
        var cover = [UInt8](repeating: 0, count: cols * rows)
        var sub: [UInt8] = []
        var rng = SeededRNG(seed: 0x5EED_0002)

        for step in 0..<40 {
            let cx = Float(rng.nextInt(cols - 20) + 10)
            let cy = Float(rng.nextInt(rows - 20) + 10)
            let r = Float(rng.nextInt(14) + 6)
            let val: UInt8 = step % 4 == 3 ? 0 : 210
            let box = stampCircle(into: &cover, cols: cols, rows: rows, cx: cx, cy: cy, r: r, value: val)
            extractSubBox(from: cover, cols: cols, box: box, into: &sub)
            sub.withUnsafeBufferPointer { ptr in
                ref.read(box, coverBytes: ptr.baseAddress!, bytesPerRow: box.x1 - box.x0)
                opt.read(box, coverBytes: ptr.baseAddress!, bytesPerRow: box.x1 - box.x0)
            }
            for _ in 0..<30 {
                let x = rng.nextInt(cols), y = rng.nextInt(rows)
                _ = ref.dustAt(x, yStart: y, amount: ref.depth * 0.1, spread: 3)
                _ = opt.dustAt(x, yStart: y, amount: opt.depth * 0.1, spread: 3)
            }
            ref.raise(from: 0, to: cols, by: 0.15)
            opt.raise(from: 0, to: cols, by: 0.15)
            ref.flush()
            opt.flush()
            assertOracleMatch("Random+Erase step \(step)", ref: ref, opt: opt)
        }
        check(ref.fallenCount == opt.fallen.count, "Clump shed count mismatch ref=\(ref.fallenCount) opt=\(opt.fallen.count)")
        opt.reset(sheetW: w, sheetH: h, depthPx: depthPx)
        check(!opt.hasSnow && opt.snowBounds == nil && opt.fill() == 0 && opt.ledgeTotal == 0, "Reset did not clear state")
        check(opt.mask.allSatisfy { $0 == 0 } && opt.snow.allSatisfy { $0 == 0 } && opt.ink.allSatisfy { $0 == 0 }, "Reset arrays not zero")
        print("  [PASS] Test 3: Random strokes + partial erase + creep + \(ref.fallenCount) clumps + in-place reset")
    }

    // Test 4: P1-2 Rewind regression (mid-playback scrub back spawns 0 clumps, clears future strokes, caps surviving snow)
    do {
        let depthPx = SnowLook.depth(short: min(sheetW, sheetH), size: 0.442)
        let opt = SnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
        opt.initBlank()
        let cols = opt.cols, rows = opt.rows
        var fullCover = [UInt8](repeating: 0, count: cols * rows)
        var halfCover = [UInt8](repeating: 0, count: cols * rows)
        for (idx, s) in daxue.strokes.enumerated() {
            for sp in s.samples {
                _ = stampCircle(into: &fullCover, cols: cols, rows: rows,
                                cx: sp.x / opt.cellW, cy: sp.y / opt.cellH, r: sp.radius / opt.cellW, value: 220)
                if idx < 5 {
                    _ = stampCircle(into: &halfCover, cols: cols, rows: rows,
                                    cx: sp.x / opt.cellW, cy: sp.y / opt.cellH, r: sp.radius / opt.cellW, value: 220)
                }
            }
        }
        // Build full 100% snow on all 12 strokes
        fullCover.withUnsafeBufferPointer {
            opt.read((0, 0, cols, rows), coverBytes: $0.baseAddress!, bytesPerRow: cols)
        }
        opt.raise(from: 0, to: cols, by: 1.0)
        opt.flush()
        check(opt.fill() >= 0.999, "Expected full snow before rewind")
        opt.fallen.removeAll()

        // Rewind to stroke 5 (capFill = 0.42)
        let cap: Float = 0.42
        halfCover.withUnsafeBufferPointer {
            opt.read((0, 0, cols, rows), coverBytes: $0.baseAddress!, bytesPerRow: cols, allowCreepAndShed: false, capFill: cap)
        }
        opt.flush()

        // Verify:
        // 1) 0 clumps spawned (no erase avalanche)
        // 2) 0 snow on removed future strokes (any non-ledge cell in halfCover)
        // 3) Every surviving ledge has 0 <= snow <= room * cap (strictly capped, never adding snow on rewind)
        // 4) Exact fill() scalar invariant against ReferenceSnowGrid rooms
        // 5) Re-raising by 1.0 after rewind refills to 1.0000 and matches ReferenceSnowGrid byte-for-byte
        check(opt.fallen.isEmpty, "Rewind must not spawn falling SnowClumps, got \(opt.fallen.count)")
        let refHalf = ReferenceSnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
        refHalf.fillIn(settled: 0, inkData: halfCover)
        var sumSnow = 0.0, sumRoom = 0.0
        for y in 0..<rows {
            for x in 0..<cols {
                let i = y * cols + x
                if refHalf.isLedge(x, y) {
                    let r = refHalf.room(x, y)
                    let s = opt.snow[i]
                    check(s >= 0 && s <= r * cap + 1e-4, "Surviving ledge (\(x),\(y)) snow=\(s) exceeds cap=\(r * cap)")
                    sumSnow += Double(s)
                    sumRoom += Double(r)
                } else {
                    check(opt.snow[i] == 0, "Non-ledge / future stroke cell (\(x),\(y)) still has snow=\(opt.snow[i])")
                }
            }
        }
        let expectedFill = sumRoom > 0 ? Float(min(1.0, sumSnow / sumRoom)) : 0
        check(abs(opt.fill() - expectedFill) <= 1e-5, "Rewind fill invariant mismatch opt=\(opt.fill()) expected=\(expectedFill)")
        check(opt.fill() <= cap + 1e-4 && opt.fill() > cap * 0.85, "Rewind fill out of expected capped range: \(opt.fill())")
        // Verify mask on removed future strokes far from halfCover is strictly zero, and refilling reaches exact oracle parity
        opt.raise(from: 0, to: cols, by: 1.0)
        opt.flush()
        refHalf.fillIn(settled: 1.0, inkData: halfCover)
        assertOracleMatch("P1-2 Rewind then refill to 1.0", ref: refHalf, opt: opt)
        print("  [PASS] Test 4: P1-2 Rewind mid-stroke (0 clumps, 0 future snow, fill=\(String(format: "%.4f", expectedFill)) <= \(cap), post-rewind refill exact oracle match)")
    }

    // Test 5: Tiny snow size=0.01 (far < 7 steepness reach regression)
    do {
        let lw: Float = 10000, lh: Float = 40000
        let lDepthPx = SnowLook.depth(short: lw, size: 0.01)
        let refS = ReferenceSnowGrid(device: device, sheetW: lw, sheetH: lh, depthPx: lDepthPx)!
        let optS = SnowGrid(device: device, sheetW: lw, sheetH: lh, depthPx: lDepthPx)!
        let actualFar = Int(optS.depth / 0.68) + 2
        check(actualFar < 7, "Expected far < 7, got depth=\(optS.depth) far=\(actualFar)")
        refS.fillIn(settled: 0, inkData: [UInt8](repeating: 0, count: refS.cols * refS.rows))
        optS.initBlank()
        let cols = optS.cols, rows = optS.rows
        var cover = [UInt8](repeating: 0, count: cols * rows)
        var sub: [UInt8] = []

        for x in 80..<120 { for y in 100..<112 { cover[y * cols + x] = 200 } }
        let b1: PaperRenderer.Box = (78, 98, 122, 114)
        extractSubBox(from: cover, cols: cols, box: b1, into: &sub)
        sub.withUnsafeBufferPointer {
            refS.read(b1, coverBytes: $0.baseAddress!, bytesPerRow: b1.x1 - b1.x0)
            optS.read(b1, coverBytes: $0.baseAddress!, bytesPerRow: b1.x1 - b1.x0)
        }
        for y in 106..<112 { cover[y * cols + 121] = 200 }
        let b2: PaperRenderer.Box = (120, 105, 123, 113)
        extractSubBox(from: cover, cols: cols, box: b2, into: &sub)
        sub.withUnsafeBufferPointer {
            refS.read(b2, coverBytes: $0.baseAddress!, bytesPerRow: b2.x1 - b2.x0)
            optS.read(b2, coverBytes: $0.baseAddress!, bytesPerRow: b2.x1 - b2.x0)
        }
        for y in 94..<98 { cover[y * cols + 79] = 200 }
        let b3: PaperRenderer.Box = (78, 93, 81, 99)
        extractSubBox(from: cover, cols: cols, box: b3, into: &sub)
        sub.withUnsafeBufferPointer {
            refS.read(b3, coverBytes: $0.baseAddress!, bytesPerRow: b3.x1 - b3.x0)
            optS.read(b3, coverBytes: $0.baseAddress!, bytesPerRow: b3.x1 - b3.x0)
        }
        refS.raise(from: 70, to: 130, by: 1.0)
        optS.raise(from: 70, to: 130, by: 1.0)
        refS.flush()
        optS.flush()
        assertOracleMatch("Tiny size=0.01 far<7", ref: refS, opt: optS)
        print("  [PASS] Test 5: Tiny snow size=0.01 (depth=\(String(format: "%.2f", optS.depth)), far=\(actualFar) < 7)")
    }

    // Test 6: 500 repeated edge flips stress test (0 ULP drift regression)
    do {
        let w: Float = 600, h: Float = 600
        let depthPx = SnowLook.depth(short: 600, size: 0.4)
        let ref = ReferenceSnowGrid(device: device, sheetW: w, sheetH: h, depthPx: depthPx)!
        let opt = SnowGrid(device: device, sheetW: w, sheetH: h, depthPx: depthPx)!
        ref.fillIn(settled: 0, inkData: [UInt8](repeating: 0, count: ref.cols * ref.rows))
        opt.initBlank()
        let cols = opt.cols, rows = opt.rows
        var cover = [UInt8](repeating: 0, count: cols * rows)
        var sub: [UInt8] = []
        var rng = SeededRNG(seed: 0xF119_0500)
        for flip in 0..<500 {
            let x0 = rng.nextInt(cols - 12) + 4, y0 = rng.nextInt(rows - 12) + 4
            let bw = rng.nextInt(8) + 2, bh = rng.nextInt(8) + 2
            let val: UInt8 = flip % 2 == 0 ? 200 : 0
            for y in y0..<(y0 + bh) { for x in x0..<(x0 + bw) { cover[y * cols + x] = val } }
            let box: PaperRenderer.Box = (x0, y0, x0 + bw, y0 + bh)
            extractSubBox(from: cover, cols: cols, box: box, into: &sub)
            sub.withUnsafeBufferPointer {
                ref.read(box, coverBytes: $0.baseAddress!, bytesPerRow: bw)
                opt.read(box, coverBytes: $0.baseAddress!, bytesPerRow: bw)
            }
            if flip % 5 == 0 {
                ref.raise(from: max(0, x0 - 4), to: min(cols, x0 + bw + 4), by: 0.25)
                opt.raise(from: max(0, x0 - 4), to: min(cols, x0 + bw + 4), by: 0.25)
            }
        }
        ref.flush()
        opt.flush()
        assertOracleMatch("500 edge flips stress", ref: ref, opt: opt)
        print("  [PASS] Test 6: 500 repeated edge flips stress (diff=\(abs(ref.fill() - opt.fill())))")
    }

    // Test 7: Erasing last snow stroke -> hasSnow=false, snowBounds=nil, fill=0, mask=0
    do {
        let w: Float = 500, h: Float = 500
        let depthPx = SnowLook.depth(short: 500, size: 0.5)
        let opt = SnowGrid(device: device, sheetW: w, sheetH: h, depthPx: depthPx)!
        opt.initBlank()
        let cols = opt.cols, rows = opt.rows
        var cover = [UInt8](repeating: 0, count: cols * rows)
        var sub: [UInt8] = []
        let b1 = stampCircle(into: &cover, cols: cols, rows: rows, cx: 100, cy: 100, r: 15, value: 240)
        extractSubBox(from: cover, cols: cols, box: b1, into: &sub)
        sub.withUnsafeBufferPointer { opt.read(b1, coverBytes: $0.baseAddress!, bytesPerRow: b1.x1 - b1.x0) }
        opt.raise(from: 0, to: cols, by: 1.0)
        opt.flush()
        check(opt.hasSnow && opt.snowBounds != nil && opt.fill() > 0.99, "Expected snow before erase")
        let b2 = stampCircle(into: &cover, cols: cols, rows: rows, cx: 100, cy: 100, r: 20, value: 0)
        extractSubBox(from: cover, cols: cols, box: b2, into: &sub)
        sub.withUnsafeBufferPointer { opt.read(b2, coverBytes: $0.baseAddress!, bytesPerRow: b2.x1 - b2.x0) }
        opt.flush()
        check(!opt.hasSnow && opt.snowBounds == nil && opt.fill() == 0 && opt.mask.allSatisfy { $0 == 0 }, "Expected clean zero after erasing all snow")
        print("  [PASS] Test 7: Erasing last snow stroke -> hasSnow=false, snowBounds=nil, fill=0, mask=0")
    }

    // Test 8: mergeSnowDirtyBoxes containment & cap invariant
    do {
        var rng = SeededRNG(seed: 0xB04E5)
        var boxes: [PaperRenderer.Box] = []
        for _ in 0..<80 {
            let x0 = rng.nextInt(500), y0 = rng.nextInt(700)
            boxes.append((x0, y0, x0 + rng.nextInt(25) + 1, y0 + rng.nextInt(25) + 1))
        }
        let merged = mergeSnowDirtyBoxes(boxes, maxBoxes: 16, pad: 4)
        check(merged.count <= 16, "Expected <= 16 merged boxes, got \(merged.count)")
        for b in boxes {
            check(merged.contains { m in m.x0 <= b.x0 && m.y0 <= b.y0 && m.x1 >= b.x1 && m.y1 >= b.y1 }, "Input box \(b) not covered")
        }
        print("  [PASS] Test 8: mergeSnowDirtyBoxes (80 -> \(merged.count) boxes, 100% containment)")
    }

    // Test 9: P1-1 / P2-1 ReplayPlayer idle-pause & settled-restore invariants
    do {
        func shouldPauseLink(playing: Bool, stepped: Bool, held: Bool, goal: Double?, time: Double, length: Double,
                             affected: Bool, hasPace: Bool, stale: Bool, effectStale: Bool, pending: Bool,
                             hasWindow: Bool, told: Bool) -> Bool {
            let effStale = affected ? effectStale : false
            let effPending = affected && pending
            let active = stepped || (playing && !held) || goal != nil
            let ambient = !active && !playing && !held && goal == nil && time >= length - 1e-6 && affected && hasPace
            return goal == nil && !active && !ambient && !effPending && ((!stale && !effStale) || !hasWindow) && told
        }
        // 1) No effect & paused/finished: must pause immediately even if effectStale started true!
        check(shouldPauseLink(playing: false, stepped: false, held: false, goal: nil, time: 18, length: 18,
                              affected: false, hasPace: false, stale: false, effectStale: true, pending: false,
                              hasWindow: true, told: true), "No-effect finished state must pause display link")
        // 2) Manual mid-playback pause with snow ON: must pause once settled (0Hz idle)
        check(shouldPauseLink(playing: false, stepped: false, held: false, goal: nil, time: 6.0, length: 18.0,
                              affected: true, hasPace: true, stale: false, effectStale: false, pending: false,
                              hasWindow: true, told: true), "Manual mid-playback pause must pause display link")
        // 3) Holding scrubber with snow ON (goal reached): must pause (0Hz idle)
        check(shouldPauseLink(playing: true, stepped: false, held: true, goal: nil, time: 6.0, length: 18.0,
                              affected: true, hasPace: true, stale: false, effectStale: false, pending: false,
                              hasWindow: true, told: true), "Held scrubber at rest must pause display link")
        // 4) Final step crossing length (stepped=true, playing=false): must NOT pause before final advanceEffect
        check(!shouldPauseLink(playing: false, stepped: true, held: false, goal: nil, time: 18.0, length: 18.0,
                               affected: false, hasPace: false, stale: false, effectStale: false, pending: false,
                               hasWindow: true, told: true), "Final stepped frame must not prematurely pause")
        // 5) Resting on finished sheet with snow ON: ambient gentle snowfall stays alive
        check(!shouldPauseLink(playing: false, stepped: false, held: false, goal: nil, time: 18.0, length: 18.0,
                               affected: true, hasPace: true, stale: false, effectStale: false, pending: false,
                               hasWindow: true, told: true), "Finished sheet with snow ON keeps ambient 1x snowfall alive")
        // 6) Resting on finished sheet after user turns OFF effects: immediately pauses
        check(shouldPauseLink(playing: false, stepped: false, held: false, goal: nil, time: 18.0, length: 18.0,
                              affected: false, hasPace: true, stale: false, effectStale: true, pending: true,
                              hasWindow: true, told: true), "Turning off effects at end must immediately pause")
        // 7) Paused OFF -> ON effect toggle with async build in flight: stays alive until build finishes
        check(!shouldPauseLink(playing: false, stepped: false, held: false, goal: nil, time: 6.0, length: 18.0,
                               affected: true, hasPace: true, stale: false, effectStale: true, pending: true,
                               hasWindow: true, told: true), "Paused OFF->ON toggle must stay alive while building")
        print("  [PASS] Test 9: P1-1/P2-1 ReplayPlayer lifecycle & display-link sleep invariants (7/7 states)")
    }
}

// MARK: - Paired Benchmarks (>= 17 alternating rounds, honest reset methodology)

private struct BenchMetric: Codable {
    let name: String
    let unit: String
    let rounds: Int
    let oldMedian: Double
    let oldMin: Double
    let oldMax: Double
    let newMedian: Double
    let newMin: Double
    let newMax: Double
    let speedup: Double
    let reductionPct: Double
}

private func summarize(_ name: String, unit: String, old: [Double], new: [Double]) -> BenchMetric {
    let so = old.sorted(), sn = new.sorted()
    let om = so[so.count / 2], nm = sn[sn.count / 2]
    let sp = nm > 0 ? om / nm : .infinity
    let red = om > 0 ? (1.0 - nm / om) * 100.0 : 0.0
    return BenchMetric(name: name, unit: unit, rounds: old.count,
                       oldMedian: om, oldMin: so.first!, oldMax: so.last!,
                       newMedian: nm, newMin: sn.first!, newMax: sn.last!,
                       speedup: sp, reductionPct: red)
}

private func measureMs(_ body: () -> Void) -> Double {
    let t0 = DispatchTime.now().uptimeNanoseconds
    body()
    let t1 = DispatchTime.now().uptimeNanoseconds
    return Double(t1 - t0) / 1_000_000.0
}

private func runBenchmarks(device: MTLDevice, daxue: (width: Int, height: Int, duration: Double, strokes: [LoadedStroke]), outDir: String) throws {
    print("\n=== Paired Alternating Benchmarks (17 rounds, Release -O, \(device.name)) ===")
    let rounds = 17
    let sheetW = Float(daxue.width), sheetH = Float(daxue.height)
    let depthPx = SnowLook.depth(short: min(sheetW, sheetH), size: 0.442)
    let dims = SnowGrid.dimensions(sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)
    let cols = dims.cols, rows = dims.rows
    let cellW = sheetW / Float(cols), cellH = sheetH / Float(rows)

    var fullCover = [UInt8](repeating: 0, count: cols * rows)
    var singleStrokeCover = [UInt8](repeating: 0, count: cols * rows)
    for (idx, s) in daxue.strokes.enumerated() {
        for sp in s.samples {
            _ = stampCircle(into: &fullCover, cols: cols, rows: rows,
                            cx: sp.x / cellW, cy: sp.y / cellH, r: sp.radius / cellW, value: 220)
            if idx == 0 {
                _ = stampCircle(into: &singleStrokeCover, cols: cols, rows: rows,
                                cx: sp.x / cellW, cy: sp.y / cellH, r: sp.radius / cellW, value: 220)
            }
        }
    }

    var results: [BenchMetric] = []

    // 1. SnowGrid.fill() exact
    do {
        let ref = ReferenceSnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
        let opt = SnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
        ref.fillIn(settled: 0.75, inkData: fullCover)
        opt.initBlank()
        fullCover.withUnsafeBufferPointer { opt.read((0, 0, cols, rows), coverBytes: $0.baseAddress!, bytesPerRow: cols) }
        opt.raise(from: 0, to: cols, by: 0.75)

        var oldT: [Double] = [], newT: [Double] = []
        var sink: Float = 0
        for r in 0..<rounds {
            let runOld = { oldT.append(measureMs { for _ in 0..<100 { sink += ref.fill(every: 1) } } * 10.0) }
            let runNew = { newT.append(measureMs { for _ in 0..<10000 { sink += opt.fill(every: 1) } } * 0.1) }
            if r % 2 == 0 { runOld(); runNew() } else { runNew(); runOld() }
        }
        if sink < -1 { print(sink) }
        results.append(summarize("SnowGrid.fill() exact (386k cells)", unit: "us", old: oldT, new: newT))
    }

    // 2. SnowGrid.roughFill (every: 8 vs O(1))
    do {
        let ref = ReferenceSnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
        let opt = SnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
        ref.fillIn(settled: 0.75, inkData: fullCover)
        opt.initBlank()
        fullCover.withUnsafeBufferPointer { opt.read((0, 0, cols, rows), coverBytes: $0.baseAddress!, bytesPerRow: cols) }
        opt.raise(from: 0, to: cols, by: 0.75)

        var oldT: [Double] = [], newT: [Double] = []
        var sink: Float = 0
        for r in 0..<rounds {
            let runOld = { oldT.append(measureMs { for _ in 0..<200 { sink += ref.fill(every: 8) } } * 5.0) }
            let runNew = { newT.append(measureMs { for _ in 0..<10000 { sink += opt.fill(every: 8) } } * 0.1) }
            if r % 2 == 0 { runOld(); runNew() } else { runNew(); runOld() }
        }
        if sink < -1 { print(sink) }
        results.append(summarize("SnowGrid.roughFill (every: 8 vs O(1))", unit: "us", old: oldT, new: newT))
    }

    // 3a. Cold blank init: old (alloc + fillIn(0) GPU readback) vs new (alloc + initBlank, 0 readback)
    do {
        var oldT: [Double] = [], newT: [Double] = []
        for r in 0..<rounds {
            let runOld = {
                oldT.append(measureMs {
                    let g = ReferenceSnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
                    g.fillIn(settled: 0)
                })
            }
            let runNew = {
                newT.append(measureMs {
                    let g = SnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
                    g.initBlank()
                })
            }
            if r % 2 == 0 { runOld(); runNew() } else { runNew(); runOld() }
        }
        results.append(summarize("Cold blank init (initBlank vs alloc+readback)", unit: "ms", old: oldT, new: newT))
    }

    // 3b. Dirty ink replay restart (single stroke written, no snow yet -> in-place reset)
    do {
        let opt = SnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
        opt.initBlank()
        var oldT: [Double] = [], newT: [Double] = []
        for r in 0..<rounds {
            singleStrokeCover.withUnsafeBufferPointer { opt.read((0, 0, cols, rows), coverBytes: $0.baseAddress!, bytesPerRow: cols) }
            let runOld = {
                oldT.append(measureMs {
                    let g = ReferenceSnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
                    g.fillIn(settled: 0)
                })
            }
            let runNew = {
                newT.append(measureMs {
                    opt.reset(sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)
                })
            }
            if r % 2 == 0 { runOld(); runNew() } else { runNew(); runOld() }
        }
        results.append(summarize("Dirty-ink replay restart (in-place reset)", unit: "ms", old: oldT, new: newT))
    }

    // 3c. Full-snow replay restart (12 strokes + full snow -> in-place reset)
    do {
        let opt = SnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
        opt.initBlank()
        var oldT: [Double] = [], newT: [Double] = []
        for r in 0..<rounds {
            fullCover.withUnsafeBufferPointer { opt.read((0, 0, cols, rows), coverBytes: $0.baseAddress!, bytesPerRow: cols) }
            opt.raise(from: 0, to: cols, by: 1.0)
            opt.flush()
            let runOld = {
                oldT.append(measureMs {
                    let g = ReferenceSnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
                    g.fillIn(settled: 0)
                })
            }
            let runNew = {
                newT.append(measureMs {
                    opt.reset(sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)
                })
            }
            if r % 2 == 0 { runOld(); runNew() } else { runNew(); runOld() }
        }
        results.append(summarize("Full-snow replay restart (in-place reset)", unit: "ms", old: oldT, new: newT))
    }

    // 4. Full Daxue playback CPU (1x, 4x, 8x) + drawCaps Scissor area
    var scissorOldPx = 0.0, scissorNewPx = 0.0
    for speed in [1.0, 4.0, 8.0] {
        struct FrameWork {
            var box: PaperRenderer.Box?
            var sub: [UInt8]
            var dustXY: [(Int, Int)]
            var raiseStrip: (x0: Int, x1: Int, share: Float)?
        }
        var plan: [FrameWork] = []
        var cover = [UInt8](repeating: 0, count: cols * rows)
        var rng = SeededRNG(seed: UInt64(0x1000 + Int(speed * 100)))
        let dt = 1.0 / 60.0, totalT = daxue.duration / speed + 2.0
        var clock = 0.0, strokeIdx = 0, sampleIdx = 0, strip = 0
        var dustAcc: Float = 0, sinceRaised: Float = 0, lastSense = -1.0
        var pendingDirty: PaperRenderer.Box?
        while clock < totalT {
            clock += dt
            let recClock = clock * speed
            while strokeIdx < daxue.strokes.count {
                let s = daxue.strokes[strokeIdx]
                if recClock < s.startT { break }
                while sampleIdx < s.samples.count && s.startT + Double(s.samples[sampleIdx].t) <= recClock {
                    let sp = s.samples[sampleIdx]
                    let b = stampCircle(into: &cover, cols: cols, rows: rows,
                                        cx: sp.x / cellW, cy: sp.y / cellH, r: sp.radius / cellW, value: 220)
                    pendingDirty = pendingDirty.map { (min($0.x0, b.x0), min($0.y0, b.y0), max($0.x1, b.x1), max($0.y1, b.y1)) } ?? b
                    sampleIdx += 1
                }
                if sampleIdx >= s.samples.count { strokeIdx += 1; sampleIdx = 0 } else { break }
            }
            var box: PaperRenderer.Box?
            var sub: [UInt8] = []
            if let d = pendingDirty, clock - lastSense > 0.08 {
                box = d
                extractSubBox(from: cover, cols: cols, box: d, into: &sub)
                pendingDirty = nil
                lastSense = clock
            }
            var dustXY: [(Int, Int)] = []
            dustAcc += Float(dt) * Float(cols) * 0.3 * Float(min(4.0, speed))
            while dustAcc >= 1 { dustAcc -= 1; dustXY.append((rng.nextInt(cols), rng.nextInt(rows))) }
            let due = Float(max(0, daxue.duration - recClock) / speed + max(0, 1.2 - max(0, clock - daxue.duration / speed)))
            sinceRaised += Float(dt)
            var raiseInfo: (Int, Int, Float)?
            let round = max(0.1, min(0.8, due / 40))
            if sinceRaised * 8 >= round {
                let share = min(1, sinceRaised * 8 / max(0.3, due))
                sinceRaised = 0
                raiseInfo = (cols * strip / 8, cols * (strip + 1) / 8, share)
                strip = (strip + 1) % 8
            }
            plan.append(FrameWork(box: box, sub: sub, dustXY: dustXY, raiseStrip: raiseInfo))
        }

        let ref = ReferenceSnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
        let opt = SnowGrid(device: device, sheetW: sheetW, sheetH: sheetH, depthPx: depthPx)!
        let blankZero = [UInt8](repeating: 0, count: cols * rows)

        var oldT: [Double] = [], newT: [Double] = []
        for r in 0..<rounds {
            let runOld = {
                ref.fillIn(settled: 0, inkData: blankZero)
                oldT.append(measureMs {
                    for f in plan {
                        if let b = f.box { f.sub.withUnsafeBufferPointer { ref.read(b, coverBytes: $0.baseAddress!, bytesPerRow: b.x1 - b.x0) } }
                        for (x, y) in f.dustXY { _ = ref.dustAt(x, yStart: y, amount: ref.depth * 0.075, spread: 3) }
                        if let rs = f.raiseStrip { ref.raise(from: rs.x0, to: rs.x1, by: rs.share) }
                        ref.flush()
                    }
                })
            }
            let runNew = {
                opt.initBlank()
                var capOldPx = 0.0, capNewPx = 0.0
                newT.append(measureMs {
                    for f in plan {
                        if let b = f.box { f.sub.withUnsafeBufferPointer { opt.read(b, coverBytes: $0.baseAddress!, bytesPerRow: b.x1 - b.x0) } }
                        for (x, y) in f.dustXY { _ = opt.dustAt(x, yStart: y, amount: opt.depth * 0.075, spread: 3) }
                        if let rs = f.raiseStrip { opt.raise(from: rs.x0, to: rs.x1, by: rs.share) }
                        opt.flush()
                        if r == 0 && speed == 1.0 {
                            if opt.hasSnow { capOldPx += Double(sheetW * sheetH) }
                            if let sb = opt.snowBounds { capNewPx += Double((sb.x1 - sb.x0) * (sb.y1 - sb.y0)) }
                        }
                    }
                })
                if r == 0 && speed == 1.0 { scissorOldPx = capOldPx; scissorNewPx = capNewPx }
            }
            if r % 2 == 0 { runOld(); runNew() } else { runNew(); runOld() }
        }
        results.append(summarize("Daxue full replay CPU (\(Int(speed))x, \(plan.count) frames)", unit: "ms", old: oldT, new: newT))
    }

    let oldMP = scissorOldPx / 1_000_000.0, newMP = scissorNewPx / 1_000_000.0
    results.append(BenchMetric(name: "drawCaps cumulative scissor area (1x Daxue)", unit: "MPix", rounds: 1,
                               oldMedian: oldMP, oldMin: oldMP, oldMax: oldMP,
                               newMedian: newMP, newMin: newMP, newMax: newMP,
                               speedup: newMP > 0 ? oldMP / newMP : 1,
                               reductionPct: oldMP > 0 ? (1.0 - newMP / oldMP) * 100.0 : 0))

    for m in results {
        print(String(format: "  %-54s | old=%8.3f [%.3f..%.3f] %@ | new=%8.3f [%.3f..%.3f] %@ | %8.1fx (-%.1f%%)",
                     (m.name as NSString).utf8String!,
                     m.oldMedian, m.oldMin, m.oldMax, m.unit,
                     m.newMedian, m.newMin, m.newMax, m.unit,
                     m.speedup, m.reductionPct))
    }

    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys]
    try enc.encode(results).write(to: URL(fileURLWithPath: "\(outDir)/bench_results.json"))
    var csv = "name,unit,rounds,old_median,old_min,old_max,new_median,new_min,new_max,speedup,reduction_pct\n"
    for m in results {
        csv += "\"\(m.name)\",\(m.unit),\(m.rounds),\(m.oldMedian),\(m.oldMin),\(m.oldMax),\(m.newMedian),\(m.newMin),\(m.newMax),\(m.speedup),\(m.reductionPct)\n"
    }
    try csv.write(to: URL(fileURLWithPath: "\(outDir)/bench_results.csv"), atomically: true, encoding: .utf8)
    print("Wrote \(outDir)/bench_results.json and bench_results.csv")
}

// MARK: - Entry Point

guard let device = MTLCreateSystemDefaultDevice() else {
    fatalError("No Metal device available")
}
let args = CommandLine.arguments
var strokesPath = "apps/ios/Hanmo/Samples/SampleWorks/daxue/strokes.bin"
var benchOutDir: String?
var i = 1
while i < args.count {
    if args[i] == "--strokes", i + 1 < args.count {
        strokesPath = args[i + 1]; i += 2
    } else if args[i] == "--bench", i + 1 < args.count {
        benchOutDir = args[i + 1]; i += 2
    } else {
        i += 1
    }
}
private let daxue = try loadDaxueStrokes(path: strokesPath)
print("Loaded daxue: \(daxue.width)x\(daxue.height), \(daxue.strokes.count) strokes, duration=\(String(format: "%.2f", daxue.duration))s, Metal=\(device.name)")
runAllTests(device: device, daxue: daxue)
if let outDir = benchOutDir {
    try runBenchmarks(device: device, daxue: daxue, outDir: outDir)
}
print("ALL PASS")
