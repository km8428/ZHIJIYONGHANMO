import Metal
import UIKit
import simd

/// 青苔 · 蝴蝶: a few butterflies that fly in, settle on the moss, open and close their wings
/// there for a while and are off again. A hand at work close by sends them up.
final class ButterflyLayer {
    /// Layout must match `Wing` in Moss.metal.
    private struct Wing {
        var a: SIMD4<Float>
        var b: SIMD4<Float>
    }

    /// Layout must match `MossU` in Moss.metal.
    private struct Uniforms {
        var rect: SIMD4<Float>
        var view: SIMD4<Float>
        var sheet: SIMD4<Float>
        var timing: SIMD4<Float> = .zero
    }

    private enum Doing { case away, coming, resting, leaving }

    private struct Butterfly {
        var kind: Int
        var size: Float
        var doing = Doing.away
        /// Seconds until it does something else, away or at rest.
        var wait: Float
        var at = SIMD2<Float>(), speed = SIMD2<Float>(), goal = SIMD2<Float>()
        /// The perch it is on or bound for.
        var perch: Int?
        /// Radians, 0 with its head up the sheet.
        var heading: Float = 0, settledHeading: Float = 0
        /// How high it is over the sheet, 0…1.
        var height: Float = 1
        /// The beat of its wings, and how far they are raised: 0 flat, a half turn's half upright.
        var beat: Float, raised: Float = 0.5
        var sway: Float
    }

