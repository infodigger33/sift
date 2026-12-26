import SwiftUI
import SiftCore

@main
struct SiftApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup("Sift") {
            RootView()
                .environment(model)
                .frame(minWidth: 1000, minHeight: 660)
                // Demo pictures show the buttons in color even when the window is behind others.
                .transformEnvironment(\.controlActiveState) { if DemoLibrary.isOn { $0 = .key } }
                // Choices from your iPhone, about as soon as they arrive.
                .task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(30))
                        await model.syncNow()
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await model.dropMissing(); await model.syncNow() }
                }
                .task {
                    await model.start()
                    if DemoLibrary.isOn { model.scan() }
                    // `Sift --export-results <file>`: write results for the iPhone, then quit.
                    let args = CommandLine.arguments
                    // SIFT_MEASURE="request.json|answer.json": read-only measurements for tuning, then quit.
                    if let paths = ProcessInfo.processInfo.environment["SIFT_MEASURE"]?.split(separator: "|"), paths.count == 2 {
                        await DeveloperTools.measure(model, input: String(paths[0]), output: String(paths[1]))
                        NSApp.terminate(nil)
                    }
                    // `Sift --check-unscanned`: say which items can't be scanned and why, then quit.
                    if args.contains("--check-unscanned") {
                        print(await model.describeUnscanned())
                        NSApp.terminate(nil)
                    }
                    if let i = args.firstIndex(of: "--export-results"), i + 1 < args.count {
                        print("Photos access: \(model.isAuthorized), scanned items: \(model.analyzedCount)")
                        let count = await model.exportResults(to: URL(fileURLWithPath: args[i + 1]))
                        print("Exported \(count) results")
                        NSApp.terminate(nil)
                    }
                }
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("Library") {
                Button("Scan Library") { model.scan() }
                    .keyboardShortcut("r")
                    .disabled(!model.isAuthorized || model.isBusy)
                Button("Stop Scan") { model.stopScan() }
                    .keyboardShortcut(".")
                    .disabled(model.phase != .analyzing)
                Divider()
                Button("Review Marked Photos") { model.selection = .marked }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                Button("Unmark All") { model.clearMarks() }
                    .disabled(model.marked.isEmpty)
                Divider()
                Button("Export Results for iPhone…") { exportForIPhone() }
                    .disabled(!model.isAuthorized || model.analyzedCount == 0 || model.isBusy)
            }
        }

        Settings {
            SettingsView()
                .environment(model)
                .tint(.siftFill(SkyPhase.shown(at: .now)))
        }
    }

    /// Saves scan results to a file the iPhone app can import (AirDrop it, then open it in Sift's Settings).
    private func exportForIPhone() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = AppModel.sharedResultsName
        panel.message = "Sift on iPhone can import this file so it doesn't have to scan the same photos again."
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            let count = await model.exportResults(to: url)
            if count > 0 {
                model.showToast("Exported \(count.formatted()) results. AirDrop the file to your iPhone, then import it in Sift's Settings.")
            } else {
                model.showToast("Couldn't export results. Sift needs iCloud Photos to match photos between devices.", isError: true)
            }
        }
    }
}
