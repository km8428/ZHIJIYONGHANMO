import SwiftUI

/// 作品集：每件作品是一张摊在桌上的纸，可以收进文件夹。
struct GalleryView: View {
    @EnvironmentObject private var store: ArtworkStore
    @EnvironmentObject private var pro: ProStore
    /// Thumbnails report where they are, as the source of the zoom into the desk.
    @ObservedObject var frames: ThumbnailFrames
    /// Counts the touches on the tab bar's button for a new sheet.
    var newRequest = 0
    let onOpen: (Artwork) -> Void

    @State private var creating = false
    @State private var created: Artwork?
    @State private var renaming: Artwork?
    @State private var newTitle = ""
    @State private var deleting: Artwork?

    /// The folder being looked into; nil on the top level.
    @State private var folderID: UUID?
    @State private var namingFolder = false
    @State private var renamingFolder: WorkFolder?
    @State private var folderName = ""
    @State private var dropTarget: UUID?

    @State private var selecting = false
    @State private var selection: Set<UUID> = []
    @State private var confirmingDelete = false
    @State private var paywall: PaywallReason?
    /// A work being played back, with how it was written.
    @State private var replay: (work: Artwork, recording: InkRecording)?

    /// Sheets packed in columns at their own proportions, without captions, instead of the
    /// captioned grid.
    @AppStorage("galleryWaterfall") private var waterfall = true

    @Environment(\.horizontalSizeClass) private var sizeClass
    @CurrentDesk private var desk
    private var cream: Color { desk.textColor }
    private var scheme: ColorScheme { desk.isLight ? .light : .dark }

    private var folder: WorkFolder? { store.folders.first { $0.id == folderID } }
    private var shownWorks: [Artwork] { store.shown(in: folder?.id) }
    private var shownFolders: [WorkFolder] { folder == nil ? store.folders : [] }

    var body: some View {
        NavigationStack {
            content
                .background { WoodSurface().ignoresSafeArea() }
                .galleryBarEdge()
                .navigationTitle(navTitle)
                .toolbarTitleDisplayMode(.inlineLarge)
                .modifier(Subtitle(text: selecting ? nil : Text("\(shownWorks.count) 件作品")))
                .toolbar { toolbar }
                // Told outright: left to itself the system goes by how light the desk is under the bar, and
                // on one of a middle tone gives the title and the status bar the other colour than ours.
                .toolbarColorScheme(desk.isLight ? .light : .dark, for: .navigationBar)
                .tint(cream)
        }
        // The bar takes its tone from the desk: light on a dark desk. Not the sheets below.
        .environment(\.colorScheme, scheme)
        .fullScreenCover(isPresented: Binding(get: { replay != nil }, set: { if !$0 { replay = nil } })) {
            if let replay {
                PlaybackView(artwork: replay.work, recording: replay.recording) { TrayThings(session: DeskSession(), paper: replay.work.paper) }
            }
        }
        .sheet(isPresented: $creating, onDismiss: {
            // The desk is presented over the gallery, so wait for this sheet to be gone.
            guard let work = created else { return }
            created = nil
            // And for SwiftUI to be done putting it away: opening a work commits the flight's
            // transaction there and then, and a layout from in here, while SwiftUI still holds
            // the sheet's state, is an exclusive access violation, which is a crash.
            DispatchQueue.main.async { onOpen(work) }
        }) {
            NewWorkSheet { work in
                var work = work
                if let id = folder?.id {
                    work.folderID = id
                    store.update(work)
                }
                created = work
                creating = false
            }
            .sheetEditorSizing()
        }
        .onChanged(of: newRequest) { _ in startNew() }
        .sheet(item: $paywall) { PaywallView(reason: $0) }
        .alert("重命名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("作品名", text: $newTitle)
            Button("好") {
                if var work = renaming, !newTitle.trimmingCharacters(in: .whitespaces).isEmpty {
                    work.title = newTitle
                    store.update(work)
                }
                renaming = nil
            }
            Button("取消", role: .cancel) { renaming = nil }
        }
        .alert(renamingFolder == nil ? "新建文件夹" : "重命名文件夹", isPresented: $namingFolder) {
            TextField("文件夹名", text: $folderName)
            Button("好") {
                let name = folderName.trimmingCharacters(in: .whitespaces)
                if let target = renamingFolder {
                    if !name.isEmpty { store.renameFolder(target.id, to: name) }
                } else {
                    store.createFolder(name: name.isEmpty ? String(localized: "文件夹 \(store.folders.count + 1)") : name)
                }
                renamingFolder = nil
            }
            Button("取消", role: .cancel) { renamingFolder = nil }
        }
    }

    @ViewBuilder
    private var content: some View {
        if shownWorks.isEmpty && shownFolders.isEmpty {
            VStack(spacing: 14) {
                Text(folder == nil ? "案上无纸" : "文件夹是空的")
                    .font(.system(size: 26, weight: .semibold, design: .serif))
                    .foregroundStyle(cream.opacity(0.85))
                Text(folder == nil ? "点下方的「+」，开始第一幅字。" : "把作品拖到文件夹上，或在这里铺一张新纸。")
                    .font(.system(size: 15, design: .serif))
                    .foregroundStyle(cream.opacity(0.55))
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                // One layout for both views, so every card keeps its identity and
                // slides to its new place when the view is switched.
                GalleryLayout(waterfall: waterfall, phone: compact) {
                    ForEach(shownFolders) { folderCard($0) }
                    ForEach(shownWorks) { card($0) }
                }
                // Side margins are the ones the bar's large title stands on (16 narrow, 20 wide),
                // so the cards line up under it.
                .padding(.horizontal, compact ? 16 : 20)
                .padding(.vertical, compact ? 16 : 24)
                .animation(.spring(duration: ProcessInfo.processInfo.arguments.contains("-slowTransitions") ? 8 : 0.55, bounce: 0.14), value: waterfall)
            }
        }
    }

