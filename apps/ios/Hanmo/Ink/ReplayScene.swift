import CoreGraphics
import Metal
import MetalKit
import UIKit

/// 回放: puts a picture of the sheet together on the GPU a frame at a time: what lies round the
/// sheet, the sheet in its edge, the snow, and the light across all of it. All but the sheet and
/// the snow is drawn beforehand and only laid down.
final class ReplayScene {
    /// The sheet's edge and its shadow, as they come out round a white sheet and a black one.
    struct Edge {
        let white: MTLTexture, black: MTLTexture
        /// How far past the sheet they go, as shares of its width and height.
        let apron: SIMD2<Float>
    }

    /// Where the sheet lies in the picture, 0…1 from its top left.
    typealias Place = SIMD4<Float>

    /// A picture that lies on the sheet, over the ink, and where on it.
    struct Picture {
        let picture: UIImage
        let place: Place
    }

    private struct Light {
        var size, move, shape, lit, shade: SIMD4<Float>
    }

    let device: MTLDevice
    /// The sheet is not a rectangle, a 斗方.
    let diamond: Bool
    var edge: Edge?
    private var mark: (texture: MTLTexture, place: Place)?
    private let plain: MTLRenderPipelineState, sheeted: MTLRenderPipelineState, lit: MTLRenderPipelineState
    /// What the light falls on, before it does.
    private var unlit: MTLTexture?
    private var shadow: (kind: String, texture: MTLTexture)?
    /// Stands for an edge where there is none: a white sheet comes out white, a black one black.
    private let bare: Edge

