import SwiftUI
import UIKit

/// One of the app's own icons, `size` points on a side: the drawing takes about four fifths of
/// that. It is carved into what it lies on: a tray or the desk, where those are named, and
/// otherwise a ground as light or dark as the colour scheme about it.
struct IconView: View {
    let icon: Icon
    var size: CGFloat
    /// What it is carved into, where that is not simply what the colour scheme gives.
    var ground: IconGround?
    /// It lies on something filled in the colour of the text: dark where the scheme is light.
    var inverted = false

    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    init(_ icon: Icon, size: CGFloat = 24, carved ground: IconGround? = nil, inverted: Bool = false) {
        self.icon = icon
        self.size = size
        self.ground = ground
        self.inverted = inverted
    }

    var body: some View {
        Image(uiImage: IconStore.carved(icon, size: size, on: ground ?? ((scheme == .dark) != inverted ? .dark : .glass), scale: scale))
            // A carving takes no colour: one out of use is fainter instead.
            .opacity(enabled ? 1 : 0.35)
            .accessibilityHidden(true)
    }
}

/// The face of a button cut into a tray: a round well, and the icon carved in the bottom of it.
struct CarvedButton: View {
    let icon: Icon
    /// Across the well.
    var size: CGFloat = 34
    let ground: IconGround
    /// How round the well is: a half is a circle, less a tile.
    var corner: CGFloat = 0.5
    /// The icon's size in it, as a share of the well's.
    var fill: CGFloat = 0.62
    /// What the well is cut in, where it is cut shallower than the icon in it.
    var seat: IconGround?

    @Environment(\.displayScale) private var scale

    /// In the bottom of the well the icon is cut a little bolder: on a dark ground, where a
    /// carving has only its lit lip to be read by, that lip is brighter.
    private var inWell: IconGround {
        var ground = ground
        ground.lip = max(ground.lip, 0.55)
        return ground
    }

    var body: some View {
        ZStack {
            Image(uiImage: IconStore.well(size: size, on: seat ?? ground, corner: corner, scale: scale))
            IconView(icon, size: (size * fill).rounded(), carved: inWell)
        }
        .accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    /// Whether an icon is a button of a navigation bar, and not a row of a menu.
    @Entry var onBar = false
}

/// A bar's button: its icon alone, marked as being on the bar.
struct BarLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        // The title stays, unseen, as what the button is called.
        Label { configuration.title } icon: { configuration.icon.environment(\.onBar, true) }
            .labelStyle(.iconOnly)
    }
}

extension View {
    /// For a system bar's button on the desk. The bar keeps the picture it first made of an
    /// icon, so one for a dark desk would stay when a light one is chosen: it is made anew.
    func onDeskBar(_ desk: DeskMaterial) -> some View { onBar(over: desk.isLight ? .light : .dark) }

    /// The same, over something else that is light or dark.
    func onBar(over scheme: ColorScheme) -> some View { environment(\.colorScheme, scheme).id(scheme) }

    /// The rows of a menu that hangs from a bar's button: they are rows, with their titles, and
    /// not more of the bar's buttons.
    func menuRows() -> some View {
        labelStyle(.titleAndIcon).environment(\.onBar, false)
    }
}

/// An icon where a picture is all that is shown of a view: a menu's row, a toolbar's button.
struct CarvedIcon: View {
    let icon: Hanmo.Icon
    var size: CGFloat = 24

    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.onBar) private var onBar

    var body: some View {
        // On a bar's greyed glass the cut is shallower, and shows its shading; in a menu it is
        // read beside black text, and is as dark.
        // One out of use is fainter in the picture itself: a system bar takes that and no opacity.
        Image(uiImage: IconStore.carved(icon, size: size, on: scheme == .dark ? .dark : onBar ? .glass : .menu, scale: scale, faint: !enabled))
    }
}

extension Label where Title == Text, Icon == CarvedIcon {
    init(_ title: LocalizedStringKey, icon: Hanmo.Icon, size: CGFloat = 24) {
        self.init { Text(title) } icon: { CarvedIcon(icon: icon, size: size) }
    }

    init(verbatim title: String, icon: Hanmo.Icon, size: CGFloat = 24) {
        self.init { Text(verbatim: title) } icon: { CarvedIcon(icon: icon, size: size) }
    }
}

