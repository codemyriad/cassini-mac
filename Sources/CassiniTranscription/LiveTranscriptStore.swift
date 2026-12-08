// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// One closed VAD segment recognised during active recording, ordered by session time.
public struct LiveTranscriptSegment: Codable, Equatable, Sendable, Identifiable {
    public let key: String
    public let trackId: String
    public let startMs: Int64
    public let endMs: Int64
    public let text: String

    public var id: String { "\(trackId):\(key)" }

    public init(key: String, trackId: String, startMs: Int64, endMs: Int64, text: String) {
        self.key = key
        self.trackId = trackId
        self.startMs = startMs
        self.endMs = endMs
        self.text = text
    }

    /// Strict session-time ordering: earliest `startMs` first, then `trackId`, then `key`.
    public static func precedes(_ lhs: LiveTranscriptSegment, _ rhs: LiveTranscriptSegment) -> Bool {
        if lhs.startMs != rhs.startMs { return lhs.startMs < rhs.startMs }
        if lhs.trackId != rhs.trackId { return lhs.trackId < rhs.trackId }
        return lhs.key < rhs.key
    }
}

/// Wire envelope emitted by warm workers on stdout when a closed VAD segment is recognised.
public struct LiveSegmentEvent: Codable, Equatable, Sendable {
    public static let eventName = "followSegment"

    public let event: String
    public let segment: LiveTranscriptSegment

    public init(segment: LiveTranscriptSegment) {
        self.event = Self.eventName
        self.segment = segment
    }
}

/// Thread-safe, session-time-sorted, deduplicated store of live transcript segments per recording.
///
/// - Deduplicates by `(trackId, key)` so restarted followers or cache hits never produce duplicates.
/// - Inserts in session-time order via binary search (`O(log N)` locate, `O(1)` amortized append
///   for in-order arrivals).
/// - Keeps at most `maxRecordings` (default 4) active recordings, evicting the oldest-touched one.
/// - `snapshot(for:limit:)` returns at most the newest `limit` (default 300) segments in session
///   order so UI rendering stays bounded even on an 11-hour recording (BUG-CLASSES #1, #2).
public final class LiveTranscriptStore: @unchecked Sendable {
    public static let defaultMaxRecordings = 4
    public static let defaultSnapshotLimit = 300

    private struct Bucket {
        var segments: [LiveTranscriptSegment] = []
        var seenIDs: Set<String> = []
        var touchOrder: UInt64 = 0
    }

    private let lock = NSLock()
    private let maxRecordings: Int
    private var buckets: [String: Bucket] = [:]
    private var touchCounter: UInt64 = 0

    public init(maxRecordings: Int = defaultMaxRecordings) {
        self.maxRecordings = max(1, maxRecordings)
    }

    /// Inserts `segment` for `folderPath`. Returns `true` if newly added, `false` if duplicate or blank.
    @discardableResult
    public func append(_ segment: LiveTranscriptSegment, for folderPath: String) -> Bool {
        let trimmed = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let normalized = trimmed == segment.text
            ? segment
            : LiveTranscriptSegment(
                key: segment.key,
                trackId: segment.trackId,
                startMs: segment.startMs,
                endMs: segment.endMs,
                text: trimmed
            )

        lock.lock()
        defer { lock.unlock() }

        touchCounter &+= 1
        var bucket = buckets[folderPath] ?? Bucket()
        guard bucket.seenIDs.insert(normalized.id).inserted else {
            return false
        }
        bucket.touchOrder = touchCounter

        // Fast path: in-order arrival appends at the end in O(1).
        if let last = bucket.segments.last, !LiveTranscriptSegment.precedes(normalized, last) {
            bucket.segments.append(normalized)
        } else {
            // Binary search for exact session-time insertion index.
            var low = 0
            var high = bucket.segments.count
            while low < high {
                let mid = low + (high - low) / 2
                if LiveTranscriptSegment.precedes(bucket.segments[mid], normalized) {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            bucket.segments.insert(normalized, at: low)
        }

        buckets[folderPath] = bucket
        evictIfNeededLocked()
        return true
    }

    /// Returns the newest `limit` segments for `folderPath` in session-time order.
    public func snapshot(for folderPath: String, limit: Int = defaultSnapshotLimit) -> [LiveTranscriptSegment] {
        guard limit > 0 else { return [] }
        lock.lock()
        defer { lock.unlock() }
        guard let segments = buckets[folderPath]?.segments, !segments.isEmpty else { return [] }
        if segments.count <= limit {
            return segments
        }
        return Array(segments.suffix(limit))
    }

    /// Total number of deduplicated segments stored for `folderPath`.
    public func count(for folderPath: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return buckets[folderPath]?.segments.count ?? 0
    }

    /// Number of recordings currently tracked in the store.
    public var recordingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return buckets.count
    }

    /// Clears all live segments for `folderPath`.
    public func clear(folderPath: String) {
        lock.lock()
        buckets.removeValue(forKey: folderPath)
        lock.unlock()
    }

    /// Clears all recordings.
    public func clearAll() {
        lock.lock()
        buckets.removeAll()
        lock.unlock()
    }

    private func evictIfNeededLocked() {
        while buckets.count > maxRecordings {
            if let oldest = buckets.min(by: { $0.value.touchOrder < $1.value.touchOrder })?.key {
                buckets.removeValue(forKey: oldest)
            } else {
                break
            }
        }
    }
}