    init?(device: MTLDevice, diamond: Bool) {
        guard let library = device.makeDefaultLibrary() else { return nil }
        func pipeline(_ fragment: String, over: Bool = false) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "replay_vert")
            d.fragmentFunction = library.makeFunction(name: fragment)
            let a = d.colorAttachments[0]!
            a.pixelFormat = .bgra8Unorm
            if over {
                // Premultiplied.
                a.isBlendingEnabled = true
                a.sourceRGBBlendFactor = .one
                a.sourceAlphaBlendFactor = .one
                a.destinationRGBBlendFactor = .oneMinusSourceAlpha
                a.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        func flat(_ grey: UInt8) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
            guard let texture = device.makeTexture(descriptor: d) else { return nil }
            texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [grey, grey, grey, 255], bytesPerRow: 4)
            return texture
        }
        guard let plain = pipeline("replay_plain_frag", over: true), let sheeted = pipeline("replay_sheet_frag", over: true),
              let lit = pipeline("replay_light_frag"), let white = flat(255), let black = flat(0) else { return nil }
        self.device = device
        self.diamond = diamond
        self.plain = plain
        self.sheeted = sheeted
        self.lit = lit
        bare = Edge(white: white, black: black, apron: .zero)
    }

    /// A picture as a texture, its colours as they are in sRGB.
    static func texture(_ image: UIImage?, device: MTLDevice) -> MTLTexture? {
        guard let image = image?.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: image.width, height: image.height, mipmapped: false)
        d.usage = .shaderRead
        guard let data = context.data, let texture = device.makeTexture(descriptor: d) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0, withBytes: data, bytesPerRow: context.bytesPerRow)
        return texture
    }

    func set(mark: Picture?) {
        self.mark = mark.flatMap { mark in Self.texture(mark.picture, device: device).map { ($0, mark.place) } }
    }

    private func rectangle(_ encoder: MTLRenderCommandEncoder, _ place: Place) {
        var place = place
        encoder.setVertexBytes(&place, length: MemoryLayout<Place>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    private static func pass(_ target: MTLTexture, clear: MTLClearColor?) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = clear == nil ? .dontCare : .clear
        if let clear { pass.colorAttachments[0].clearColor = clear }
        pass.colorAttachments[0].storeAction = .store
        return pass
    }

    private func draw(_ sheet: MTLTexture, at place: Place, with encoder: MTLRenderCommandEncoder) {
        defer {
            if let mark {
                encoder.setRenderPipelineState(plain)
                encoder.setFragmentTexture(mark.texture, index: 0)
                rectangle(encoder, Place(place.x + mark.place.x * place.z, place.y + mark.place.y * place.w, mark.place.z * place.z, mark.place.w * place.w))
            }
        }
        // Without the edge a 斗方 is cut by what its own picture leaves out.
        guard edge != nil || !diamond else {
            encoder.setRenderPipelineState(plain)
            encoder.setFragmentTexture(sheet, index: 0)
            return rectangle(encoder, place)
        }
        let edge = edge ?? bare, past = edge.apron
        var inner = SIMD4<Float>(past.x / (1 + 2 * past.x), past.y / (1 + 2 * past.y), (diamond ? -1 : 1) / (1 + 2 * past.x), 1 / (1 + 2 * past.y))
        encoder.setRenderPipelineState(sheeted)
        encoder.setFragmentTexture(sheet, index: 0)
        encoder.setFragmentTexture(edge.white, index: 1)
        encoder.setFragmentTexture(edge.black, index: 2)
        encoder.setFragmentBytes(&inner, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        rectangle(encoder, Place(place.x - past.x * place.z, place.y - past.y * place.w, place.z * (1 + 2 * past.x), place.w * (1 + 2 * past.y)))
    }

    /// The sheet in its edge, and nothing else, over all of `target`.
    func draw(sheet: MTLTexture, into cb: MTLCommandBuffer, target: MTLTexture) {
        guard let encoder = cb.makeRenderCommandEncoder(descriptor: Self.pass(target, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0))) else { return }
        let past = edge?.apron ?? .zero
        draw(sheet, at: Place(past.x / (1 + 2 * past.x), past.y / (1 + 2 * past.y), 1 / (1 + 2 * past.x), 1 / (1 + 2 * past.y)), with: encoder)
        encoder.endEncoding()
    }

    /// The whole picture, `seconds` into the clip.
    func draw(ground: MTLTexture?, sheet: MTLTexture, at place: Place, effect: SheetEffects?, light: DeskLight.Setting?, seconds: Double,
              into cb: MTLCommandBuffer, target: MTLTexture) {
        var light = light
        if light != nil, unlit?.width != target.width || unlit?.height != target.height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: target.width, height: target.height, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            unlit = device.makeTexture(descriptor: d)
        }
        if let kind = light?.kind, shadow?.kind != kind {
            shadow = Self.texture(UIImage(named: "Light-\(kind)"), device: device).map { (kind, $0) }
        }
        if shadow == nil || unlit == nil { light = nil }
        guard let picture = light == nil ? target : unlit,
              let encoder = cb.makeRenderCommandEncoder(descriptor: Self.pass(picture, clear: MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1))) else { return }
        if let ground {
            encoder.setRenderPipelineState(plain)
            encoder.setFragmentTexture(ground, index: 0)
            rectangle(encoder, Place(0, 0, 1, 1))
        }
        draw(sheet, at: place, with: encoder)
        encoder.endEncoding()
        let w = Float(target.width), h = Float(target.height)
        effect?.encode(into: cb, target: picture, rect: SIMD4(place.x * w, place.y * h, place.z * w, place.w * h))
        guard let light, let shadow, let encoder = cb.makeRenderCommandEncoder(descriptor: Self.pass(target, clear: nil)) else { return }
        // As the desk has it, by the seconds that go by and not by how fast the hand writes.
        let window = DeskLight.isWindow(light.kind), rates = DeskLight.rates(window: window, speed: light.speed, wind: light.wind)
        let tints = DeskLight.tints(kelvin: light.warmth)
        var u = Light(size: SIMD4(w, h, Float(light.power), 0),
                      move: SIMD4(Float(light.angle * .pi / 180), Float(rates.drift * seconds), Float(rates.flutter * seconds), Float(window ? 0 : light.wind)),
                      shape: SIMD4(Float(light.size), Float(window ? light.slant : 0), window ? 1 : 0, 0),
                      lit: SIMD4(SIMD3<Float>(tints.lit), 1), shade: SIMD4(SIMD3<Float>(tints.shade), 1))
        encoder.setRenderPipelineState(lit)
        encoder.setFragmentTexture(picture, index: 0)
        encoder.setFragmentTexture(shadow.texture, index: 1)
        encoder.setFragmentBytes(&u, length: MemoryLayout<Light>.stride, index: 0)
        rectangle(encoder, Place(0, 0, 1, 1))
        encoder.endEncoding()
    }
}