    private final class Pipelines {
        let wing: MTLRenderPipelineState, shadow: MTLRenderPipelineState, sampler: MTLSamplerState, atlas: MTLTexture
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
            guard let library = device.makeDefaultLibrary(),
                  let wing = EffectKit.pipeline("wing_vert", "wing_frag", library: library, device: device),
                  let shadow = EffectKit.pipeline("wing_vert", "wing_shadow_frag", library: library, device: device),
                  let sampler = EffectKit.sampler(device), let atlas = EffectKit.atlas("ButterflyAtlas", device: device) else { return nil }
            (self.wing, self.shadow, self.sampler, self.atlas) = (wing, shadow, sampler, atlas)
        }
    }

    static func prewarm() {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        _ = Pipelines.shared(for: device)
    }

    var on = true {
        didSet {
            if on, !oldValue { opacity = max(opacity, 0.01) }
        }
    }
    private var opacity: Float = 1
    var isLive: Bool { on || opacity > 0 }
    var pace: Int? {
        if !on || opacity < 1 { return 60 }
        if all.contains(where: { $0.doing == .coming || $0.doing == .leaving }) { return 60 }
        if all.allSatisfy({ $0.doing == .away }) { return hasPerches ? 30 : nil }
        if reduced { return all.allSatisfy({ $0.doing == .resting }) ? nil : 30 }
        return 30
    }

    private let pipes: Pipelines
    private var all: [Butterfly]
    private var hasPerches = false
    private var clock: Float = 0
    private var short: Float = 1
    /// Reduce Motion: they sit on the moss and do not fly.
    private let reduced = UIAccessibility.isReduceMotionEnabled

    init?(device: MTLDevice) {
        guard let pipes = Pipelines.shared(for: device) else { return nil }
        self.pipes = pipes
        let first = Int.random(in: 0..<3)
        all = (0..<3).map { i in
            Butterfly(kind: (first + i) % 3, size: [1.0, 0.92, 0.74][(first + i) % 3] * Float.random(in: 0.92...1.08),
                      wait: 0.6 + Float(i) * 4.5 + Float.random(in: 0...1.5), beat: Float.random(in: 0...6), sway: Float.random(in: 0...6))
        }
    }

    /// The sheet they were on is gone.
    func leave() {
        for i in all.indices where all[i].doing == .resting || all[i].doing == .coming { depart(i) }
    }

    /// Someone is writing or rubbing out in `box` (sheet pixels).
    func startle(_ box: PaperRenderer.Box) {
        let near = 0.1 * short
        for i in all.indices where all[i].doing == .resting && !reduced {
            let p = all[i].at
            if p.x > Float(box.x0) - near, p.x < Float(box.x1) + near, p.y > Float(box.y0) - near, p.y < Float(box.y1) + near { depart(i) }
        }
    }

    private func depart(_ i: Int) {
        all[i].doing = .leaving
        all[i].perch = nil
        let a = Float.random(in: -2.7 ... -0.44)
        all[i].goal = all[i].at + SIMD2(cos(a), sin(a)) * short * 4
        all[i].speed = SIMD2(cos(a), sin(a)) * short * 0.2
    }

    func advance(dt: Double, visible: (min: SIMD2<Float>, max: SIMD2<Float>), short: Float, moss: MossLayer?) {
        let step = Float(min(dt, 0.05))
        self.short = short
        clock += step
        opacity = max(0, min(1, opacity + step / 0.8 * (on ? 1 : -1)))
        let margin = 0.16 * short
        let lo = visible.min - margin, hi = visible.max + margin
        let activeMoss = moss?.on == true ? moss : nil
        hasPerches = activeMoss?.hasReadyPerches == true
        let minSepSq = (0.12 * short) * (0.12 * short)
        for i in all.indices {
            var f = all[i]
            switch f.doing {
            case .away:
                f.wait -= step
                if f.wait <= 0 {
                    // Not two on one spot, nor where one is only just off, and only where it can be seen.
                    let picked = activeMoss?.randomPerch(in: visible) { id, at in
                        for other in all {
                            if other.perch == id { return false }
                            if other.doing != .away {
                                let p = other.doing == .coming ? other.goal : other.at
                                if simd_distance_squared(p, at) < minSepSq { return false }
                            }
                        }
                        return true
                    }
                    if let perch = picked {
                        f.perch = perch.id
                        f.goal = perch.at
                        f.settledHeading = Float.random(in: -0.6...0.6)
                        if reduced {
                            f.at = perch.at
                            f.heading = f.settledHeading
                            f.height = 0
                            f.raised = 0.35
                            f.doing = .resting
                        } else {
                            // In from one side, or from above.
                            let side = Int.random(in: 0..<3)
                            f.at = side == 0 ? SIMD2(lo.x, .random(in: lo.y...(lo.y + hi.y) / 2)) : side == 1 ? SIMD2(hi.x, .random(in: lo.y...(lo.y + hi.y) / 2))
                                : SIMD2(.random(in: lo.x...hi.x), lo.y)
                            f.speed = simd_normalize(f.goal - f.at) * 0.2 * short
                            f.heading = atan2(f.speed.x, -f.speed.y)
                            f.height = 1
                            f.doing = .coming
                        }
                    } else {
                        f.wait = 1
                    }
                }
            case .coming, .leaving:
                if f.doing == .coming {
                    if let id = f.perch, let at = activeMoss?.perchPosition(id: id) { f.goal = at } else {
                        all[i] = f
                        depart(i)
                        f = all[i]
                    }
                }
                f.sway += step
                let way = f.goal - f.at, far = simd_length(way)
                let ahead = far > 1e-3 ? way / far : SIMD2(0, -1), across = SIMD2(-ahead.y, ahead.x)
                let close = f.doing == .coming ? min(1, far / (0.22 * short)) : 1
                // A butterfly never goes straight: it swings from side to side and drops and rises.
                let swing = (sin(f.sway * 2.7) + 0.6 * sin(f.sway * 4.9 + 1.7)) * 0.75 * close
                let bob = SIMD2<Float>(0, sin(f.sway * 7.3) * 0.35 * close)
                let wish = (ahead + across * swing + bob) * short * (0.05 + 0.23 * close)
                f.speed += (wish - f.speed) * min(1, step * 4.5)
                f.at += f.speed * step
                f.height += ((f.doing == .coming ? close : 1) - f.height) * min(1, step * 3)
                // It looks where it goes, and settles to how it will sit.
                let there = close > 0.35 ? atan2(f.speed.x, -f.speed.y) : f.settledHeading
                var turn = (there - f.heading).truncatingRemainder(dividingBy: 2 * .pi)
                if turn > .pi { turn -= 2 * .pi } else if turn < -.pi { turn += 2 * .pi }
                f.heading += turn * min(1, step * 5)
                // Beats, with a short glide between runs of them.
                let gliding = f.height > 0.6 && sin(f.sway * 1.9 + 0.8) > 0.82
                f.beat += step * (gliding ? 6 : 52)
                let wanted: Float = gliding ? 0.25 : 0.62 + 0.72 * sin(f.beat)
                f.raised += (wanted - f.raised) * min(1, step * 40)
                if f.doing == .coming, far < 0.006 * short {
                    f.doing = .resting
                    f.at = f.goal
                    f.wait = .random(in: 9...22)
                    f.beat = 0
                } else if f.doing == .leaving, f.at.x < lo.x || f.at.x > hi.x || f.at.y < lo.y || f.at.y > hi.y {
                    f.doing = .away
                    f.wait = .random(in: 3...10)
                }
            case .resting:
                f.height *= 1 - min(1, step * 6)
                if let id = f.perch, let at = activeMoss?.perchPosition(id: id) { f.at = at } else {
                    all[i] = f
                    depart(i)
                    f = all[i]
                    break
                }
                if reduced { break }
                f.beat += step
                // Slowly open and to, resting a while at either end.
                let s = sin(f.beat * 1.25)
                let open = 0.5 + 0.5 * s * (1.5 - 0.5 * s * s)
                f.raised += (0.22 + 1.0 * open - f.raised) * min(1, step * 6)
                f.wait -= step
                if f.wait <= 0 {
                    all[i] = f
                    depart(i)
                    f = all[i]
                }
            }
            all[i] = f
        }
    }

    /// Draws the butterflies into an already-open `MTLRenderCommandEncoder`.
    func draw(into enc: MTLRenderCommandEncoder, targetWidth: Int, targetHeight: Int, rect: SIMD4<Float>, sheet: SIMD2<Float>, still: Bool = false) {
        guard opacity > 0, !still || on else { return }
        // Nine of them at the most: small enough to build on the stack and go along with the commands.
        withUnsafeTemporaryAllocation(of: Wing.self, capacity: 9) { wings in
            var count = 0
            for f in all where f.doing != .away && (!still || f.doing == .resting) {
                let long = 0.05 * short * f.size
                let clampedRaised = max(0.02, min(1.42, f.raised))
                @inline(__always) func part(_ side: Float) -> Wing {
                    Wing(a: SIMD4(f.at.x, f.at.y, f.heading, long), b: SIMD4(side, clampedRaised, Float(side == 0 ? 3 : f.kind), f.height))
                }
                if f.raised > 0.95 {
                    wings[count] = part(0); wings[count + 1] = part(-1); wings[count + 2] = part(1)
                } else {
                    wings[count] = part(-1); wings[count + 1] = part(1); wings[count + 2] = part(0)
                }
                count += 3
            }
            guard count > 0, let base = wings.baseAddress else { return }
            enc.setVertexBytes(base, length: count * MemoryLayout<Wing>.stride, index: 0)
            enc.setFragmentTexture(pipes.atlas, index: 0)
            enc.setFragmentSamplerState(pipes.sampler, index: 0)
            for shadow in [true, false] {
                var u = Uniforms(rect: rect, view: SIMD4(Float(targetWidth), Float(targetHeight), still ? 1 : opacity, shadow ? 1 : 0),
                                 sheet: SIMD4(sheet.x, sheet.y, 0, 0))
                enc.setRenderPipelineState(shadow ? pipes.shadow : pipes.wing)
                enc.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
            }
        }
    }

    /// `still` for a picture: only those that sit.
    func encode(into cb: MTLCommandBuffer, target: MTLTexture, rect: SIMD4<Float>, sheet: SIMD2<Float>, still: Bool = false) {
        guard opacity > 0, all.contains(where: { $0.doing != .away && (!still || $0.doing == .resting) }) else { return }
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .load
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return }
        draw(into: enc, targetWidth: target.width, targetHeight: target.height, rect: rect, sheet: sheet, still: still)
        enc.endEncoding()
    }
}
