// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Observation
import CassiniTranscription

/// Coalesced `@MainActor` feed bridging off-main `WarmSpeechWorker` live-segment
/// events (`followSegment`) to SwiftUI views without per-segment UI churn (BUG-CLASSES #2).
@MainActor @Observable final class LiveTranscriptFeed {
    static let shared = LiveTranscriptFeed()

    private final class PendingState: @unchecked Sendable {
        private let lock = NSLock()
        private var folders = Set<String>()
        private var scheduled = false

        func markDirty(_ path: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            folders.insert(path)
            if scheduled { return false }
            scheduled = true
            return true
        }

        func drain() -> Set<String> {
            lock.lock()
            defer { lock.unlock() }
            let result = folders
            folders.removeAll()
            scheduled = false
            return result
        }

        func remove(_ path: String) {
            lock.lock()
            folders.remove(path)
            lock.unlock()
        }

        func removeAll() {
            lock.lock()
            folders.removeAll()
            lock.unlock()
        }
    }

    private(set) var snapshots: [String: [LiveTranscriptSegment]] = [:]

    @ObservationIgnored private nonisolated let store = LiveTranscriptStore()
    @ObservationIgnored private nonisolated let pending = PendingState()

    init() {}

    nonisolated static func canonicalPath(_ folder: URL) -> String {
        if let resolved = realpath(folder.path, nil) {
            defer { free(resolved) }
            return String(cString: resolved)
        }
        return folder.standardizedFileURL.path
    }

    func segments(for folder: URL) -> [LiveTranscriptSegment] {
        snapshots[Self.canonicalPath(folder)] ?? []
    }

    /// Parses and stores an unsolicited `followSegment` JSON line off the main actor,
    /// coalescing UI publication to at most one bounded main-actor snapshot per burst.
    nonisolated func ingest(eventData: Data, for canonicalFolderPath: String) {
        guard let envelope = try? JSONDecoder().decode(LiveSegmentEvent.self, from: eventData),
              envelope.event == LiveSegmentEvent.eventName else {
            return
        }
        guard store.append(envelope.segment, for: canonicalFolderPath) else { return }
        if pending.markDirty(canonicalFolderPath) {
            Task { @MainActor [weak self] in
                self?.flushPendingPublishes()
            }
        }
    }

    private func flushPendingPublishes() {
        let dirty = pending.drain()
        for path in dirty {
            let next = store.snapshot(for: path, limit: LiveTranscriptStore.defaultSnapshotLimit)
            if next.isEmpty {
                snapshots.removeValue(forKey: path)
            } else {
                snapshots[path] = next
            }
        }
    }

    func clear(folder: URL) {
        let path = Self.canonicalPath(folder)
        store.clear(folderPath: path)
        pending.remove(path)
        snapshots.removeValue(forKey: path)
    }

    func clearAll() {
        store.clearAll()
        pending.removeAll()
        snapshots.removeAll()
    }

    #if DEBUG
    func seedForScreenshot(folder: URL, segments: [LiveTranscriptSegment]) {
        let path = Self.canonicalPath(folder)
        store.clear(folderPath: path)
        for segment in segments {
            store.append(segment, for: path)
        }
        snapshots[path] = store.snapshot(for: path, limit: LiveTranscriptStore.defaultSnapshotLimit)
    }
    #endif
}
