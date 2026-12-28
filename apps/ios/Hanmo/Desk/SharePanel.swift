import AVFoundation
import ImageIO
import Photos
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// What goes into the shared picture, asked before the system share sheet comes up. The choices
/// are kept between launches.
struct SharePanel: View {
    let canvas: CanvasController
    let title: String
    let hasGuides: Bool
    /// A copybook shows on the sheet.
    var hasCopybook = false
    /// An effect (snow) is showing on the sheet.
    var hasEffects = false
    /// The desk the sheet lies on, and whether it is a light one: what 显示桌面 and 显示毛毡 draw.
    var desk: DeskMaterial?
    var deskIsLight = true
    /// Called with the finished PNG file.
    let onReady: (URL) -> Void

    @AppStorage("shareHideGuides") private var hideGuides = false
    @AppStorage("shareHidePaper") private var hidePaper = false
    @AppStorage("shareHideCopybook") private var hideCopybook = false
    @AppStorage("shareHideEffects") private var hideEffects = false
    @AppStorage("shareFelt") private var showFelt = false
    @AppStorage("shareDesk") private var showDesk = false
    @AppStorage("shareRatio") private var ratio = ""
    @AppStorage("deskLight") private var light = ""
    @AppStorage("shareFormat") private var stored = ClipFormat.image
    @AppStorage("shareSeconds") private var seconds = 3.0
    @AppStorage("shareGifSide") private var gifSide = 720
    @AppStorage("shareGifFPS") private var gifFPS = 15
    @AppStorage("shareVideoSide") private var videoSide = 1080
    @AppStorage("shareVideoFPS") private var videoFPS = 30
    @State private var detailed = false
    /// How far along a clip is, while one is being made.
    @State private var progress: Double?
    @State private var saved = false
    @State private var preview: UIImage?
    @State private var working = false
    @State private var failed = false

    private var guides: Bool { hasGuides && !hideGuides }
    /// The copybook lies on the paper, and goes with it.
    private var copybook: Bool { hasCopybook && !hideCopybook && !hidePaper }
    private var effects: Bool { (hasEffects || !light.isEmpty) && !hideEffects }
    /// The felt and the desk are under the paper: without the paper there is nothing to lie on them.
    private var felt: Bool { showFelt && !hidePaper }
    private var onDesk: Bool { showDesk && !hidePaper }
    /// The light across the sheet, and the snow on it, are in the picture.
    private var shadow: Bool { effects && !light.isEmpty && !hidePaper }
    private var snowing: Bool { effects && hasEffects }
    /// Something in the picture moves: it can be shared as a clip. On paper only.
    private var alive: Bool { (shadow || snowing) && !hidePaper }
    private var format: ClipFormat { alive ? stored : .image }

    /// 画质: three sizes of clip, each a longer side in pixels and so many frames a second.
    private static let gifPresets = [(480, 12), (720, 15), (1080, 20)], videoPresets = [(720, 24), (1080, 30), (1440, 30)]
    private static let gifSides = [360, 480, 720, 1080], gifRates = [8, 10, 12, 15, 20, 25]
    private static let videoSides = [720, 1080, 1440, 2160], videoRates = [24, 30, 60]
    /// A Live Photo's clip is what the camera's is.
    private static let live = (side: 1080, fps: 30)

    private var side: Binding<Int> { format == .gif ? $gifSide : $videoSide }
    private var rate: Binding<Int> { format == .gif ? $gifFPS : $videoFPS }
    /// Which of the three it is set to, -1 when to none of them.
    private var preset: Binding<Int> {
        let presets = format == .gif ? Self.gifPresets : Self.videoPresets
        return Binding(get: { presets.firstIndex { $0.0 == side.wrappedValue && $0.1 == rate.wrappedValue } ?? -1 },
                       set: { i in
                           guard presets.indices.contains(i) else { return }
                           side.wrappedValue = presets[i].0
                           rate.wrappedValue = presets[i].1
                       })
    }

    /// The shapes the picture can be given once there is felt or desk round the sheet to fill
    /// them: as wide to as tall. "" is as the sheet itself is.
    private static let ratios: [(id: String, value: Double)] = [("1:1", 1), ("3:4", 0.75), ("4:3", 4.0 / 3), ("9:16", 0.5625), ("16:9", 16.0 / 9)]

