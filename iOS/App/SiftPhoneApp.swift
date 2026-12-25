import SwiftUI
import SiftCore

@main
struct SiftPhoneApp: App {
    @State private var model = AppModel()
    @State private var viewer = ViewerState()

    var body: some Scene {
        WindowGroup {
            PhoneRoot()
                .environment(model)
                .environment(viewer)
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

/// Which photo is open full screen.
@MainActor
@Observable
final class ViewerState {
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
    @State private var tab = 0

    var body: some View {
        @Bindable var viewer = viewer
        Group {
            if model.isAuthorized {
                TabView(selection: $tab) {
                    Tab("Clean Up", systemImage: "sparkles", value: 0) {
                        NavigationStack { HomeScreen() }
                    }
                    Tab("Marked", systemImage: "trash", value: 1) {
                        NavigationStack { MarkedScreen() }
                    }
                    .badge(model.marked.count)
                    Tab("Settings", systemImage: "gearshape", value: 2) {
                        NavigationStack { PhoneSettingsScreen() }
                    }
                }
            } else {
                PhoneWelcome()
            }
        }
        // Just above the tab bar, and above the Delete button when that is showing, so it never covers a button.
        .overlay(alignment: .bottom) {
            ToastView().padding(.bottom, !model.isAuthorized ? 12 : tab == 1 && !model.marked.isEmpty ? 124 : 60)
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

struct ToastView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let toast = model.toast {
            Label(toast.message, systemImage: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.subheadline)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .glassEffect(.regular, in: .rect(cornerRadius: 20))
                .padding(.horizontal, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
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
