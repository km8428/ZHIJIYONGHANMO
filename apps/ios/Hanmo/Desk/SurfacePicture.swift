import Metal
import SwiftUI

/// The desk top and the felt as cached still pictures: the functions in Surfaces.metal have no
/// time parameter, so rendering them once into a cached texture avoids running multi-octave fBM
/// shaders across the full screen at 120Hz in the system compositor on every frame.
enum SurfacePicture {
    private struct Uniforms {
        var size: SIMD2<Float>
        var scale: Float
        var kind: Float
        var dark: SIMD4<Float>
        var light: SIMD4<Float>
        var p: SIMD4<Float>
    }

    private static let device = MTLCreateSystemDefaultDevice()
    private static let queue = device?.makeCommandQueue()
    private static let library = device?.makeDefaultLibrary()
    private static let lock = NSLock()
    /// A pipeline that could not be made is remembered as such, not tried again at every redraw.
    private static var pipelines: [String: MTLRenderPipelineState?] = [:]
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        // A few full screens' worth: both orientations of the desk, the felt, the swatches.
        cache.totalCostLimit = 160 << 20
        return cache
    }()

    static func prewarm() {
        for name in ["deskSurfaceFragment", "feltWoolFragment", "goldInkSwatchFragment"] {
            _ = pipeline(name)
        }
    }

    static func desk(_ m: DeskMaterial, size: CGSize, scale: CGFloat) -> UIImage? {
        picture("deskSurfaceFragment", size: size, scale: scale, kind: m.kind, dark: m.dark, light: m.light,
                p: SIMD4(m.plank, m.rings, m.sheen, m.knots))
    }

    /// The desk top if it has been drawn already; draws nothing.
    static func keptDesk(_ m: DeskMaterial, size: CGSize, scale: CGFloat) -> UIImage? {
        cache.object(forKey: key("deskSurfaceFragment", Int((size.width * scale).rounded()), Int((size.height * scale).rounded()),
                                 kind: m.kind, dark: m.dark, light: m.light, p: SIMD4(m.plank, m.rings, m.sheen, m.knots)))
    }

    private static func key(_ fragment: String, _ w: Int, _ h: Int, kind: Float, dark: RGB, light: RGB, p: SIMD4<Float>) -> NSString {
        "\(fragment) \(w)x\(h) \(kind) \(dark) \(light) \(p)" as NSString
    }

    static func felt(_ color: RGB, size: CGSize, scale: CGFloat) -> UIImage? {
        picture("feltWoolFragment", size: size, scale: scale, kind: 0, dark: color, light: color, p: .zero)
    }

    static func goldInk(size: CGSize, scale: CGFloat) -> UIImage? {
        picture("goldInkSwatchFragment", size: size, scale: scale, kind: 0, dark: InkColor.gold.rgb, light: InkColor.gold.rgb, p: .zero)
    }

    private static func picture(_ fragment: String, size: CGSize, scale: CGFloat, kind: Float, dark: RGB, light: RGB, p: SIMD4<Float>) -> UIImage? {
        let w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded())
        guard w > 0, h > 0, w <= 8192, h <= 8192 else { return nil }
        let key = Self.key(fragment, w, h, kind: kind, dark: dark, light: light, p: p)
        if let hit = cache.object(forKey: key) { return hit }

        guard let device, let queue, let pipeline = pipeline(fragment) else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: desc), let commands = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var uniforms = Uniforms(size: SIMD2(Float(size.width), Float(size.height)), scale: Float(scale), kind: kind,
                                dark: SIMD4(dark.vec, 1), light: SIMD4(light.vec, 1), p: p)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        // Turned away (the app is in the background), the texture holds nothing: that is not kept.
        guard commands.status == .completed else { return nil }

        let byteCount = w * h * 4
        guard let buffer = NSMutableData(length: byteCount) else { return nil }
        texture.getBytes(buffer.mutableBytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: buffer as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        let picture = UIImage(cgImage: image, scale: scale, orientation: .up)
        cache.setObject(picture, forKey: key, cost: byteCount)
        return picture
    }

    private static func pipeline(_ fragment: String) -> MTLRenderPipelineState? {
        lock.lock()
        if let known = pipelines.index(forKey: fragment) {
            let made = pipelines[known].value
            lock.unlock()
            return made
        }
        lock.unlock()
        guard let device, let library else { return nil }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name: "surfaceVertex")
        desc.fragmentFunction = library.makeFunction(name: fragment)
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        let made = try? device.makeRenderPipelineState(descriptor: desc)
        lock.lock()
        pipelines.updateValue(made, forKey: fragment)
        lock.unlock()
        return made
    }
}
