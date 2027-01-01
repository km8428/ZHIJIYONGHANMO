import CoreVideo
import Metal
import SwiftUI
import UIKit

/// 回放, written out as a clip: the same writing as is watched, on a sheet and a clock of its
/// own, a frame at a time and as fast as the GPU draws them.
@MainActor
struct ReplayClip {
    /// How long a clip may be. A minute is what is watched and sent on; a GIF keeps every frame
    /// whole, and past this has to be made too small to read.
    static func longest(_ format: ClipFormat) -> Double { format == .gif ? 20 : 60 }
    /// The longest one that is offered as a Live Photo.
    static let liveMost = 10.0

    /// The speeds there are: each twice as fast as the last but one.
    private static func ladder(_ i: Int) -> Double { pow(2, Double(i / 2)) * (i % 2 == 0 ? 1 : 1.5) }
    /// What a writing of `duration` seconds can be played at in `format`: from the slowest that
    /// keeps the clip within its length, to one that has it over in a few seconds.
    static func speeds(duration: Double, format: ClipFormat) -> [Double] {
        let room = longest(format) - ReplayPlayer.hold
        var i = 0
        while duration / ladder(i) > room { i += 1 }
        var speeds = [ladder(i)]
        while speeds.count < 5 || duration / speeds[speeds.count - 1] > 4 { speeds.append(ladder(i + speeds.count)) }
        return speeds
    }

    let artwork: Artwork
    let recording: InkRecording
    let copybookImage: UIImage?
    let speed: Double
    let seconds: Double
    let fps: Int
    /// When in the clip a Live Photo's still is taken; nil for the finished sheet at its end.
    let cover: Double?
    let width: Int, height: Int
    let guides: Bool, copybook: Bool
    let effect: SheetEffect?
    let light: DeskLight.Setting?
    let layout: ExportScene.Layout
    /// What lies round the sheet, and the sheet's edge, drawn for this size.
    let ground: UIImage?
    let mark: ReplayScene.Picture?
    let edge: ExportScene.EdgePair?

    var count: Int { max(2, Int((seconds * Double(fps)).rounded())) }

    /// A blank sheet for `artwork` to be written on again, `longest` pixels on its longer side.
    static func sheet(for artwork: Artwork, copybookImage: UIImage?, longest: Double) async -> (renderer: PaperRenderer, pxPerCM: Float)? {
        let size = simulationSize(widthCM: artwork.widthCM, heightCM: artwork.heightCM)
        // As fine as it is to be seen, and no finer.
        let screen = max(1, longest / Double(max(size.width, size.height))) * size.pxPerCM
        let paper = artwork.paper, guide = artwork.guide, decor = artwork.printedDecor, copybook = artwork.copybook
        let diamond = artwork.couplet?.spec.single == true, width = artwork.widthCM, height = artwork.heightCM
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        return await Task.detached(priority: .userInitiated) {
            await PaperRenderer.prepare(device: device, paper: paper, guide: guide, evaporation: 0.25, widthCM: width, heightCM: height,
                                        screenPxPerCM: screen, ink: nil, fine: nil, decor: decor, diamond: diamond,
                                        copybook: copybook, copybookImage: copybookImage)
        }.value
    }

