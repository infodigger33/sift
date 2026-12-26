import SwiftUI
import SiftCore

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var phase = SkyPhase.shown(at: .now)

    var body: some View {
        Group {
            if model.isAuthorized {
                MainView()
            } else {
                WelcomeView()
                    .overlay(alignment: .bottom) { ToastView() }
            }
        }
        .tint(.siftTint(phase))
        .environment(\.skyPhase, phase)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in TotalLine.shared.changeIfAwayAWhile() }
        // Keeps the time of day, so every page changes color together.
        .task {
            while !Task.isCancelled {
                let now = SkyPhase.shown(at: .now)
                if now != phase { withAnimation(.easeInOut(duration: 0.8)) { phase = now } }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmDelete = false
    @State private var preview = PreviewController()
    @State private var quickSift = QuickSiftSession()
    @State private var windowSize = CGSize(width: 1000, height: 610)

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 260, ideal: 270, max: 340)
        } detail: {
            detail
                // When the sidebar opens or closes, re-lay the grid out in one step. Animating it makes photos
                // that change rows cross-fade, which shows two half-transparent grids mid-animation.
                .transaction { if model.selection != .quickSift { $0.animation = nil } }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !model.marked.isEmpty && model.selection != .marked && model.selection != .quickSift { MarkedBar(confirmDelete: $confirmDelete) }
                }
                // In the middle of the page, not of the page and sidebar together.
                // Quick Sift has its buttons at the bottom, so there it shows below the title.
                .overlay(alignment: model.selection == .quickSift ? .top : .bottom) {
                    ToastView(edge: model.selection == .quickSift ? .top : .bottom)
                }
        }
        .toolbar { MainToolbar() }
        // Each page shows its own large title (iOS style), so the small window title would just repeat it.
        .toolbar(removing: .title)
        .deleteConfirmation(isPresented: $confirmDelete)
        .overlay { PeekOverlay() }
        .environment(preview)
        .environment(quickSift)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { windowSize = $0 }
        .sheet(item: $preview.session) { session in
            // Always a little smaller than the window, so it never covers the edges or half of the bar below.
            PhotoViewer(session: session)
                .frame(width: min(max(windowSize.width - 64, 900), 1700), height: min(max(windowSize.height - 64, 520), 1200))
                .environment(model)
        }
        .sheet(item: $preview.compare) { session in
            CompareSheet(session: session)
                .frame(width: min(max(windowSize.width - 64, 900), 1500), height: min(max(windowSize.height - 40, 560), 1200))
                .environment(model)
        }
        .task { await openForTesting() }
        .task { await DeveloperTools.press(model, preview) }
    }

    /// SIFT_OPEN="videos" or "similar" or "blurry": opens the large preview of the first item there, for checking its layout.
    private func openForTesting() async {
        guard let name = ProcessInfo.processInfo.environment["SIFT_OPEN"] else { return }
        while model.similar.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
        let ids: [String]
        switch name {
        case "videos": ids = model.videoDuplicates.prefix(10).flatMap(\.memberIDs)
        case "similar": ids = Array(model.similar.prefix(10).flatMap(\.memberIDs))
        case "live": ids = Array(model.similar.flatMap(\.memberIDs).filter { model.item($0)?.isLivePhoto == true }.prefix(20))
        case "dark": ids = Array((model.junk[.dark] ?? []).prefix(20))
        default: ids = Array((model.junk[.blurry] ?? []).prefix(20))
        }
        try? await Task.sleep(for: .seconds(2))
        if let first = ids.first { preview.open(first, in: ids) }
    }

    @ViewBuilder private var detail: some View {
        switch model.selection ?? .overview {
        case .overview: OverviewView()
        case .quickSift: QuickSiftView()
        case .duplicates: ClustersView(kind: .duplicate)
        case .videoDuplicates: ClustersView(kind: .duplicate, videos: true)
        case .similar: ClustersView(kind: .similar)
        case .junk(let kind): JunkView(kind: kind)
        case .screenshots: ScreenshotsView()
        case .utility: UtilityView()
        case .marked: MarkedView()
        }
    }
}

struct MainToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        @Bindable var model = model
        // The landscape says it better on the Overview page. That and Quick Sift have no photo grid either.
        let hasGrid = ![.overview, .quickSift].contains(model.selection ?? .overview)
        if hasGrid {
            ToolbarItem(placement: .principal) { ScanStatusView() }
        }
        // Photo size slider in its own glass capsule, with room on both sides.
        if hasGrid {
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 8) {
                    Image(systemName: "square.grid.3x3.fill").font(.system(size: 11))
                    Slider(value: $model.settings.thumbnailSize, in: 100...320).frame(width: 110)
                    Image(systemName: "square.grid.2x2.fill").font(.system(size: 13))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .glassEffect(.regular, in: .capsule)
                .help("Photo size")
            }
            // Its own glass shape, so the Scan button below gets a separate one.
            .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.fixed, placement: .primaryAction)
        } else {
            // Something in the middle, even if it's nothing, keeps the Scan button in its corner on every page.
            ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
                .sharedBackgroundVisibility(.hidden)
        }
        // Scan / Stop as a separate round glass button.
        ToolbarItem(placement: .primaryAction) {
            if model.phase == .analyzing {
                Button { model.stopScan() } label: { Label("Stop", systemImage: "stop.fill") }
                    .help("Pause the scan. Progress is saved; scanning again continues where it stopped.")
            } else {
                Button { model.scan() } label: { Label("Scan", systemImage: "arrow.clockwise") }
                    .disabled(model.isBusy)
                    .help("Scan the library. Only new or changed photos are analyzed.")
            }
        }
    }
}

