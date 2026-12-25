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

struct PhoneRoot: View {
    @Environment(AppModel.self) private var model
    @Environment(ViewerState.self) private var viewer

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
                // Teal wouldn't show against Quick Sift's own teal.
                .tint(viewer.tab == .quickSift ? .siftAmber : .siftTeal)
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
        .tint(.siftTeal)
        .fullScreenCover(item: $viewer.session) { PhotoPager(session: $0) }
        // A long first scan shouldn't stop because the screen went to sleep.
        .onChange(of: model.phase) { _, phase in
            UIApplication.shared.isIdleTimerDisabled = phase == .analyzing
        }
    }
}

private extension PhoneRoot {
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
            Label(toast.message, systemImage: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.subheadline)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .glassEffect(.regular, in: .rect(cornerRadius: 20))
                .padding(.horizontal, 16)
                .transition(.move(edge: edge).combined(with: .opacity))
                .onTapGesture { model.toast = nil }
                .id(toast.id)
        }
    }
}

struct PhoneWelcome: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Image("Logo")
                .resizable().frame(width: 110, height: 110)
                .clipShape(RoundedRectangle(cornerRadius: 25, style: .continuous))
                .shadow(color: .black.opacity(0.2), radius: 12, y: 6)
            Text("Sift").font(.largeTitle.bold())
            Text("Find duplicates, screenshots and accidental photos in your library, then delete them in one go.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 12) {
                Label("Everything is analyzed on this iPhone. Nothing is uploaded.", systemImage: "lock.shield")
                Label("Nothing is deleted until you review it and confirm.", systemImage: "hand.raised")
                Label("Deleted photos go to Recently Deleted for 30 days.", systemImage: "arrow.uturn.backward")
            }
            .font(.subheadline)
            .padding()
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Spacer()
            if model.authorization == .denied || model.authorization == .restricted {
                Text("Sift doesn't have access to your photos. Open Settings → Apps → Sift → Photos and choose Full Access.")
                    .font(.footnote).multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.glassProminent).controlSize(.large)
            } else {
                Button { Task { await model.connect() } } label: {
                    Text("Connect to Photos").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent).controlSize(.large)
            }
        }
        .padding(28)
    }
}
