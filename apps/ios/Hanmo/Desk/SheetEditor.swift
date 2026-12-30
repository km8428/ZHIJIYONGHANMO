import Metal
import SwiftUI
import UIKit

// MARK: - Pictures of a blank sheet

/// Draws blank sheets with the paper renderer itself, so the preview is the paper as it will be
/// laid. One renderer each for the large preview and for the small pictures of 常用纸样, so the
/// two do not keep resizing each other's textures.
@MainActor
final class SheetPictures {
    static let preview = SheetPictures()
    static let thumbnails = SheetPictures(cached: true)

    private var renderer: PaperRenderer?
    private var made: (w: Int, h: Int, detail: Float)?
    private let cached: Bool
    private var cache: [SheetSpec: UIImage] = [:]

    private init(cached: Bool = false) {
        self.cached = cached
    }

    func cachedPicture(_ spec: SheetSpec) -> UIImage? {
        cached ? cache[spec] : nil
    }

    /// The sheet with its guides, `longSide` pixels along its longer side.
    func picture(_ spec: SheetSpec, decor: Decor? = nil, diamond: Bool = false, longSide: Int) -> UIImage? {
        // A sheet's own decoration unless another is given (a couplet's).
        let overrideDecor = decor
        let resolvedDecor = overrideDecor ?? spec.decor
        if cached, overrideDecor == nil, !diamond, let kept = cache[spec] { return kept }
        if renderer == nil, let device = MTLCreateSystemDefaultDevice() { renderer = PaperRenderer(device: device) }
        guard let renderer, spec.widthCM > 0, spec.heightCM > 0 else { return nil }
        // The paper is simulated small and its detail drawn at the size asked for.
        let simSide = min(560, max(64, longSide))
        let k = Double(simSide) / max(spec.widthCM, spec.heightCM)
        let w = max(8, Int((spec.widthCM * k).rounded())), h = max(8, Int((spec.heightCM * k).rounded()))
        let detail = Float(max(1, Double(longSide) / Double(simSide)))
        let paperChanged = renderer.paper.id != spec.paperID
        renderer.paper = spec.paper
        if made?.w != w || made?.h != h || made?.detail != detail {
            // Lays fresh paper too.
            renderer.resize(width: w, height: h, detail: detail)
            made = (w, h, detail)
        } else if paperChanged {
            renderer.regeneratePaper()
        }
        renderer.pxPerCM = Float(k)
        renderer.guide = spec.guide
        renderer.setDecorImage(resolvedDecor.flatMap {
            DecorPainter.image($0, widthCM: spec.widthCM, heightCM: spec.heightCM,
                               layout: spec.guide.layout(widthCM: spec.widthCM, heightCM: spec.heightCM), longSide: longSide,
                               diamond: diamond)
        })
        renderer.diamond = diamond
        let image = renderer.image(maxSide: longSide)
        if cached, overrideDecor == nil, !diamond, let image { cache[spec] = image }
        return image
    }
}

// MARK: - The editor

