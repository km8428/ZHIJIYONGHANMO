import SwiftUI

/// What the desk top is made of.
struct DeskMaterial: Identifiable, Hashable {
    var id: String
    var name: String
    var localizedName: String { localized(name) }
    /// 0 timber, 1 bamboo, 2 stone (see `deskSurface` in Surfaces.metal), 3 painted, 4 concrete,
    /// 5 linen laid over the desk.
    var kind: Float
    var dark: RGB
    var light: RGB
    var plank: Float = 200
    var rings: Float = 5.5
    var sheen: Float = 0.5
    var knots: Float = 0.12
    /// A photograph of the real thing, in the asset catalog, laid in tiles: the desk is this
    /// picture where it has one, and `dark` and `light` only say how deep it is, for what is
    /// lettered on it.
    var picture: String?
    /// How wide one tile of the picture lies, in points.
    static let pictureTile: CGFloat = 900

    /// Pale tops need dark lettering.
    var isLight: Bool { (dark.r + dark.g + dark.b + light.r + light.g + light.b) / 6 > 0.56 }
    /// Colour for lettering that sits straight on the desk.
    var textColor: Color {
        // 墨色: ink on a light desk, and on a dark one the white of paper, not a cream.
        isLight ? Color(red: 0.1, green: 0.1, blue: 0.11) : Color(red: 0.93, green: 0.93, blue: 0.92)
    }
    var textShadow: Color { isLight ? .clear : .black.opacity(0.6) }

    /// Follows the system appearance: a white top by day, charcoal by night.
    static let automaticID = "auto"
    private static let automaticDark = DeskMaterial(id: automaticID, name: "默认", kind: 3,
                                                    dark: RGB(0.105, 0.107, 0.112), light: RGB(0.125, 0.127, 0.132), sheen: 0.3)

    /// Linen that follows the system appearance: undyed flax by day, charcoal by night.
    static let linenID = "linen"
    private static let linenDark = DeskMaterial(id: linenID, name: "亚麻", kind: 5,
                                                dark: RGB(0.185, 0.185, 0.19), light: RGB(0.2, 0.2, 0.205), sheen: 0)
    /// Whether the choice is one thing by day and another by night.
    static func follows(_ id: String) -> Bool { id == automaticID || id == linenID }

    static let presets: [DeskMaterial] = [
        DeskMaterial(id: automaticID, name: "默认", kind: 3, dark: RGB(0.93, 0.93, 0.92), light: RGB(0.955, 0.955, 0.95), sheen: 0.04),
        DeskMaterial(id: "white", name: "纯白", kind: 3, dark: RGB(0.93, 0.93, 0.92), light: RGB(0.955, 0.955, 0.95), sheen: 0.04),
        DeskMaterial(id: "mist", name: "雾灰", kind: 3, dark: RGB(0.74, 0.745, 0.75), light: RGB(0.78, 0.785, 0.79), sheen: 0.06),
        DeskMaterial(id: "black", name: "哑光黑", kind: 3, dark: RGB(0.085, 0.087, 0.092), light: RGB(0.105, 0.107, 0.112), sheen: 0.35),
        DeskMaterial(id: "maple", name: "浅枫木", kind: 0, dark: RGB(0.74, 0.62, 0.46), light: RGB(0.89, 0.80, 0.65),
                     plank: 4000, rings: 3.2, sheen: 0.12, knots: 0, picture: "Desk-maple"),
        DeskMaterial(id: "concrete", name: "水泥", kind: 4, dark: RGB(0.29, 0.29, 0.285), light: RGB(0.45, 0.45, 0.44), sheen: 0.12),
        DeskMaterial(id: "walnut", name: "胡桃木", kind: 0, dark: RGB(0.240, 0.150, 0.100), light: RGB(0.440, 0.300, 0.220),
                     picture: "Desk-walnut"),
        DeskMaterial(id: "rosewood", name: "紫檀", kind: 0, dark: RGB(0.115, 0.038, 0.034), light: RGB(0.335, 0.115, 0.080),
                     plank: 4000, rings: 9, sheen: 0.8, knots: 0, picture: "Desk-rosewood"),
        DeskMaterial(id: "elm", name: "老榆木", kind: 0, dark: RGB(0.300, 0.205, 0.120), light: RGB(0.560, 0.420, 0.270),
                     plank: 250, rings: 3.6, sheen: 0.3, knots: 0.3, picture: "Desk-elm"),
        DeskMaterial(id: "ebony", name: "乌木", kind: 0, dark: RGB(0.036, 0.032, 0.030), light: RGB(0.135, 0.115, 0.100),
                     plank: 320, rings: 7.5, sheen: 0.9, knots: 0.04, picture: "Desk-ebony"),
        DeskMaterial(id: "bamboo", name: "碳化竹", kind: 1, dark: RGB(0.270, 0.170, 0.085), light: RGB(0.520, 0.375, 0.200), sheen: 0.45, picture: "Desk-bamboo"),
        DeskMaterial(id: "slate", name: "青石", kind: 2, dark: RGB(0.105, 0.125, 0.135), light: RGB(0.265, 0.295, 0.305), sheen: 0.3),
        DeskMaterial(id: linenID, name: "亚麻", kind: 5, dark: RGB(0.82, 0.8, 0.76), light: RGB(0.84, 0.82, 0.78), sheen: 0),
        DeskMaterial(id: "linen-grey", name: "亚麻灰", kind: 5, dark: RGB(0.6, 0.605, 0.615), light: RGB(0.62, 0.625, 0.635), sheen: 0),
        DeskMaterial(id: "linen-cream", name: "亚麻奶白", kind: 5, dark: RGB(0.93, 0.915, 0.87), light: RGB(0.945, 0.93, 0.885), sheen: 0),
        DeskMaterial(id: "linen-beige", name: "亚麻米色", kind: 5, dark: RGB(0.79, 0.715, 0.6), light: RGB(0.81, 0.735, 0.62), sheen: 0),
    ]

