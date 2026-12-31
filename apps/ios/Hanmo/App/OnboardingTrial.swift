import Combine
import SwiftUI

/// The welcome's third page, on the desk just chosen, its felt, its tray and its dishes, which
/// come here from where the page before had them (`CrossingStage`): one sheet with a single guide
/// cell on it, to write one character in and press a seal beside, and under it the few things of
/// the desk that are its own: the inkstone to dip the brush in and the bowl of water to rinse it,
/// and, with the seal in the hand, the dish of paste to pat it on and its face to see how the
/// paste has taken. The page says what to do next. The sheet is shaped to the screen, with room
/// left round it, and sized so that the largest brush writes one character in its cell.
///
/// What is written is handed on, and is not in the library until the welcome puts it there: one can
/// come back from the next page and write some more.
struct OnboardingTrial: View {
    /// The sheet as it was left.
    struct Written {
        let spec: SheetSpec
        let export: (ink: Data, fine: Data?, recording: InkRecording?, width: Int, height: Int, thumbnail: UIImage?)
        /// What was in the stone.
        let ink: InkSettings
        /// How much ink the brush held, and what paste was on the seal.
        let load: Double
        let paste: SealPaste

        /// Becomes a work in the library.
        @MainActor func keep(in store: ArtworkStore) {
            var work = store.create(title: String(localized: "未命名 \(store.works.count + 1)"), spec: spec)
            work.inkWidth = export.width
            work.inkHeight = export.height
            store.saveInk(export.ink, fine: export.fine, recording: export.recording, thumbnail: export.thumbnail, for: work)
        }

        /// As the page that writes it again takes it.
        var artwork: Artwork {
            Artwork(title: "", paperID: spec.paperID, widthCM: spec.widthCM, heightCM: spec.heightCM, guide: spec.guide)
        }
    }

    /// The screen's safe area: the welcome this page stands in runs under all of it.
    let safe: EdgeInsets
    /// Told where the things on the desk lie here, for them to come from the page before.
    let stage: CrossingStage
    /// This is the page one is on, and not one gone back from.
    let up: Bool
    /// They are there. Until then the page is up without them.
    let landed: Bool
    /// Told what was written, nil where the sheet was left blank.
    let next: (Written?) -> Void

    @CurrentDesk private var desk
    @CurrentTray private var tray
    @AppStorage("feltColor") private var feltID = FeltColor.automaticID
    @Environment(\.colorScheme) private var scheme
    @Environment(\.systemScheme) private var system
    @Environment(\.trayCorner) private var trayCorner
    @Environment(\.crease) private var crease
    @Environment(\.accessibilityReduceMotion) private var still
    @AppStorage(Dish.Place.ink.key) private var inkDish = Dish.Place.ink.standard
    @AppStorage(Dish.Place.water.key) private var waterDish = Dish.Place.water.standard
    @AppStorage(Dish.Place.paste.key) private var pasteDish = Dish.Place.paste.standard
    @StateObject private var canvas = CanvasController()
    @StateObject private var hand = SealHand(trial: true)
    @State private var brush = OnboardingTrial.fresh()
    /// How much ink the brush holds, as far as the page needs to know: for the brush's picture
    /// and for what the page says.
    @StateObject private var meter = LoadMeter()
    @State private var waterEpoch = 0
    @State private var paper = PaperKind.presets[0]
    /// The paper has just been changed, and is named.
    @State private var named = false
    @State private var naming: Task<Void, Never>?
    /// The sheet that was there being torn off the one just laid.
    @State private var swap: PaperSwap?
    @State private var swapping: Task<Void, Never>?
    @State private var swapToken = UUID()
    /// 特效：光影 is on.
    @State private var lit = false
    @State private var sealing = false
    /// Where the sheet may lie, in the window: what the words above and the tools below leave.
    @State private var slot = CGRect.zero
    @State private var canvasFrame = CGRect.zero
    /// The sheet as it was laid, for keeping what is written on it.
    @State private var sheet: SheetSpec?
    /// The size the sheet was last laid for.
    @State private var laid = CGSize.zero
    @State private var relaying: Task<Void, Never>?
    @State private var settling: Task<Void, Never>?
    /// The stone itself lies on the dock, in place of its picture.
    @State private var stoneOut = false
    /// The screen's own, for what lies in them.
    @State private var corners: ScreenCorners?

