import Metal
import SwiftUI
import simd

/// The writing from its first stroke to its last, small: made on a sheet of its own, so that the
/// one being watched is left alone.
@MainActor
final class CoverFrames: ObservableObject {
    /// How many there are: more than lie side by side, for the one under the finger to follow it.
    static let count = 25

    @Published private(set) var images: [UIImage] = []

    func make(_ artwork: Artwork, recording: InkRecording, copybookImage: UIImage?, guides: Bool, copybook: Bool, effect: SheetEffect? = nil) async {
        guard let made = await ReplayClip.sheet(for: artwork, copybookImage: copybookImage, longest: 300), !Task.isCancelled else { return }
        let stage = WritingStage(renderer: made.renderer, pxPerCM: made.pxPerCM, recording: recording, canGoBack: false)
        stage.guides = guides
        stage.copybook = copybook
        // Over in a few seconds of the ink's time, whatever the writing took.
        let duration = stage.player.duration, speed = max(1, duration / 8)
        let rw = made.renderer.width, rh = made.renderer.height
        let fit = min(1.0, 300.0 / Double(max(1, max(rw, rh))))
        let tw = max(2, Int((Double(rw) * fit).rounded())), th = max(2, Int((Double(rh) * fit).rounded()))
        let device = made.renderer.device
        let visible = (min: SIMD2<Float>(0, 0), max: SIMD2<Float>(Float(rw), Float(rh)))
        let all = SIMD4<Float>(0, 0, Float(tw), Float(th))
        var shared: MTLTexture?
        if let effect {
            stage.resize(width: tw, height: th)
            stage.setEffect(effect)
            shared = ReplayClip.shared(device, tw, th)
        }
        var images: [UIImage] = []
        var prevClock = 0.0
        for i in 0..<Self.count {
            let clock = duration * Double(i) / Double(Self.count - 1)
            while !stage.seek(to: clock, speed: speed, within: 0.006) {
                // The page goes on meanwhile.
                try? await Task.sleep(for: .milliseconds(8))
                guard !Task.isCancelled else { return }
            }
            if let shared, let cb = made.renderer.queue.makeCommandBuffer() {
                // Frame 0 uses 0.4s so SnowLayer's 0.4s fade-in reaches full opacity immediately.
                let stepDT = i == 0 ? 0.4 : max(0.05, (clock - prevClock) / speed) + (i == Self.count - 1 ? 1.2 : 0)
                stage.advanceEffect(stepDT, visible: visible, into: cb, sync: true)
                stage.paint(into: cb, drying: true)
                guard let sheet = stage.sheet, let blit = cb.makeBlitCommandEncoder() else { return }
                blit.copy(from: sheet, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                          sourceSize: MTLSize(width: tw, height: th, depth: 1),
                          to: shared, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
                blit.endEncoding()
                stage.effect?.encode(into: cb, target: shared, rect: all)
                let ok = await withCheckedContinuation { next in
                    cb.addCompletedHandler { next.resume(returning: $0.status == .completed) }
                    cb.commit()
                }
                guard ok, let cg = ReplayClip.image(shared, clear: made.renderer.diamond) else { return }
                images.append(UIImage(cgImage: cg))
            } else {
                guard let image = made.renderer.image(maxSide: 300, guides: guides, copybook: copybook) else { return }
                images.append(image)
            }
            prevClock = clock
            await Task.yield()
            guard !Task.isCancelled else { return }
        }
        self.images = images
    }
}

/// 封面: which moment of the writing a Live Photo is seen by while it is still. The writing lies
/// in a row, and a frame on it is drawn to the one that is wanted.
struct CoverStrip: View {
    /// How far through the writing, 0…1; at 1 it is the finished sheet.
    @Binding var part: Double
    let images: [UIImage]
    /// What stands in the row until those are made.
    let blank: UIImage?
    /// The sheet's width to its height.
    let shape: CGFloat
    var ended: () -> Void = {}

    private static let height: CGFloat = 52
    @State private var held: Double?
    @GestureState private var dragging = false

    /// A long sheet is cut to a cell that can still be seen and taken hold of.
    private var cell: CGFloat { Self.height * min(1.6, max(0.6, shape)) }

    private func image(_ part: Double) -> UIImage? {
        images.isEmpty ? blank : images[min(images.count - 1, max(0, Int((part * Double(images.count - 1)).rounded())))]
    }

    @ViewBuilder private func picture(_ part: Double, width: CGFloat, height: CGFloat) -> some View {
        Color.primary.opacity(0.1)
            .overlay { if let image = image(part) { Image(uiImage: image).resizable().scaledToFill() } }
            .frame(width: width, height: height)
            .clipped()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("封面").font(.system(size: 13))
            GeometryReader { geo in
                let across = geo.size.width, run = max(1, across - cell)
                let cells = max(2, Int((across / cell).rounded())), each = across / CGFloat(cells)
                ZStack(alignment: .leading) {
                    HStack(spacing: 0) {
                        ForEach(0..<cells, id: \.self) { i in
                            picture(Double(i) / Double(cells - 1), width: each, height: Self.height - 8)
                        }
                    }
                    .overlay { Color(.secondarySystemGroupedBackground).opacity(0.35) }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    picture(part, width: cell, height: Self.height)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary, lineWidth: 3)
                        }
                        .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                        .contentShape(Rectangle())
                        // As a slider's knob is taken: anywhere else the drag is the page's.
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .updating($dragging) { _, on, _ in on = true }
                            .onChanged { drag in
                                let began = held ?? part
                                held = began
                                let to = min(1, max(0, began + drag.translation.width / run))
                                if to != part { part = to }
                            })
                        .offset(x: run * part)
                }
                .frame(height: Self.height)
                .contentShape(Rectangle())
                .onTapGesture { at in
                    part = min(1, max(0, (at.x - cell / 2) / run))
                    ended()
                }
            }
            .frame(height: Self.height)
            .environment(\.layoutDirection, .leftToRight)
        }
        .onChanged(of: dragging) { on in
            guard !on else { return }
            held = nil
            ended()
        }
        .sensoryFeedback(.selection, trigger: Int((part * Double(CoverFrames.count - 1)).rounded()))
        .accessibilityElement()
        .accessibilityLabel("封面")
        .accessibilityValue(Text(verbatim: "\(Int((part * 100).rounded()))%"))
        .accessibilityAdjustableAction { way in
            part = min(1, max(0, part + (way == .increment ? 0.05 : -0.05)))
            ended()
        }
    }
}
