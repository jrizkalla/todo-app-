import CoreData
import Foundation
import SwiftData
import os

/// Answers one question: has this device heard from iCloud lately?
///
/// It exists for work the app does *on its own initiative* from what is in the
/// local store — the week rollover is the case in point. A device that has been
/// asleep since last week opens holding last week's rows, and anything it
/// writes from them is a new edit as far as CloudKit is concerned: newer than,
/// and so winning over, whatever the user did to those same rows on another
/// device in the meantime. Waiting for the import that every launch and
/// foreground kicks off is what lets such work act on what is true rather than
/// on what this device last saw.
///
/// It is a wait with a ceiling, not a guarantee. A device that is offline has
/// no import to wait for, and the automatic work still has to happen there.
@MainActor
final class CloudImportMonitor {
    nonisolated static let shared = CloudImportMonitor()

    /// Whether the store mirrors to CloudKit at all.
    ///
    /// False for a local store — no account, no entitlement, tests — where no
    /// import will ever arrive and waiting for one would only be a delay.
    ///
    /// Read from the container by default; settable so tests can stand in for
    /// a store that mirrors.
    var isMirroring: Bool {
        get { mirroringOverride ?? ModelContainer.mirrorsToCloudKit.withLock { $0 } }
        set { mirroringOverride = newValue }
    }

    private var mirroringOverride: Bool?

    nonisolated init() {}

    /// When the most recent import finished, successfully or not.
    private(set) var lastImportEnd: Date?

    private var observer: NSObjectProtocol?
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    /// Begin listening. Safe to call more than once.
    ///
    /// Called before the container is built, so the launch import cannot
    /// finish unheard.
    func start() {
        guard observer == nil else { return }

        // `object: nil` because SwiftData never hands out the
        // `NSPersistentCloudKitContainer` it mirrors through.
        observer = NotificationCenter.default.addObserver(
            forName: NSPersistentCloudKitContainer.eventChangedNotification,
            object: nil,
            queue: .main
        ) { notification in
            guard let event = notification.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey]
                    as? NSPersistentCloudKitContainer.Event,
                  event.type == .import,
                  let end = event.endDate
            else { return }

            // A failed import counts as finished. It is how "offline" shows up
            // here, and there is nothing further to wait for.
            MainActor.assumeIsolated {
                CloudImportMonitor.shared.noteImportEnded(at: end)
            }
        }
    }

    /// Record that an import finished, releasing anyone waiting on one.
    func noteImportEnded(at date: Date = Date()) {
        lastImportEnd = max(lastImportEnd ?? date, date)

        let waiting = waiters
        waiters.removeAll()
        for continuation in waiting.values {
            continuation.resume()
        }
    }

    /// Return once an import has finished at or after `since`, or `timeout`
    /// has passed — whichever is first. Immediately, when nothing mirrors.
    func importSettled(since: Date, timeout: Duration) async {
        guard isMirroring else { return }
        if let lastImportEnd, lastImportEnd >= since { return }

        let id = UUID()
        await withCheckedContinuation { continuation in
            waiters[id] = continuation
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                self.waiters.removeValue(forKey: id)?.resume()
            }
        }
    }
}