    /// 斗笔, at its own size: the sheet is sized to it, so that it looks in the inkstone as it
    /// does on the desk.
    private static let kind = BrushKind.presets[3]
    /// White, black and red, each with the ink that shows on it, and on the red a paste that does.
    private static let papers = [PaperKind.presets[0], PaperKind.find("hei"), PaperKind.find("sajin")]
    private static func ink(on paper: PaperKind) -> InkSettings {
        var ink = InkSettings()
        if paper.flecks > 0 { ink.color = .gold } else if paper.isDark { ink.color = .white }
        return ink
    }
    private var ink: InkSettings { Self.ink(on: paper) }
    private static func paste(on paper: PaperKind) -> SealPaste { paper.flecks > 0 ? .gold : .cinnabar }
    /// How far in from the tray's edge what lies in it is kept.
    private static let trayPad: CGFloat = 14

    /// A dry brush, and ink in the stone for it.
    static func fresh(_ ink: InkSettings = InkSettings()) -> BrushState {
        let brush = BrushState()
        brush.kind = kind
        fill(brush, with: ink)
        return brush
    }

    /// The ink in the stone, and what the brush has taken up of it, is this one now.
    private static func fill(_ brush: BrushState, with ink: InkSettings) {
        brush.pigment = ink.pigment
        brush.poolPigment = ink.pigment
        brush.metal = ink.metal
        brush.poolMetal = ink.metal
        brush.chalk = ink.chalk
        brush.poolChalk = ink.chalk
        brush.waterMurk = .zero
        brush.waterMilk = 0
    }