    /// The sheet's picture as it is shared: by itself, or lying on the felt, on the desk, in
    /// the light across them.
    private func scene(_ sheet: UIImage?) -> UIImage? {
        guard let sheet else { return nil }
        return scene(sheet, light: shadow)
    }

    private func scene(_ sheet: UIImage, light shadow: Bool) -> UIImage {
        guard felt || onDesk || shadow else { return sheet }
        return ExportScene.picture(sheet: sheet, felt: felt, desk: onDesk ? desk : nil, light: shadow,
                                   ratio: felt || onDesk ? Self.ratios.first { $0.id == ratio }?.value : nil,
                                   scheme: deskIsLight ? .light : .dark) ?? sheet
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
          ScrollView {
           VStack(alignment: .leading, spacing: 16) {
            ZStack {
                if let preview {
                    Image(uiImage: preview)
                        .resizable()
                        .scaledToFit()
                        .background { if hidePaper { Checkerboard() } }
                        .clipShape(RoundedRectangle(cornerRadius: hidePaper ? 6 : 3))
                        .shadow(color: .black.opacity(hidePaper ? 0 : 0.16), radius: 4, y: 2)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 170)

            VStack(spacing: 0) {
                Toggle("隐藏网格线", isOn: $hideGuides)
                    .disabled(!hasGuides)
                    .padding(.vertical, 9)
                Divider()
                Toggle("隐藏背景（透明 PNG）", isOn: $hidePaper)
                    .padding(.vertical, 9)
                if hasCopybook {
                    Divider()
                    Toggle("隐藏字帖", isOn: hidePaper ? .constant(true) : $hideCopybook)
                        .disabled(hidePaper)
                        .padding(.vertical, 9)
                }
                if hasEffects || !light.isEmpty {
                    Divider()
                    Toggle("隐藏特效", isOn: $hideEffects)
                        .padding(.vertical, 9)
                }
                Divider()
                Toggle("显示毛毡", isOn: hidePaper ? .constant(false) : $showFelt)
                    .disabled(hidePaper)
                    .padding(.vertical, 9)
                Divider()
                Toggle("显示桌面", isOn: hidePaper ? .constant(false) : $showDesk)
                    .disabled(hidePaper)
                    .padding(.vertical, 9)
                if felt || onDesk {
                    Divider()
                    HStack {
                        Text("比例")
                        Spacer()
                        Picker("比例", selection: $ratio) {
                            Text("自动").tag("")
                            ForEach(Self.ratios, id: \.id) { Text(verbatim: $0.id).tag($0.id) }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .tint(.primary)
                    }
                    .padding(.vertical, 4)
                }
            }
            .font(.system(size: 15))
            .padding(.horizontal, 14)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))

            if alive {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("格式", selection: $stored) {
                        ForEach(ClipFormat.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if format != .image {
                        PanelSlider(title: "时长", value: Binding(get: { seconds }, set: { seconds = ($0 * 2).rounded() / 2 }),
                                    range: 2...5, reading: String(format: "%.1fs", seconds), low: "minus", high: "plus")
                    }
                    if format == .gif || format == .video {
                        HStack {
                            Text("画质").font(.system(size: 13))
                            Spacer()
                            Text(verbatim: "\(side.wrappedValue)p · \(rate.wrappedValue)fps")
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Picker("画质", selection: preset) {
                            Text("小").tag(0)
                            Text("标准").tag(1)
                            Text("高清").tag(2)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        DisclosureGroup("详细设置", isExpanded: $detailed) {
                            VStack(spacing: 0) {
                                choice("分辨率", side, format == .gif ? Self.gifSides : Self.videoSides) { "\($0)p" }
                                choice("帧率", rate, format == .gif ? Self.gifRates : Self.videoRates) { "\($0) fps" }
                            }
                            .padding(.top, 4)
                        }
                        .font(.system(size: 13))
                        .tint(.primary)
                    }
                }
                .padding(14)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
            }

           }
           .padding(.horizontal, 20)
           .padding(.top, 20)
          }
          VStack(alignment: .leading, spacing: 10) {
            if saved {
                Text("已存到相册。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            if failed {
                Text("图片生成失败，请再试一次。")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
            }

            Button(action: share) {
                HStack(spacing: 8) {
                    if working { ProgressView().tint(Color(.systemBackground)) }
                    if let progress {
                        Text(verbatim: "\(Int((progress * 100).rounded()))%")
                    } else {
                        Text(working ? "正在生成图片…" : format == .live ? "存到相册" : "分享")
                    }
                }
                .font(.system(size: 16, weight: .semibold).monospacedDigit())
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(Capsule().fill(Color.primary.opacity(working ? 0.5 : 0.88)))
                .foregroundStyle(Color(.systemBackground))
            }
            .buttonStyle(.plain)
            .disabled(working)
          }
          .padding(.horizontal, 20)
          .padding(.bottom, 20)
        }
        // A popover is as large as this would be; a sheet from the bottom is as wide as the screen.
        .frame(idealWidth: 340, maxWidth: Device.isPhone ? .infinity : 340)
        .frame(idealHeight: alive ? 640 : 520)
        .onAppear(perform: refresh)
        .onChanged(of: hideGuides) { _ in refresh() }
        .onChanged(of: hidePaper) { _ in refresh() }
        .onChanged(of: hideCopybook) { _ in refresh() }
        .onChanged(of: hideEffects) { _ in refresh() }
        .onChanged(of: showFelt) { _ in refresh() }
        .onChanged(of: showDesk) { _ in refresh() }
        .onChanged(of: ratio) { _ in refresh() }
        .animation(.easeOut(duration: 0.2), value: felt || onDesk)
        .animation(.easeOut(duration: 0.2), value: format)
        .animation(.easeOut(duration: 0.2), value: detailed)
    }

    private func choice(_ title: LocalizedStringKey, _ value: Binding<Int>, _ among: [Int], _ name: @escaping (Int) -> String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Picker(title, selection: value) {
                ForEach(among, id: \.self) { Text(verbatim: name($0)).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }

    /// A few seconds of it, in `format`: drawn frame by frame and written out as it goes.
    private func clip() async -> Bool {
        let live = format == .live
        let side = live ? Self.live.side : side.wrappedValue, fps = live ? Self.live.fps : rate.wrappedValue
        guard let sheet = canvas.picture(guides: guides, paper: true, copybook: copybook, effects: effects, maxSide: side) else { return false }
        // What does not move, drawn once: the light and the snow go over it frame by frame.
        let still = scene(sheet, light: false)
        let pixels = CGSize(width: still.size.width * still.scale, height: still.size.height * still.scale)
        let fit = CGFloat(side) / max(pixels.width, pixels.height)
        let width = Int((pixels.width * fit).rounded()), height = Int((pixels.height * fit).rounded())
        let count = max(2, Int((seconds * Double(fps)).rounded()))
        let scheme: ColorScheme = deskIsLight ? .light : .dark
        progress = 0
        defer { progress = nil }
        func frames(_ each: (Int, CGImage) async -> Bool) async -> Bool {
            await Clip.frames(still: still, light: shadow, snow: snowing, seconds: seconds, fps: fps, side: side, scheme: scheme,
                              each: each, progress: { progress = $0 })
        }
        switch format {
        case .gif:
            guard let writer = GifWriter(url: Clip.file(title, "gif"), frames: count, fps: fps) else { return false }
            guard await frames({ _, frame in writer.add(frame); return true }), writer.finish() else { return false }
            onReady(writer.url)
        case .video:
            guard let writer = MovieWriter(url: Clip.file(title, "mp4"), width: width, height: height, fps: fps) else { return false }
            guard await frames({ await writer.add($1, at: $0) }), await writer.finish(frames: count) else { return false }
            onReady(writer.url)
        case .live:
            let name = UUID().uuidString, picture = Clip.file(title, "jpg")
            guard let writer = MovieWriter(url: Clip.file(title, "mov"), width: width, height: height, fps: fps, live: name) else { return false }
            var kept = false
            guard await frames({ i, frame in
                if i == 0 { kept = LivePhoto.still(frame, name: name, to: picture) }
                return await writer.add(frame, at: i)
            }), kept, await writer.finish(frames: count) else { return false }
            guard await LivePhoto.save(still: picture, clip: writer.url) else { return false }
            saved = true
        case .image:
            return false
        }
        return true
    }

    private func refresh() {
        preview = scene(canvas.picture(guides: guides, paper: !hidePaper, copybook: copybook, effects: effects, maxSide: 760))
    }

    private func share() {
        failed = false
        saved = false
        working = true
        if format != .image {
            Task {
                let made = await clip()
                working = false
                if !made {
                    failed = true
                    ReviewPrompt.trouble()
                }
            }
            return
        }
        let guides = guides, paper = !hidePaper, copybook = copybook, effects = effects, title = title
        Task {
            // Let the button show that it is working before the sheet is drawn.
            try? await Task.sleep(for: .milliseconds(30))
            // Drawing the sheet is quick; packing it into a PNG is the slow part and is kept
            // off the main thread.
            let image = scene(canvas.picture(guides: guides, paper: paper, copybook: copybook, effects: effects))
            let url = await Task.detached(priority: .userInitiated) { () -> URL? in
                guard let data = image?.pngData() else { return nil }
                let name = title.replacingOccurrences(of: "/", with: "-")
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("export", isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let url = dir.appendingPathComponent((name.isEmpty ? "翰墨" : name) + ".png")
                do {
                    try data.write(to: url, options: .atomic)
                    return url
                } catch {
                    return nil
                }
            }.value
            working = false
            if let url {
                onReady(url)
            } else {
                failed = true
                ReviewPrompt.trouble()
            }
        }
    }
}

/// 导出: the sheet as it lies on the desk, drawn again for a picture: the desk, the felt on it,
/// the sheet, and 光影 across them all, each only if asked for.
struct ExportScene: View {
    let sheet: UIImage
    /// The sheet's size in the scene, and the whole picture's.
    let size: CGSize
    let canvas: CGSize
    var felt = false
    var desk: DeskMaterial?
    var light = false

    @AppStorage("feltColor") private var feltID = FeltColor.automaticID
    @Environment(\.colorScheme) private var scheme

    /// How long the sheet's longer side is in the scene: about what it is on a large screen,
    /// for the felt's fibres and the desk's grain to be to it what they are there.
    private static let long: CGFloat = 900
    /// The felt round the sheet, and the desk round the felt.
    private static let feltPad: CGFloat = 46
    private static let deskPad: CGFloat = 44
    /// The longest side a picture is made with.
    private static let most: CGFloat = 6000

    var body: some View {
        ZStack {
            if let desk {
                WoodSurface(material: desk)
            }
            if felt {
                if desk != nil {
                    FeltMat().padding(Self.deskPad)
                } else {
                    // No desk for it to lie on: felt to every edge.
                    FeltFill(color: FeltColor.find(feltID, dark: scheme == .dark).rgb)
                }
            }
            Image(uiImage: sheet)
                .resizable()
                .frame(width: size.width, height: size.height)
                .shadow(color: .black.opacity(felt || desk != nil ? 0.3 : 0), radius: 5, y: 3)
            // Over all of it: with no felt and no desk the sheet is all of it.
            if light { DeskLight() }
        }
        .frame(width: canvas.width, height: canvas.height)
        .clipped()
    }

    /// Where everything goes for a sheet of so many pixels: the sheet's size and the whole
    /// picture's, in the scene's points, and how many pixels a point of it is. `ratio` is how
    /// wide the picture is to its height, nil for whatever the sheet and what is round it come to.
    static func layout(pixels: CGSize, felt: Bool, desk: Bool, ratio: Double?) -> (size: CGSize, canvas: CGSize, scale: CGFloat) {
        var scale = max(pixels.width, pixels.height) / long
        let size = CGSize(width: pixels.width / scale, height: pixels.height / scale)
        let pad = (felt ? feltPad : 0) + (desk ? deskPad : 0)
        var canvas = CGSize(width: size.width + 2 * pad, height: size.height + 2 * pad)
        if let ratio, ratio > 0 {
            // The smallest picture of that shape with all of it inside.
            if canvas.width / canvas.height < ratio { canvas.width = canvas.height * ratio } else { canvas.height = canvas.width / ratio }
        }
        scale = min(scale, most / max(canvas.width, canvas.height))
        return (size, canvas, scale)
    }

    /// The picture of it.
    @MainActor
    static func picture(sheet: UIImage, felt: Bool, desk: DeskMaterial?, light: Bool, ratio: Double?, scheme: ColorScheme) -> UIImage? {
        let pixels = CGSize(width: sheet.size.width * sheet.scale, height: sheet.size.height * sheet.scale)
        guard pixels.width > 0, pixels.height > 0 else { return nil }
        let (size, canvas, scale) = layout(pixels: pixels, felt: felt, desk: desk != nil, ratio: ratio)
        let renderer = ImageRenderer(content: ExportScene(sheet: sheet, size: size, canvas: canvas, felt: felt, desk: desk, light: light)
            .environment(\.colorScheme, scheme))
        renderer.scale = scale
        renderer.isOpaque = felt || desk != nil
        return renderer.uiImage
    }
}

/// 导出: snow coming down over a clip. Not the desk's own snow, which falls by the desk's
/// clock: these flakes are where the time says, and after `loop` seconds are back where they
/// began, for a clip that plays round and round.
struct SnowFall: View {
    let time: Double
    let loop: Double

    private struct Flake {
        var x, y, radius, falls, sway, turns, phase, alpha: Double
    }
    private static let flakes: [Flake] = {
        var state: UInt64 = 0x9E3779B97F4A7C15
        func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
        return (0..<90).map { _ in
            let near = next()
            return Flake(x: next(), y: next(), radius: 1.2 + 4.5 * near * near, falls: 0.16 + 0.3 * near + 0.08 * next(),
                         sway: 0.006 + 0.02 * next(), turns: Double(1 + Int(next() * 3)), phase: next() * 2 * .pi,
                         alpha: 0.55 + 0.4 * next())
        }
    }()

    var body: some View {
        Canvas { context, size in
            let part = loop > 0 ? time / loop : 0
            for flake in Self.flakes {
                // Down the picture a whole number of times in a loop, to end where it began.
                let times = max(1, (flake.falls * loop).rounded())
                let y = (flake.y + times * part).truncatingRemainder(dividingBy: 1)
                let x = flake.x + flake.sway * sin(2 * .pi * flake.turns * part + flake.phase)
                let r = flake.radius * max(size.width, size.height) / 900
                let at = CGRect(x: x * size.width - r, y: y * (size.height + 4 * r) - 2 * r - r, width: 2 * r, height: 2 * r)
                context.fill(Path(ellipseIn: at), with: .radialGradient(
                    Gradient(colors: [.white.opacity(flake.alpha), .white.opacity(flake.alpha * 0.6), .white.opacity(0)]),
                    center: CGPoint(x: at.midX, y: at.midY), startRadius: 0, endRadius: r))
            }
        }
        .allowsHitTesting(false)
    }
}

/// 导出: a few seconds of the sheet with its effects alive (the light going over, the leaves
/// stirring, the snow coming down), as a GIF, a video, or a Live Photo.
enum ClipFormat: String, CaseIterable, Identifiable {
    case image, gif, video, live
    var id: Self { self }
    var name: LocalizedStringKey {
        switch self {
        case .image: "图片"
        case .gif: "GIF"
        case .video: "视频"
        case .live: "实况"
        }
    }
}

@MainActor
enum Clip {
    /// The frames of a clip, one after another: what does not move is drawn once, and the light
    /// and the snow over it at each frame's time.
    static func frames(still: UIImage, light: Bool, snow: Bool, seconds: Double, fps: Int, side: Int, scheme: ColorScheme,
                       each: (Int, CGImage) async -> Bool, progress: (Double) -> Void) async -> Bool {
        let pixels = CGSize(width: still.size.width * still.scale, height: still.size.height * still.scale)
        guard pixels.width > 0, pixels.height > 0 else { return false }
        // Drawn in points as large as the scene's own, for the light to be to it what it is there.
        let points = 900 / max(pixels.width, pixels.height)
        let size = CGSize(width: pixels.width * points, height: pixels.height * points)
        let count = max(2, Int((seconds * Double(fps)).rounded()))
        for i in 0..<count {
            let time = Double(i) / Double(fps)
            let renderer = ImageRenderer(content: ZStack {
                Image(uiImage: still).resizable()
                if light { DeskLight(at: time) }
                if snow { SnowFall(time: time, loop: seconds) }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .environment(\.colorScheme, scheme))
            renderer.scale = CGFloat(side) / max(size.width, size.height)
            renderer.isOpaque = true
            guard let frame = renderer.cgImage, await each(i, frame) else { return false }
            progress(Double(i + 1) / Double(count))
            await Task.yield()
        }
        return true
    }

    static func file(_ title: String, _ ext: String) -> URL {
        let name = title.replacingOccurrences(of: "/", with: "-")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("export", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent((name.isEmpty ? "翰墨" : name) + "." + ext)
        try? FileManager.default.removeItem(at: url)
        return url
    }
}

/// A GIF, a frame at a time.
final class GifWriter {
    private let destination: CGImageDestination
    private let delay: Double
    let url: URL

    init?(url: URL, frames: Int, fps: Int) {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames, nil) else { return nil }
        self.destination = destination
        self.url = url
        delay = 1 / Double(fps)
        // Round and round, without end.
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
    }

    func add(_ frame: CGImage) {
        CGImageDestinationAddImage(destination, frame, [kCGImagePropertyGIFDictionary: [
            kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay]] as CFDictionary)
    }

    func finish() -> Bool { CGImageDestinationFinalize(destination) }
}

/// A video, a frame at a time. `live` makes it the moving half of a Live Photo, which carries
/// the name it shares with its still and says which of its frames that still is.
final class MovieWriter {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var still: AVAssetWriterInputMetadataAdaptor?
    private let fps: Int
    private let width: Int, height: Int
    let url: URL

    init?(url: URL, width: Int, height: Int, fps: Int, live: String? = nil) {
        // Even sizes, which the encoder wants.
        self.width = max(2, width / 2 * 2)
        self.height = max(2, height / 2 * 2)
        self.fps = fps
        self.url = url
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: live == nil ? .mp4 : .mov) else { return nil }
        self.writer = writer
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: self.width, AVVideoHeightKey: self.height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: max(2_000_000, self.width * self.height * 6)],
        ])
        input.expectsMediaDataInRealTime = false
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: self.width, kCVPixelBufferHeightKey as String: self.height,
        ])
        guard writer.canAdd(input) else { return nil }
        writer.add(input)
        if let live {
            let name = AVMutableMetadataItem()
            name.keySpace = .quickTimeMetadata
            name.key = "com.apple.quicktime.content.identifier" as NSString
            name.value = live as NSString
            name.dataType = "com.apple.metadata.datatype.UTF-8"
            writer.metadata = [name]
            let spec: [String: Any] = [
                kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: "mdta/com.apple.quicktime.still-image-time",
                kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: "com.apple.metadata.datatype.int8",
            ]
            var format: CMFormatDescription?
            CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed,
                                                                         metadataSpecifications: [spec] as CFArray, formatDescriptionOut: &format)
            let track = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: format)
            if writer.canAdd(track) {
                writer.add(track)
                still = AVAssetWriterInputMetadataAdaptor(assetWriterInput: track)
            }
        }
        guard writer.startWriting() else { return nil }
        writer.startSession(atSourceTime: .zero)
        if let still {
            // The still is the clip's first frame.
            let item = AVMutableMetadataItem()
            item.keySpace = .quickTimeMetadata
            item.key = "com.apple.quicktime.still-image-time" as NSString
            item.value = 0 as NSNumber
            item.dataType = "com.apple.metadata.datatype.int8"
            still.append(AVTimedMetadataGroup(items: [item], timeRange: CMTimeRange(start: .zero, duration: CMTime(value: 1, timescale: 600))))
        }
    }

    func add(_ frame: CGImage, at index: Int) async -> Bool {
        var waited = 0
        while !input.isReadyForMoreMediaData {
            guard waited < 2000, writer.status == .writing else { return false }
            try? await Task.sleep(for: .milliseconds(5))
            waited += 1
        }
        guard let pool = adaptor.pixelBufferPool else { return false }
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
        guard let buffer = made else { return false }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue) else { return false }
        context.draw(frame, in: CGRect(x: 0, y: 0, width: width, height: height))
        return adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: CMTimeScale(fps)))
    }

    func finish(frames: Int) async -> Bool {
        input.markAsFinished()
        still?.assetWriterInput.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(fps)))
        await writer.finishWriting()
        return writer.status == .completed
    }
}

