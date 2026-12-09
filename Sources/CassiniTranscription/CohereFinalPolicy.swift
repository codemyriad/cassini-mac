// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CassiniKit
import CassiniLibrary

/// Approved Cohere final transcription profiles (`docs/cohere-final.md`, D-1350).
/// Integer 16 kHz sample decisions; independent of live/session state or wall clock.
public enum CohereFinalProfile: String, Sendable, Equatable, CaseIterable {
    /// GNOME default: keep existing VAD speech spans and fallback, apply offline final text language label.
    case vadFinalV1 = "cohere-vad-final-v1"
    /// Selectable context profile: greedily join eligible adjacent short spans on one track (<=24 s, <=1.5 s gap),
    /// decode once, accept/reject by exact policy, and apply offline final text language label.
    case finalV1 = "cohere-final-v1"

    public static let defaultProfile: Self = .vadFinalV1
    public static let contextProfile: Self = .finalV1
    public static let environmentKey = "CASSINI_COHERE_FINAL_PROFILE"

    /// Resolves a profile identifier per `contract/TRANSCRIPTION-PARITY.md` §3.3:
    /// `nil`, empty, or unknown values fall back to `.vadFinalV1`.
    public static func resolve(_ raw: String?) -> Self {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let parsed = Self(rawValue: trimmed) else {
            return .defaultProfile
        }
        return parsed
    }

    public static func fromEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Self {
        guard let raw = environment[environmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return .defaultProfile
        }
        guard let profile = Self(rawValue: raw) else {
            throw TranscriptionFailure.runtime("Unknown Cohere final transcription profile: \(raw)")
        }
        return profile
    }
}

public enum CohereFinalPolicy {
    public static let sampleRate = 16_000
    /// At least one of two neighboring original spans must be <= 4 s (64,000 samples).
    public static let shortSpanSamples = 64_000
    /// Maximum bounding interval of a joined group: 24 s (384,000 samples), inclusive.
    public static let maxGroupSamples = 384_000
    /// Maximum uncovered gap between neighboring spans: 1.5 s (24,000 samples), inclusive.
    public static let maxGapSamples = 24_000
    public static let contextReason = "cohereContextV1"

    /// A half-open session-millisecond ownership window `[startMs, endMs)` where `endMs == nil` means open-ended.
    public struct OwnershipWindow: Sendable, Equatable {
        public let startMs: Double
        public let endMs: Double?

        public init(startMs: Double, endMs: Double?) {
            self.startMs = startMs
            self.endMs = endMs
        }
    }

    /// Partition one track's existing VAD ranges using already-resolved track-local `kept` ranges
    /// (which combine D52.2 presence and D49/D33 source ownership).
    public static func groups(
        spans: [SpeechSegment],
        kept: [Range<Int>]? = nil,
        multiFile: Bool = false,
        physicalSpanHasOwnership: Bool = false
    ) -> [[SpeechSegment]] {
        let mergedKept = kept.map(coalesceRanges)
        return partition(
            spans: spans,
            discontinuousSource: multiFile || physicalSpanHasOwnership,
            isContinuouslyCovered: { range in
                guard let mergedKept else { return true }
                return containsContinuous(range, in: mergedKept)
            }
        )
    }

    /// Partition one track's existing VAD ranges directly against track-local `presence` ranges and
    /// session-clock `ownershipWindows` (used by portable `policy.json` conformance vectors).
    public static func groups(
        spans: [SpeechSegment],
        presence: [Range<Int>]?,
        ownershipWindows: [OwnershipWindow]?,
        offsetMs: Double = 0,
        multiFile: Bool = false,
        physicalSpanHasOwnership: Bool = false
    ) -> [[SpeechSegment]] {
        let mergedPresence = presence.map(coalesceRanges)
        let placedOffsetMs = Double(TrackPlacement.frame(ms: offsetMs, rate: sampleRate)) / 16.0
        let ownershipRanges: [(start: Int, end: Int?)]? = ownershipWindows.map { windows in
            windows.map { window in
                let a = Int(((window.startMs - placedOffsetMs) * 16.0 - 1e-6).rounded(.up))
                let b = window.endMs.map { Int((($0 - placedOffsetMs) * 16.0 - 1e-6).rounded(.up)) }
                return (a, b)
            }
        }
        return partition(
            spans: spans,
            discontinuousSource: multiFile || physicalSpanHasOwnership,
            isContinuouslyCovered: { range in
                if let mergedPresence, !containsContinuous(range, in: mergedPresence) {
                    return false
                }
                if let ownershipRanges {
                    return ownershipCoversContinuously(range, in: ownershipRanges)
                }
                return true
            }
        )
    }

