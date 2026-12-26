import SwiftUI
import SiftCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmReset = false

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Duplicates") {
                Picker("Matching", selection: $model.settings.matching) {
                    ForEach(MatchingPreset.allCases) { Text($0.title).tag($0) }
                }
                Text(model.settings.matching.explanation).font(.caption).foregroundStyle(.secondary)
                Picker("Which copy to keep", selection: $model.settings.keepRule) {
                    ForEach(KeepRule.allCases) { Text($0.title).tag($0) }
                }
                Text(model.settings.keepRule.explanation).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("A copy you picked yourself with Keep This always wins.").font(.caption).foregroundStyle(.secondary)
                Toggle("Find similar shots (series of nearly the same photo)", isOn: $model.settings.findSimilar)
                Toggle("Suggest several photos to keep from longer series", isOn: $model.settings.severalBest)
                    .disabled(!model.settings.findSimilar)
            }

            Section("iPhone") {
                Toggle("Sync choices with your iPhone", isOn: Binding(get: { model.sync.isOn }, set: { model.setSync($0) }))
                Text("Keeps your marks, the copies you chose to keep and the groups you hid the same on both. They're shared through a small file in a folder named Sift in your iCloud Drive. Your photos aren't shared, and syncing never deletes anything.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if model.sync.isOn { SyncStatus() }
            }

            Section("Accidental photo sensitivity") {
                ForEach(JunkKind.allCases) { kind in
                    LabeledContent(kind.title) {
                        Slider(value: Binding(
                            get: { model.settings.sensitivity(for: kind) },
                            set: { model.settings.sensitivity[kind.rawValue] = $0 }
                        ), in: 0...1)
                        .frame(maxWidth: 260)
                    }
                }
                Button("Restore Default Sensitivity") { model.settings.sensitivity = AppSettings().sensitivity }
            }

            Section("Safety") {
                Toggle("Protect favorites (never auto-marked or listed as accidental)", isOn: $model.settings.protectFavorites)
                Button("Reset Hidden Items") { model.resetDismissed() }
                Text("Shows groups marked \"Not duplicates\" and photos marked \"Not junk\" again.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Scanning") {
                Toggle("Download from iCloud when needed", isOn: $model.settings.allowNetwork)
                Text("Sift only needs a small preview of each photo, not the original. With Optimize Mac Storage on, previews are usually already on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Include hidden photos", isOn: $model.settings.includeHidden)
                Stepper("Photos analyzed at once: \(model.settings.concurrency)", value: $model.settings.concurrency, in: 1...12)
                Button("Clear Analysis Cache…", role: .destructive) { confirmReset = true }
                    .disabled(model.isBusy)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 640)
        .confirmationDialog("Clear the analysis cache?", isPresented: $confirmReset) {
            Button("Clear Cache", role: .destructive) { model.resetAnalysis() }
        } message: {
            Text("Your photos are not affected. The next scan analyzes every photo again.")
        }
    }
}

private struct SyncStatus: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        LabeledContent("Last synced") {
            TimelineView(.periodic(from: .now, by: 15)) { _ in Text(model.sync.lastSyncedText) }
        }
        if let problem = model.sync.problem {
            Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        } else if model.sync.others.isEmpty {
            Text("On your iPhone, open Settings in Sift, tap Sync with Mac and choose the folder named Sift in iCloud Drive.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