/// A Live Photo is a still and a clip that carry one name: the two are put in the photo library
/// together, which is the only place that keeps them as one.
enum LivePhoto {
    static func still(_ frame: CGImage, name: String, to url: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, frame, [
            kCGImagePropertyMakerAppleDictionary: ["17": name], kCGImageDestinationLossyCompressionQuality: 0.92,
        ] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    static func save(still: URL, clip: URL) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return false }
        return await withCheckedContinuation { done in
            PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, fileURL: still, options: nil)
                request.addResource(with: .pairedVideo, fileURL: clip, options: nil)
            } completionHandler: { saved, _ in done.resume(returning: saved) }
        }
    }
}

/// The grey squares that stand for "nothing here".
private struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            let side: CGFloat = 10
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.97)))
            for row in 0...Int(size.height / side) {
                for col in 0...Int(size.width / side) where (row + col) % 2 == 1 {
                    context.fill(Path(CGRect(x: CGFloat(col) * side, y: CGFloat(row) * side, width: side, height: side)),
                                 with: .color(Color(white: 0.84)))
                }
            }
        }
    }
}

/// Sits behind the share button so the system share sheet has a view to point at.
struct ShareAnchor: UIViewRepresentable {
    @MainActor
    final class Box {
        /// Every view made for this anchor. SwiftUI may build more than one, and a view put
        /// behind a bar button is not always the one on screen: on iPadOS 27 it never reaches a
        /// window at all.
        private let views = NSHashTable<UIView>.weakObjects()