    /// Reject empty, excessively dense (>8 words/s), periodic looping, or newly gap-centered joined output.
    public static func accept(
        words: [RecognitionFallback.Word],
        parts: [SpeechSegment],
        startSample: Int
    ) -> Bool {
        guard let first = parts.first, let last = parts.last else { return false }
        let duration = last.endSample - first.startSample
        if words.isEmpty || duration <= 0 || Int64(words.count) * Int64(sampleRate) > 8 * Int64(duration) {
            return false
        }
        let origin = Int64(startSample)
        var gaps: [(Int64, Int64)] = []
        if parts.count > 1 {
            gaps.reserveCapacity(parts.count - 1)
            for idx in 0..<(parts.count - 1) {
                gaps.append((Int64(parts[idx].endSample), Int64(parts[idx + 1].startSample)))
            }
        }
        var tokens: [String] = []
        tokens.reserveCapacity(words.count)
        for word in words {
            let mid = 8 * (word.startMs + word.endMs) - origin
            if gaps.contains(where: { $0.0 <= mid && mid < $0.1 }) {
                return false
            }
            tokens.append(word.text)
        }
        // Reject an exactly periodic run of max(8, 4 * p) successive word texts
        // (case and punctuation significant) for period p in 1...4.
        for width in 1...4 {
            guard tokens.count >= max(8, 4 * width) else { continue }
            var run = width
            let limit = max(8, 4 * width)
            for i in width..<tokens.count {
                run = tokens[i] == tokens[i - width] ? (run + 1) : width
                if run >= limit {
                    return false
                }
            }
        }
        return true
    }

    /// Convenience overload accepting `offsetMs` (rounded via D55 `TrackPlacement.frame`).
    public static func accept(
        words: [RecognitionFallback.Word],
        parts: [SpeechSegment],
        offsetMs: Double
    ) -> Bool {
        accept(words: words, parts: parts, startSample: Int(TrackPlacement.frame(ms: offsetMs, rate: sampleRate)))
    }

    private static func partition(
        spans: [SpeechSegment],
        discontinuousSource: Bool,
        isContinuouslyCovered: (Range<Int>) -> Bool
    ) -> [[SpeechSegment]] {
        var result: [[SpeechSegment]] = []
        var group: [SpeechSegment] = []
        for span in spans {
            let a = span.startSample
            let b = span.endSample
            if let first = group.first?.startSample, let prevSpan = group.last {
                let prev = prevSpan.endSample
                let gap = a - prev
                let prevLen = prev - prevSpan.startSample
                let currLen = b - a
                if discontinuousSource
                    || gap < 0 || gap > maxGapSamples
                    || b - first > maxGroupSamples
                    || min(prevLen, currLen) > shortSpanSamples
                    || !isContinuouslyCovered(first..<b)
                {
                    result.append(group)
                    group = []
                }
            }
            group.append(span)
        }
        if !group.isEmpty {
            result.append(group)
        }
        return result
    }

    private static func coalesceRanges(_ ranges: [Range<Int>]) -> [Range<Int>] {
        let sorted = ranges.filter { !$0.isEmpty }.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [Range<Int>] = []
        for range in sorted {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    private static func containsContinuous(_ range: Range<Int>, in merged: [Range<Int>]) -> Bool {
        // Binary search for the last range with lowerBound <= range.lowerBound.
        var lo = 0
        var hi = merged.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if merged[mid].lowerBound <= range.lowerBound {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let idx = lo - 1
        return idx >= 0 && merged[idx].upperBound >= range.upperBound
    }

    private static func ownershipCoversContinuously(
        _ range: Range<Int>,
        in windows: [(start: Int, end: Int?)]
    ) -> Bool {
        // Coalesce touching/overlapping windows and check single-window coverage of [lowerBound, upperBound).
        var merged: [(start: Int, end: Int?)] = []
        for window in windows.sorted(by: { $0.start < $1.start }) {
            if let end = window.end, end <= window.start { continue }
            if let last = merged.last {
                if last.end == nil {
                    continue
                }
                if window.start <= last.end! {
                    let newEnd: Int? = window.end.map { max(last.end!, $0) }
                    merged[merged.count - 1] = (last.start, newEnd)
                    continue
                }
            }
            merged.append(window)
        }
        for window in merged {
            if window.start <= range.lowerBound {
                if let end = window.end {
                    if end >= range.upperBound { return true }
                } else {
                    return true
                }
            }
        }
        return false
    }
}