/// 铺一张纸: the sheet drawn large on the desk, and everything about it beside. Used to lay a
/// new sheet from the gallery and to change the sheet on the desk.
struct SheetEditor: View {
    enum MobileTab: String, CaseIterable, Identifiable {
        case presets, paper, size, guide, decor
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .presets: "常用"
            case .paper: "纸质"
            case .size: "尺寸"
            case .guide: "格子"
            case .decor: "装饰"
            }
        }
    }

    enum SizeAxis: Hashable { case width, height }

    @Binding var spec: SheetSpec
    @EnvironmentObject private var store: ArtworkStore
    /// Width over height while 锁定比例 is on.
    @State private var ratio: Double?
    @State private var naming = false
    @State private var newName = ""
    @State private var renaming: SheetPreset?
    @State private var renamed = ""
    @State private var sizeAxis: SizeAxis = .width
    @State private var mobileTab: MobileTab = {
        #if DEBUG
        if let raw = UserDefaults.standard.string(forKey: "shotSheetTab"),
           let tab = MobileTab(rawValue: raw) {
            return tab
        }
        #endif
        return .paper
    }()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geo in
            if geo.size.width >= 700 {
                HStack(spacing: 0) {
                    SheetPreview(spec: $spec, ratio: ratio)
                    Divider()
                    inspector.frame(width: 384)
                }
            } else {
                EditorDeck(tabs: MobileTab.allCases, tab: $mobileTab, title: \.title) { inset in
                    SheetPreview(spec: $spec, ratio: ratio, inset: inset)
                } tray: { tab in
                    mobileTray(tab, decorHeight: MobileDecorTray.height(in: geo.size))
                }
            }
        }
        .alert("存为常用", isPresented: $naming) {
            TextField("名称", text: $newName)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let name = newName.trimmingCharacters(in: .whitespaces)
                store.savePreset(name: name.isEmpty ? defaultName : name, spec: spec)
            }
        } message: {
            Text("纸质、尺寸和格子一起存下来，下次一点就铺好。")
        }
        .alert("重命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("名称", text: $renamed)
            Button("取消", role: .cancel) {}
            Button("好") {
                let name = renamed.trimmingCharacters(in: .whitespaces)
                if let renaming, !name.isEmpty { store.renamePreset(renaming.id, to: name) }
            }
        }
    }

    private var defaultName: String {
        String(localized: "\(spec.guide.style == .none ? spec.paper.localizedName : spec.guide.style.localizedName) \(cm(spec.widthCM))×\(cm(spec.heightCM))")
    }

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                presetsSection
                paperSection
                sizeSection
                guideSection
                // A plain sheet is mostly for practice: its decoration is there, folded away.
                DecorSection(decor: $spec.decor, paperID: spec.paperID, sample: spec, startsOpen: false)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - Mobile Control Deck (Procreate Studio HUD × Hanmo Materiality)

    @ViewBuilder
    private func mobileTray(_ tab: MobileTab, decorHeight: CGFloat) -> some View {
        switch tab {
        case .presets: mobilePresetsTray
        case .paper: MobilePaperTray(paperID: $spec.paperID)
        case .size: mobileSizeTray
        case .guide: mobileGuideContent
        case .decor: MobileDecorTray(decor: $spec.decor, paperID: spec.paperID, sample: spec, height: decorHeight)
        }
    }

    private func applyPreset(_ preset: SheetPreset) {
        spec = preset.spec
        if ratio != nil, spec.heightCM > 0 {
            ratio = spec.widthCM / spec.heightCM
        }
    }

    private var mobilePresetsTray: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(SheetPreset.builtIn) { preset in
                    MobilePresetCard(preset: preset, selected: preset.spec == spec) {
                        withAnimation(.snappy(duration: 0.22)) { applyPreset(preset) }
                    }
                }
                ForEach(store.presets) { preset in
                    MobilePresetCard(preset: preset, selected: preset.spec == spec) {
                        withAnimation(.snappy(duration: 0.22)) { applyPreset(preset) }
                    }
                    .contextMenu {
                        Button {
                            renamed = preset.name
                            renaming = preset
                        } label: { Label("重命名", icon: .pencil) }
                        Button {
                            store.deletePreset(preset.id)
                        } label: { Label("删除", icon: .trash) }
                    }
                }
                Button {
                    newName = ""
                    naming = true
                } label: {
                    VStack(spacing: 8) {
                        ZStack {
                            Circle()
                                .fill(Color.primary.opacity(0.08))
                                .frame(width: 40, height: 40)
                            IconView(.plus, size: 18)
                        }
                        Text("存为常用")
                            .font(.system(size: 13.5, weight: .medium))
                    }
                    .foregroundStyle(Color.primary.opacity(0.75))
                    .frame(width: 108, height: 158)
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.22), style: StrokeStyle(lineWidth: 1.25, dash: [5, 4]))
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
        }
    }

    private var mobileSizeTray: some View {
        let activeValue = Binding<Double>(
            get: { sizeAxis == .width ? spec.widthCM : spec.heightCM },
            set: { if sizeAxis == .width { setWidth($0) } else { setHeight($0) } }
        )
        return VStack(spacing: 18) {
            // Compact format preset pills (Hanmo ChoiceChip materiality + mini aspect ratio icon).
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(PaperSize.presets) { size in
                        let isSelected = size.widthCM == spec.widthCM && size.heightCM == spec.heightCM
                        MobileSizeChip(size: size, selected: isSelected) {
                            withAnimation(.snappy(duration: 0.22)) {
                                spec.widthCM = size.widthCM
                                spec.heightCM = size.heightCM
                                if ratio != nil { ratio = size.widthCM / size.heightCM }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
            }

            // Procreate Crop & Resize pattern: [宽] — [🔗] — [高] + [⇄]
            HStack(spacing: 10) {
                sizeAxisWell(title: "宽", value: spec.widthCM, active: sizeAxis == .width) {
                    withAnimation(.snappy(duration: 0.18)) { sizeAxis = .width }
                }

                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        ratio = ratio == nil ? (spec.heightCM > 0 ? spec.widthCM / spec.heightCM : nil) : nil
                    }
                } label: {
                    IconView(ratio == nil ? .lockOpen : .lock, size: 16)
                        .foregroundStyle(ratio != nil ? Color(.systemBackground) : Color.primary.opacity(0.68))
                        .frame(width: 44, height: 44)
                        .background(
                            Circle().fill(ratio != nil ? Color.primary.opacity(0.88) : Color.primary.opacity(0.08))
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("锁定比例")
                .accessibilityAddTraits(ratio != nil ? .isSelected : [])

                sizeAxisWell(title: "高", value: spec.heightCM, active: sizeAxis == .height) {
                    withAnimation(.snappy(duration: 0.18)) { sizeAxis = .height }
                }

                Button {
                    withAnimation(.snappy(duration: 0.24)) {
                        (spec.widthCM, spec.heightCM) = (spec.heightCM, spec.widthCM)
                        if let r = ratio, r > 0 { ratio = 1 / r }
                    }
                } label: {
                    IconView(.swap, size: 16)
                        .foregroundStyle(.primary.opacity(0.75))
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("横竖互换")
            }
            .padding(.horizontal, 16)

            // Hanmo's signature PanelSlider for 1-thumb scrubbing of the active axis.
            PanelSlider(
                title: sizeAxis == .width ? "宽度" : "高度",
                value: activeValue,
                range: SheetSpec.sizeRange,
                reading: String(localized: "\(cm(activeValue.wrappedValue)) 厘米"),
                step: 1
            )
            .padding(.horizontal, 16)
        }
    }

    private func sizeAxisWell(title: LocalizedStringKey, value: Double, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            // The name over the number: side by side they only fit where the name is one character.
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: 11, weight: .medium, design: .serif))
                    .foregroundStyle(active ? Color.primary : Color.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(cm(value))
                        .font(.system(size: 19, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .contentTransition(.numericText())
                    Text("cm")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 48)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(active ? Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08) : Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(active ? Color.primary.opacity(0.55) : Color.clear, lineWidth: 1.25)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var mobileGuideContent: some View {
        let layout = spec.guide.layout(widthCM: spec.widthCM, heightCM: spec.heightCM)
        let displayedRows = layout?.rows ?? spec.guide.rows
        let colsBinding = Binding<Double>(
            get: { Double(spec.guide.cols) },
            set: { spec.guide.cols = Int($0.rounded()) }
        )
        let rowsBinding = Binding<Double>(
            get: { Double(displayedRows) },
            set: { spec.guide.rows = Int($0.rounded()); spec.guide.autoRows = false }
        )
        let marginBinding = Binding<Double>(
            get: { (spec.guide.margin * 100).rounded() },
            set: { spec.guide.margin = $0 / 100 }
        )

        return VStack(spacing: 14) {
            // All 6 guide styles visible at once — generous tap height matching Hanmo SwatchGrid.
            MobileGuideRow(style: $spec.guide.style)

            if spec.guide.style != .none {
                // Quiet status + comfortable inline 正方格 / 行数随纸张 toggles.
                HStack(spacing: 6) {
                    Text(verbatim: guideSummary)
                        .font(.system(size: 12.5, design: .serif).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    if spec.guide.fit == .square {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                spec.guide.autoRows.toggle()
                            }
                        } label: {
                            Text("行数随纸张")
                                .font(.system(size: 12.5, weight: spec.guide.autoRows ? .semibold : .medium))
                                .foregroundStyle(spec.guide.autoRows ? Color(.systemBackground) : Color.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .padding(.horizontal, 11)
                                .frame(height: 34)
                                .background(
                                    Capsule().fill(spec.guide.autoRows ? Color.primary.opacity(0.88) : Color.primary.opacity(0.08))
                                )
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(spec.guide.autoRows ? .isSelected : [])
                    }
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            spec.guide.fit = spec.guide.fit == .square ? .stretch : .square
                        }
                    } label: {
                        Text("正方格")
                            .font(.system(size: 12.5, weight: spec.guide.fit == .square ? .semibold : .medium))
                            .foregroundStyle(spec.guide.fit == .square ? Color(.systemBackground) : Color.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .padding(.horizontal, 12)
                            .frame(height: 34)
                            .background(
                                Capsule().fill(spec.guide.fit == .square ? Color.primary.opacity(0.88) : Color.primary.opacity(0.08))
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(spec.guide.fit == .square ? .isSelected : [])
                }
                .padding(.horizontal, 16)

                // Procreate Drawing Guide pattern: airy 2×2 Hanmo PanelSliders.
                VStack(spacing: 16) {
                    HStack(spacing: 18) {
                        PanelSlider(
                            title: "列数",
                            value: colsBinding,
                            range: Double(GuideConfig.countRange.lowerBound)...Double(GuideConfig.countRange.upperBound),
                            reading: "\(spec.guide.cols)",
                            step: 1
                        )
                        PanelSlider(
                            title: "行数",
                            value: rowsBinding,
                            range: Double(GuideConfig.countRange.lowerBound)...Double(GuideConfig.countRange.upperBound),
                            reading: "\(displayedRows)",
                            step: 1
                        )
                        .opacity(spec.guide.fit == .square && spec.guide.autoRows ? 0.65 : 1)
                    }
                    HStack(spacing: 18) {
                        PanelSlider(
                            title: "留白",
                            value: marginBinding,
                            range: GuideConfig.marginRange.lowerBound * 100...GuideConfig.marginRange.upperBound * 100,
                            reading: "\(Int((spec.guide.margin * 100).rounded()))%",
                            step: 1
                        )
                        PanelSlider(
                            title: "格间距",
                            value: $spec.guide.gap,
                            range: GuideConfig.gapRange,
                            reading: String(localized: "\(cm(spec.guide.gap)) 厘米"),
                            step: 0.5
                        )
                    }
                }
                .padding(.horizontal, 16)
            } else {
                Text("选择一种格型以显示辅助线")
                    .font(.system(size: 13.5, design: .serif))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 36)
            }
        }
    }

    // MARK: 常用

    private var presetsSection: some View {
        EditorSection(title: "常用") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(SheetPreset.builtIn) { preset in
                        PresetCard(preset: preset, selected: preset.spec == spec) { applyPreset(preset) }
                    }
                    ForEach(store.presets) { preset in
                        PresetCard(preset: preset, selected: preset.spec == spec) { applyPreset(preset) }
                            .contextMenu {
                                Button {
                                    renamed = preset.name
                                    renaming = preset
                                } label: { Label("重命名", icon: .pencil) }
                                Button {
                                    store.deletePreset(preset.id)
                                } label: { Label("删除", icon: .trash) }
                            }
                    }
                    Button {
                        newName = ""
                        naming = true
                    } label: {
                        VStack(spacing: 6) {
                            IconView(.plus, size: 23)
                            Text("存为常用").font(.system(size: 13, weight: .medium))
                        }
                        .foregroundStyle(Color.accentInk)
                        .frame(width: 104, height: 124)
                        .background(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentInk.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
                    }
                    .buttonStyle(.plain)
                }
                .padding(2)
            }
        }
    }

    // MARK: 纸质

    private var paperSection: some View {
        EditorSection(title: "纸质", summary: spec.paper.localizedDetail) {
            PaperRow(paperID: $spec.paperID)
        }
    }

    // MARK: 尺寸

    private var sizeSection: some View {
        EditorSection(title: "尺寸", summary: String(localized: "\(cm(spec.widthCM)) × \(cm(spec.heightCM)) 厘米")) {
            FlowChips(items: PaperSize.presets) { size in
                EditorChip(title: LocalizedStringKey(size.name), selected: size.widthCM == spec.widthCM && size.heightCM == spec.heightCM) {
                    spec.widthCM = size.widthCM
                    spec.heightCM = size.heightCM
                    if ratio != nil { ratio = size.widthCM / size.heightCM }
                }
            }
            HStack(spacing: 8) {
                ScrubField(label: "宽", value: Binding(get: { spec.widthCM }, set: { setWidth($0) }),
                           range: SheetSpec.sizeRange, step: 1, unit: "cm")
                ScrubField(label: "高", value: Binding(get: { spec.heightCM }, set: { setHeight($0) }),
                           range: SheetSpec.sizeRange, step: 1, unit: "cm")
            }
            HStack(spacing: 6) {
                EditorChip(title: "横竖互换", icon: .swap, selected: false) {
                    (spec.widthCM, spec.heightCM) = (spec.heightCM, spec.widthCM)
                    if let r = ratio { ratio = 1 / r }
                }
                EditorChip(title: "锁定比例", icon: ratio == nil ? .lockOpen : .lock, selected: ratio != nil) {
                    ratio = ratio == nil ? spec.widthCM / spec.heightCM : nil
                }
            }
        }
    }

    private func setWidth(_ w: Double) {
        spec.widthCM = w
        if let ratio { spec.heightCM = clampSize((w / ratio).rounded()) }
    }

    private func setHeight(_ h: Double) {
        spec.heightCM = h
        if let ratio { spec.widthCM = clampSize((h * ratio).rounded()) }
    }

    // MARK: 格子

    private var guideSummary: String {
        guard spec.guide.style != .none else { return "" }
        guard let l = spec.guide.layout(widthCM: spec.widthCM, heightCM: spec.heightCM) else { return String(localized: "格子太小了") }
        let size = spec.guide.fit == .square ? String(localized: "\(cm(l.cellCM.x)) 厘米见方")
                                             : "\(cm(l.cellCM.x)) × \(cm(l.cellCM.y)) cm"
        return String(localized: "\(l.cols) × \(l.rows) 格 · \(size)")
    }

    private var guideSection: some View {
        let layout = spec.guide.layout(widthCM: spec.widthCM, heightCM: spec.heightCM)
        return EditorSection(title: "格子", summary: guideSummary) {
            FlowChips(items: GuideStyle.allCases) { style in
                EditorChip(title: LocalizedStringKey(style.name), selected: spec.guide.style == style, icon: { GuideIcon(style: style) }) {
                    spec.guide.style = style
                }
            }
            if spec.guide.style != .none {
                HStack(spacing: 8) {
                    Picker("排法", selection: $spec.guide.fit) {
                        ForEach(GuideFit.allCases) { Text(LocalizedStringKey($0.name)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 220)
                    if spec.guide.fit == .square {
                        EditorChip(title: "行数随纸张", selected: spec.guide.autoRows) { spec.guide.autoRows.toggle() }
                    }
                }
                GridPicker(cols: layout?.cols ?? spec.guide.cols, rows: layout?.rows ?? spec.guide.rows) { c, r in
                    spec.guide.cols = c
                    spec.guide.rows = r
                    spec.guide.autoRows = false
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ScrubField(label: "列", value: Binding(get: { Double(spec.guide.cols) }, set: { spec.guide.cols = Int($0) }),
                               range: Double(GuideConfig.countRange.lowerBound)...Double(GuideConfig.countRange.upperBound), step: 1)
                    ScrubField(label: "行", value: Binding(get: { Double(layout?.rows ?? spec.guide.rows) },
                                                          set: { spec.guide.rows = Int($0); spec.guide.autoRows = false }),
                               range: Double(GuideConfig.countRange.lowerBound)...Double(GuideConfig.countRange.upperBound), step: 1)
                    ScrubField(label: "留白", value: Binding(get: { (spec.guide.margin * 100).rounded() }, set: { spec.guide.margin = $0 / 100 }),
                               range: GuideConfig.marginRange.lowerBound * 100...GuideConfig.marginRange.upperBound * 100, step: 1, unit: "%")
                    ScrubField(label: "格间距", value: $spec.guide.gap, range: GuideConfig.gapRange, step: 0.5, unit: "cm")
                }
                Text("数字可以直接输入，也可以按住左右拖。在小网格上按住划过，选出几列几行。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private func clampSize(_ v: Double) -> Double { min(SheetSpec.sizeRange.upperBound, max(SheetSpec.sizeRange.lowerBound, v)) }

/// Centimetres as the editor shows them: whole numbers bare, others to a tenth.
func cm(_ v: Double) -> String {
    let r = (v * 10).rounded() / 10
    return r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)
}

extension Color {
    /// 朱砂, for what is chosen.
    static let accentInk = Color(red: 0.74, green: 0.2, blue: 0.12)
}

extension SheetSpec {
    init(_ work: Artwork) {
        self.init(paperID: work.paperID, widthCM: work.widthCM, heightCM: work.heightCM, guide: work.guide, decor: work.decor)
    }
}

extension SheetPreset {
    /// Ones that come with the app, ahead of the user's own.
    static let builtIn: [SheetPreset] = [
        SheetPreset(id: UUID(uuidString: "5E5E0001-0000-4000-8000-000000000001")!, name: "米字练习",
                    spec: SheetSpec(paperID: "sheng", widthCM: 46, heightCM: 34,
                                    guide: GuideConfig(style: .mi, rows: 4, cols: 6, fit: .square, autoRows: true))),
        SheetPreset(id: UUID(uuidString: "5E5E0001-0000-4000-8000-000000000002")!, name: "小楷方格",
                    spec: SheetSpec(paperID: "shu", widthCM: 34, heightCM: 46,
                                    guide: GuideConfig(style: .grid, rows: 12, cols: 10, margin: 0.07, fit: .square, autoRows: true))),
        SheetPreset(id: UUID(uuidString: "5E5E0001-0000-4000-8000-000000000003")!, name: "九宫斗方",
                    spec: SheetSpec(paperID: "banshu", widthCM: 50, heightCM: 50,
                                    guide: GuideConfig(style: .jiugong, rows: 3, cols: 3, margin: 0.08, gap: 1))),
        SheetPreset(id: UUID(uuidString: "5E5E0001-0000-4000-8000-000000000004")!, name: "回宫条幅",
                    spec: SheetSpec(paperID: "sheng", widthCM: 34, heightCM: 100,
                                    guide: GuideConfig(style: .huigong, rows: 6, cols: 2, fit: .square, autoRows: true))),
    ]
}

// MARK: - Preview

/// The sheet lying on the desk, with its measurements. Its bottom right corner can be dragged
/// to change the size.
private struct SheetPreview: View {
    @Binding var spec: SheetSpec
    let ratio: Double?
    var inset = EdgeInsets()
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var shown: SheetSpec?
    /// While the corner is dragged: the size it started at and the scale it is drawn at.
    @State private var drag: (w: Double, h: Double, scale: CGFloat)?

    private struct Key: Equatable {
        var spec: SheetSpec
        var side: Int
    }

    var body: some View {
        GeometryReader { geo in
            let safeW = max(0.1, spec.widthCM), safeH = max(0.1, spec.heightCM)
            let stageWidth = max(120, geo.size.width - inset.trailing)
            let stageHeight = max(80, geo.size.height - inset.bottom)
            let pad: CGFloat = min(stageWidth < 500 ? 40 : 60, max(12, stageHeight * 0.2))
            let fit: CGFloat = min((stageWidth - 2 * pad) / CGFloat(safeW), (stageHeight - 2 * pad) / CGFloat(safeH))
            let scale = max(0.1, drag?.scale ?? fit)
            let size = CGSize(width: safeW * scale, height: safeH * scale)
            let center = CGPoint(x: stageWidth / 2, y: stageHeight / 2)
            let frame = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
            // Keep render resolution stable across transient deck height changes on tab switches,
            // and quantized in 160px steps so dragging does not resize Metal textures every point.
            let refHeight = inset.bottom > 0 ? max(120, geo.size.height - 260) : stageHeight
            let refFit: CGFloat = min((stageWidth - 2 * pad) / CGFloat(safeW), (refHeight - 2 * pad) / CGFloat(safeH))
            let refScale = max(0.1, drag?.scale ?? refFit)
            let side = min(1600, max(320, Int((max(safeW, safeH) * refScale * displayScale / 160).rounded(.up)) * 160))
            ZStack {
                WoodSurface()
                Group {
                    if let image {
                        Image(uiImage: image).resizable().interpolation(.high)
                    } else {
                        Rectangle().fill(spec.paper.tint.color)
                    }
                }
                .frame(width: size.width, height: size.height)
                .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
                .position(center)
                .accessibilityLabel("纸张预览")
                .accessibilityValue("\(cm(spec.widthCM)) × \(cm(spec.heightCM)) 厘米")
                Measure(text: "\(cm(spec.widthCM)) cm")
                    .position(x: center.x, y: frame.minY - 20)
                Measure(text: "\(cm(spec.heightCM)) cm")
                    .rotationEffect(.degrees(-90))
                    .position(x: frame.maxX + 22, y: center.y)
                Circle()
                    .fill(.white)
                    .overlay(Circle().strokeBorder(Color.accentInk, lineWidth: 2))
                    .frame(width: 24, height: 24)
                    .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
                    .position(x: frame.maxX, y: frame.maxY)
                    .gesture(cornerDrag(scale: scale))
                    .accessibilityHidden(true)
            }
            .clipped()
            .task(id: Key(spec: spec, side: side)) {
                if shown != nil {
                    try? await Task.sleep(for: .milliseconds(24))
                    guard !Task.isCancelled else { return }
                }
                image = SheetPictures.preview.picture(spec, longSide: side)
                shown = spec
            }
        }
    }

    private func cornerDrag(scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                let start = drag ?? (spec.widthCM, spec.heightCM, scale)
                if drag == nil { drag = start }
                // The sheet stays centred, so the corner moves half as far as the sheet grows.
                var w = clampSize((start.w + 2 * g.translation.width / start.scale).rounded())
                var h = clampSize((start.h + 2 * g.translation.height / start.scale).rounded())
                if let ratio {
                    if abs(g.translation.width) >= abs(g.translation.height) { h = clampSize((w / ratio).rounded()) } else { w = clampSize((h * ratio).rounded()) }
                }
                if w != spec.widthCM { spec.widthCM = w }
                if h != spec.heightCM { spec.heightCM = h }
            }
            .onEnded { _ in drag = nil }
    }
}

private struct Measure: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(.black.opacity(0.5)))
            .fixedSize()
    }
}

// MARK: - Parts

/// One group of settings, under a heading that folds it away.
private struct EditorSection<Content: View>: View {
    let title: LocalizedStringKey
    var summary: String = ""
    @ViewBuilder var content: Content
    @State private var open: Bool

    init(title: LocalizedStringKey, summary: String = "", startsOpen: Bool = true, @ViewBuilder content: () -> Content) {
        self.title = title
        self.summary = summary
        self.content = content()
        _open = State(initialValue: startsOpen)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { open.toggle() }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).font(.system(size: 14, weight: .semibold, design: .serif))
                    Spacer(minLength: 8)
                    Text(summary)
                        .font(.system(size: 12.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    IconView(.chevronDown, size: 14)
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 0 : -90))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? Text("已展开") : Text("已收起"))
            if open { content }
        }
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct EditorChip<Icon: View>: View {
    let title: LocalizedStringKey
    var glyph: Hanmo.Icon?
    let selected: Bool
    @ViewBuilder var icon: Icon
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let glyph { IconView(glyph, size: 17) }
                icon
                Text(title).font(.system(size: 14, weight: selected ? .semibold : .regular)).lineLimit(1)
            }
            .padding(.horizontal, 11)
            .frame(minHeight: 36)
            .background(RoundedRectangle(cornerRadius: 9).fill(selected ? Color.primary.opacity(0.88) : Color.primary.opacity(0.07)))
            .foregroundStyle(selected ? Color(.systemBackground) : Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension EditorChip where Icon == EmptyView {
    init(title: LocalizedStringKey, icon glyph: Hanmo.Icon? = nil, selected: Bool, action: @escaping () -> Void) {
        self.init(title: title, glyph: glyph, selected: selected, icon: { EmptyView() }, action: action)
    }
}

/// Chips that wrap onto as many lines as they need.
private struct FlowChips<Item: Hashable, Chip: View>: View {
    let items: [Item]
    @ViewBuilder var chip: (Item) -> Chip

    var body: some View {
        Flow(spacing: 6) {
            ForEach(items, id: \.self) { chip($0) }
        }
    }
}

private struct Flow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        var current: (items: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            let next = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if next > width, !current.items.isEmpty {
                rows.append(current)
                current = ([i], size.width, size.height)
            } else {
                current = (current.items + [i], next, max(current.height, size.height))
            }
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}

/// A number that can be typed, stepped, or changed by pressing on it and dragging sideways.
private struct ScrubField: View {
    let label: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var unit: String = ""
    @State private var text = ""
    @State private var start: Double?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 2) {
            Text(label)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
            TextField("", text: $text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .font(.system(size: 16).monospacedDigit())
                .focused($focused)
                .onSubmit(commit)
            if !unit.isEmpty {
                Text(unit).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Button { set(value - step) } label: {
                IconView(.minus, size: 17).frame(width: 26, height: 40).contentShape(Rectangle())
            }
            Button { set(value + step) } label: {
                IconView(.plus, size: 17).frame(width: 26, height: 40).contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.primary)
        .padding(.leading, 10)
        .padding(.trailing, 2)
        .frame(minHeight: 44)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
        .overlay {
            if start != nil { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentInk, lineWidth: 1.5) }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 6)
                .onChanged { g in
                    guard !focused else { return }
                    let from = start ?? value
                    if start == nil { start = from }
                    // A step for every few points: finer for half centimetres.
                    let per: CGFloat = step < 1 ? 9 : 6
                    set(from + Double((g.translation.width / per).rounded()) * step)
                }
                .onEnded { _ in start = nil }
        )
        .onAppear { text = show(value) }
        .onChange(of: value) { _, new in if !focused { text = show(new) } }
        .onChange(of: focused) { _, now in if !now { commit() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue("\(show(value)) \(unit)")
        .accessibilityAdjustableAction { direction in
            set(value + (direction == .increment ? step : -step))
        }
    }

    private func set(_ v: Double) {
        let snapped = (v / step).rounded() * step
        let clamped = min(range.upperBound, max(range.lowerBound, snapped))
        if clamped != value { value = clamped }
        if !focused { text = show(clamped) }
    }

    private func commit() {
        if let v = Double(text.replacingOccurrences(of: ",", with: ".")) { set(v) }
        text = show(value)
    }

    private func show(_ v: Double) -> String { cm(v) }
}

/// A small grid to sweep across: where the finger lifts is how many columns and rows.
private struct GridPicker: View {
    let cols: Int
    let rows: Int
    let onPick: (Int, Int) -> Void
    @State private var hover: (c: Int, r: Int)?
    private let maxCols = 12, maxRows = 8

    var body: some View {
        GeometryReader { geo in
            let cell = geo.size.width / CGFloat(maxCols)
            let shown = hover ?? (cols, rows)
            Canvas { ctx, _ in
                for r in 0..<maxRows {
                    for c in 0..<maxCols {
                        let rect = CGRect(x: CGFloat(c) * cell + 1.5, y: CGFloat(r) * cell + 1.5, width: cell - 3, height: cell - 3)
                        let on = c < shown.c && r < shown.r
                        let path = Path(roundedRect: rect, cornerRadius: 3)
                        if on {
                            ctx.fill(path, with: .color(hover != nil ? Color.accentInk : Color.accentInk.opacity(0.25)))
                        } else {
                            ctx.fill(path, with: .color(Color(.systemBackground)))
                            ctx.stroke(path, with: .color(Color.primary.opacity(0.12)), lineWidth: 1)
                        }
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                if let hover {
                    Text("\(hover.c) 列 × \(hover.r) 行")
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Capsule().fill(.regularMaterial))
                        .padding(6)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { hover = at($0.location, cell: cell) }
                    .onEnded {
                        let p = at($0.location, cell: cell)
                        hover = nil
                        onPick(p.c, p.r)
                    }
            )
            .onContinuousHover { phase in
                if case .active(let location) = phase { hover = at(location, cell: cell) } else { hover = nil }
            }
        }
        .aspectRatio(CGFloat(maxCols) / CGFloat(maxRows), contentMode: .fit)
        .frame(maxWidth: 300)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
        .accessibilityElement()
        .accessibilityLabel("行列")
        .accessibilityValue("\(cols) 列 × \(rows) 行")
    }

    private func at(_ p: CGPoint, cell: CGFloat) -> (c: Int, r: Int) {
        (min(maxCols, max(1, Int(p.x / cell) + 1)), min(maxRows, max(1, Int(p.y / cell) + 1)))
    }
}

/// A little picture of each kind of guide.
private struct GuideIcon: View {
    let style: GuideStyle

    var body: some View {
        Canvas { ctx, size in
            let r = CGRect(origin: .zero, size: size).insetBy(dx: 1.5, dy: 1.5)
            let frame = Path(r)
            if style == .none {
                ctx.stroke(frame, with: .foreground, style: StrokeStyle(lineWidth: 1.2, dash: [2, 2]))
                return
            }
            ctx.stroke(frame, with: .foreground, lineWidth: 1.3)
            var inner = Path()
            switch style {
            case .tian, .mi:
                inner.move(to: CGPoint(x: r.midX, y: r.minY)); inner.addLine(to: CGPoint(x: r.midX, y: r.maxY))
                inner.move(to: CGPoint(x: r.minX, y: r.midY)); inner.addLine(to: CGPoint(x: r.maxX, y: r.midY))
                if style == .mi {
                    inner.move(to: r.origin); inner.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
                    inner.move(to: CGPoint(x: r.maxX, y: r.minY)); inner.addLine(to: CGPoint(x: r.minX, y: r.maxY))
                }
            case .jiugong:
                for k in [1.0 / 3, 2.0 / 3] {
                    inner.move(to: CGPoint(x: r.minX + r.width * k, y: r.minY)); inner.addLine(to: CGPoint(x: r.minX + r.width * k, y: r.maxY))
                    inner.move(to: CGPoint(x: r.minX, y: r.minY + r.height * k)); inner.addLine(to: CGPoint(x: r.maxX, y: r.minY + r.height * k))
                }
            case .huigong:
                inner.addRect(r.insetBy(dx: r.width * 0.19, dy: r.height * 0.19))
            case .none, .grid:
                break
            }
            ctx.stroke(inner, with: .foreground, style: StrokeStyle(lineWidth: 0.8, dash: style == .huigong ? [] : [1.6, 1.2]))
        }
        .frame(width: 18, height: 18)
    }
}

/// A scrap of the paper, flecked with gold where the paper is.
private struct PaperSwatch: View {
    let kind: PaperKind

    var body: some View {
        RoundedRectangle(cornerRadius: 7)
            .fill(kind.tint.color)
            .overlay {
                if kind.flecks > 0 {
                    Canvas { ctx, size in
                        var seed: UInt64 = 7
                        func next() -> CGFloat {
                            seed = seed &* 6364136223846793005 &+ 1442695040888963407
                            return CGFloat(seed >> 33) / CGFloat(UInt32.max >> 1)
                        }
                        for _ in 0..<40 {
                            let r = 0.5 + next() * 1.3
                            ctx.fill(Path(ellipseIn: CGRect(x: next() * size.width, y: next() * size.height, width: r * 2, height: r * 1.4)),
                                     with: .color(Color(red: 0.95, green: 0.8, blue: 0.4).opacity(0.85)))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(0.15)))
    }
}

private struct PresetCard: View {
    let preset: SheetPreset
    let selected: Bool
    let action: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                ZStack {
                    if let image {
                        Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
                            .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                    } else {
                        Rectangle().fill(preset.spec.paper.tint.color)
                            .aspectRatio(preset.spec.widthCM / preset.spec.heightCM, contentMode: .fit)
                    }
                }
                .frame(width: 88, height: 68)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 4)
                Text(localized(preset.name))
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text("\(cm(preset.spec.widthCM))×\(cm(preset.spec.heightCM)) cm")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(8)
            .frame(width: 104, height: 124, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06)))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentInk, lineWidth: 2) }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: preset.spec) {
            image = SheetPictures.thumbnails.picture(preset.spec, longSide: 240)
        }
    }
}

// MARK: - Changing the sheet on the desk

/// 换纸, from the desk. Paper and guides change the sheet as it is; a new size lays a new,
/// blank sheet, and asks first, unless that was already agreed to since the app was started.
struct ChangeSheetView: View {
    let current: SheetSpec
    /// The sheet as chosen; `resized` says a new blank sheet is to be laid.
    let onDone: (_ spec: SheetSpec, _ resized: Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var spec: SheetSpec
    @State private var confirming = false

    init(current: SheetSpec, onDone: @escaping (SheetSpec, Bool) -> Void) {
        self.current = current
        self.onDone = onDone
        _spec = State(initialValue: current)
    }

    private var resized: Bool { spec.widthCM != current.widthCM || spec.heightCM != current.heightCM }

    var body: some View {
        NavigationStack {
            SheetEditor(spec: $spec)
                .safeAreaInset(edge: .bottom) {
                    if resized {
                        Label("尺寸改了：会换一张新纸，纸上的字迹清空。", icon: .warning)
                            .font(.system(size: 13))
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(Capsule().fill(.regularMaterial))
                            .padding(.bottom, 8)
                    }
                }
                .navigationTitle("换纸")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(resized ? "换新纸" : "完成") {
                            if resized, !PaperSwap.confirmed { confirming = true } else { onDone(spec, resized) }
                        }
                        .fontWeight(.semibold)
                    }
                }
                .confirmationDialog("换纸会清空当前纸上的字迹", isPresented: $confirming, titleVisibility: .visible) {
                    Button("换新纸", role: .destructive) {
                        PaperSwap.confirmed = true
                        onDone(spec, true)
                    }
                    Button("取消", role: .cancel) {}
                }
        }
    }
}

extension View {
    /// Sheets holding the sheet editor are as large as the system allows, so the preview has room.
    @ViewBuilder
    func sheetEditorSizing() -> some View {
        if #available(iOS 18, *) {
            presentationSizing(.page)
        } else {
            presentationDetents([.large])
        }
    }
}