    // MARK: Toolbar

    private var compact: Bool { sizeClass == .compact }

    private var navTitle: Text {
        if selecting { return Text("已选 \(selection.count) 件") }
        if let folder { return Text(verbatim: folder.name) }
        return Text(verbatim: "翰墨")
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if folder != nil {
            BarGroup(placement: .topBarLeading, tint: cream) {
                // Also a drop target: dragging a work here takes it out of the folder.
                Button { leaveFolder() } label: { Label("返回作品集", icon: .chevronLeft) }
                    .dropDestination(for: String.self) { ids, _ in
                        move(ids, to: nil)
                    }
            }
        }
        if selecting {
            BarGroup(placement: .topBarTrailing, tint: cream) {
                Menu {
                  Group {
                    if folder != nil {
                        Button {
                            finish { store.move(selection, to: nil) }
                        } label: {
                            Label("移出文件夹", icon: .arrowUpLeft)
                        }
                    }
                    ForEach(store.folders.filter { $0.id != folder?.id }) { target in
                        Button {
                            finish { store.move(selection, to: target.id) }
                        } label: {
                            Label(verbatim: target.name, icon: .folder)
                        }
                    }
                    Button {
                        let target = store.createFolder(name: String(localized: "文件夹 \(store.folders.count + 1)"))
                        finish { store.move(selection, to: target.id) }
                    } label: {
                        Label("新建文件夹并移入", icon: .folderPlus)
                    }
                  }
                  .menuRows()
                } label: {
                    Label("移动", icon: .folder)
                }
                .disabled(selection.isEmpty)
                Button {
                    confirmingDelete = true
                } label: {
                    Label("删除", icon: .trash)
                }
                .disabled(selection.isEmpty)
                .confirmationDialog("删除选中的 \(selection.count) 件作品？此操作无法撤销", isPresented: $confirmingDelete, titleVisibility: .visible) {
                    Button("删除", role: .destructive) { finish { store.delete(selection) } }
                    Button("取消", role: .cancel) {}
                }
                Button {
                    finish {}
                } label: {
                    Label("完成", icon: .checkmark)
                }
            }
        } else {
            // One button: the rest is under it. A new sheet is the tab bar's to lay. It is the
            // system's own button, glass and all, as the tab bar under it is the system's.
            if !(shownWorks.isEmpty && shownFolders.isEmpty) || folder == nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Group {
                            if !shownWorks.isEmpty {
                                Button {
                                    selecting = true
                                } label: {
                                    Label("选择", icon: .checkCircleFill)
                                }
                            }
                            layoutButton
                            folderButton
                        }
                        .menuRows()
                    } label: {
                        Label("更多", icon: .ellipsis)
                    }
                    .onDeskBar(desk)
                }
            }
            NewSheetBarItem()
        }
    }

    /// Lays a new sheet, in the folder being looked into if there is one.
    private func startNew() {
        withAnimation(.spring(duration: 0.35)) {
            selecting = false
            selection = []
        }
        // The free plan holds only so many works of one's own.
        if pro.canAdd(to: store.ownCount) { creating = true } else { paywall = .works }
    }

    @ViewBuilder
    private var layoutButton: some View {
        if !(shownWorks.isEmpty && shownFolders.isEmpty) {
            Button {
                waterfall.toggle()
            } label: {
                Label(waterfall ? "切换到网格视图" : "切换到瀑布流视图",
                      icon: waterfall ? .grid : .waterfall)
            }
        }
    }

    @ViewBuilder
    private var folderButton: some View {
        if folder == nil {
            Button {
                renamingFolder = nil
                folderName = ""
                namingFolder = true
            } label: {
                Label("新建文件夹", icon: .folderPlus)
            }
        }
    }

    private func finish(_ action: () -> Void) {
        withAnimation(.spring(duration: 0.35)) {
            action()
            selecting = false
            selection = []
        }
    }

    private func leaveFolder() {
        withAnimation(.spring(duration: 0.35)) {
            folderID = nil
            selecting = false
            selection = []
        }
    }

    /// Moves dragged works (their ids as strings) into a folder, or out to the top level.
    private func move(_ ids: [String], to target: UUID?) -> Bool {
        let works = Set(ids.compactMap(UUID.init(uuidString:)))
        guard !works.isEmpty else { return false }
        withAnimation(.spring(duration: 0.35)) { store.move(works, to: target) }
        return true
    }

    // MARK: Cards

    /// Captions go at once when the cards start to move and come back once they have landed,
    /// so they are never seen trailing after their sheets.
    private var captionFade: Animation {
        let slow: Double = ProcessInfo.processInfo.arguments.contains("-slowTransitions") ? 14 : 1
        return waterfall ? .easeOut(duration: 0.12 * slow) : .easeIn(duration: 0.22 * slow).delay(0.3 * slow)
    }

    private func thumbnail(_ work: Artwork) -> some View {
        ZStack {
            if let part = work.couplet {
                // Not a sheet but what its sheets hang on: each of them has its own edge.
                CoupletThumbnail(sheets: store.members(of: work), spec: part.spec)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            } else if let image = store.thumbnail(for: work) {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .modifier(TornEdge())
            } else {
                Rectangle()
                    .fill(work.paper.tint.color)
                    .aspectRatio(work.widthCM / work.heightCM, contentMode: .fit)
                    .modifier(TornEdge())
            }
        }
    }

    private func caption(_ work: Artwork) -> String {
        if let part = work.couplet {
            if part.spec.single { return "\(work.paper.localizedName) · " + String(localized: "斗方") }
            return "\(work.paper.localizedName) · " + String(localized: "\(part.spec.chars) 言对联")
        }
        return "\(work.paper.localizedName) · \(Int(work.widthCM))×\(Int(work.heightCM))"
    }

    private func card(_ work: Artwork) -> some View {
        let selected = selection.contains(work.id)
        return VStack(spacing: waterfall ? 0 : 12) {
            thumbnail(work)
                .overlay(alignment: .topLeading) {
                    if store.isSample(work) { SampleMark() }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.rects[work.id] = $0 }
                // The sheet itself is in flight to or from the desk.
                .opacity(frames.flying == work.id ? 0 : 1)
                .animation(nil, value: frames.flying)
                .overlay(alignment: .bottomTrailing) {
                    if selecting {
                        IconView(selected ? .checkCircleFill : .circle, size: 34, carved: selected ? .light : .dark)
                            // The tick is cut out of the disc: what shows through it is the white behind.
                            .foregroundStyle(selected ? Color.accentColor : Color.white)
                            .background { Circle().fill(selected ? Color.white : Color.black.opacity(0.25)).padding(5) }
                            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                            .padding(8)
                    }
                }
                .overlay {
                    if let progress = store.preparing[work.id] {
                        PreparingVeil(progress: progress)
                    }
                }
                .animation(.easeOut(duration: 0.3), value: store.preparing[work.id] == nil)
                // In the waterfall the sheet takes the column's width and its own height.
                .frame(height: waterfall ? nil : 210)
            // The caption stays with its card and folds away, rather than being left behind.
            VStack(spacing: 3) {
                Text(work.title)
                    .font(.system(size: 16, weight: .semibold, design: .serif))
                    .foregroundStyle(cream)
                    .lineLimit(1)
                Text(verbatim: "\(caption(work)) · \(work.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: 12))
                    .foregroundStyle(cream.opacity(0.5))
                    .lineLimit(1)
            }
            .frame(height: waterfall ? 0 : nil, alignment: .top)
            .opacity(waterfall ? 0 : 1)
            .animation(captionFade, value: waterfall)
            .accessibilityHidden(waterfall)
        }
        .opacity(selecting && !selected ? 0.75 : 1)
        .contentShape(Rectangle())
        .onTapGesture {
            // Its ink is still being written.
            guard store.preparing[work.id] == nil else { return }
            if selecting {
                if selected { selection.remove(work.id) } else { selection.insert(work.id) }
            } else {
                onOpen(work)
            }
        }
        .draggable(work.id.uuidString) {
            // The picture carried under the finger is drawn outside the gallery: on iOS 17 it has
            // none of the gallery's environment, and a couplet's picture asks for the store.
            thumbnail(work).frame(width: 150).environmentObject(store)
        }
        .contextMenu {
            // Not until its ink is down.
            if store.preparing[work.id] == nil {
                Button {
                    newTitle = work.title
                    renaming = work
                } label: {
                    Label("重命名", icon: .pencil)
                }
                if work.replayable == true {
                    Button {
                        if let recording = store.loadRecording(for: work), recording.isReplayable {
                            replay = (work, recording)
                        }
                    } label: {
                        Label("书写回放", icon: .playCircle)
                    }
                }
                Button {
                    guard pro.canAdd(to: store.ownCount) else {
                        paywall = .works
                        return
                    }
                    withAnimation(.spring(duration: 0.4, bounce: 0.15)) { _ = store.duplicate(work) }
                } label: {
                    Label("复制一份", icon: .duplicate)
                }
                Button {
                    selecting = true
                    selection.insert(work.id)
                } label: {
                    Label("选择", icon: .checkCircleFill)
                }
                if work.folderID != nil {
                    Button {
                        _ = move([work.id.uuidString], to: nil)
                    } label: {
                        Label("移出文件夹", icon: .arrowUpLeft)
                    }
                }
                Button {
                    deleting = work
                } label: {
                    Label("删除", icon: .trash)
                }
            }
        }
        // Hung on the work itself: on an iPad the question comes up as a popover, and one hung on
        // the whole gallery has nowhere to show.
        .confirmationDialog("删除「\(work.title)」？此操作无法撤销",
                            isPresented: Binding(get: { deleting?.id == work.id }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                store.delete(work)
                deleting = nil
            }
            Button("取消", role: .cancel) { deleting = nil }
        }
    }

    /// A folder standing on the desk: a tabbed back, the first sheets tucked in, and a frosted
    /// glass front they show through. The front tips forward while something is dragged over it.
    private func folderArt(_ inside: [Artwork], open: Bool) -> some View {
        GeometryReader { geo in
            let h = geo.size.height
            let w = min(geo.size.width, h * 1.32)
            let frontHeight = h * 0.82
            // The same outline as the back, without the tab, so the corners sit on each other.
            let front = FolderBack(tab: 0.4, tabHeight: 0, radius: 18)
            let back = FolderBack(tab: 0.4, tabHeight: 22, radius: 18)
            let sheets = Array(inside.prefix(3).reversed())
            // The newest sheet in front, the others fanned out behind it.
            let pile = ZStack(alignment: .bottom) {
                ForEach(Array(sheets.enumerated()), id: \.element.id) { i, work in
                    let k = CGFloat(sheets.count - 1 - i)
                    let side: CGFloat = k == 1 ? -1 : 1
                    thumbnail(work)
                        .frame(width: w * 0.66, height: h * 0.62, alignment: .bottom)
                        .rotationEffect(.degrees(Double(k == 0 ? 0 : side * 7)), anchor: .bottom)
                        .offset(x: k == 0 ? 0 : side * w * 0.11, y: -h * (open ? 0.36 : 0.29) + k * 5)
                }
            }
            .frame(width: w, height: h, alignment: .bottom)
            ZStack(alignment: .bottom) {
                back.fill(.regularMaterial)
                    .overlay(back.fill(cream.opacity(0.10)))
                    .overlay(back.stroke(cream.opacity(0.18), lineWidth: 1))
                    .shadow(color: .black.opacity(0.16), radius: 5, y: 3)
                pile
                // Frosted glass: what stands behind it, softened, under a milky sheen.
                Color.clear
                    .frame(width: w, height: h)
                    // Nothing shows through the panel itself: everything behind it is redrawn
                    // out of focus, so it stays frosted when the panel tips open.
                    .background(RGB((desk.light.r + desk.dark.r) / 2, (desk.light.g + desk.dark.g) / 2, (desk.light.b + desk.dark.b) / 2).color)
                    .overlay {
                        ZStack(alignment: .bottom) {
                            back.fill(cream.opacity(0.16))
                            back.stroke(cream.opacity(0.3), lineWidth: 2)
                            pile
                        }
                        .blur(radius: 4)
                    }
                    .overlay(LinearGradient(colors: [.white.opacity(0.26), .white.opacity(0.08)], startPoint: .center, endPoint: .bottom))
                    .mask(alignment: .bottom) { front.frame(height: frontHeight) }
                    .overlay(alignment: .bottom) {
                        front.stroke(LinearGradient(colors: [.white.opacity(0.75), .white.opacity(0.12)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
                            .frame(height: frontHeight)
                    }
                    .overlay(alignment: .bottom) {
                        if inside.isEmpty {
                            IconView(.tray, size: 39, carved: .dark)
                                .foregroundStyle(cream.opacity(0.35))
                                .frame(height: frontHeight)
                        }
                    }
                    .shadow(color: .black.opacity(0.16), radius: 4, y: -1)
                    .rotation3DEffect(.degrees(open ? -28 : 0), axis: (x: 1, y: 0, z: 0), anchor: .bottom, perspective: 0.5)
            }
            .frame(width: w, height: h)
            .frame(maxWidth: .infinity)
            .environment(\.colorScheme, scheme)
            .animation(.spring(duration: 0.35, bounce: 0.25), value: open)
        }
    }

    /// A folder in the waterfall: a square tray showing its first four sheets, two by two.
    private func folderTile(_ inside: [Artwork]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return VStack(spacing: 10) {
            ForEach(0..<2, id: \.self) { row in
                HStack(spacing: 10) {
                    ForEach(0..<2, id: \.self) { col in
                        let i = row * 2 + col
                        // Each sheet cropped to a square, so the four sit in an even grid.
                        let sheet = Color.clear
                            .aspectRatio(1, contentMode: .fit)
                            .overlay {
                                if i < inside.count {
                                    if let image = store.thumbnail(for: inside[i]) {
                                        Image(uiImage: image).resizable().scaledToFill()
                                    } else {
                                        inside[i].paper.tint.color
                                    }
                                } else if !inside.isEmpty {
                                    cream.opacity(0.07)
                                }
                            }
                        if i < inside.count {
                            sheet.clipped().modifier(TornEdge())
                        } else {
                            sheet.clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(shape.fill(.regularMaterial))
        .overlay(shape.fill(cream.opacity(0.08)))
        .overlay(shape.strokeBorder(cream.opacity(0.2), lineWidth: 1))
        .overlay {
            if inside.isEmpty {
                IconView(.tray, size: 39, carved: .dark)
                    .foregroundStyle(cream.opacity(0.35))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .shadow(color: .black.opacity(0.1), radius: 1.5, y: 1)
        .environment(\.colorScheme, scheme)
    }

    private func folderCard(_ item: WorkFolder) -> some View {
        let inside = store.works(in: item.id)
        let targeted = dropTarget == item.id
        let swap = AnyTransition.opacity.combined(with: .scale(scale: 0.9))
        return VStack(spacing: waterfall ? 0 : 12) {
            ZStack {
                if waterfall {
                    folderTile(inside)
                        .accessibilityLabel("文件夹 \(item.name)")
                        .transition(swap)
                } else {
                    folderArt(inside, open: targeted || ProcessInfo.processInfo.arguments.contains("-folderOpen"))
                        .frame(height: 210)
                        .transition(swap)
                }
            }
            .scaleEffect(targeted ? 1.04 : 1)
            .animation(.spring(duration: 0.25), value: targeted)
            VStack(spacing: 3) {
                Text(item.name)
                    .font(.system(size: 16, weight: .semibold, design: .serif))
                    .foregroundStyle(cream)
                    .lineLimit(1)
                Text("\(inside.count) 件作品")
                    .font(.system(size: 12))
                    .foregroundStyle(cream.opacity(0.5))
            }
            .frame(height: waterfall ? 0 : nil, alignment: .top)
            .opacity(waterfall ? 0 : 1)
            .animation(captionFade, value: waterfall)
            .accessibilityHidden(waterfall)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard !selecting else { return }
            withAnimation(.spring(duration: 0.35)) { folderID = item.id }
        }
        .dropDestination(for: String.self) { ids, _ in
            move(ids, to: item.id)
        } isTargeted: { dropTarget = $0 ? item.id : (dropTarget == item.id ? nil : dropTarget) }
        .contextMenu {
            Button {
                renamingFolder = item
                folderName = item.name
                namingFolder = true
            } label: {
                Label("重命名", icon: .pencil)
            }
            Button {
                withAnimation(.spring(duration: 0.35)) { store.deleteFolder(item.id) }
            } label: {
                Label("删除文件夹（作品移回首页）", icon: .trash)
            }
        }
    }
}

struct NewWorkSheet: View {
    @EnvironmentObject private var store: ArtworkStore
    @EnvironmentObject private var pro: ProStore
    @Environment(\.dismiss) private var dismiss
    let onCreate: (Artwork) -> Void
    @State private var paywall = false

    /// The sheet last laid, to start from next time.
    @AppStorage("lastSheetSpec") private var lastSheet = Data()
    /// And the couplet last laid.
    @AppStorage("lastCouplet") private var lastCouplet = Data()
    @AppStorage("newWorkCouplet") private var couplet = false
    @State private var title = ""
    @State private var spec = SheetSpec()
    @State private var coupletSpec = CoupletSpec()

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    TextField(couplet ? "对联名（可不填）" : "作品名（可不填）", text: $title)
                        .font(.system(size: 17, design: .serif))
                        .padding(.horizontal, 12)
                        .frame(height: 44)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
                    CoupletSwitch(couplet: $couplet)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
                Divider().ignoresSafeArea(.container, edges: .horizontal)
                if couplet {
                    CoupletEditor(spec: $coupletSpec)
                } else {
                    SheetEditor(spec: $spec)
                }
            }
            .navigationTitle("铺一张纸")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("开始写") { create() }
                        .fontWeight(.semibold)
                }
            }
        }
        .onAppear {
            if let last = try? JSONDecoder().decode(SheetSpec.self, from: lastSheet) { spec = last }
            if var last = try? JSONDecoder().decode(CoupletSpec.self, from: lastCouplet) {
                // Laid before there was decoration to choose.
                if last.decor == nil { last.decor = .couplet }
                coupletSpec = last
            }
        }
        .sheet(isPresented: $paywall) { PaywallView(reason: .decor) }
    }

    private func create() {
        let name = title.trimmingCharacters(in: .whitespaces)
        let work: Artwork
        if (couplet ? coupletSpec.decor : spec.decor)?.needsPro == true, !pro.isPro {
            paywall = true
            return
        }
        if couplet {
            if let data = try? JSONEncoder().encode(coupletSpec) { lastCouplet = data }
            work = store.createCouplet(title: name.isEmpty ? String(localized: "对联 \(store.ownCount + 1)") : name, spec: coupletSpec)
            // Blank sheets have no pictures of their own yet: the gallery shows them decorated.
            for sheet in store.members(of: work) {
                if let image = SheetPictures.preview.picture(SheetSpec(sheet), decor: coupletSpec.decor, diamond: coupletSpec.single,
                                                             longSide: 900) {
                    store.saveThumbnail(image, for: sheet)
                }
            }
        } else {
            if let data = try? JSONEncoder().encode(spec) { lastSheet = data }
            work = store.create(title: name.isEmpty ? String(localized: "未命名 \(store.works.count + 1)") : name, spec: spec)
        }
        onCreate(work)
    }
}

/// 单张 or 对联, as tall and as round as the title's field beside it, which the system's segmented
/// picker cannot be made.
private struct CoupletSwitch: View {
    @Binding var couplet: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var thumb

    private static let radius: CGFloat = 10
    private static let inset: CGFloat = 3

    var body: some View {
        HStack(spacing: 0) {
            segment("单张", false)
            segment("对联", true)
        }
        .padding(Self.inset)
        .frame(height: 44)
        .background(RoundedRectangle(cornerRadius: Self.radius, style: .continuous).fill(Color.primary.opacity(0.06)))
        .fixedSize(horizontal: true, vertical: false)
        .animation(.snappy(duration: 0.22), value: couplet)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("纸")
    }

    private func segment(_ title: LocalizedStringKey, _ value: Bool) -> some View {
        let active = couplet == value
        return Button { couplet = value } label: {
            Text(title)
                .font(.system(size: 14, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(maxHeight: .infinity)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: Self.radius - Self.inset, style: .continuous)
                            .fill(colorScheme == .dark ? Color.white.opacity(0.16) : Color(.systemBackground))
                            .shadow(color: .black.opacity(colorScheme == .dark ? 0.22 : 0.08), radius: 3, y: 1)
                            .matchedGeometryEffect(id: "thumb", in: thumb)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private extension View {
    /// The bar over the gallery has no fill of its own, so the wood runs up under the title.
    /// Where the system can, sheets scrolling up under it soften into a progressive blur
    /// instead of running sharp into the title and buttons.
    @ViewBuilder
    func galleryBarEdge() -> some View {
        if #available(iOS 26, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            toolbarBackground(.hidden, for: .navigationBar)
        }
    }
}

/// A couplet's three sheets as they hang, for its card in the gallery.
struct CoupletThumbnail: View {
    @EnvironmentObject private var store: ArtworkStore
    let sheets: [Artwork]
    let spec: CoupletSpec

    var body: some View {
        if spec.single { doufang } else { hung }
    }

    /// A 斗方: its picture is the diamond already, the corners clear.
    private var doufang: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                ZStack {
                    Color.black.opacity(0.12)
                    if let work = sheets.first, let image = store.thumbnail(for: work) {
                        // Thumbnails are kept without transparency: the diamond is cut out again here.
                        Image(uiImage: image).resizable().modifier(TornDiamond()).padding(8)
                    }
                }
            }
    }

    @ViewBuilder
    private var hung: some View {
        let banner = sheets.first { $0.couplet?.role == .banner }
        let line = sheets.first { $0.couplet?.role != .banner }
        let hanging = CoupletHanging(
            banner: CGSize(width: banner?.widthCM ?? spec.sheet(.banner).widthCM, height: banner?.heightCM ?? spec.sheet(.banner).heightCM),
            line: CGSize(width: line?.widthCM ?? spec.sheet(.upper).widthCM, height: line?.heightCM ?? spec.sheet(.upper).heightCM),
            rightToLeft: spec.rightToLeft)
        // A little room round the hanging, in the paper's own scale.
        let pad = hanging.size.width * 0.035
        Color.clear
            .aspectRatio((hanging.size.width + 2 * pad) / (hanging.size.height + 2 * pad), contentMode: .fit)
            .overlay {
                GeometryReader { geo in
                    let k = geo.size.width / (hanging.size.width + 2 * pad)
                    ZStack(alignment: .topLeading) {
                        Color.black.opacity(0.12)
                        ForEach(hanging.places, id: \.role) { place in
                            let work = sheets.first { $0.couplet?.role == place.role }
                            Group {
                                if let work, let image = store.thumbnail(for: work) {
                                    Image(uiImage: image).resizable()
                                } else {
                                    PaperKind.find(spec.paperID).tint.color
                                }
                            }
                            .frame(width: place.rect.width * k, height: place.rect.height * k)
                            .modifier(TornEdge(radius: 2))
                            .offset(x: (place.rect.minX + pad) * k, y: (place.rect.minY + pad) * k)
                        }
                    }
                }
            }
    }
}

/// The back of a folder: a rounded board with a tab at the top left.
private struct FolderBack: Shape {
    /// Width of the tab as a fraction of the whole.
    var tab: CGFloat
    var tabHeight: CGFloat
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = radius
        let tw = rect.width * tab
        let top = rect.minY + tabHeight
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.minX + tw - r, y: rect.minY))
        // The tab slopes down to the board's top edge.
        p.addCurve(to: CGPoint(x: rect.minX + tw + tabHeight, y: top),
                   control1: CGPoint(x: rect.minX + tw, y: rect.minY),
                   control2: CGPoint(x: rect.minX + tw + tabHeight * 0.4, y: top))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: top))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: top + r), control: CGPoint(x: rect.maxX, y: top))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r), control: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// Lays the gallery's cards out as a captioned grid or as a waterfall. Both are the same layout