    /// Draws the frames one after another, each into the texture `target` hands out for it, and
    /// says when it is drawn. False when one could not be made or taken, or it was given up.
    func frames(target: (MTLDevice, Int) async -> MTLTexture?, done: (Int) async -> Bool, progress: (Double) -> Void) async -> Bool {
        let across = CGSize(width: layout.size.width / layout.canvas.width, height: layout.size.height / layout.canvas.height)
        let w = max(2, Int((across.width * Double(width)).rounded())), h = max(2, Int((across.height * Double(height)).rounded()))
        guard let made = await Self.sheet(for: artwork, copybookImage: copybookImage, longest: Double(max(w, h))), !Task.isCancelled,
              let scene = ReplayScene(device: made.renderer.device, diamond: made.renderer.diamond) else { return false }
        let device = made.renderer.device
        let stage = WritingStage(renderer: made.renderer, pxPerCM: made.pxPerCM, recording: recording, canGoBack: false)
        stage.guides = guides
        stage.copybook = copybook
        stage.resize(width: w, height: h)
        stage.setEffect(effect)
        scene.edge = edge?.textures(device)
        scene.set(mark: mark)
        let ground = ReplayScene.texture(ground, device: device)
        let place = layout.place
        let sheet = SIMD2(Float(made.renderer.width) / place.z, Float(made.renderer.height) / place.w)
        let visible = (min: SIMD2(-place.x, -place.y) * sheet, max: SIMD2(1 - place.x, 1 - place.y) * sheet)
        // No longer steps than the screen takes.
        let steps = max(1, Int((60.0 / Double(fps)).rounded(.up))), dt = 1 / Double(fps)
        for i in 0..<count {
            guard !Task.isCancelled else { return false }
            if i > 0 { for _ in 0..<steps { stage.step(dt / Double(steps), speed: speed) } }
            guard let texture = await target(device, i), let cb = stage.renderer.queue.makeCommandBuffer() else { return false }
            stage.advanceEffect(dt, visible: visible, into: cb, sync: true)
            stage.paint(into: cb, drying: true)
            guard let picture = stage.sheet else { return false }
            scene.draw(ground: ground, sheet: picture, at: place, effect: stage.effect, light: light, seconds: Double(i) * dt, into: cb, target: texture)
            let drawn = await withCheckedContinuation { next in
                cb.addCompletedHandler { next.resume(returning: $0.status == .completed) }
                cb.commit()
            }
            guard drawn, await done(i) else { return false }
            progress(Double(i + 1) / Double(count))
        }
        return !Task.isCancelled
    }

    /// A texture the CPU can read, and what is in it as a picture.
    static func shared(_ device: MTLDevice, _ width: Int, _ height: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        return device.makeTexture(descriptor: d)
    }
    /// `clear` keeps what is see-through: round a 斗方 there is no paper.
    static func image(_ texture: MTLTexture, clear: Bool = false) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: texture.width, height: texture.height, bitsPerComponent: 8, bytesPerRow: texture.width * 4, space: space,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | (clear ? CGImageAlphaInfo.premultipliedFirst : .noneSkipFirst).rawValue),
              let data = context.data else { return nil }
        texture.getBytes(data, bytesPerRow: context.bytesPerRow, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        return context.makeImage()
    }

    // MARK: Files

    /// Makes the clip in `format`, in `folder`. `progress` is nil while there is no telling.
    func make(_ format: ClipFormat, in folder: URL, progress: @escaping (Double?) -> Void) async -> ClipMade {
        let title = artwork.title + " " + localized("书写")
        if format == .gif {
            guard let writer = GifWriter(url: Clip.file(in: folder, title, "gif"), frames: count, seconds: seconds) else { return .failed }
            var texture: MTLTexture?
            guard await frames(target: { device, _ in
                if texture == nil { texture = Self.shared(device, width, height) }
                return texture
            }, done: { i in
                guard let frame = texture.flatMap({ Self.image($0) }) else { return false }
                writer.add(frame, at: i)
                return true
            }, progress: progress) else { return .failed }
            // Packing it is the long part, and is not the main thread's to wait for.
            progress(nil)
            guard await writer.finish(), !Task.isCancelled else { return .failed }
            return .file(writer.url)
        }
        let live = format == .live ? UUID().uuidString : nil
        let still = cover.map { min(count - 1, max(0, Int(($0 * Double(fps)).rounded()))) } ?? count - 1
        guard let writer = MovieWriter(url: Clip.file(in: folder, title, live == nil ? "mp4" : "mov"), width: width, height: height, fps: fps,
                                       live: live, still: still) else { return .failed }
        let picture = Clip.file(in: folder, title, "jpg")
        var frame: MovieWriter.Frame?, kept = live == nil
        guard await frames(target: { device, _ in
            frame = await writer.frame(device)
            return frame?.texture
        }, done: { i in
            guard let frame else { return false }
            if i == still, let live, let image = frame.image { kept = LivePhoto.still(image, name: live, to: picture) }
            return writer.add(frame, at: i)
        }, progress: progress), kept else {
            writer.cancel()
            return .failed
        }
        guard await writer.finish(frames: count), !Task.isCancelled else { return .failed }
        guard live != nil else { return .file(writer.url) }
        progress(nil)
        return await LivePhoto.whole(still: picture, clip: writer.url).map { .live($0) } ?? .failed
    }
}