    var body: some View {
        // For the system's own bar, glass and all: it knows where a bar's buttons go, along the
        // top or, on an iPhone Duo, in the column down the right under the status bar.
        NavigationStack {
            page
                .toolbarBackground(.hidden, for: .navigationBar)
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var page: some View {
        GeometryReader { geo in
            // A phone on its side has no height to stack things in: they go down the right.
            // So they do on the inside of a Duo, wider than it is tall and not much taller:
            // stacked there, the sheet is small between them with the screen empty either side.
            let beside = geo.size.height < 700 && geo.size.width > geo.size.height
            // The column they go down: wider where the screen has the width to spare.
            let column: CGFloat = geo.size.width >= 800 ? 340 : 270
            let inner = isInner(geo.size)
            ZStack {
                WoodSurface()
                felt
                PaperCanvas(controller: canvas, brush: brush, insets: insets)
                    .opacity(landed ? 1 : 0)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { canvasFrame = $0 }
                Group {
                    if inner {
                        HStack(spacing: 0) {
                            sheetSlot
                            sideTray(width: crease.map { geo.size.width - $0 } ?? column + safe.trailing)
                        }
                    } else if beside {
                        HStack(spacing: 0) {
                            sheetSlot
                            VStack(spacing: 14) {
                                words(inTray: false)
                                dock(width: column, stacked: true)
                                proceed(inTray: false)
                            }
                            .frame(width: column)
                            .padding(.trailing, max(safe.trailing, 16))
                            .padding(.vertical, 12)
                        }
                    } else {
                        VStack(spacing: 0) {
                            words(inTray: false)
                                // Under the marks of how far through the welcome this is.
                                .padding(.top, OnboardingView.marks(safe) + 24)
                                .padding(.horizontal, max(60, safe.leading, safe.trailing))
                            sheetSlot
                            if OnboardingView.isTall(geo.size) {
                                footTray(width: geo.size.width).padding(.top, 14)
                            } else {
                                dock(width: geo.size.width, stacked: false).padding(.top, 14)
                                proceed(inTray: false)
                                    .padding(.top, 16)
                                    .padding(.bottom, max(safe.bottom, 20) + 8)
                            }
                        }
                    }
                }
                if let swap { PaperSwapOverlay(swap: swap).id(swap.id) }
                // Over everything on the desk, as it falls there.
                if lit, landed { DeskLight(paused: !up, trial: DeskLight.sample) }
            }
            .background { ScreenCornerReader(corners: $corners) }
            // The time is over the tray there, and is to be read on that.
            .toolbarColorScheme((inner ? !tray.dark : desk.isLight) ? .light : .dark, for: .navigationBar)
            .toolbar { if !inner { bar } }
        }
        .ignoresSafeArea()
        .task {
            lay()
            stage.look = look
            if landed { scheduleSettle() }
        }
        .onChanged(of: slot) { _ in
            guard laid != .zero else { return lay() }
            // It may be on its way to another size: laid anew for that one, and not for each between.
            relaying?.cancel()
            relaying = Task {
                try? await Task.sleep(for: .seconds(0.12))
                if !Task.isCancelled { lay() }
            }
        }
        .onChanged(of: landed) { if $0 { scheduleSettle() } }
        .onChanged(of: up) { up in
            guard !up else {
                // Come back to from the page after it, where everything lies as it did.
                if landed { scheduleSettle() }
                return
            }
            // The stone is drawn over the window: it is put down before anything is moved.
            settling?.cancel()
            settling = nil
            swapping?.cancel()
            swapping = nil
            swapToken = UUID()
            stoneOut = false
            sealing = false
            swap = nil
        }
        .onDisappear {
            settling?.cancel()
            settling = nil
            swapping?.cancel()
            swapping = nil
            swapToken = UUID()
            relaying?.cancel()
            naming?.cancel()
        }
        .onChanged(of: look) { stage.look = $0 }
        .onChanged(of: paper) { canvas.setPaper($0) }
        .onChanged(of: sealing) { on in
            if on { hand.takeUp() }
            canvas.setSeal(on ? hand : nil)
        }
        .task(id: up) {
            guard up else { return }
            while !Task.isCancelled {
                let load = Double(brush.load)
                if abs(load - meter.value) > 0.004 { meter.value = load }
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
    }

    /// The stone can be shown once the page has come up under it: it is drawn over the whole
    /// window, and takes no part in the page's coming up.
    private func scheduleSettle() {
        settling?.cancel()
        settling = Task {
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled, up, landed else { return }
            stoneOut = SealArt.solid
        }
    }

    /// The inside of a Duo on its side: the status bar is at the head of a column of its own down
    /// the right, with nothing under it. The tray is all of that side there, and everything there is
    /// to press lies in it.
    private func isInner(_ size: CGSize) -> Bool {
        size.height < 700 && size.width > size.height && Device.isPhone && safe.trailing > 16
    }

    /// What the things on the desk are made of, for the stage.
    private var look: CrossingStage.Look {
        var look = CrossingStage.Look(felt: FeltColor.find(feltID, dark: (system ?? scheme) == .dark).rgb, tray: tray, desk: desk, corner: trayCorner, dark: (system ?? scheme) == .dark, paper: paper)
        if isInner(canvasFrame.size), let corners {
            look.feltCorners = feltCorners
            look.trayCorners = RectangleCornerRadii(topLeading: trayCorner, bottomLeading: trayCorner,
                                                    bottomTrailing: max(trayCorner, corners.bottomRight), topTrailing: max(trayCorner, corners.topRight))
        } else if OnboardingView.isTall(canvasFrame.size), let corners {
            look.trayCorners = RectangleCornerRadii(topLeading: trayCorner, bottomLeading: max(trayCorner, corners.bottomLeft),
                                                    bottomTrailing: max(trayCorner, corners.bottomRight), topTrailing: trayCorner)
        }
        return look
    }

    /// Where the felt lies, in the window.
    private var feltFrame: CGRect {
        // By the corners of a Duo's screen as far in from the one side as from the other, for its own
        // to go round the same middle.
        isInner(canvasFrame.size) ? slot.insetBy(dx: 12, dy: 12) : slot.insetBy(dx: 14, dy: 10)
    }

    private var feltCorners: RectangleCornerRadii? {
        isInner(canvasFrame.size) ? corners?.concentric(with: feltFrame.offsetBy(dx: -canvasFrame.minX, dy: -canvasFrame.minY)) : nil
    }

    /// There is ink on the brush to write with.
    private var inked: Bool { meter.value > 0.02 }

    // MARK: Pieces

    private static let hints: [LocalizedStringResource] = ["先把笔伸进砚台里蘸墨", "用手指或 Apple Pencil，在格子里写", "试试双指点按撤销"]

    /// Lettered for what they are on, the desk or the tray.
    private func words(inTray: Bool) -> some View {
        let bright = inTray ? tray.lettering.bright : desk.textColor
        let plain = inTray ? tray.lettering.color : desk.textColor.opacity(0.7)
        let shadow = inTray ? tray.lettering.cut : desk.textShadow, blur: CGFloat = inTray ? 0 : 3
        return VStack(spacing: 6) {
            Text("写一个字试试")
                .font(.system(size: 22, weight: .semibold, design: .serif))
                .foregroundStyle(bright)
                .shadow(color: shadow, radius: blur, y: 1)
            // What to do next: dip, then write; with the seal, what the seal's own hand says. Its place
            // is as tall as the longest of the page's own lines, whichever is up, and a longer one of
            // the seal's hangs down out of it over the edge of the felt: the sheet is fitted into what
            // is left under this, and would be laid anew at every change of height.
            ZStack {
                ForEach(Self.hints, id: \.key) { Text($0).font(.system(size: 14)) }
            }
            .frame(minHeight: 30)
            .frame(maxWidth: .infinity)
            .hidden()
            .overlay(alignment: .top) {
                ZStack(alignment: .top) {
                    if named {
                        Text(paper.localizedName)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(bright)
                            .shadow(color: shadow, radius: blur, y: 1)
                            .frame(minHeight: 30)
                            .id(paper.id)
                            .transition(.opacity)
                    } else if sealing {
                        SealTipView(hand: hand)
                    } else {
                        // Once something is written, how to take it back.
                        let now = canvas.canUndo ? 2 : inked ? 1 : 0
                        Text(Self.hints[now])
                            .font(.system(size: 14))
                            .foregroundStyle(plain)
                            .shadow(color: shadow, radius: blur, y: 1)
                            .frame(minHeight: 30)
                            .id(now)
                            .transition(.opacity)
                    }
                }
                .frame(height: 60, alignment: .top)
                .allowsHitTesting(false)
            }
        }
        .multilineTextAlignment(.center)
        .animation(.easeOut(duration: 0.2), value: sealing)
        .animation(.easeOut(duration: 0.2), value: named)
        .animation(.easeOut(duration: 0.2), value: inked)
        .animation(.easeOut(duration: 0.2), value: canvas.canUndo)
    }

    /// The felt the sheet lies on, over what the words and the tools leave of the desk. It goes
    /// where the sheet goes when that is zoomed or moved, as on the desk.
    private var felt: some View {
        // Before the page is laid out there is no room to take it from, and an inset of nothing
        // lies at infinity.
        let known = slot.width > 80 && slot.height > 80 && canvasFrame.width > 1
        let own = known ? feltFrame : .zero
        return FeltUnderSheet(view: canvas.sheetView, radii: known ? feltCorners : nil)
            .frame(width: max(1, own.width), height: max(1, own.height))
            .placed { if known { stage.to.felt = $0 } }
            .position(x: own.midX - canvasFrame.minX, y: own.midY - canvasFrame.minY)
            .opacity(known && landed ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// The room the sheet is fitted into; the canvas itself lies under the whole page.
    private var sheetSlot: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { now in
                // Only its side moves as the hinge is bent: the felt goes along with the tray's.
                let bends = laid != .zero && !still && abs(now.height - slot.height) < 1 && abs(now.minX - slot.minX) < 1
                withAnimation(bends ? .spring(duration: 0.45, bounce: 0) : nil) { slot = now }
            }
            .allowsHitTesting(false)
    }

    /// Another go; and what else there is to try: a new sheet of another paper at every touch, round and round,
    /// and the light of 特效 across the desk.
    @ToolbarContentBuilder
    private var bar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            clearButton
                .onDeskBar(desk)
                // The bar keeps the picture it first made of an icon, in use or out of it.
                .id(canvas.canUndo)
        }
        ToolbarItem(placement: .topBarTrailing) { paperButton.onDeskBar(desk) }
        // Each in a glass of its own: the one of them is filled while it is on.
        if #available(iOS 26, *) { ToolbarSpacer(.fixed, placement: .topBarTrailing) }
        ToolbarItem(placement: .topBarTrailing) {
            if lit, #available(iOS 26, *) {
                // An icon is cut for what it lies on: light into dark, and dark into light.
                lightButton.buttonStyle(.glassProminent)
                    .tint(filled)
                    .environment(\.colorScheme, desk.isLight ? .dark : .light)
            } else {
                lightButton.onDeskBar(desk)
            }
        }
    }

    /// A button as the system's bar has it, where there is no bar: a round of glass, filled while
    /// what it is for is on.
    private struct RoundButton: ButtonStyle {
        let light: Bool
        var fill: Color?

        func makeBody(configuration: Configuration) -> some View {
            let face = configuration.label
                .labelStyle(.iconOnly)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
                .environment(\.colorScheme, light == (fill == nil) ? .light : .dark)
            if let fill, #available(iOS 26, *), !Perf.noGlass {
                face.glassEffect(.regular.tint(fill).interactive(), in: Circle())
            } else if let fill {
                face.background(Circle().fill(fill))
            } else {
                face.deskGlass(in: Circle()).environment(\.colorScheme, light ? .light : .dark)
            }
        }
    }

    private var filled: Color { desk.isLight ? OnboardingView.ink : .white }

    /// The same sheet laid again bare at once, with nothing of the desk's throwing away of the
    /// old one.
    private var clearButton: some View {
        Button { lay(again: true) } label: { Label("清除", icon: .trash) }
            .disabled(!canvas.canUndo)
    }

    private var paperButton: some View {
        Button {
            let at = Self.papers.firstIndex { $0.id == paper.id } ?? 0
            change(to: Self.papers[(at + 1) % Self.papers.count])
        } label: {
            Label("换纸", icon: .paper)
        }
        .disabled(swap != nil || swapping != nil)
        .accessibilityValue(Text(paper.localizedName))
    }

    private var lightButton: some View {
        Button { lit.toggle() } label: { Label("光影", icon: .sparkles) }
            .accessibilityAddTraits(lit ? .isSelected : [])
    }

    /// A bare sheet of another paper, the one that was there torn off it with what is written on it,
    /// as on the desk. One zoomed is eased back to rest first, for all of it to be taken off.
    private func change(to new: PaperKind) {
        guard swap == nil, swapping == nil else { return }
        func lay() {
            paper = new
            // Its own ink and paste come with it, and clean water.
            Self.fill(brush, with: Self.ink(on: new))
            waterEpoch += 1
            hand.paste = Self.paste(on: new)
            canvas.resetZoom()
            self.lay(again: true, on: new)
            name()
        }
        guard !still, Compat.shaderEffects else { return lay() }
        let token = UUID()
        swapToken = token
        swapping = Task {
            defer { if swapToken == token { swapping = nil } }
            if canvas.isZoomed { await canvas.unzoom() }
            guard !Task.isCancelled, swapToken == token, swap == nil else { return }
            guard let from = canvas.sheetFrame,
                  let old = canvas.picture(guides: true, lying: true, maxSide: Int(max(from.width, from.height) * UIScreen.main.scale)) else { return lay() }
            let next = PaperSwap(old: old, from: from, tint: paper.tint)
            swap = next
            // Its picture is up before the sheet under it is changed.
            try? await Task.sleep(for: .seconds(0.05))
            guard !Task.isCancelled, swapToken == token, swap?.id == next.id else { return }
            lay()
            try? await Task.sleep(for: .seconds(0.04))
            guard !Task.isCancelled, swapToken == token, swap?.id == next.id else { return }
            swap?.start = Date()
            try? await Task.sleep(for: .seconds(PaperSwap.takes))
            if !Task.isCancelled, swapToken == token, swap?.id == next.id { swap = nil }
        }
    }

    /// Says for a moment which paper it now is.
    private func name() {
        naming?.cancel()
        named = true
        naming = Task {
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled { named = false }
        }
    }

    /// The inkstone and the water, or with the seal in the hand its paste and its face; and
    /// the brush and the seal themselves, whichever is touched being the one in the hand.
    private func dock(width: CGFloat, stacked: Bool) -> some View {
        things(width: width, stacked: stacked)
            .padding(Self.trayPad)
            .traySurface(reach: EdgeInsets(), against: [], screen: nil)
            .placed { stage.to.tray = $0 }
            .opacity(landed ? 1 : 0)
    }

    /// The tray as all of the foot of a tall, narrow phone, up against its edges: the things to write
    /// with, and under them, as wide as they are, the way on.
    private func footTray(width: CGFloat) -> some View {
        VStack(spacing: 18) {
            things(width: width, stacked: false)
            // `things` leaves as much at either side.
            proceed(inTray: true).padding(.horizontal, 24)
        }
        .padding(.top, 22)
        // The line along the foot of the screen lies in what is left under the button.
        .padding(.bottom, max(safe.bottom - 6, 20))
        .frame(width: width)
        .traySurface(reach: EdgeInsets(), against: [.leading, .bottom, .trailing], screen: corners)
        .placed { stage.to.tray = $0 }
        .opacity(landed ? 1 : 0)
    }

    /// The tray as all of the screen's side, up against its edges: what the page says at its head,
    /// the things to write with in the middle, and along its foot what there is to press.
    private func sideTray(width: CGFloat) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            words(inTray: true)
            things(width: width - 16, stacked: true).padding(.top, 24)
            Spacer(minLength: 12)
            HStack(spacing: 12) {
                clearButton.buttonStyle(RoundButton(light: !tray.dark))
                paperButton.buttonStyle(RoundButton(light: !tray.dark))
                lightButton.buttonStyle(RoundButton(light: !tray.dark, fill: lit ? (tray.dark ? .white : OnboardingView.ink) : nil))
                proceed(inTray: true)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 22)
        .frame(width: width)
        .frame(maxHeight: .infinity)
        .traySurface(reach: EdgeInsets(), against: [.top, .trailing, .bottom], screen: corners)
        .placed { stage.to.tray = $0 }
        .opacity(landed ? 1 : 0)
    }