// MARK: - 对联

/// Lays out a couplet: how many characters, how large, on what paper. The three sheets are
/// shown hung round a door, as they will be.
struct CoupletEditor: View {
    @Binding var spec: CoupletSpec
    /// On the desk the sheets are already written on: only the paper and guides can change.
    var sizeFixed = false

    private enum MobileTab: String, CaseIterable, Identifiable {
        case size, paper, guide, decor
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .size: "尺寸"
            case .paper: "纸质"
            case .guide: "格子"
            case .decor: "装饰"
            }
        }
    }

    @State private var mobileTab: MobileTab

    init(spec: Binding<CoupletSpec>, sizeFixed: Bool = false) {
        _spec = spec
        self.sizeFixed = sizeFixed
        var tab: MobileTab = sizeFixed ? .paper : .size
        #if DEBUG
        if let raw = UserDefaults.standard.string(forKey: "shotCoupletTab"), let asked = MobileTab(rawValue: raw),
           !(sizeFixed && asked == .size) { tab = asked }
        #endif
        _mobileTab = State(initialValue: tab)
    }

    var body: some View {
        GeometryReader { geo in
            if geo.size.width >= 700 {
                HStack(spacing: 0) {
                    CoupletPreview(spec: spec)
                    Divider()
                    inspector.frame(width: 384)
                }
            } else {
                EditorDeck(tabs: MobileTab.allCases.filter { !sizeFixed || $0 != .size }, tab: $mobileTab, title: \.title) { inset in
                    CoupletPreview(spec: spec, inset: inset)
                } tray: { tab in
                    // An iPhone Duo closed is short: the tray closes up to leave the couplet some height.
                    mobileTray(tab, tight: geo.size.height < 520 && geo.size.width < 600,
                               decorHeight: MobileDecorTray.height(in: geo.size))
                }
            }
        }
    }

    // MARK: The phone's deck

    @ViewBuilder
    private func mobileTray(_ tab: MobileTab, tight: Bool, decorHeight: CGFloat) -> some View {
        switch tab {
        case .size: mobileSizeTray(tight: tight)
        case .paper: MobilePaperTray(paperID: $spec.paperID)
        case .guide: MobileGuideRow(style: $spec.style)
        case .decor: MobileDecorTray(decor: $spec.decor, paperID: spec.paperID, sample: spec.sheet(.upper), diamond: spec.single,
                                      height: decorHeight)
        }
    }

    /// Where a line of so many characters is on the slider: 单字 is first, before the shortest line.
    private static func index(chars: Int) -> Int { chars - CoupletSpec.charsRange.lowerBound + 1 }

    private var charsIndex: Binding<Int> {
        Binding {
            spec.single ? 0 : Self.index(chars: spec.chars)
        } set: { index in
            // The tray changes with 单字, so that is not left to jump.
            withAnimation((index == 0) == spec.single ? nil : .snappy(duration: 0.22)) {
                if index == 0 {
                    if !spec.single { spec.squareCM = 50 }
                } else {
                    spec.squareCM = nil
                    spec.chars = index - 1 + CoupletSpec.charsRange.lowerBound
                }
            }
        }
    }

    private func mobileSizeTray(tight: Bool) -> some View {
        let spacing: CGFloat = tight ? 10 : 16
        return VStack(spacing: spacing) {
            AnchorSlider(title: "每联", reading: spec.single ? "单字" : "\(spec.chars) 言", index: charsIndex,
                         last: CoupletSpec.charsRange.count,
                         anchors: [(0, 1)] + [5, 7, 9, 11].map { (Self.index(chars: $0), $0) },
                         labelled: !tight)
                .padding(.horizontal, 16)
            if let side = spec.squareCM {
                chipRow(showing: side) {
                    ForEach(CoupletSpec.squareSizes, id: \.self) { size in
                        MobileChip(title: "\(cm(size)) cm", selected: side == size) {
                            withAnimation(.snappy(duration: 0.22)) { spec.squareCM = size }
                        }
                    }
                }
                Text("斗方斜放成菱形，字正写在中间。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
            } else {
                MobileSegments(name: "读向", options: [(true, "右起（传统）"), (false, "左起")], selection: $spec.rightToLeft)
                    .accessibilityHint(spec.rightToLeft ? "上联贴在门的右边，横批从右往左读。" : "上联贴在门的左边，横批从左往右读。")
                    .padding(.horizontal, 16)
                VStack(spacing: spacing) {
                    PanelSlider(title: "横批", value: whole($spec.bannerChars), range: span(CoupletSpec.bannerRange),
                                reading: "\(spec.bannerChars)", step: 1)
                    HStack(spacing: 18) {
                        PanelSlider(title: "字格", value: $spec.cellCM, range: CoupletSpec.cellRange,
                                    reading: String(localized: "\(cm(spec.cellCM)) 厘米"), step: 1)
                        PanelSlider(title: "字距", value: $spec.gapCM, range: CoupletSpec.gapRange,
                                    reading: String(localized: "\(cm(spec.gapCM)) 厘米"), step: 0.5)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    /// Starts with the chosen chip in sight, where the words are too long for all to be.
    private func chipRow<ID: Hashable, Chips: View>(showing chosen: ID, @ViewBuilder _ chips: () -> Chips) -> some View {
        let row = HStack(spacing: 10) { chips() }.padding(.horizontal, 16)
        return ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) { row }
                .onAppear { proxy.scrollTo(chosen, anchor: .center) }
        }
    }

    private func whole(_ value: Binding<Int>) -> Binding<Double> {
        Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) })
    }

    private func span(_ range: ClosedRange<Int>) -> ClosedRange<Double> { Double(range.lowerBound)...Double(range.upperBound) }

    // MARK: The wide layout's column

    private var sizes: String {
        if let side = spec.squareCM { return String(localized: "斗方 \(cm(side))×\(cm(side)) cm") }
        let line = spec.sheet(.upper), banner = spec.sheet(.banner)
        return String(localized: "联 \(cm(line.widthCM))×\(cm(line.heightCM)) · 横批 \(cm(banner.widthCM))×\(cm(banner.heightCM)) cm")
    }

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !sizeFixed { specSection }
                EditorSection(title: "纸质", summary: PaperKind.find(spec.paperID).localizedDetail) {
                    PaperRow(paperID: $spec.paperID)
                }
                decorSection
                EditorSection(title: "字格辅助线") {
                    FlowChips(items: GuideStyle.allCases) { style in
                        EditorChip(title: LocalizedStringKey(style.name), selected: spec.style == style, icon: { GuideIcon(style: style) }) {
                            spec.style = style
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var decorSection: some View {
        DecorSection(decor: $spec.decor, paperID: spec.paperID, sample: spec.sheet(.upper), diamond: spec.single)
    }

    private var specSection: some View {
        EditorSection(title: "对联规格", summary: sizes) {
            // 0 stands for 单字, a 斗方.
            FlowChips(items: [0, 5, 7, 9, 11]) { n in
                if n == 0 {
                    EditorChip(title: "单字", selected: spec.single) { if !spec.single { spec.squareCM = 50 } }
                } else {
                    EditorChip(title: "\(n) 言", selected: !spec.single && spec.chars == n) {
                        spec.squareCM = nil
                        spec.chars = n
                    }
                }
            }
            if let side = spec.squareCM {
                // A 斗方 is laid as the paper comes: only its size is chosen.
                FlowChips(items: CoupletSpec.squareSizes) { size in
                    EditorChip(title: "\(cm(size)) cm", selected: side == size) { spec.squareCM = size }
                }
                Text("斗方斜放成菱形，字正写在中间。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ScrubField(label: "每联", value: Binding(get: { Double(spec.chars) }, set: { spec.chars = Int($0) }),
                               range: Double(CoupletSpec.charsRange.lowerBound)...Double(CoupletSpec.charsRange.upperBound), step: 1, unit: "")
                    ScrubField(label: "横批", value: Binding(get: { Double(spec.bannerChars) }, set: { spec.bannerChars = Int($0) }),
                               range: Double(CoupletSpec.bannerRange.lowerBound)...Double(CoupletSpec.bannerRange.upperBound), step: 1, unit: "")
                    ScrubField(label: "字格", value: $spec.cellCM, range: CoupletSpec.cellRange, step: 1, unit: "cm")
                    ScrubField(label: "字距", value: $spec.gapCM, range: CoupletSpec.gapRange, step: 0.5, unit: "cm")
                }
                Picker("读向", selection: $spec.rightToLeft) {
                    Text("右起（传统）").tag(true)
                    Text("左起").tag(false)
                }
                .pickerStyle(.segmented)
                Text(spec.rightToLeft ? "上联贴在门的右边，横批从右往左读。" : "上联贴在门的左边，横批从左往右读。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// 换纸 for a couplet, from the desk: paper and guides, for all three sheets at once.
struct ChangeCoupletView: View {
    let onDone: (CoupletSpec) -> Void
    @EnvironmentObject private var pro: ProStore
    @Environment(\.dismiss) private var dismiss
    @State private var spec: CoupletSpec
    @State private var paywall = false

    init(current: CoupletSpec, onDone: @escaping (CoupletSpec) -> Void) {
        self.onDone = onDone
        _spec = State(initialValue: current)
    }

    var body: some View {
        NavigationStack {
            CoupletEditor(spec: $spec, sizeFixed: true)
                .navigationTitle("换纸")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") {
                            if spec.decor?.needsPro == true, !pro.isPro { paywall = true } else { onDone(spec) }
                        }
                        .fontWeight(.semibold)
                    }
                }
                .sheet(isPresented: $paywall) { PaywallView(reason: .decor) }
        }
    }
}

/// The paper swatches in a row.
private struct PaperRow: View {
    @Binding var paperID: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(PaperKind.presets) { kind in
                    let selected = kind.id == paperID
                    Button {
                        paperID = kind.id
                    } label: {
                        VStack(spacing: 5) {
                            PaperSwatch(kind: kind)
                                .frame(width: 58, height: 44)
                                .overlay {
                                    if selected {
                                        RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentInk, lineWidth: 2).padding(-4)
                                    }
                                }
                            Text(kind.localizedName)
                                .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                                .lineLimit(1)
                        }
                        .padding(.top, 4)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 4)
        }
    }
}

extension SheetPictures {
    /// One for 横批 and one for the two lines, which are the same blank sheet.
    static let banner = SheetPictures()
    static let line = SheetPictures()
}

/// The three blank sheets hung round a door on the desk.
private struct CoupletPreview: View {
    let spec: CoupletSpec
    /// What the deck covers, at the foot or the side: the sheets hang in what is left.
    var inset = EdgeInsets()
    @Environment(\.displayScale) private var displayScale
    @State private var banner: UIImage?
    @State private var line: UIImage?

    private struct Key: Equatable {
        var spec: CoupletSpec
        var side: Int
    }

    var body: some View {
        if spec.single { doufang } else { hung }
    }

    /// A 斗方 alone, stood on its corner.
    private var doufang: some View {
        GeometryReader { geo in
            let sheet = spec.sheet(.upper)
            // The diamond's diagonal is the sheet's side times √2; it is shown that wide.
            let stage = stage(geo)
            let box = max(40, min(stage.width, stage.height) - 2 * (stage.height < 240 ? 36 : 56))
            let side = min(1400, max(240, Int((box * displayScale / 160).rounded(.up)) * 160))
            ZStack {
                WoodSurface()
                Group {
                    if let image = line {
                        Image(uiImage: image).resizable().interpolation(.high)
                    } else {
                        PaperOutline(diamond: true).fill(PaperKind.find(spec.paperID).tint.color)
                    }
                }
                .frame(width: box, height: box)
                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                .position(x: stage.width / 2, y: stage.height / 2)
                Measure(text: String(localized: "斗方  \(cm(sheet.widthCM)) × \(cm(sheet.heightCM)) cm"))
                    .fixedSize()
                    .position(x: stage.width / 2, y: stage.height / 2 + box / 2 + 18)
            }
            .clipped()
            .task(id: Key(spec: spec, side: side)) {
                line = SheetPictures.line.picture(sheet, decor: spec.decor, diamond: true, longSide: side)
            }
            .accessibilityElement()
            .accessibilityLabel("斗方预览")
            .accessibilityValue(String(localized: "\(cm(sheet.widthCM)) × \(cm(sheet.heightCM)) cm"))
        }
    }

    private var hung: some View {
        GeometryReader { geo in
            let hanging = CoupletHanging(spec)
            let stage = stage(geo)
            // Room for the names above and below, and no more where there is little.
            let pad: CGFloat = stage.height < 240 ? 32 : 44
            let scale = max(0.05, min((stage.width - 2 * pad) / hanging.size.width, (stage.height - 2 * pad) / hanging.size.height))
            let origin = CGPoint(x: (stage.width - hanging.size.width * scale) / 2, y: (stage.height - hanging.size.height * scale) / 2)
            let side = min(1400, max(240, Int((max(spec.sheet(.upper).heightCM, spec.sheet(.banner).widthCM) * scale * displayScale / 160).rounded(.up)) * 160))
            ZStack(alignment: .topLeading) {
                WoodSurface()
                ForEach(hanging.places, id: \.role) { place in
                    let r = CGRect(x: origin.x + place.rect.minX * scale, y: origin.y + place.rect.minY * scale,
                                   width: place.rect.width * scale, height: place.rect.height * scale)
                    Group {
                        if let image = place.role == .banner ? banner : line {
                            Image(uiImage: image).resizable().interpolation(.high)
                        } else {
                            Rectangle().fill(PaperKind.find(spec.paperID).tint.color)
                        }
                    }
                    .frame(width: r.width, height: r.height)
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                    .position(x: r.midX, y: r.midY)
                    let sheet = spec.sheet(place.role)
                    // Under the two lines the sizes only fit where the doorway is wide.
                    let roomy = place.role == .banner || hanging.door.width * scale > 230
                    // The two lines' labels stand out from the doorway, each from its own sheet's inner edge.
                    let onLeft = place.role != .banner && r.midX < origin.x + hanging.size.width * scale / 2
                    Measure(text: roomy ? "\(place.role.localizedName)  \(cm(sheet.widthCM)) × \(cm(sheet.heightCM)) cm" : place.role.localizedName)
                        .fixedSize()
                        .frame(width: 0, alignment: place.role == .banner ? .center : onLeft ? .trailing : .leading)
                        .position(x: place.role == .banner ? r.midX : onLeft ? r.maxX - 2 : r.minX + 2,
                                  y: place.role == .banner ? r.minY - 16 : r.maxY + 16)
                }
            }
            .clipped()
            .task(id: Key(spec: spec, side: side)) {
                banner = SheetPictures.banner.picture(spec.sheet(.banner), decor: spec.decor, longSide: side)
                line = SheetPictures.line.picture(spec.sheet(.upper), decor: spec.decor, longSide: side)
            }
            .accessibilityElement()
            .accessibilityLabel("对联预览")
            .accessibilityValue(sizes(spec))
        }
    }

    private func stage(_ geo: GeometryProxy) -> CGSize {
        CGSize(width: max(120, geo.size.width - inset.trailing), height: max(120, geo.size.height - inset.bottom))
    }

    private func sizes(_ spec: CoupletSpec) -> String {
        let line = spec.sheet(.upper), banner = spec.sheet(.banner)
        return String(localized: "联 \(cm(line.widthCM))×\(cm(line.heightCM)) · 横批 \(cm(banner.widthCM))×\(cm(banner.heightCM)) cm")
    }
}


/// 装饰: a whole look in one tap, or a colour and a piece for each place, mixed freely.
private struct DecorSection: View {
    @Binding var decor: Decor?
    let paperID: String
    /// The sheet the looks are shown on.
    let sample: SheetSpec
    var diamond = false
    var startsOpen = true
    var bare = false

    private var value: Decor { decor ?? Decor() }
    private func set(_ change: (inout Decor) -> Void) {
        var d = value
        change(&d)
        decor = d.isEmpty ? nil : d
    }

    private var summary: String {
        guard let decor, !decor.isEmpty else { return String(localized: "无") }
        if let style = DecorStyle.all.first(where: { $0.decor == decor }) { return style.localizedName }
        return DecorSlot.allCases.compactMap { decor[$0].flatMap(DecorAsset.find)?.localizedName }.joined(separator: "、")
    }

    @ViewBuilder
    var body: some View {
        if bare {
            VStack(alignment: .leading, spacing: 12) {
                decorContent
            }
        } else {
            EditorSection(title: "装饰", summary: summary, startsOpen: startsOpen) {
                decorContent
            }
        }
    }

    @ViewBuilder
    private var decorContent: some View {
            HStack(spacing: 6) {
                ForEach(DecorTone.allCases) { tone in
                    EditorChip(title: LocalizedStringKey(tone.name), selected: value.tone == tone, icon: {
                        Circle().fill(Color(tone.color)).frame(width: 14, height: 14)
                            .overlay(Circle().strokeBorder(.primary.opacity(0.2), lineWidth: 0.5))
                    }) {
                        set { $0.tone = tone }
                    }
                }
            }
            row("款式") {
                DecorStyleTile(style: nil, sample: sample, diamond: diamond, paperID: paperID, selected: decor == nil) { decor = nil }
                ForEach(DecorStyle.all) { style in
                    DecorStyleTile(style: style, sample: sample, diamond: diamond, paperID: paperID,
                                   selected: decor == style.decor) { decor = style.decor }
                }
            }
            ForEach(DecorSlot.allCases) { slot in
                row(LocalizedStringKey(slot.name)) {
                    DecorTile(asset: nil, slot: slot, tone: value.tone, paperID: paperID,
                              selected: value[slot] == nil) { set { $0[slot] = nil } }
                    // A 斗方 has no ends to dress, only a foot for the year's mark.
                    ForEach(DecorAsset.for(slot).filter { !diamond || slot != .ends || $0.mark }) { asset in
                        DecorTile(asset: asset, slot: slot, tone: value.tone, paperID: paperID,
                                  selected: value[slot] == asset.id) { set { $0[slot] = asset.id } }
                    }
                }
            }
    }

    private func row<Tiles: View>(_ title: LocalizedStringKey, @ViewBuilder tiles: () -> Tiles) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .bottom, spacing: 8) { tiles() }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 4)
            }
        }
    }
}