        /// Where the panel that asked for the share was pointing, taken while it goes away.
        private var source: (item: UIPopoverPresentationControllerSourceItem?, view: UIView?, rect: CGRect)?

        fileprivate func add(_ view: UIView) { views.add(view) }

        /// The anchor's view that is in a window now.
        private var shownView: UIView? {
            views.allObjects.first { $0.window != nil && !$0.isHidden }
        }

        /// Brings up the system share sheet for `url`, once whatever is on top has gone away.
        func present(_ url: URL, attempt: Int = 0) { present([url], attempt: attempt) }

        /// The share sheet for several files at once.
        func present(_ urls: [URL], attempt: Int = 0) {
            if attempt == 0 { source = nil }
            let view = shownView
            guard let window = view?.window ?? Self.keyWindow else { return }
            // The controller the button belongs to, so that inside a full-screen cover the sheet
            // goes over the cover, not the screen under it.
            var responder: UIResponder? = view
            while let r = responder, !(r is UIViewController) { responder = r.next }
            guard let base = (responder as? UIViewController) ?? window.rootViewController else { return }

            var top = base
            while let next = top.presentedViewController { top = next }
            if top !== base {
                // The panel the button opened is still going away. It knows where the button
                // is, which the anchor may not.
                if source == nil, let popover = top.presentationController as? UIPopoverPresentationController {
                    source = (popover.sourceItem, popover.sourceView, popover.sourceRect)
                }
                if attempt < 30 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { self.present(urls, attempt: attempt + 1) }
                    return
                }
            }

            let sheet = UIActivityViewController(activityItems: urls, applicationActivities: nil)
            // Saved, sent or copied, not just closed: one of the good moments a rating is asked after.
            sheet.completionWithItemsHandler = { _, completed, _, _ in
                if completed { Task { @MainActor in ReviewPrompt.shared() } }
            }
            if let popover = sheet.popoverPresentationController {
                if let view {
                    popover.sourceView = view
                    popover.sourceRect = view.bounds
                } else if let source, source.item != nil || source.view?.window != nil {
                    if let item = source.item {
                        popover.sourceItem = item
                    } else {
                        popover.sourceView = source.view
                        popover.sourceRect = source.rect
                    }
                } else {
                    // Nothing to point at: the top corner, where the bar keeps the button.
                    popover.sourceView = window
                    popover.sourceRect = CGRect(x: window.bounds.maxX - 60, y: window.safeAreaInsets.top, width: 1, height: 1)
                }
            }
            top.present(sheet, animated: true)
        }

        private static var keyWindow: UIWindow? {
            UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }
                .first
        }
    }

    let anchor: Box

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        anchor.add(view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { anchor.add(view) }
}