    static func find(_ id: String, dark: Bool) -> DeskMaterial {
        if id == automaticID, dark { return automaticDark }
        if id == linenID, dark { return linenDark }
        return presets.first { $0.id == id } ?? presets[0]
    }
}

/// The desk the user has chosen, resolved for the current appearance.
@propertyWrapper
struct CurrentDesk: DynamicProperty {
    @AppStorage("deskMaterial") private var id = DeskMaterial.automaticID
    @Environment(\.colorScheme) private var scheme

    var wrappedValue: DeskMaterial { DeskMaterial.find(id, dark: scheme == .dark) }
    var projectedValue: Binding<String> { $id }
}

/// 毛毡的颜色
struct FeltColor: Identifiable, Hashable {
    var id: String
    var name: String
    var rgb: RGB

    /// Follows the system appearance: light grey by day, dark grey by night.
    static let automaticID = "auto"
    private static let light = RGB(0.76, 0.76, 0.75), dark = RGB(0.2, 0.2, 0.21)

    static let presets: [FeltColor] = [
        FeltColor(id: automaticID, name: "自动", rgb: light),
        FeltColor(id: "light", name: "浅灰", rgb: light),
        FeltColor(id: "dark", name: "深灰", rgb: dark),
        FeltColor(id: "slate", name: "青灰", rgb: RGB(0.25, 0.27, 0.30)),
        FeltColor(id: "ink", name: "墨黑", rgb: RGB(0.11, 0.11, 0.12)),
        FeltColor(id: "navy", name: "藏青", rgb: RGB(0.12, 0.17, 0.29)),
        FeltColor(id: "pine", name: "松绿", rgb: RGB(0.14, 0.24, 0.19)),
        FeltColor(id: "camel", name: "驼色", rgb: RGB(0.55, 0.45, 0.33)),
        FeltColor(id: "wine", name: "绛红", rgb: RGB(0.36, 0.12, 0.13)),
        FeltColor(id: "cream", name: "米白", rgb: RGB(0.80, 0.77, 0.70)),
    ]

    static func find(_ id: String, dark: Bool) -> FeltColor {
        if id == automaticID, dark { return FeltColor(id: automaticID, name: "自动", rgb: Self.dark) }
        return presets.first { $0.id == id } ?? presets[0]
    }
}

/// 盘: what a dish on the tray is made of. The inkstone, the water bowl and the dish of seal
/// paste are each one of these, chosen apart.
struct Dish: Identifiable, Hashable {
    var id: String
    var name: String
    /// How far out the ink or water reaches, of the way from the middle to the rim: a little
    /// up the wall from the floor's edge. The paste lies as far.
    var pool: Float
    /// Where the middle of that pool lies from the middle of the dish, in dish radii, right
    /// and down: the dishes were pictured a little from one side, and the hollow of a
    /// thick-rimmed one shows off-centre.
    var well = SIMD2<Float>(0, 0)

    /// A picture of it from above, lit from the upper left, its rim at the picture's edge
    /// (see design/desk-dishes).
    var picture: String { "Dish-\(id)" }

    static let standard = Dish(id: "ivory", name: "象牙白瓷", pool: 0.74)
    static let presets: [Dish] = [
        standard,
        Dish(id: "crackle", name: "开片青瓷", pool: 0.78),
        Dish(id: "tenmoku", name: "天目釉", pool: 0.80),
        Dish(id: "zisha", name: "紫砂", pool: 0.84),
        Dish(id: "bluestone", name: "青黑石", pool: 0.81, well: SIMD2(0.025, 0.02)),
        Dish(id: "bamboo", name: "青花竹纹瓷", pool: 0.78),
        Dish(id: "ru", name: "汝窑天青", pool: 0.78),
        Dish(id: "persimmon", name: "柿红釉", pool: 0.79),
        Dish(id: "jun", name: "钧瓷窑变", pool: 0.82),
        Dish(id: "longquan", name: "龙泉梅子青", pool: 0.78),
        Dish(id: "hare", name: "银兔毫", pool: 0.86),
        Dish(id: "shino", name: "志野釉", pool: 0.78),
        Dish(id: "jade", name: "羊脂白玉", pool: 0.84),
        Dish(id: "taohe", name: "洮河青石", pool: 0.81, well: SIMD2(0.025, 0.02)),
        Dish(id: "duanni", name: "黄金段泥", pool: 0.82),
        Dish(id: "plum", name: "釉彩红梅", pool: 0.82),
        Dish(id: "landscape", name: "青花山水", pool: 0.82),
        Dish(id: "goldfish", name: "描金游鱼", pool: 0.82),
    ]

    static func find(_ id: String) -> Dish { presets.first { $0.id == id } ?? standard }

    /// The three dishes on the tray.
    enum Place: String, CaseIterable, Identifiable {
        case ink, water, paste
        var id: String { rawValue }
        /// Where the choice for it is kept.
        var key: String { "dish.\(rawValue)" }
        /// What it is until one is chosen.
        var standard: String {
            switch self {
            case .ink: "crackle"
            case .water: "jade"
            case .paste: "persimmon"
            }
        }
        var name: LocalizedStringKey {
            switch self {
            case .ink: "墨盘"
            case .water: "清水盘"
            case .paste: "印泥盘"
            }
        }
    }
}

/// A dish seen from above, empty.
struct DishPicture: View {
    let dish: Dish

    var body: some View {
        Image(dish.picture).resizable().interpolation(.high)
            .aspectRatio(1, contentMode: .fit)
            .clipShape(Circle())
    }
}