/// A whole look, shown on the sheet it would go on; nil for none.
private struct DecorStyleTile: View {
    let style: DecorStyle?
    let sample: SheetSpec
    var diamond = false
    let paperID: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    /// The sheet shown: a long line cut down to three characters, so the look can be seen.
    private var shown: SheetSpec {
        var spec = sample
        spec.decor = nil
        let g = spec.guide
        if spec.heightCM > spec.widthCM * 2.6, g.rows > 3 {
            spec.heightCM = spec.heightCM * (3 / Double(g.rows)) + spec.widthCM * 0.3
            spec.guide.rows = 3
        } else if spec.widthCM > spec.heightCM * 2.6, g.cols > 3 {
            spec.widthCM = spec.widthCM * (3 / Double(g.cols)) + spec.heightCM * 0.3
            spec.guide.cols = 3
        }
        return spec
    }

    private var tileSize: CGSize {
        let s = shown
        let k = min(110 / s.heightCM, 90 / s.widthCM)
        return CGSize(width: s.widthCM * k, height: s.heightCM * k)
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    PaperKind.find(paperID).tint.color
                    if style == nil {
                        IconView(.nosign, size: 23).foregroundStyle(.secondary)
                    } else if let image {
                        Image(uiImage: image).resizable().interpolation(.high)
                    }
                }
                .frame(width: tileSize.width, height: tileSize.height)
                .clipShape(PaperOutline(diamond: diamond))
                .frame(height: 110)
                .overlay(alignment: .topTrailing) {
                    if style?.pro == true {
                        Text(verbatim: "Pro")
                            .font(.system(size: 8, weight: .bold))
                            .padding(.horizontal, 3).padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentInk))
                            .foregroundStyle(.white)
                            .padding(2)
                    }
                }
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentInk, lineWidth: 2)
                            .frame(width: tileSize.width + 6, height: tileSize.height + 6)
                    }
                }
                Text(style?.localizedName ?? String(localized: "无"))
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .frame(width: 96)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: TileKey(style: style?.id, spec: shown, diamond: diamond, scale: Int(displayScale.rounded()))) {
            guard let style else { image = nil; return }
            let s = shown
            let key = TileKey(style: style.id, spec: s, diamond: diamond, scale: Int(displayScale.rounded()))
            if let kept = Self.cache[key] { image = kept; return }
            if let rendered = DecorPainter.image(style.decor, widthCM: s.widthCM, heightCM: s.heightCM,
                                                 layout: s.guide.layout(widthCM: s.widthCM, heightCM: s.heightCM),
                                                 longSide: Int(110 * displayScale), diamond: diamond) {
                if Self.cache.count >= 64 { Self.cache.removeAll(keepingCapacity: true) }
                Self.cache[key] = rendered
                image = rendered
            }
        }
    }

    @MainActor private static var cache: [TileKey: UIImage] = [:]

    private struct TileKey: Hashable {
        var style: String?
        var spec: SheetSpec
        var diamond: Bool
        var scale: Int
    }
}