/// The app's name in the brush's hand, carved into the felt.
struct Wordmark: View {
    var height: CGFloat
    /// Whether the felt is light.
    let light: Bool
    @Environment(\.displayScale) private var scale

    /// Where its outlines lie in their own measure, with a little round them for the lit lip.
    static let box = HeroGlyphs.paths(HeroGlyphs.han.outlines)
        .reduce(CGRect.null) { $0.union($1.boundingBoxOfPath) }.insetBy(dx: -0.1, dy: -0.1)

    var body: some View {
        let width = (height * Self.box.width / Self.box.height).rounded()
        Image(uiImage: IconStore.wordmark(width: width, on: light ? .feltLight : .feltDark, scale: scale))
            .frame(width: width, height: height)
            .accessibilityElement()
            .accessibilityLabel(Text(verbatim: "翰墨"))
            .accessibilityAddTraits(.isHeader)
    }
}

/// The icons as pictures, drawn once each.
enum IconStore {
    private static let cache = NSCache<NSString, UIImage>()

    /// The icon's shape, to be tinted.
    static func flat(_ icon: Icon, size: CGFloat, scale: CGFloat) -> UIImage {
        picture("\(icon.rawValue)-\(size)-\(scale)") {
            IconArt.mask(icon, pixels: Int((size * scale).rounded()))
                .map { UIImage(cgImage: $0, scale: scale, orientation: .up).withRenderingMode(.alwaysTemplate) }
        }
    }

    /// The icon carved into a surface.
    static func carved(_ icon: Icon, size: CGFloat, on ground: IconGround, scale: CGFloat, faint: Bool = false) -> UIImage {
        if faint {
            let whole = carved(icon, size: size, on: ground, scale: scale)
            return picture("faint-\(icon.rawValue)-\(size)-\(scale)-\(ground.hollow)-\(ground.lip)-\(ground.pale)-\(ground.depth)-\(ground.bevel)-\(ground.shade)") {
                let format = UIGraphicsImageRendererFormat()
                format.scale = scale
                format.opaque = false
                return UIGraphicsImageRenderer(size: whole.size, format: format)
                    .image { _ in whole.draw(at: .zero, blendMode: .normal, alpha: 0.35) }
                    .withRenderingMode(.alwaysOriginal)
            }
        }
        return picture("\(icon.rawValue)-\(size)-\(scale)-\(ground.hollow)-\(ground.lip)-\(ground.pale)-\(ground.depth)-\(ground.bevel)-\(ground.shade)") {
            let pixels = Int((size * scale).rounded())
            guard let cut = IconArt.engraved(icon, pixels: pixels, on: ground) else { return nil }
            let image = UIImage(cgImage: cut, scale: scale, orientation: .up)
            return image.withRenderingMode(.alwaysOriginal)
        }
    }

    /// 翰墨, as the welcome page has it, carved into a surface: a square picture `width` across.
    static func wordmark(width: CGFloat, on ground: IconGround, scale: CGFloat) -> UIImage {
        picture("wordmark-\(width)-\(scale)-\(ground.hollow)-\(ground.lip)-\(ground.pale)-\(ground.depth)-\(ground.shade)") {
            IconArt.engraved(HeroGlyphs.paths(HeroGlyphs.han.outlines), box: Wordmark.box, pixels: Int((width * scale).rounded()), on: ground)
                .map { UIImage(cgImage: $0, scale: scale, orientation: .up).withRenderingMode(.alwaysOriginal) }
        }
    }

    /// A round well in a surface, for a button to sit in.
    static func well(size: CGFloat, on ground: IconGround, corner: CGFloat = 0.5, scale: CGFloat) -> UIImage {
        picture("well-\(size)-\(scale)-\(ground.hollow)-\(ground.lip)-\(ground.pale)-\(corner)") {
            IconArt.well(pixels: Int((size * scale).rounded()), on: ground, corner: corner)
                .map { UIImage(cgImage: $0, scale: scale, orientation: .up).withRenderingMode(.alwaysOriginal) }
        }
    }

    private static func picture(_ key: String, _ draw: () -> UIImage?) -> UIImage {
        if let image = cache.object(forKey: key as NSString) { return image }
        guard let image = draw() else { return UIImage() }
        cache.setObject(image, forKey: key as NSString)
        return image
    }
}
