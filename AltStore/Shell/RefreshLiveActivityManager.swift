#if os(iOS)
//
//  RefreshLiveActivityManager.swift
//  Aran
//
//  Drives the refresh/install Live Activity: start it when a renew-all,
//  single renew, or pending install begins, mirror the operation group's
//  Progress into it, and end it (with a brief finished state) on
//  completion. Reuses the same ActivityKit setup as the pairing-code
//  activity (NSSupportsLiveActivities already in Info.plist).
//
//  Needs proper testing on a real device: island rendering, updates
//  while the app is backgrounded, and dismissal timing.
//
//  Copyright © 2026 Aran Contributors. All rights reserved.
//

import ActivityKit
import Foundation

@MainActor
final class RefreshLiveActivityManager
{
    static let shared = RefreshLiveActivityManager()

    private init() {}

    private var activity: Any?
    private var progressObservation: NSKeyValueObservation?
    private var endTask: Task<Void, Never>?

    /// Starts (or retargets) the activity and mirrors `progress`.
    /// Safe to call on any iOS version; no-ops below iOS 16.2 or when
    /// Live Activities are disabled.
    func start(title: String, detail: String, progress: Progress)
    {
        guard #available(iOS 16.2, *) else { return }
        endTask?.cancel()
        progressObservation?.invalidate()

        let state = RefreshActivityAttributes.ContentState(
            title: title, detail: detail,
            progress: progress.fractionCompleted, isFinished: false)
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(30 * 60))

        if let existing = activity as? Activity<RefreshActivityAttributes>
        {
            Task { await existing.update(content) }
        }
        else if ActivityAuthorizationInfo().areActivitiesEnabled
        {
            activity = try? Activity.request(
                attributes: RefreshActivityAttributes(),
                content: content,
                pushType: nil)
        }

        progressObservation = progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
            let fraction = progress.fractionCompleted
            Task { @MainActor [weak self] in
                self?.update(title: title, detail: detail, fraction: fraction)
            }
        }
    }

    func finish(title: String, detail: String)
    {
        guard #available(iOS 16.2, *) else { return }
        progressObservation?.invalidate()
        progressObservation = nil
        guard let existing = activity as? Activity<RefreshActivityAttributes> else { return }
        activity = nil
        let state = RefreshActivityAttributes.ContentState(
            title: title, detail: detail, progress: 1, isFinished: true)
        let content = ActivityContent(state: state, staleDate: nil)
        endTask = Task {
            await existing.end(content, dismissalPolicy: .after(Date().addingTimeInterval(10)))
        }
    }

    @available(iOS 16.2, *)
    private func update(title: String, detail: String, fraction: Double)
    {
        guard let existing = activity as? Activity<RefreshActivityAttributes> else { return }
        let state = RefreshActivityAttributes.ContentState(
            title: title, detail: detail,
            progress: min(max(fraction, 0), 1), isFinished: false)
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(30 * 60))
        Task { await existing.update(content) }
    }
}
#endif