/// A sheet's outline in a picker: a rounded rectangle, or a 斗方 stood on its corner.
struct PaperOutline: Shape {
    var diamond = false
    func path(in rect: CGRect) -> Path {
        guard diamond else { return RoundedRectangle(cornerRadius: 6).path(in: rect) }
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        p.closeSubpath()
        return p
    }
}

private struct DecorTile: View {
    let asset: DecorAsset?
    let slot: DecorSlot
    let tone: DecorTone
    let paperID: String
    let selected: Bool
    let action: () -> Void
    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    @MainActor private static var cache: [Key: UIImage] = [:]

    private struct Key: Hashable {
        var id: String?
        var slot: DecorSlot
        var tone: DecorTone
        var scale: Int
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ZStack {
                    PaperKind.find(paperID).tint.color
                    if asset == nil {
                        IconView(.nosign, size: 23).foregroundStyle(.secondary)
                    } else if let image {
                        Image(uiImage: image).resizable().interpolation(.high)
                    }
                }
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topTrailing) {
                    if asset?.pro == true {
                        Text(verbatim: "Pro")
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 4).padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.accentInk))
                            .foregroundStyle(.white)
                            .padding(3)
                    }
                }
                .overlay {
                    if selected { RoundedRectangle(cornerRadius: 11).strokeBorder(Color.accentInk, lineWidth: 2).padding(-3) }
                }
                Text(asset?.localizedName ?? String(localized: "无"))
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .frame(width: 70)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: Key(id: asset?.id, slot: slot, tone: tone, scale: Int(displayScale.rounded()))) {
            guard let asset else { image = nil; return }
            let key = Key(id: asset.id, slot: slot, tone: tone, scale: Int(displayScale.rounded()))
            if let kept = Self.cache[key] { image = kept; return }
            var decor = Decor(tone: tone)
            decor[slot] = asset.id
            // A small square sheet with one cell in the middle: 字底 fill it, the rest show at
            // a size that reads.
            let cm = slot == .cell ? 12.0 : slot == .ground ? 18.0 : 9.0
            let guide = GuideConfig(style: .none, rows: 1, cols: 1, margin: 0.08, fit: .square, autoRows: false)
            if let rendered = DecorPainter.image(decor, widthCM: cm, heightCM: cm, layout: guide.layout(widthCM: cm, heightCM: cm),
                                                 longSide: Int(64 * displayScale)) {
                if Self.cache.count >= 128 { Self.cache.removeAll(keepingCapacity: true) }
                Self.cache[key] = rendered
                image = rendered
            }
        }
    }
}