/// with a different rule, so switching between them moves each card rather than replacing it.
private struct GalleryLayout: Layout {
    var waterfall: Bool
    /// Two columns on an iPhone, however narrow that makes them.
    var phone = false

    private func frames(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], height: CGFloat) {
        let gap: CGFloat = waterfall ? 12 : (phone ? 16 : 34)
        let rowGap: CGFloat = waterfall ? 12 : (phone ? 22 : 38)
        let count = phone ? 2 : max(1, Int((width + gap) / (230 + gap)))
        let column = (width - CGFloat(count - 1) * gap) / CGFloat(count)
        // A card never grows past this, however wide the column.
        let card = min(column, 320)
        var frames: [CGRect] = []
        func x(_ col: Int) -> CGFloat { CGFloat(col) * (column + gap) + (column - card) / 2 }

        if waterfall {
            // Each card goes on the shortest column so far.
            var bottoms = Array(repeating: CGFloat(0), count: count)
            for view in subviews {
                let col = bottoms.indices.min { bottoms[$0] < bottoms[$1] } ?? 0
                let h = view.sizeThatFits(ProposedViewSize(width: card, height: nil)).height
                frames.append(CGRect(x: x(col), y: bottoms[col], width: card, height: h))
                bottoms[col] += h + rowGap
            }
            return (frames, max(0, (bottoms.max() ?? 0) - rowGap))
        }
        var y: CGFloat = 0
        var index = 0
        while index < subviews.count {
            let row = Array(index..<min(subviews.count, index + count))
            let heights = row.map { subviews[$0].sizeThatFits(ProposedViewSize(width: card, height: nil)).height }
            for (col, h) in heights.enumerated() {
                frames.append(CGRect(x: x(col), y: y, width: card, height: h))
            }
            y += (heights.max() ?? 0) + rowGap
            index += count
        }
        return (frames, max(0, y - rowGap))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 800
        return CGSize(width: width, height: frames(width: width, subviews: subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let placed = frames(width: bounds.width, subviews: subviews).frames
        for (view, frame) in zip(subviews, placed) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                       proposal: ProposedViewSize(width: frame.width, height: frame.height))
        }
    }
}

