import BackgroundTasks
import SwiftUI

/// Keeps a scan you started running after you leave Sift. iOS shows its progress in the
/// Dynamic Island and on the Lock Screen, where it can also be stopped.
@MainActor
enum BackgroundScan {
    /// Each scan gets its own task name under this prefix (Info.plist allows "app.sift.photocleaner.phone.scan.*").
    private static let prefix = "app.sift.photocleaner.phone.scan."
    /// The task currently showing progress, if any.
    private static var current: BGContinuedProcessingTask?

    /// Starts a scan (if none is running) and asks iOS to let it continue in the background.
    static func start(_ model: AppModel) {
        guard model.isAuthorized else { return }
        if !model.isScanning { model.scan() }
        guard current == nil else { return }   // already showing in the Dynamic Island

        let identifier = prefix + UUID().uuidString
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            guard let task = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
            MainActor.assumeIsolated { run(task, model: model) }
        }
        guard registered else {
            model.showToast("iOS didn't allow scanning in the background. The scan keeps going while Sift is open.", isError: true)
            return
        }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier,
                                                       title: "Scanning your library",
                                                       subtitle: "Starting…")
        // Start now or not at all: the scan keeps running in the app either way.
        request.strategy = .fail
        Task {
            do {
                try await BGTaskScheduler.shared.submitTaskRequest(request)
            } catch {
                model.showToast("iOS can't run the scan in the background right now (\(error.localizedDescription)). It keeps going while Sift is open.",
                                isError: true)
            }
        }
    }

    private static func run(_ task: BGContinuedProcessingTask, model: AppModel) {
        current = task
        var finished = false
        func finish(success: Bool) {
            guard !finished else { return }
            finished = true
            if current === task { current = nil }
            task.setTaskCompleted(success: success)
        }
        task.expirationHandler = {
            // You tapped Stop, or iOS needs the time back: pause. The next scan continues where this one stopped.
            Task { @MainActor in
                guard !finished else { return }
                model.stopScan()
                finish(success: false)
                model.showToast("The background scan was paused. Open Sift and tap Continue to pick it up again.")
            }
        }
        Task { @MainActor in
            task.progress.totalUnitCount = 100
            while !finished {
                guard model.isScanning else {
                    task.progress.completedUnitCount = task.progress.totalUnitCount
                    task.updateTitle(model.pendingCount > 0 ? "Scan paused" : "Scan finished", subtitle: "\(model.analyzedCount.formatted()) of \(model.libraryCount.formatted()) items checked")
                    finish(success: true)
                    break
                }
                switch model.phase {
                case .analyzing:
                    let p = model.progress
                    task.progress.totalUnitCount = Int64(max(p.total, 1))
                    task.progress.completedUnitCount = Int64(min(p.done, p.total))
                    var subtitle = "\(p.done.formatted()) of \(p.total.formatted())"
                    if let left = p.remaining { subtitle += " · about \(Format.duration(left)) left" }
                    task.updateTitle(p.step, subtitle: subtitle)
                case .grouping:
                    task.updateTitle("Scanning your library", subtitle: "Finding duplicates…")
                case .loading, .idle:
                    task.updateTitle("Scanning your library", subtitle: "Reading your library…")
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