// MARK: - Mobile Sheet Deck Components

/// Adaptive surface for the floating mobile deck: native Liquid Glass on iOS 26+ without
/// stacking an opaque fill or duplicate shadow on top; translucent material fallback on iOS 17–25.
private struct MobileDeckSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let colorScheme: ColorScheme

    func body(content: Content) -> some View {
        if !Perf.noGlass, #available(iOS 26, *) {
            // Behind what is on it, not around it: glass takes the greys it holds for its own and
            // washes them out, and the sliders' tracks go with them.
            content
                .background { Color.clear.glassEffect(.regular, in: shape) }
        } else {
            content
                .background(
                    shape.fill(Color(.systemBackground).opacity(colorScheme == .dark ? 0.48 : 0.68))
                )
                .deskGlass(in: shape, interactive: false)
                .overlay(
                    shape.strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.14 : 0.55), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.30 : 0.14), radius: 12, y: 4)
        }
    }
}

/// Tactile paper specimen card for 常用 templates on mobile.
private struct MobilePresetCard: View {
    let preset: SheetPreset
    let selected: Bool
    let action: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(0.045))
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .shadow(color: .black.opacity(0.14), radius: 3, y: 1.5)
                            .padding(8)
                    } else {
                        Rectangle()
                            .fill(preset.spec.paper.tint.color)
                            .aspectRatio(max(0.1, preset.spec.widthCM) / max(0.1, preset.spec.heightCM), contentMode: .fit)
                            .padding(10)
                    }
                }
                .frame(width: 100, height: 92)
                .overlay(alignment: .topTrailing) {
                    if selected {
                        Circle()
                            .fill(Color.primary)
                            .frame(width: 18, height: 18)
                            .overlay(IconView(.checkmark, size: 10).foregroundStyle(Color(.systemBackground)))
                            .padding(6)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(localized(preset.name))
                        .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(cm(preset.spec.widthCM))×\(cm(preset.spec.heightCM)) cm")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 4)
            }
            .padding(7)
            .frame(width: 116, height: 158, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(selected ? Color.primary.opacity(0.06) : Color.primary.opacity(0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(selected ? Color.primary : Color.primary.opacity(0.07), lineWidth: selected ? 1.5 : 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: preset.spec) {
            if let kept = SheetPictures.thumbnails.cachedPicture(preset.spec) {
                image = kept
                return
            }
            await Task.yield()
            guard !Task.isCancelled else { return }
            image = SheetPictures.thumbnails.picture(preset.spec, longSide: 240)
        }
    }
}

/// Pure, deterministic paper texture + ink-drop test isolated from button selection/closures
/// so SwiftUI never re-runs the procedural Canvas when parent state changes.
private struct MobilePaperTexture: View, Equatable {
    let kind: PaperKind

    private var inkColor: Color {
        if kind.isDark { return Color(red: 0.94, green: 0.84, blue: 0.56) }
        if kind.flecks > 0 { return Color(red: 0.12, green: 0.08, blue: 0.07) }
        return Color(red: 0.11, green: 0.11, blue: 0.12)
    }

    private static func deterministicSeed(for id: String) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for byte in id.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return hash
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(kind.tint.color)
            .overlay {
                Canvas { ctx, size in
                    var seed = Self.deterministicSeed(for: kind.id)
                    func next() -> CGFloat {
                        seed = seed &* 6364136223846793005 &+ 1442695040888963407
                        return CGFloat(seed >> 33) / CGFloat(UInt32.max >> 1)
                    }
                    // Subtle paper fibers proportional to `kind.fiber`.
                    let fiberCount = Int(kind.fiber * 26)
                    let fiberColor = kind.isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.045)
                    for _ in 0..<fiberCount {
                        let x = next() * size.width
                        let y = next() * size.height
                        let len = 8 + next() * 18
                        let dy = (next() - 0.5) * 3
                        var p = Path()
                        p.move(to: CGPoint(x: x, y: y))
                        p.addLine(to: CGPoint(x: x + len, y: y + dy))
                        ctx.stroke(p, with: .color(fiberColor), lineWidth: 0.6)
                    }
                    // Gold flecks for 洒金红宣.
                    if kind.flecks > 0 {
                        for _ in 0..<36 {
                            let r = 0.7 + next() * 1.4
                            ctx.fill(
                                Path(ellipseIn: CGRect(x: next() * size.width, y: next() * size.height, width: r * 2, height: r * 1.35)),
                                with: .color(Color(red: 0.96, green: 0.81, blue: 0.42).opacity(0.88))
                            )
                        }
                    }
                    // Procedural ink-drop test in top-right: halo width reflects absorbency.
                    let center = CGPoint(x: size.width - 20, y: 20)
                    let coreR: CGFloat = 5.2
                    let haloR: CGFloat = coreR + CGFloat(kind.absorbency) * 12.5
                    if kind.absorbency > 0.12 {
                        let grad = Gradient(stops: [
                            .init(color: inkColor.opacity(0.38 * kind.absorbency), location: 0.25),
                            .init(color: inkColor.opacity(0.14 * kind.absorbency), location: 0.65),
                            .init(color: inkColor.opacity(0), location: 1.0),
                        ])
                        ctx.fill(
                            Path(ellipseIn: CGRect(x: center.x - haloR, y: center.y - haloR, width: haloR * 2, height: haloR * 2)),
                            with: .radialGradient(grad, center: center, startRadius: coreR * 0.5, endRadius: haloR)
                        )
                    }
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2)),
                        with: .color(inkColor.opacity(0.88))
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .drawingGroup()
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(kind.isDark ? 0.22 : 0.12), lineWidth: 0.75)
            )
    }
}