    private func things(width: CGFloat, stacked: Bool) -> some View {
        // Down the side of a screen with room to spare, the inside of a Duo, they are as large
        // as the column lets them be; on a phone on its side, small enough to leave it height.
        let roomy = stacked && width > 300
        let bowl = stacked ? min(roomy ? 190 : 96, (width - 28 - 10) / 2) : min(124, (width - 24 - 24 - 124 - 20) / 2)
        let high = stacked ? (roomy ? 66 : 48) : (bowl - 6) / 2
        // Side by side under the bowls, each tool has half the dock; one over the other, its own width.
        let wide = stacked ? (width - 28 - 6) / 2 : 124
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        let picture = { [tray] in
            AnyView(tools(high: high, wide: wide, stacked: stacked)
                .environment(\.trayLettering, tray.lettering).environment(\.colorScheme, tray.dark ? .dark : .light))
        }
        return layout {
            HStack(spacing: 10) {
                ZStack {
                    if sealing {
                        SealDish(hand: hand, dish: Dish.find(pasteDish))
                    } else {
                        InkstoneCanvas(brush: brush, ink: ink, brushKind: Self.kind, dish: Dish.find(inkDish))
                            .dishShade()
                    }
                }
                .frame(width: bowl, height: bowl)
                .placed { stage.to.dishes[.ink] = $0 }
                ZStack {
                    if sealing {
                        SealFaceView(hand: hand)
                            .opacity(canvas.sealAway ? 0 : 1)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { canvas.setSealHome($0) }
                            // Its knob reaches out past its place, and is not to be cut off at the tray's rim.
                            .padding(roomy ? 14 : 0)
                    } else {
                        InkstoneCanvas(brush: brush, ink: ink, brushKind: Self.kind, water: true, epoch: waterEpoch, dish: Dish.find(waterDish))
                            .dishShade()
                    }
                }
                .frame(width: bowl, height: bowl)
                .placed { stage.to.dishes[.water] = $0 }
            }
            tools(high: high, wide: wide, stacked: stacked)
                .placed { stage.to.tools = $0 }
        }
        .onAppear { stage.tools = picture }
        .onChanged(of: width) { _ in stage.tools = picture }
        .onChanged(of: stoneOut) { canvas.setDeskUp($0) }
    }

