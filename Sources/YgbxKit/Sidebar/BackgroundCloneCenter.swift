import AppKit
import Foundation

/// The minimal seam `BackgroundCloneCenter` needs from a clone runner so
/// tests can drive completion without launching a real `git` process.
@MainActor
protocol CloneRunning: AnyObject {
    func start()
    func cancel()
}

extension GitCloneRunner: CloneRunning {}

/// Runs clones started from the "Add / File Projects" sheet after the sheet
/// closes. The user can keep working while git runs; each finished clone is
/// committed into the owning window's store, and completion / failure is
/// announced with an in-app notice plus a system notification when ygbx isn't
/// frontmost (with a Dock bounce so a backgrounded app still catches the eye).
@MainActor
final class BackgroundCloneCenter {
    static let shared = BackgroundCloneCenter()

    struct Job {
        let name: String
        let request: AddProjectModel.CloneRequest
        let destination: VirtualWorkspaceDestination
        weak var store: WorkspaceStore?
    }

    /// One user-visible result. `message`/`systemName` drive the in-app
    /// notice; `title`/`body` are posted as a system notification when the
    /// app is not active.
    struct Notice: Equatable {
        var message: String
        var systemName: String
        var title: String?
        var body: String?
    }

    typealias RunnerFactory = (
        _ request: AddProjectModel.CloneRequest,
        _ createdDirectory: Bool,
        _ onProgress: @escaping (AddProjectModel.Progress) -> Void,
        _ onFinish: @escaping (GitCloneRunner.Outcome) -> Void
    ) -> any CloneRunning

    /// Injectable runner factory (tests substitute a scripted fake).
    var runnerFactory: RunnerFactory = { request, createdDirectory, onProgress, onFinish in
        GitCloneRunner(
            request: request,
            createdDirectory: createdDirectory,
            onProgress: onProgress,
            onFinish: onFinish
        )
    }

    /// Injectable notice delivery (tests record instead of touching AppKit).
    var deliver: @MainActor (Notice) -> Void = BackgroundCloneCenter.present

    private var queue: [Job] = []
    private var current: (job: Job, runner: any CloneRunning)?

    // MARK: - Enqueue

    /// Hands over the staged clone rows from a sheet submission. Fast rows
    /// should already have been committed by the caller; these run one at a
    /// time in the background, in staging order.
    func enqueue(
        _ items: [ProjectIntentItem],
        into store: WorkspaceStore,
        destination: VirtualWorkspaceDestination
    ) {
        let jobs = items.compactMap { item -> Job? in
            guard item.kind == .clone, let request = item.cloneRequest else { return nil }
            return Job(
                name: item.name,
                request: request,
                destination: destination,
                store: store
            )
        }
        guard !jobs.isEmpty else { return }
        queue.append(contentsOf: jobs)
        deliver(Self.enqueuedNotice(for: jobs))
        startNextIfNeeded()
    }

    // MARK: - Running

    private func startNextIfNeeded() {
        while current == nil, !queue.isEmpty {
            let job = queue.removeFirst()
            guard let store = job.store, !store.isTerminated else { continue }
            let existed = FileManager.default.fileExists(atPath: job.request.destination.path)
            let runner = runnerFactory(
                job.request,
                !existed,
                { _ in },
                { [weak self] outcome in
                    self?.finish(job: job, outcome: outcome)
                }
            )
            current = (job, runner)
            runner.start()
        }
    }

    private func finish(job: Job, outcome: GitCloneRunner.Outcome) {
        current = nil
        switch outcome {
        case .success(let url):
            if let store = job.store, !store.isTerminated {
                store.commitProjectIntent(
                    urls: [url],
                    to: store.resolvedDestination(job.destination),
                    activateOpened: false
                )
                deliver(Self.successNotice(name: job.name))
            }
        case .failure(let message):
            if let store = job.store, !store.isTerminated {
                deliver(Self.failureNotice(name: job.name, message: message))
            }
        case .cancelled:
            break
        }
        startNextIfNeeded()
    }

    /// Drops every queued clone for `store` and stops the one in flight (the
    /// runner removes a directory it created). Called from
    /// `WorkspaceStore.terminate()` so a finished clone never lands in a
    /// terminated store.
    func cancelAll(for store: WorkspaceStore) {
        queue.removeAll { $0.store === store }
        if let current, current.job.store === store {
            current.runner.cancel()
        }
    }

    // MARK: - Notices

    private static func enqueuedNotice(for jobs: [Job]) -> Notice {
        let message: String
        if jobs.count == 1, let name = jobs.first?.name {
            message = String.localizedStringWithFormat(
                String(localized: "Cloning %@ in the background…", bundle: .ygbxResources),
                name
            )
        } else {
            message = String.localizedStringWithFormat(
                String(localized: "Cloning %d repositories in the background…", bundle: .ygbxResources),
                jobs.count
            )
        }
        return Notice(message: message, systemName: "arrow.down.circle")
    }

    static func successNotice(name: String) -> Notice {
        let message = String.localizedStringWithFormat(
            String(localized: "Cloned “%@”", bundle: .ygbxResources),
            name
        )
        let body = String.localizedStringWithFormat(
            String(localized: "“%@” was added to projects.", bundle: .ygbxResources),
            name
        )
        return Notice(
            message: message,
            systemName: "checkmark.circle",
            title: String(localized: "Clone complete", bundle: .ygbxResources),
            body: body
        )
    }

    static func failureNotice(name: String, message detail: String) -> Notice {
        let message = String.localizedStringWithFormat(
            String(localized: "Clone failed: %@", bundle: .ygbxResources),
            name
        )
        let body = String.localizedStringWithFormat(
            String(localized: "Could not clone “%@”: %@", bundle: .ygbxResources),
            name,
            detail
        )
        return Notice(
            message: message,
            systemName: "exclamationmark.triangle",
            title: String(localized: "Clone failed", bundle: .ygbxResources),
            body: body
        )
    }

    private static func present(_ notice: Notice) {
        ReplayNotice.show(notice.message, systemName: notice.systemName)
        guard let title = notice.title, let body = notice.body else { return }
        // The banner shows even while ygbx is frontmost (the delegate opts
        // into that), so the completion is never missed mid-task.
        NotificationManager.shared.post(title: title, body: body)
        // A Dock bounce adds a second cue when the user moved to another app.
        guard !NSApp.isActive else { return }
        NSApp.requestUserAttention(.informationalRequest)
    }
}