/// Paper specimen card with a procedural ink-drop test (试墨点) driven by `absorbency` and `fiber`.
private struct MobilePaperCard: View {
    let kind: PaperKind
    let selected: Bool
    let action: () -> Void

    private var labelColor: Color {
        if kind.isDark || kind.flecks > 0 { return Color.white.opacity(0.95) }
        return Color.black.opacity(0.84)
    }

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottomLeading) {
                MobilePaperTexture(kind: kind).equatable()

                Text(kind.localizedName)
                    .font(.system(size: 13, weight: selected ? .bold : .semibold, design: .serif))
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 9)
                    .padding(.bottom, 8)
            }
            .frame(height: 74)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.primary, lineWidth: 2)
                        .padding(-2.5)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Slim physical trait gauge for paper absorbency / friction.
private struct PaperTraitBar: View {
    let label: LocalizedStringKey
    let value: Double

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize()
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule()
                        .fill(Color.primary.opacity(0.65))
                        .frame(width: max(4, geo.size.width * min(1, max(0, value))))
                }
            }
            .frame(height: 4)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Compact format preset pill (Hanmo ChoiceChip materiality + mini proportional paper icon).
private struct MobileSizeChip: View {
    let size: PaperSize
    let selected: Bool
    let action: () -> Void

    private var iconSize: CGSize {
        // 小品 is drawn smaller, or it would be the same square as 斗方.
        let maxSide: CGFloat = max(size.widthCM, size.heightCM) < 40 ? 11 : 14
        let k = maxSide / CGFloat(max(size.widthCM, size.heightCM))
        return CGSize(width: max(6, CGFloat(size.widthCM) * k), height: max(6, CGFloat(size.heightCM) * k))
    }

    /// Wide enough for the curve to show inside the line too, and less on a narrow strip.
    private var iconRadius: CGFloat { min(3.5, min(iconSize.width, iconSize.height) * 0.3) }

    var body: some View {
        MobileChip(title: LocalizedStringKey(size.name), selected: selected, action: action) {
            RoundedRectangle(cornerRadius: iconRadius, style: .continuous)
                .strokeBorder(selected ? Color(.systemBackground).opacity(0.85) : Color.primary.opacity(0.45), lineWidth: 1.2)
                .frame(width: iconSize.width, height: iconSize.height)
        }
    }
}

/// A pill to choose by, on the deck.
private struct MobileChip<Icon: View>: View {
    let title: LocalizedStringKey
    let selected: Bool
    let action: () -> Void
    @ViewBuilder var icon: Icon

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                icon
                Text(title)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(Capsule().fill(selected ? Color.primary.opacity(0.88) : Color.primary.opacity(0.075)))
            .foregroundStyle(selected ? Color(.systemBackground) : Color.primary)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension MobileChip where Icon == EmptyView {
    init(title: LocalizedStringKey, selected: Bool, action: @escaping () -> Void) {
        self.init(title: title, selected: selected, action: action, icon: { EmptyView() })
    }
}

/// Crisp guide swatch tile matching Hanmo's DeskPanel SwatchGrid materiality.
private struct MobileGuideSwatch: View {
    let style: GuideStyle
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    shape
                        .fill(Color.primary.opacity(selected ? 0.11 : 0.055))
                    GuideIcon(style: style)
                        .foregroundStyle(selected ? Color.primary : Color.primary.opacity(0.5))
                        .scaleEffect(1.25)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .overlay(
                    shape.strokeBorder(Color.primary.opacity(selected ? 0.88 : 0.10), lineWidth: selected ? 2 : 0.75)
                )