struct ScanStatusView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ViewThatFits(in: .horizontal) {
            content(full: true)
            content(full: false)
        }
        .lineLimit(1)
        .font(.callout)
        .padding(.horizontal, 8)
    }

    /// `full: false` leaves out the extras when the window is narrow.
    private func content(full: Bool) -> some View {
        HStack(spacing: 8) {
            switch model.phase {
            case .loading:
                ProgressView().controlSize(.small)
                Text("Reading library…")
            case .grouping:
                ProgressView().controlSize(.small)
                Text("Finding duplicates…")
            case .analyzing:
                ProgressView(value: model.progress.fraction).frame(width: full ? 120 : 60)
                if full { Text(model.progress.step) }
                Text("\(model.progress.done.formatted()) of \(model.progress.total.formatted())").monospacedDigit()
                if full, let left = model.progress.remaining {
                    Text("· \(Format.duration(left)) left").foregroundStyle(.secondary)
                }
            case .idle:
                if model.pendingCount > 0 {
                    if full { Text(model.count(model.libraryCount, "item")) }
                    Text("\(full ? "· " : "")\(model.pendingCount.formatted()) not scanned").foregroundStyle(.orange)
                } else if model.libraryCount > 0 {
                    Text(full ? "\((model.libraryCount - model.videoCount).formatted()) photos · \(model.videoCount.formatted()) videos" : model.count(model.libraryCount, "item"))
                }
            }
        }
        .fixedSize()
    }
}

/// Bottom bar shown everywhere while photos are marked.
struct MarkedBar: View {
    @Environment(AppModel.self) private var model
    @Binding var confirmDelete: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "trash.fill").foregroundStyle(.red)
            Text("**\(model.marked.count.formatted())** marked for deletion").lineLimit(1)
            Text(Format.bytes(model.markedBytes)).foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1)
            Spacer(minLength: 0)
            Button("Unmark All") { model.clearMarks() }
            Button("Review Marked") { model.selection = .marked }
            Button(role: .destructive) { confirmDelete = true } label: {
                Text("Delete \(model.marked.count.formatted())…")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(model.isWorking)
        }
        .padding(.horizontal, Layout.pagePadding)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

extension View {
    /// Shared confirmation before photos are sent to Photos' Recently Deleted.
    func deleteConfirmation(isPresented: Binding<Bool>) -> some View {
        modifier(DeleteConfirmation(isPresented: isPresented))
    }
}

private struct DeleteConfirmation: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        let ids = Array(model.marked)
        content.confirmationDialog("Delete \(model.describe(ids))?", isPresented: $isPresented, titleVisibility: .visible) {
            Button("Delete \(model.describe(ids).capitalized)", role: .destructive) {
                Task { await model.deleteMarked(ids) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text((model.markedElsewhereNote.map { $0 + "\n\n" } ?? "") + "They'll move to Recently Deleted in Photos, where you can recover them for 30 days. With iCloud Photos on, they're removed from your other devices too. Photos will ask you to confirm once more.")
        }
        .onChange(of: isPresented) { model.isConfirming = isPresented }
    }
}

struct ToastView: View {
    @Environment(AppModel.self) private var model
    var edge = Edge.bottom

    var body: some View {
        if let toast = model.toast {
            HStack(spacing: 10) {
                Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(toast.isError ? .orange : .green)
                Text(toast.message).fixedSize(horizontal: false, vertical: true)
                Button { model.toast = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .glassEffect(.regular, in: .rect(cornerRadius: 20))
            .frame(maxWidth: 560)
            .padding(.horizontal, 20)
            // Sits above the bar of marked photos when that is showing.
            .padding(edge == .top ? .top : .bottom, edge == .top ? 21 : model.marked.isEmpty ? 24 : 70)
            .transition(.move(edge: edge).combined(with: .opacity))
            .id(toast.id)
        }
    }
}

struct WelcomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 22) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 128, height: 128)
            Text("Sift").font(.largeTitle.bold())
            Text("Find duplicates, screenshots and accidental photos in your Photos library, then delete them in one go.")
                .font(.title3).multilineTextAlignment(.center).foregroundStyle(.secondary)
                .frame(maxWidth: 520)
            VStack(alignment: .leading, spacing: 10) {
                IconRow(symbol: "lock.shield") { Text("Everything is analyzed on this Mac. Nothing is uploaded.") }
                IconRow(symbol: "hand.raised") { Text("Nothing is deleted until you review it and confirm.") }
                IconRow(symbol: "arrow.uturn.backward") { Text("Deleted photos go to Recently Deleted for 30 days.") }
            }
            .foregroundStyle(.secondary)
            if model.authorization == .denied || model.authorization == .restricted {
                VStack(spacing: 8) {
                    Text("Sift doesn't have access to Photos.").bold()
                    Text("Open System Settings → Privacy & Security → Photos and turn on Sift, then reopen the app.")
                        .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Open Privacy Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!)
                    }
                }
            } else {
                Button { Task { await model.connect() } } label: {
                    Text("Connect to Photos").padding(.horizontal, 12).padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent).skyFill().controlSize(.large)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