/// On the corner of a sample work that came with the app: it does not count towards the free
/// plan's works.
private struct SampleMark: View {
    var body: some View {
        Text("示例")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(Capsule().fill(.black.opacity(0.45)))
            .padding(7)
            .accessibilityLabel("示例作品")
    }
}

/// Over a sample whose ink is still being written from its recording.
private struct PreparingVeil: View {
    let progress: Double

    var body: some View {
        ZStack {
            Rectangle().fill(.white.opacity(0.55))
            VStack(spacing: 8) {
                ZStack {
                    Circle().stroke(.black.opacity(0.12), lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: max(0.03, progress))
                        .stroke(.black.opacity(0.6), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.linear(duration: 0.3), value: progress)
                }
                .frame(width: 26, height: 26)
                Text("铺墨中")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.black.opacity(0.6))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .transition(.opacity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("正在准备，暂时不能打开")
    }
}

// MARK: - Tabs

/// The pages of the home: the works, the desk they are written on, and the settings. The last
/// is no page: the button for a new sheet, standing where the system puts a bar's own action.
enum HomeTab: Hashable {
    case home, desk, settings, new

    var title: LocalizedStringKey {
        switch self {
        case .home: "首页"
        case .desk: "书桌"
        case .settings: "设置"
        case .new: "铺纸"
        }
    }

    /// Our own drawing of it, as a tab bar's are: in outline at rest, solid for the one shown.
    /// The home's is the layout its works are in.
    func icon(shown: Bool, waterfall: Bool) -> Icon {
        switch self {
        case .home: waterfall ? (shown ? .tabFlowFill : .tabFlow) : (shown ? .tabHomeFill : .tabHome)
        case .desk: shown ? .tabDeskFill : .tabDesk
        case .settings: shown ? .tabGearFill : .tabGear
        case .new: .plus
        }
    }
}

/// The home: the system's own tabs, laid out as the system lays them out on each device, with
/// the button for a new sheet beside them.
struct HomeTabs: View {
    @ObservedObject var frames: ThumbnailFrames
    let onOpen: (Artwork) -> Void

    init(frames: ThumbnailFrames, onOpen: @escaping (Artwork) -> Void) {
        self.frames = frames
        self.onOpen = onOpen
        // The bar's glass turns light or dark by itself with what lies under it, and tells what is
        // in it which it is. So what is chosen in it is of a colour that listens: a `tint` would be
        // settled before the glass is, and stay when that turns over.
        let look = UITabBarAppearance()
        look.configureWithDefaultBackground()
        for item in [look.stackedLayoutAppearance, look.inlineLayoutAppearance, look.compactInlineLayoutAppearance] {
            item.selected.iconColor = .label
            // iOS 17 cuts the chosen tab's name short once this is set, and has the accent colour
            // for it anyway, which is the same.
            if #available(iOS 18, *) { item.selected.titleTextAttributes = [.foregroundColor: UIColor.label] }
        }
        UITabBar.appearance().standardAppearance = look
        UITabBar.appearance().scrollEdgeAppearance = look
    }

    @State private var tab = HomeTab.home
    @State private var newRequest = 0

    @Environment(\.displayScale) private var scale
    @CurrentDesk private var desk
    @Environment(\.colorScheme) private var system
    @CurrentTray private var tray
    @State private var width: CGFloat = 0
    /// Whether the tabs stand on something light: the desk, or where a page fills the screen to
    /// its foot, what lies there: the tray on the desk's own page, the sheet of paper on the settings'.
    private var light: Bool {
        guard !columned, width < DeskStylePage.besideFrom else { return desk.isLight }
        switch tab {
        case .desk: return !tray.dark
        case .settings: return system != .dark
        default: return desk.isLight
        }
    }
    @StateObject private var asked = NewSheetAsk()
    /// The screen has the system's column down the right, and the tabs stand in it: the button
    /// for a new sheet is then one of the bar's, apart from them, and not a tab among them.
    private var columned: Bool { asked.columned }
    /// How the works are laid out: the home's tab is drawn the same way.
    @AppStorage("galleryWaterfall") private var waterfall = true

    /// The button for a new sheet is a tab to the system, but is never the one shown: a touch
    /// on it goes to the works, and lays a sheet there.
    private var shown: Binding<HomeTab> {
        Binding(get: { tab }, set: { picked in
            if picked == .new { layNew() } else { tab = picked }
        })
    }

    private func layNew() {
        if tab == .home {
            newRequest += 1
        } else {
            tab = .home
            // Once the works are on screen again: they are what the sheet comes up over.
            DispatchQueue.main.async { newRequest += 1 }
        }
    }

    /// The button for a new sheet stands apart from the tabs. As a search it does on a narrow
    /// screen, but an iPhone Duo opened out and held upright has it in one bar with them.
    @available(iOS 18, *)
    private var newRole: TabRole {
        if #available(iOS 27, *), Device.isPhone { return .prominent }
        return .search
    }

    var body: some View {
        tabs
            // The bar takes its tone from what it stands on, as the navigation bar does.
            .environment(\.colorScheme, light ? .light : .dark)
            .environmentObject(asked)
            .onChanged(of: asked.count) { _ in layNew() }
            .onGeometryChange(for: Bool.self) { $0.safeAreaInsets.trailing > 0 } action: { asked.columned = Device.isPhone && $0 }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    @ViewBuilder
    private var tabs: some View {
        if #available(iOS 18, *) {
            TabView(selection: shown) {
                Tab(value: HomeTab.home) { works } label: { label(.home) }
                Tab(value: HomeTab.desk) { deskPage } label: { label(.desk) }
                Tab(value: HomeTab.settings) { settings } label: { label(.settings) }
                if !columned { Tab(value: HomeTab.new, role: newRole) { Color.clear } label: { label(.new) } }
            }
        } else {
            TabView(selection: shown) {
                works.tabItem { label(.home) }.tag(HomeTab.home)
                deskPage.tabItem { label(.desk) }.tag(HomeTab.desk)
                settings.tabItem { label(.settings) }.tag(HomeTab.settings)
                if !columned { Color.clear.tabItem { label(.new) }.tag(HomeTab.new) }
            }
        }
    }

    private var works: some View {
        GalleryView(frames: frames, newRequest: newRequest, onOpen: onOpen)
            .environment(\.colorScheme, desk.isLight ? .light : .dark)
    }

    private var settings: some View {
        SettingsView(embedded: true)
            .environment(\.colorScheme, desk.isLight ? .light : .dark)
            // What felt set to 自动 goes by, as on the desk's page: the theme, not the desk.
            .environment(\.systemScheme, system)
            .toolbarColorScheme(paleFoot, for: .tabBar)
    }

    /// In a dark theme the bar's glass stays dark, with white names, over something pale: it is
    /// told so. Otherwise it finds its own tone.
    private var paleFoot: ColorScheme? { light && system == .dark ? .light : nil }

    /// What is chosen here may follow the system, and is shown as it will be: the page is told
    /// the system's own appearance, not the bar's.
    private var deskPage: some View {
        DeskStylePage().environment(\.colorScheme, system)
            .toolbarColorScheme(paleFoot, for: .tabBar)
    }

    /// A tab's name and its icon: our own drawing, flat, for the system to tint.
    private func label(_ item: HomeTab) -> some View {
        Label { Text(item.title) } icon: {
            Image(uiImage: IconStore.flat(item.icon(shown: item == tab, waterfall: waterfall), size: 26, scale: scale))
        }
    }
}

/// The tray with the three dishes in it, full, as they stand on the desk, and as they are
/// used there: the ink and the water are stirred, and a seal pressed into the paste.
private struct TrayPreview: View {
    let vertical: Bool
    let dish: CGFloat
    @AppStorage(Dish.Place.ink.key) private var ink = Dish.Place.ink.standard
    @AppStorage(Dish.Place.water.key) private var water = Dish.Place.water.standard
    @AppStorage(Dish.Place.paste.key) private var paste = Dish.Place.paste.standard
    /// A brush and a seal of the tray's own: nothing done here reaches the desk's.
    @State private var brush = BrushState()
    @StateObject private var hand = SealHand()
    /// The ink and the water are fresh each time the page is come back to.
    @State private var visit = 0

    var body: some View {
        // Close together, in the middle of the tray.
        let stack = vertical ? AnyLayout(VStackLayout(spacing: 16)) : AnyLayout(HStackLayout(spacing: 16))
        stack {
            vessel(water: false, ink)
            vessel(water: true, water)
            SealDish(hand: hand, dish: Dish.find(paste)).frame(width: dish, height: dish)
                .onAppear { hand.recall() }
        }
        .padding(vertical ? .horizontal : .top, 20)
        .padding(.bottom, vertical ? 0 : 12)
        .frame(maxWidth: vertical ? nil : .infinity, maxHeight: vertical ? .infinity : nil)
        .onDisappear {
            brush = BrushState()
            visit += 1
        }
    }

    private func vessel(water: Bool, _ id: String) -> some View {
        InkstoneCanvas(brush: brush, ink: InkSettings(), brushKind: BrushKind.presets[1], water: water, dish: Dish.find(id))
            .id(visit)
            .dishShade()
            .frame(width: dish, height: dish)
    }
}

/// 书桌：what the desk, the felt and the tray are made of, chosen on the desk itself.
private struct DeskStylePage: View {
    @CurrentDesk private var desk
    @EnvironmentObject private var asked: NewSheetAsk
    /// The system's own appearance, which the felt and the tray follow where they are left to.
    @Environment(\.colorScheme) private var system
    /// The page's own room, clear of the bars, and how far the bars and the screen's edges are in.
    @State private var room = CGSize.zero
    @State private var bars = EdgeInsets()
    @State private var corners: ScreenCorners?
    @State private var group = DeskGroup.desk
    /// The page has been scrolled up under the status bar.
    @State private var under = false

    /// The widest the sheet and the mat get, as on the page of settings.
    private static let sheet: CGFloat = 700
    /// Whether the tray has room beside the sheet; where it has not it lies at the foot.
    static let besideFrom: CGFloat = 800
    private var beside: Bool { room.width >= Self.besideFrom }
    private var dish: CGFloat {
        beside ? min(132, max(72, (room.height + bars.top + bars.bottom - 110) / 3)) : min(room.width > 500 ? 104 : 88, max(56, (room.width - 110) / 3))
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                DeskPanel(group: group)
                    // A sheet of paper on the felt, as the page of settings is.
                    .padding(-6)
                    // The sheet reaches the foot of the screen, however little is on it.
                    .frame(minHeight: max(0, room.height - 160), alignment: .top)
                    .padding(.bottom, beside ? 0 : DialSize.thickness)
                    .modifier(OnDeskSheet())
                    .frame(maxWidth: Self.sheet)
                    .padding(.top, 12)
                    .padding(.bottom, 28)
                    .frame(maxWidth: .infinity, alignment: beside ? .leading : .center)
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .global).minY < bars.top - 1 } action: { under = $0 }
            }
            .onDeskSheetRuns()
            .modifier(StatusVeil(under: under && !asked.columned, top: bars.top))
            // The groups are turned through just above the tray.
            .overlay {
                if !beside, room.width > 0 {
                    GroupDial(group: $group).padding(.bottom, 12)
                        // It lies over the sheet of paper, which is as light or dark as the theme.
                        .environment(\.colorScheme, system)
                }
            }
            // What is chosen, laid out as it will be: it stays while the page is scrolled. It lies
            // against the screen's edges, as on the desk, and runs on under the tabs, which stand
            // on it; the dishes are clear of them.
            .safeAreaInset(edge: .leading, spacing: 0) {
                if beside {
                    TrayPreview(vertical: true, dish: dish)
                        .traySurface(reach: EdgeInsets(top: 0, leading: bars.leading, bottom: 0, trailing: 0),
                                     against: [.top, .leading, .bottom], screen: corners)
                        // The whole height of the screen, the dishes in the middle of that.
                        .padding(.top, -bars.top)
                        .padding(.bottom, -bars.bottom)
                        .environment(\.colorScheme, system)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !beside, room.width > 0 {
                    TrayPreview(vertical: false, dish: dish)
                        .traySurface(reach: EdgeInsets(top: 0, leading: bars.leading, bottom: bars.bottom, trailing: bars.trailing),
                                     against: [.leading, .bottom, .trailing], screen: corners)
                        .environment(\.colorScheme, system)
                }
            }
            // With the tray down the left, they are at the right, half way down the screen: in
            // the system's column where there is one, in line with its buttons.
            .overlay {
                if beside {
                    GroupDial(group: $group, edge: .trailing)
                        .offset(x: asked.columned ? bars.trailing - 24 : -14, y: (bars.bottom - bars.top) / 2)
                }
            }
            .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { bars = $0 }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { room = $0 }
            .background { ScreenCornerReader(corners: $corners).ignoresSafeArea() }
            .background { WoodSurface().ignoresSafeArea() }
            .galleryBarEdge()
            // No title: the tab says which page it is, and the sheet begins at the top. The bar
            // is there only for the button that stands in the system's column.
            .toolbarTitleDisplayMode(.inline)
            .toolbar { NewSheetBarItem() }
            .toolbar(asked.columned ? .automatic : .hidden, for: .navigationBar)
        }
        .environment(\.colorScheme, desk.isLight ? .light : .dark)
        .environment(\.systemScheme, system)
    }
}