                Text(LocalizedStringKey(style.name))
                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular, design: .serif))
                    .foregroundStyle(selected ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The deck's tabs in one row: each as wide as its word and an equal share of the room left over,
/// so a long word takes from the short ones instead of breaking. Where the words together are
/// wider than the row, all give way in proportion.
private struct TabRow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let natural = sizes.map(\.width).reduce(0, +) + gaps(subviews.count)
        return CGSize(width: proposal.width ?? natural, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let natural = subviews.map { $0.sizeThatFits(.unspecified).width }
        let total = natural.reduce(0, +)
        let room = max(0, bounds.width - gaps(subviews.count))
        guard total > 0 else { return }
        var x = bounds.minX
        for (view, width) in zip(subviews, natural) {
            let given = room >= total ? width + (room - total) / CGFloat(subviews.count) : width * room / total
            view.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: given, height: bounds.height))
            x += given + spacing
        }
    }

    private func gaps(_ count: Int) -> CGFloat { spacing * CGFloat(max(0, count - 1)) }
}

// MARK: - The phone's deck, for a sheet and a couplet alike

/// Whether the deck stands beside the sheet, not under it.
private func deckBeside(_ size: CGSize) -> Bool { size.width >= 600 && size.width > size.height }

/// The preview over the whole screen, and floating at its foot a glass deck of tabs as tall as
/// what the chosen one holds. Where the screen is wider than tall (an iPhone Duo open) the deck
/// floats at the side instead, or there would be no height left for the preview.
private struct EditorDeck<Tab: Hashable & Identifiable, Preview: View, Tray: View>: View {
    let tabs: [Tab]
    @Binding var tab: Tab
    let title: (Tab) -> LocalizedStringKey
    /// Given how much of it the deck covers.
    @ViewBuilder var preview: (EdgeInsets) -> Preview
    @ViewBuilder var tray: (Tab) -> Tray

    private static var sideWidth: CGFloat { 360 }
    @State private var height: CGFloat = 280
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var thumb

    var body: some View {
        GeometryReader { geo in
            let beside = deckBeside(geo.size)
            let foot = geo.safeAreaInsets.bottom
            ZStack(alignment: beside ? .trailing : .bottom) {
                // It runs on under the home indicator, so that is covered too.
                preview(beside ? EdgeInsets(top: 0, leading: 0, bottom: foot, trailing: Self.sideWidth + 12)
                               : EdgeInsets(top: 0, leading: 0, bottom: height + 4 + foot, trailing: 0))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea(edges: .bottom)
                deck
                    .frame(maxWidth: beside ? Self.sideWidth : 520)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                        if abs(h - height) > 1 { height = h }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // A folded Duo keeps its status in a column down the side, but only the top of it: what
            // is above here stands clear of that, and the desk and the deck have the whole width.
            .ignoresSafeArea(.container, edges: beside ? [] : .horizontal)
        }
        // The keyboard is for the title above: the deck stays where it is under it.
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    private var deck: some View {
        let shape = RoundedRectangle(cornerRadius: 34, style: .continuous)
        return VStack(spacing: 0) {
            tabBar
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 16)
            Group { tray(tab) }
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, alignment: .top)
        }
        // Rows that scroll sideways run on past the deck where it lies over the safe area.
        .clipShape(shape)
        .modifier(MobileDeckSurface(shape: shape, colorScheme: colorScheme))
    }

    private var tabBar: some View {
        TabRow(spacing: 2) {
            ForEach(tabs) { item in
                let active = tab == item
                Button {
                    withAnimation(.snappy(duration: 0.22)) { tab = item }
                } label: {
                    Text(title(item))
                        .font(.system(size: 14, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, 5)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .background {
                            if active { DeckThumb(shape: Capsule()).matchedGeometryEffect(id: "tab", in: thumb) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.075)))
    }
}

/// What slides under the chosen one of a row.
private struct DeckThumb<S: Shape>: View {
    let shape: S
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        shape
            .fill(colorScheme == .dark ? Color.white.opacity(0.16) : Color(.systemBackground))
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.22 : 0.08), radius: 3, y: 1)
    }
}

/// One of a few, side by side across the deck; as round as the deck's other fields.
private struct MobileSegments<Value: Hashable>: View {
    let name: LocalizedStringKey
    let options: [(value: Value, title: LocalizedStringKey)]
    @Binding var selection: Value
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var thumb

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let active = selection == option.value
                Button {
                    withAnimation(.snappy(duration: 0.22)) { selection = option.value }
                } label: {
                    Text(option.title)
                        .font(.system(size: 13.5, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if active {
                                DeckThumb(shape: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    .matchedGeometryEffect(id: "segment", in: thumb)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(3)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.075)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }
}

/// A slider over a row of places, some of them marked: the knob is drawn to those from either
/// side, and still rests on any between. As the panels' own slider otherwise.
private struct AnchorSlider: View {
    let title: LocalizedStringKey
    let reading: LocalizedStringKey
    @Binding var index: Int
    /// The last place; the first is 0.
    let last: Int
    let anchors: [(index: Int, label: Int)]
    /// With the marks' names under the track; else only the marks.
    var labelled = true

    private static let knob: CGFloat = 26
    private static let end = knob / 2 + 2
    /// How far off, in places, a mark takes the knob. Over half, and it reaches past its own place.
    private static let pull = 0.7
    @State private var held: Double?
    @GestureState private var dragging = false

    private func set(_ place: Double) {
        let near = anchors.map(\.index).min { abs(Double($0) - place) < abs(Double($1) - place) }
        let to = near.flatMap { abs(Double($0) - place) < Self.pull ? $0 : nil } ?? Int(place.rounded())
        let new = min(last, max(0, to))
        if new != index { index = new }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.system(size: 13))
                Spacer()
                Text(reading).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                let gap = max(1, geo.size.width - 2 * Self.end) / CGFloat(max(1, last))
                let x = Self.end + gap * CGFloat(index)
                ZStack(alignment: .topLeading) {
                    track(gap: gap, x: x)
                    if labelled { labels(gap: gap) }
                }
            }
            .frame(height: 2 * Self.end + (labelled ? 18 : 0))
            .environment(\.layoutDirection, .leftToRight)
        }
        .onChanged(of: dragging) { on in if !on { held = nil } }
        // One short tap a place, firmer on a mark.
        .sensoryFeedback(trigger: index) { _, now in
            anchors.contains { $0.index == now } ? .impact(weight: .medium) : .selection
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(Text(reading))
        .accessibilityAdjustableAction { way in index = min(last, max(0, index + (way == .increment ? 1 : -1))) }
    }

    private func track(gap: CGFloat, x: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(.primary.opacity(0.1))
            Capsule().fill(.primary.opacity(0.55)).frame(width: x + Self.end)
            ForEach(anchors, id: \.index) { anchor in
                Circle()
                    .fill(anchor.index < index ? Color(.systemBackground).opacity(0.75) : Color.primary.opacity(0.38))
                    .frame(width: 6, height: 6)
                    .offset(x: Self.end + gap * CGFloat(anchor.index) - 3)
            }
            Circle()
                .fill(.white)
                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                .overlay { Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5) }
                .frame(width: Self.knob, height: Self.knob)
                .padding(.horizontal, 10)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .updating($dragging) { _, on, _ in on = true }
                    .onChanged { drag in
                        let began = held ?? Double(index)
                        held = began
                        set(began + drag.translation.width / gap)
                    })
                .offset(x: x - Self.knob / 2 - 10)
                .animation(.snappy(duration: 0.16), value: index)
        }
        .frame(height: 2 * Self.end)
        .contentShape(Rectangle())
        .onTapGesture { at in set((at.x - Self.end) / gap) }
    }

    private func labels(gap: CGFloat) -> some View {
        ForEach(anchors, id: \.index) { anchor in
            let chosen = anchor.index == index
            let width = gap * 2
            Text(verbatim: "\(anchor.label)")
                .font(.system(size: 11.5, weight: chosen ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(chosen ? Color.primary : Color.secondary)
                .frame(width: width, height: 18)
                .contentShape(Rectangle())
                .onTapGesture { if index != anchor.index { index = anchor.index } }
                .offset(x: Self.end + gap * CGFloat(anchor.index) - width / 2, y: 2 * Self.end + 2)
        }
    }
}

/// The papers in a grid, and what the chosen one is like.
private struct MobilePaperTray: View {
    @Binding var paperID: String

    var body: some View {
        let paper = PaperKind.find(paperID)
        VStack(alignment: .leading, spacing: 16) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                ForEach(PaperKind.presets) { kind in
                    MobilePaperCard(kind: kind, selected: kind.id == paperID) {
                        withAnimation(.snappy(duration: 0.2)) { paperID = kind.id }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(paper.localizedName)
                        .font(.system(size: 13.5, weight: .semibold, design: .serif))
                        .foregroundStyle(.primary)
                    Text(paper.localizedDetail)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 20) {
                    PaperTraitBar(label: "洇墨", value: paper.absorbency)
                    PaperTraitBar(label: "纸涩", value: paper.friction)
                }
            }
        }
        .padding(.horizontal, 16)
    }
}

/// All the guides at once.
private struct MobileGuideRow: View {
    @Binding var style: GuideStyle

    var body: some View {
        HStack(spacing: 8) {
            ForEach(GuideStyle.allCases) { item in
                MobileGuideSwatch(style: item, selected: style == item) {
                    withAnimation(.snappy(duration: 0.2)) { style = item }
                }
            }
        }
        .padding(.horizontal, 16)
    }
}

private struct MobileDecorTray: View {
    @Binding var decor: Decor?
    let paperID: String
    let sample: SheetSpec
    var diamond = false
    let height: CGFloat

    /// Beside the sheet there is room for it; under the sheet it leaves some for that.
    static func height(in size: CGSize) -> CGFloat {
        deckBeside(size) ? 256 : min(256, max(120, size.height * 0.36))
    }

    var body: some View {
        ScrollView {
            DecorSection(decor: $decor, paperID: paperID, sample: sample, diamond: diamond, startsOpen: true, bare: true)
                .padding(.horizontal, 16)
                .padding(.top, 2)
                .padding(.bottom, 16)
        }
        .frame(height: height)
    }
}