    private func tools(high: CGFloat, wide: CGFloat, stacked: Bool) -> some View {
        let layout = stacked ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(spacing: 6))
        return layout {
            tool(on: !sealing, high: high, wide: wide, label: "毛笔 \(Self.kind.localizedName)") { sealing = false } picture: {
                let scale = min(0.8, (high - 12) / BrushHead.metrics(Self.kind).diameter)
                let m = BrushHead.metrics(Self.kind, scale: scale)
                // All of it in the middle of its place, as much room before its tip as after its handle.
                BrushHead(kind: Self.kind, ink: ink.color.rgb.color, load: meter.value, scale: scale)
                    .frame(width: wide - 22, height: m.diameter + 8)
                    .shadow(color: .black.opacity(0.35), radius: 3, x: 2, y: 4)
            }
            tool(on: sealing, high: high, wide: wide, label: "印章") { sealing = true } picture: {
                let tall = min(SealStone.metrics(scale: 0.8).thickness * 1.24, high - 14)
                let wide = tall * (SealArt.side.map { $0.size.width / max($0.size.height, 1) } ?? 2.27)
                SealStone(scale: tall / 1.24 / SealStone.metrics().thickness, paste: Self.paste(on: paper))
                    .frame(width: wide, height: tall)
                    // The picture has more room after the stone and under it than before and over it.
                    .offset(x: wide * 0.023, y: tall * 0.026)
                    .shadow(color: .black.opacity(0.35), radius: 3, x: 2, y: 4)
            }
        }
    }

    private func tool<Picture: View>(on: Bool, high: CGFloat, wide: CGFloat, label: LocalizedStringKey, action: @escaping () -> Void,
                                     @ViewBuilder picture: () -> Picture) -> some View {
        // Its corners go round the same middle as the tray's, which are so much further out.
        let shape = RoundedRectangle(cornerRadius: max(6, trayCorner - Self.trayPad), style: .circular)
        return Button(action: action) {
            picture()
                .frame(width: wide, height: high)
                .background(shape.fill(Color.primary.opacity(on ? 0.1 : 0)))
                .clipShape(shape)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
        .animation(.easeOut(duration: 0.15), value: on)
    }

    /// In the tray it takes what room the other buttons leave.
    private func proceed(inTray: Bool) -> some View {
        let onLight = inTray ? !tray.dark : desk.isLight
        return Button(action: leave) {
            Text("继续")
                .font(.system(size: 17, weight: .semibold))
                // Ink on what is light, paper on what is dark.
                .foregroundStyle(onLight ? .white : OnboardingView.ink)
                .frame(minWidth: inTray ? nil : 220, maxWidth: inTray ? .infinity : nil, minHeight: 54)
                .background(Capsule().fill(onLight ? OnboardingView.ink : .white))
        }
        .buttonStyle(.plain)
        .disabled(swap != nil || swapping != nil)
    }

    private func leave() {
        guard swap == nil, swapping == nil else { return }
        // The stone is drawn over the window: its picture takes its place for the page to go.
        stoneOut = false
        canvas.setSeal(nil)
        next(written())
    }

    private func written() -> Written? {
        guard canvas.canUndo, var spec = sheet, let export = canvas.export() else { return nil }
        spec.paperID = paper.id
        return Written(spec: spec, export: export, ink: ink, load: Double(brush.load), paste: Self.paste(on: paper))
    }

    // MARK: The sheet

    /// The sheet's room less the space left round it: the sheet does not fill the screen.
    private var room: CGRect {
        slot.insetBy(dx: max(12, slot.width * 0.12), dy: max(8, slot.height * 0.04))
    }

    /// What covers the canvas round the sheet's room.
    private var insets: EdgeInsets {
        guard slot.width > 1, canvasFrame.width > 1 else { return EdgeInsets() }
        let slot = room
        return EdgeInsets(top: max(0, slot.minY - canvasFrame.minY), leading: max(0, slot.minX - canvasFrame.minX),
                          bottom: max(0, canvasFrame.maxY - slot.maxY), trailing: max(0, canvasFrame.maxX - slot.maxX))
    }

    /// Places the sheet's crossing target for the current room, without rebuilding the sheet.
    private func placeSheet(width: Double, height: Double) {
        let rest = room.insetBy(dx: PaperCanvasView.restPad, dy: PaperCanvasView.restPad)
        let fit = min(rest.width / width, rest.height / height)
        stage.to.sheet = CGRect(x: rest.midX - width * fit / 2, y: rest.midY - height * fit / 2, width: width * fit, height: height * fit)
    }

    /// Lays a sheet in the shape of its room, with one square cell in the middle of it, and
    /// sizes the brush and the seal to that cell. A sheet already written on is left as it is
    /// when the screen turns.
    private func lay(again: Bool = false, on kind: PaperKind? = nil) {
        let paper = kind ?? paper
        guard canvas.view != nil, slot.width > 80, slot.height > 80, again || slot.size != laid else { return }
        if !again, laid != .zero, canvas.canUndo {
            laid = slot.size
            if let sheet { placeSheet(width: sheet.widthCM, height: sheet.heightCM) }
            return
        }
        laid = slot.size
        // The canvas keeps the sheet 16 clear of its room's edges. Nearly square, whatever
        // the room: the one cell is square, and paper far past it either way is paper wasted.
        let room = room
        let aspect = min(1.25, max(0.8, Double((room.width - 32) / max(1, room.height - 32))))
        let guide = GuideConfig(style: .mi, rows: 1, cols: 1, margin: 0.09, fit: .square)
        // The cell is five of the brush's full widths across: a finger writes at about half
        // that width, strokes a tenth of the cell. The seal prints as large as the brush is wide.
        let short = Self.kind.widthCM * 5 / (1 - 2 * guide.margin)
        // To the millimetre, as a sheet's size is shown and kept.
        let width = aspect >= 1 ? (short * aspect * 10).rounded() / 10 : (short * 10).rounded() / 10
        let height = aspect >= 1 ? (short * 10).rounded() / 10 : (short / aspect * 10).rounded() / 10
        hand.sizeCM = Self.kind.widthCM
        canvas.setPaper(paper)
        canvas.setGuide(guide)
        canvas.setEvaporation(ink.evaporation)
        canvas.layOut(widthCM: width, heightCM: height, ink: nil)
        sheet = SheetSpec(paperID: paper.id, widthCM: width, heightCM: height, guide: guide)
        placeSheet(width: width, height: height)
        if sealing { canvas.setSeal(hand) }
    }
}
