import SwiftUI

/// A sheet being changed for a new one: the old one is torn off by its top left corner, curling
/// over and down as a page of a pad does, and the new one lies under it.
struct PaperSwap: Identifiable {
    let id = UUID()
    /// The old sheet as it was, and where it lay, in global coordinates.
    let old: UIImage
    let from: CGRect
    /// The colour of its back.
    let tint: RGB
    /// When it starts to come away: nil until the new sheet is down.
    var start: Date?

    static let takes = 0.8

    /// Asked once each time the app is started: after that a new sheet is laid at a tap.
    @MainActor static var confirmed = false
}

struct PaperSwapOverlay: View {
    let swap: PaperSwap

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            let sheet = swap.from.offsetBy(dx: -origin.x, dy: -origin.y)
            TimelineView(.animation) { context in
                let t = swap.start.map { min(1, max(0, context.date.timeIntervalSince($0) / PaperSwap.takes)) } ?? 0
                let turn = PageTurn(t: t, sheet: sheet, screen: geo.size)
                Rectangle()
                    .fill(.white)
                    .colorEffect(ShaderLibrary.sheetTurn(
                        .float4(sheet.minX, sheet.minY, sheet.width, sheet.height),
                        .float2(turn.across.dx, turn.across.dy), .float(turn.fold), .float(turn.radius),
                        .float3(swap.tint.r, swap.tint.g, swap.tint.b), .image(Image(uiImage: swap.old))))
            }
        }
        .ignoresSafeArea()
        // Nothing gets written while the sheets change.
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }
}

/// How far the page has turned: the crease runs square to `across`, `fold` from the top left
/// corner, and the paper goes over it round a cylinder of `radius`.
private struct PageTurn {
    let across: CGVector
    let fold: CGFloat
    let radius: CGFloat

    init(t: Double, sheet: CGRect, screen: CGSize) {
        func across(_ degrees: Double) -> CGVector {
            CGVector(dx: cos(degrees * .pi / 180), dy: sin(degrees * .pi / 180))
        }
        // Up by the corner first, then down the sheet, a little to the right.
        let last = 84.0
        let eased = 1 - (1 - t) * (1 - t)
        self.across = across(60 + (last - 60) * eased)
        let full = min(60, max(16, min(sheet.width, sheet.height) * 0.11))
        // Far enough for all of it to have gone over the bottom edge of the screen.
        let end = across(last)
        let extent = end.dx * sheet.width + end.dy * sheet.height
        let reach = end.dx * max(0, screen.width - sheet.minX) + end.dy * max(0, screen.height - sheet.minY)
        fold = CGFloat(pow(t, 1.6)) * (extent + reach + .pi * full) / 2
        radius = max(0.5, full * (1 - exp(-fold / (full * 1.5))))
    }
}
