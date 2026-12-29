import SwiftUI

/// The writing from its first stroke to its last, small: made on a sheet of its own, so that the
/// one being watched is left alone.
@MainActor
final class CoverFrames: ObservableObject {
    /// How many there are: more than lie side by side, for the one under the finger to follow it.
    static let count = 25

    @Published private(set) var images: [UIImage] = []

    func make(_ artwork: Artwork, recording: InkRecording, copybookImage: UIImage?, guides: Bool, copybook: Bool) async {
        guard let made = await ReplayClip.sheet(for: artwork, copybookImage: copybookImage, longest: 300), !Task.isCancelled else { return }
        let stage = WritingStage(renderer: made.renderer, pxPerCM: made.pxPerCM, recording: recording, canGoBack: false)
        // Over in a few seconds of the ink's time, whatever the writing took.
        let duration = stage.player.duration, speed = max(1, duration / 8)
        var images: [UIImage] = []
        for i in 0..<Self.count {
            let clock = duration * Double(i) / Double(Self.count - 1)
            while !stage.seek(to: clock, speed: speed, within: 0.006) {
                // The page goes on meanwhile.
                try? await Task.sleep(for: .milliseconds(8))
                guard !Task.isCancelled else { return }
            }
            guard let image = made.renderer.image(maxSide: 300, guides: guides, copybook: copybook) else { return }
            images.append(image)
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
