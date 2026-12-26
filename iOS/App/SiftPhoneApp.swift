import SwiftUI
import SiftCore

@main
struct SiftPhoneApp: App {
    @State private var model = AppModel()
    @State private var viewer = ViewerState()
    @State private var quickSift = QuickSiftSession()

    var body: some Scene {
        WindowGroup {
            PhoneRoot()
                .environment(model)
                .environment(viewer)
                .environment(quickSift)
                .task {
                    await model.start()
                    if DemoLibrary.isOn { model.scan() }
                    // Results copied in from the Mac (see README): import once, then remove the file.
                    let pickup = SupportFolder.url.appendingPathComponent(AppModel.sharedResultsName)
                    if FileManager.default.fileExists(atPath: pickup.path), await model.importResults(from: pickup) != nil {
                        try? FileManager.default.removeItem(at: pickup)
                    }
                }
        }
    }
}

enum AppTab { case cleanUp, quickSift, marked, settings }

/// Which tab is showing, and which photo is open full screen.
@MainActor
@Observable
final class ViewerState {
    var tab = AppTab.cleanUp
    var session: ViewerSession?
    var compare: CompareSession?
    func open(_ id: String, in list: [String]) {
        let ids = list.isEmpty ? [id] : list
        session = ViewerSession(ids: ids, start: ids.firstIndex(of: id) ?? 0)
    }
}

struct ViewerSession: Identifiable {
    let id = UUID()
    let ids: [String]
    let start: Int
}

/// Keeps the time of day, so every screen changes color together.
struct PhoneRoot: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var phase = SkyPhase.shown(at: .now)

    var body: some View {
        PhoneTabs(phase: phase)
            // While you're away, so it never changes in front of you.
            .onChange(of: scenePhase) { _, now in if now == .background { TotalLine.shared.change() } }
            // Choices from your Mac: when you open the app, then every half minute while it's open.
            .task(id: scenePhase) {
                if scenePhase == .active { await model.dropMissing() }
                while scenePhase == .active, !Task.isCancelled {
                    await model.syncNow()
                    try? await Task.sleep(for: .seconds(30))
                }
            }
            // Sends what you just did before iOS pauses Sift.
            .onChange(of: scenePhase) { _, now in
                guard now == .background, model.sync.isOn else { return }
                var task = UIBackgroundTaskIdentifier.invalid
                func finish() { if task != .invalid { UIApplication.shared.endBackgroundTask(task); task = .invalid } }
                task = UIApplication.shared.beginBackgroundTask { finish() }
                Task { await model.syncNow(); finish() }
            }
            // Checks when you open the app, then every half minute while it's open.
            .task(id: scenePhase) {
                while scenePhase == .active, !Task.isCancelled {
                    let now = SkyPhase.shown(at: .now)
                    if now != phase { withAnimation(.easeInOut(duration: 0.8)) { phase = now } }
                    try? await Task.sleep(for: .seconds(30))
                }
            }
    }
}

private struct PhoneTabs: View {
    @Environment(AppModel.self) private var model
    @Environment(ViewerState.self) private var viewer
    let phase: SkyPhase

    var body: some View {
        @Bindable var viewer = viewer
        Group {
            if model.isAuthorized {
                TabView(selection: $viewer.tab) {
                    Tab("Clean Up", systemImage: "sparkles", value: AppTab.cleanUp) {
                        NavigationStack { HomeScreen() }
                    }
                    Tab("Quick Sift", systemImage: "square.stack.fill", value: AppTab.quickSift) {
                        NavigationStack { QuickSiftScreen() }
                    }
                    Tab("Marked", systemImage: "trash", value: AppTab.marked) {
                        NavigationStack { MarkedScreen() }
                    }
                    .badge(model.marked.count)
                    Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                        NavigationStack { PhoneSettingsScreen() }
                    }
                }
                // Quick Sift is dark, so its tab takes the bright color.
                .tint(viewer.tab == .quickSift ? SkyAccents(phase).button : .siftTint(phase))
            } else {
                PhoneWelcome()
            }
        }
        // Just above the tab bar, and above any buttons sitting on it, so it never covers one.
        // Quick Sift is full of text and buttons at the bottom, so there it shows below the title.
        .overlay(alignment: viewer.tab == .quickSift ? .top : .bottom) {
            ToastView(edge: viewer.tab == .quickSift ? .top : .bottom)
                .padding(viewer.tab == .quickSift ? .top : .bottom, toastInset)
        }
        .animation(.snappy, value: model.toast)
        .tint(.siftTint(phase))
        .environment(\.skyPhase, phase)
        .fullScreenCover(item: $viewer.session) { PhotoPager(session: $0) }
        .fullScreenCover(item: $viewer.compare) { CompareScreen(session: $0).tint(.siftTint(phase)).environment(\.skyPhase, phase) }
        // A long first scan shouldn't stop because the screen went to sleep.
        .onChange(of: model.phase) { _, phase in
            UIApplication.shared.isIdleTimerDisabled = phase == .analyzing
        }
    }
}

private extension PhoneTabs {
    var toastInset: CGFloat {
        guard model.isAuthorized else { return 12 }
        switch viewer.tab {
        case .marked where !model.marked.isEmpty: return 124
        case .quickSift: return 58
        default: return 60
        }
    }
}

struct ToastView: View {
    @Environment(AppModel.self) private var model
    var edge = Edge.bottom

    var body: some View {
        if let toast = model.toast {
            HStack(spacing: 8) {
                Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").accessibilityHidden(true)
                Text(toast.message)
            }
                .font(.subheadline)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .glassEffect(.regular, in: .rect(cornerRadius: 20))
                .padding(.horizontal, pageMargin)
                .transition(.move(edge: edge).combined(with: .opacity))
                .onTapGesture { model.toast = nil }
                .id(toast.id)
        }
    }
}

struct PhoneWelcome: View {
    @Environment(AppModel.self) private var model
    @ScaledMetric(relativeTo: .subheadline) private var iconWidth: CGFloat = 22

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Image("Logo")
                .resizable().frame(width: 110, height: 110)
                .clipShape(RoundedRectangle(cornerRadius: 25, style: .continuous))
                .shadow(color: .black.opacity(0.2), radius: 12, y: 6)
            Text("Sift").font(.largeTitle.bold())
            Text("Find duplicates, screenshots and accidental photos, then delete them in one go.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 12) {
                promise("Everything is analyzed on this iPhone. Nothing is uploaded.", "lock.shield")
                promise("Nothing is deleted until you review it and confirm.", "hand.raised")
                promise("Deleted photos go to Recently Deleted for 30 days.", "arrow.uturn.backward")
            }
            .font(.subheadline)
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Spacer()
            if model.authorization == .denied || model.authorization == .restricted {
                Text("Sift doesn't have access to your photos. Open Settings → Apps → Sift → Photos and choose Full Access.")
                    .font(.footnote).multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.glassProminent).skyFill().controlSize(.large)
            } else {
                Button { Task { await model.connect() } } label: {
                    Text("Connect to Photos").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent).skyFill().controlSize(.large)
            }
        }
        .padding(.horizontal, pageMargin).padding(.vertical, 28)
    }

    /// Icons differ in width, so they get a column of their own and the text lines up.
    private func promise(_ text: String, _ symbol: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: iconWidth).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
