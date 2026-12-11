// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CryptoKit
import CassiniLibrary
import CassiniRecording

/// Tier 1 zero-ML track speaker resolution and Tier 2 mixed-audio eligibility (D118 / D-1369).
public enum LiveSpeakerTrackResolver {
    /// Resolves the Tier 1 speaker header for a track from `session.json` at zero ML cost:
    /// - Local microphone -> `"You"` (`live.speaker.you`)
    /// - Browser Companion remote participant (`labelSource == "dom"`) -> participant name
    /// - System audio / unseparated remote -> `"Others"` (`live.speaker.others`)
    public static func resolveTrackSpeaker(
        track: RecordingTrack,
        youLabel: String,
        othersLabel: String,
        colourIndex: Int
    ) -> LiveSpeakerInfo {
        if ["microphone", "local"].contains(track.kind) {
            return LiveSpeakerInfo(id: "me", name: youLabel, provenance: .track, colourIndex: colourIndex)
        }
        if track.kind == "system" {
            return LiveSpeakerInfo(id: "others", name: othersLabel, provenance: .track, colourIndex: colourIndex)
        }
        let participantName = LibraryAudioTrack.participantName(
            label: track.label,
            labelSource: track.labelSource,
            kind: track.kind
        )
        let speaker = TranscriptSpeaker.fromTrack(
            id: track.id,
            kind: track.kind,
            sourceTrackID: track.sourceTrackId,
            me: youLabel,
            others: othersLabel,
            participantName: participantName
        )
        return LiveSpeakerInfo(
            id: speaker.id,
            name: speaker.name ?? othersLabel,
            provenance: .track,
            colourIndex: colourIndex
        )
    }

    /// Returns `true` when `track` belongs to a D24 / D121 diarization-eligible group
    /// across the complete session layout in `manifest` (including silent tracks and
    /// `sourceTrackId` grouping).
    public static func isMixedAudioTrack(_ track: RecordingTrack, in manifest: RecordingManifest) -> Bool {
        func makeInput(_ t: RecordingTrack) -> D24Diarization.GroupTrackInput {
            let participantName = LibraryAudioTrack.participantName(
                label: t.label,
                labelSource: t.labelSource,
                kind: t.kind
            )
            return D24Diarization.GroupTrackInput(
                id: t.id,
                kind: t.kind,
                sourceTrackId: t.sourceTrackId,
                participantName: participantName,
                labelSource: t.labelSource,
                startOffsetMs: Int64((t.startOffsetMs ?? 0).rounded()),
                frames: Int64(t.frames),
                sampleRate: t.sampleRate
            )
        }
        var inputs = manifest.tracks.map(makeInput)
        if !manifest.tracks.contains(where: { $0.id == track.id }) {
            inputs.append(makeInput(track))
        }
        let groups = D24Diarization.groupTracks(origin: "own", tracks: inputs)
        return groups.first(where: { $0.tracks.contains(track.id) })?.eligible ?? false
    }
}

/// One diarized speech span in 16 kHz mono track-local samples, optionally carrying
/// native float32 seconds from the diarizer backend for exact D24 turn normalization.
public struct LiveDiarizationSpan: Codable, Equatable, Sendable {
    public let startSample: Int
    public let endSample: Int
    public let speakerCluster: Int32
    /// Native backend start time in seconds (float32-precision), preserved verbatim for D24
    /// `truncate(Double(Float(seconds)) * 1000)` normalization without sample-rounding drift.
    public let startSeconds: Double?
    /// Native backend end time in seconds (float32-precision), preserved verbatim for D24
    /// `truncate(Double(Float(seconds)) * 1000)` normalization without sample-rounding drift.
    public let endSeconds: Double?

    public init(
        startSample: Int,
        endSample: Int,
        speakerCluster: Int32,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil
    ) {
        self.startSample = startSample
        self.endSample = endSample
        self.speakerCluster = speakerCluster
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }
}

/// Abstraction over Nemotron/Sortformer diarization so `LiveDiarizationCoordinator`
/// is 100% deterministically unit-testable offline without native ONNX weights.
public protocol LiveDiarizerBackend: Sendable {
    var modelIdentity: String { get }
    func diarize(samples: [Float]) throws -> [LiveDiarizationSpan]
    /// Zero-copy buffer-pointer entry point used by file-backed offline finalization
    /// so long recordings are diarized without materializing a full-track `[Float]` copy.
    func diarize(samples: UnsafeBufferPointer<Float>) throws -> [LiveDiarizationSpan]
}

public extension LiveDiarizerBackend {
    func diarize(samples: UnsafeBufferPointer<Float>) throws -> [LiveDiarizationSpan] {
        try diarize(samples: Array(samples))
    }
}

/// Abstraction over CAM++ 512-dim voiceprint extraction for opportunistic live matching.
public protocol LiveVoiceEmbeddingBackend: Sendable {
    func computeEmbedding(samples: [Float]) throws -> [Float]
}

/// Configuration for streaming Sortformer windows and opportunistic live CAM++ matching.
public struct LiveDiarizationConfig: Codable, Equatable, Sendable {
    public var sampleRate: Int
    public var windowSamples: Int
    public var stepSamples: Int
    public var minCleanSpeechSamplesForVoiceMatch: Int
    public var maxVoiceClipSamples: Int
    public var minDurationOnSeconds: Float
    public var minDurationOffSeconds: Float

    public init(
        sampleRate: Int = 16_000,
        windowSamples: Int = 28 * 16_000,
        stepSamples: Int = 14 * 16_000,
        minCleanSpeechSamplesForVoiceMatch: Int = 4 * 16_000,
        maxVoiceClipSamples: Int = 45 * 16_000,
        minDurationOnSeconds: Float = 0.0,
        minDurationOffSeconds: Float = 0.0
    ) {
        self.sampleRate = max(8_000, sampleRate)
        self.windowSamples = max(16_000, windowSamples)
        self.stepSamples = max(8_000, min(stepSamples, self.windowSamples))
        self.minCleanSpeechSamplesForVoiceMatch = max(16_000, minCleanSpeechSamplesForVoiceMatch)
        self.maxVoiceClipSamples = max(self.minCleanSpeechSamplesForVoiceMatch, maxVoiceClipSamples)
        self.minDurationOnSeconds = max(0, minDurationOnSeconds)
        self.minDurationOffSeconds = max(0, minDurationOffSeconds)
    }
}

/// Serialized live diarization & embedding state handed off at Stop time,
/// subject to `LiveDiarizationBatchEquivalenceGate` before reuse (D118 / HARMONY §3.1).
public struct LiveDiarizationSnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let trackId: String
    public let modelIdentity: String
    public let config: LiveDiarizationConfig
    public let groupedPCMSha256: String
    public let groupedPCMSampleCount: Int
    public let wasShed: Bool
    public let wasInterrupted: Bool
    /// `true` ONLY when the live diarizer preserved exact offline streaming/batch state
    /// across the entire track. Rolling independent window calls reset the backend speaker
    /// cache and therefore always record `false`, forcing deterministic offline diarization
    /// at Stop time until batch equivalence is demonstrated.
    public let isBatchEquivalent: Bool
    public let spans: [LiveDiarizationSpan]
    public let speakerEmbeddings: [Int32: [Float]]
    public let stateChecksum: String

    public init(
        schemaVersion: Int = LiveDiarizationSnapshot.currentSchemaVersion,
        trackId: String,
        modelIdentity: String,
        config: LiveDiarizationConfig,
        groupedPCMSha256: String,
        groupedPCMSampleCount: Int,
        wasShed: Bool,
        wasInterrupted: Bool,
        isBatchEquivalent: Bool = false,
        spans: [LiveDiarizationSpan],
        speakerEmbeddings: [Int32: [Float]],
        stateChecksum: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.trackId = trackId
        self.modelIdentity = modelIdentity
        self.config = config
        self.groupedPCMSha256 = groupedPCMSha256
        self.groupedPCMSampleCount = groupedPCMSampleCount
        self.wasShed = wasShed
        self.wasInterrupted = wasInterrupted
        self.isBatchEquivalent = isBatchEquivalent
        self.spans = spans
        self.speakerEmbeddings = speakerEmbeddings
        self.stateChecksum = stateChecksum ?? Self.computeChecksum(
            schemaVersion: schemaVersion,
            trackId: trackId,
            modelIdentity: modelIdentity,
            config: config,
            groupedPCMSha256: groupedPCMSha256,
            groupedPCMSampleCount: groupedPCMSampleCount,
            isBatchEquivalent: isBatchEquivalent,
            spans: spans
        )
    }

    public func computedStateChecksum() -> String {
        Self.computeChecksum(
            schemaVersion: schemaVersion,
            trackId: trackId,
            modelIdentity: modelIdentity,
            config: config,
            groupedPCMSha256: groupedPCMSha256,
            groupedPCMSampleCount: groupedPCMSampleCount,
            isBatchEquivalent: isBatchEquivalent,
            spans: spans
        )
    }

    public static func computeChecksum(
        schemaVersion: Int,
        trackId: String,
        modelIdentity: String,
        config: LiveDiarizationConfig,
        groupedPCMSha256: String,
        groupedPCMSampleCount: Int,
        isBatchEquivalent: Bool = false,
        spans: [LiveDiarizationSpan]
    ) -> String {
        var hasher = SHA256()
        func feed(_ s: String) { hasher.update(data: Data(s.utf8)); hasher.update(data: Data([0])) }
        feed("v\(schemaVersion)")
        feed(trackId)
        feed(modelIdentity)
        feed("\(config.sampleRate):\(config.windowSamples):\(config.stepSamples):\(config.minDurationOnSeconds.bitPattern):\(config.minDurationOffSeconds.bitPattern)")
        feed(groupedPCMSha256)
        feed("\(groupedPCMSampleCount)")
        feed(isBatchEquivalent ? "batch-eq:1" : "batch-eq:0")
        for span in spans {
            if let s = span.startSeconds, let e = span.endSeconds {
                feed("\(span.startSample):\(span.endSample):\(span.speakerCluster):\(s.bitPattern):\(e.bitPattern)")
            } else {
                feed("\(span.startSample):\(span.endSample):\(span.speakerCluster)")
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Computes canonical SHA-256 of 16 kHz mono float32 PCM samples (little-endian IEEE-754)
    /// without allocating a full-size temporary buffer.
    public static func pcmSha256(_ samples: [Float]) -> String {
        var hasher = SHA256()
        updatePCMHasher(&hasher, samples: samples)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func updatePCMHasher(_ hasher: inout SHA256, samples: [Float]) {
        guard !samples.isEmpty else { return }
        #if _endian(little)
        samples.withUnsafeBytes { hasher.update(data: $0) }
        #else
        let chunkSize = 16_384
        var buffer = [UInt32](repeating: 0, count: min(chunkSize, samples.count))
        var offset = 0
        while offset < samples.count {
            let take = min(chunkSize, samples.count - offset)
            for i in 0..<take {
                buffer[i] = samples[offset + i].bitPattern.littleEndian
            }
            buffer.withUnsafeBytes { raw in
                hasher.update(data: UnsafeRawBufferPointer(start: raw.baseAddress, count: take * MemoryLayout<UInt32>.stride))
            }
            offset += take
        }
        #endif
    }
}

/// D118 / HARMONY §3.1 Stop-time batch-equivalence gate for desktop live-diarization reuse.
///
/// Live diarization state is reused at Stop ONLY when:
/// 1. Schema version matches `LiveDiarizationSnapshot.currentSchemaVersion`.
/// 2. Live diarization was never shed or interrupted during recording.
/// 3. Model identity and diarization config match the offline batch config exactly.
/// 4. Grouped PCM SHA-256 and sample count match the finalized track audio exactly.
/// 5. Serialized state checksum validates cleanly.
///
/// Any validation miss falls back deterministically to offline diarization while
/// retaining valid `cassini.recognition-cache.v2` ASR cache entries.
public enum LiveDiarizationBatchEquivalenceGate {
    public enum FallbackReason: String, Equatable, Sendable {
        case missingSnapshot
        case schemaMismatch
        case shedDuringRecording
        case interrupted
        case batchEquivalenceUnverified
        case modelMismatch
        case configMismatch
        case pcmMismatch
        case checksumMismatch
    }

    public enum ValidationResult: Equatable, Sendable {
        case reuse(LiveDiarizationSnapshot)
        case fallbackToOffline(FallbackReason)
    }

    /// Cheap metadata pre-check run before streaming/hashing PCM so ineligible snapshots
    /// never pay an unnecessary full-track SHA-256 pass.
    private static func validatePreconditions(
        snapshot: LiveDiarizationSnapshot?,
        expectedModelIdentity: String,
        expectedConfig: LiveDiarizationConfig,
        groupedPCMSampleCount: Int
    ) -> ValidationResult {
        guard let snapshot else { return .fallbackToOffline(.missingSnapshot) }
        guard snapshot.schemaVersion == LiveDiarizationSnapshot.currentSchemaVersion else {
            return .fallbackToOffline(.schemaMismatch)
        }
        guard !snapshot.wasShed else { return .fallbackToOffline(.shedDuringRecording) }
        guard !snapshot.wasInterrupted else { return .fallbackToOffline(.interrupted) }
        guard snapshot.isBatchEquivalent else { return .fallbackToOffline(.batchEquivalenceUnverified) }
        guard snapshot.modelIdentity == expectedModelIdentity else {
            return .fallbackToOffline(.modelMismatch)
        }
        guard snapshot.config == expectedConfig else {
            return .fallbackToOffline(.configMismatch)
        }
        guard snapshot.groupedPCMSampleCount == groupedPCMSampleCount else {
            return .fallbackToOffline(.pcmMismatch)
        }
        return .reuse(snapshot)
    }

    public static func validate(
        snapshot: LiveDiarizationSnapshot?,
        expectedModelIdentity: String,
        expectedConfig: LiveDiarizationConfig,
        groupedPCMSha256: String,
        groupedPCMSampleCount: Int
    ) -> ValidationResult {
        switch validatePreconditions(
            snapshot: snapshot,
            expectedModelIdentity: expectedModelIdentity,
            expectedConfig: expectedConfig,
            groupedPCMSampleCount: groupedPCMSampleCount
        ) {
        case .fallbackToOffline(let reason):
            return .fallbackToOffline(reason)
        case .reuse(let valid):
            guard valid.groupedPCMSha256 == groupedPCMSha256 else {
                return .fallbackToOffline(.pcmMismatch)
            }
            guard valid.stateChecksum == valid.computedStateChecksum() else {
                return .fallbackToOffline(.checksumMismatch)
            }
            return .reuse(valid)
        }
    }

    /// Resolves final diarization spans at Stop time using bounded/file-backed PCM callbacks:
    /// checks cheap metadata preconditions before hashing PCM, reuses validated batch-equivalent
    /// live state only when verified, and otherwise deterministically runs offline diarization.
    public static func resolveFinalSpans(
        snapshot: LiveDiarizationSnapshot?,
        expectedModelIdentity: String,
        expectedConfig: LiveDiarizationConfig,
        groupedPCMSampleCount: Int,
        computePCMSha256: () throws -> String,
        runOffline: () throws -> [LiveDiarizationSpan]
    ) throws -> (spans: [LiveDiarizationSpan], reusedLive: Bool, fallbackReason: FallbackReason?) {
        switch validatePreconditions(
            snapshot: snapshot,
            expectedModelIdentity: expectedModelIdentity,
            expectedConfig: expectedConfig,
            groupedPCMSampleCount: groupedPCMSampleCount
        ) {
        case .fallbackToOffline(let reason):
            let offlineSpans = try runOffline()
            return (offlineSpans, false, reason)
        case .reuse(let candidate):
            let pcmHash = try computePCMSha256()
            switch validate(
                snapshot: candidate,
                expectedModelIdentity: expectedModelIdentity,
                expectedConfig: expectedConfig,
                groupedPCMSha256: pcmHash,
                groupedPCMSampleCount: groupedPCMSampleCount
            ) {
            case .reuse(let valid):
                return (valid.spans, true, nil)
            case .fallbackToOffline(let reason):
                let offlineSpans = try runOffline()
                return (offlineSpans, false, reason)
            }
        }
    }

    /// Convenience overload for in-memory test buffers.
    public static func resolveFinalSpans(
        snapshot: LiveDiarizationSnapshot?,
        expectedModelIdentity: String,
        expectedConfig: LiveDiarizationConfig,
        groupedPCM: [Float],
        runOffline: ([Float]) throws -> [LiveDiarizationSpan]
    ) throws -> (spans: [LiveDiarizationSpan], reusedLive: Bool, fallbackReason: FallbackReason?) {
        try resolveFinalSpans(
            snapshot: snapshot,
            expectedModelIdentity: expectedModelIdentity,
            expectedConfig: expectedConfig,
            groupedPCMSampleCount: groupedPCM.count,
            computePCMSha256: { LiveDiarizationSnapshot.pcmSha256(groupedPCM) },
            runOffline: { try runOffline(groupedPCM) }
        )
    }
}

/// Coordinates Tier 2 streaming Sortformer diarization and opportunistic live CAM++
/// voiceprint matching for mixed audio tracks during recording (D118 / D-1369).
///
/// Designed to run strictly off `@MainActor` inside the utility-QoS `SessionFollower` thread.
public final class LiveDiarizationCoordinator: @unchecked Sendable {
    private final class TrackDiarizationState {
        let trackId: String
        var pcmBuffer: [Float] = []
        var pcmBufferStartSample: Int = 0
        var totalSamples: Int = 0
        var pcmHasher = SHA256()
        var processedUpToSample: Int = 0
        var nextWindowEndSample: Int
        var wasShed = false
        var wasInterrupted = false

        var spans: [LiveDiarizationSpan] = []
        var nextSpeakerOrdinal: Int32 = 1
        var speakersByCluster: [Int32: LiveSpeakerInfo] = [:]
        var voiceClipsByCluster: [Int32: [Float]] = [:]
        var lastVoiceMatchClipCount: [Int32: Int] = [:]
        var embeddingsByCluster: [Int32: [Float]] = [:]

        init(trackId: String, windowSamples: Int) {
            self.trackId = trackId
            self.nextWindowEndSample = windowSamples
        }
    }

    public let config: LiveDiarizationConfig
    private let diarizer: any LiveDiarizerBackend
    private let voiceBackend: (any LiveVoiceEmbeddingBackend)?
    private let voicesDirectory: URL?
    private var savedVoices: [SavedVoice]
    private var savedVoicesGeneration: Int64
    private var savedVoicesSignature: String?
    private let uiLanguage: CassiniLanguage
    private let lock = NSLock()
    private var tracks: [String: TrackDiarizationState] = [:]
    private var nextNamedColourIndex = 0

    public init(
        config: LiveDiarizationConfig = LiveDiarizationConfig(),
        diarizer: any LiveDiarizerBackend,
        voiceBackend: (any LiveVoiceEmbeddingBackend)? = nil,
        savedVoices: [SavedVoice] = [],
        voicesDirectory: URL? = nil,
        voicesGeneration: Int64 = 0,
        voicesSignature: String? = nil,
        uiLanguage: CassiniLanguage = .system
    ) {
        self.config = config
        self.diarizer = diarizer
        self.voiceBackend = voiceBackend
        self.voicesDirectory = voicesDirectory
        if let voicesDirectory, savedVoices.isEmpty, voicesSignature == nil {
            let snap = SavedVoicesStore.readSnapshotReadOnly(directory: voicesDirectory)
            self.savedVoices = snap.voices
            self.savedVoicesGeneration = snap.generation
            self.savedVoicesSignature = snap.fileSignature
        } else {
            self.savedVoices = savedVoices
            self.savedVoicesGeneration = voicesGeneration
            self.savedVoicesSignature = voicesSignature
        }
        self.uiLanguage = uiLanguage
    }

    /// Discards live diarization state for `trackId` (e.g., when a late DOM participant name
    /// makes the track an authoritative single-speaker Tier 1 track).
    public func discardTrack(_ trackId: String) {
        lock.lock()
        defer { lock.unlock() }
        tracks.removeValue(forKey: trackId)
    }

    /// Checks `voicesDirectory` for saved-voice renames, forgets, or additions and
    /// immediately updates or reverts any affected live `.auto` speakers.
    @discardableResult
    public func refreshSavedVoices() -> [LiveSpeakerInfo] {
        lock.lock()
        defer { lock.unlock() }
        return refreshSavedVoicesLocked()
    }

    /// Appends newly resampled 16 kHz mono samples for a mixed track, running rolling
    /// Sortformer windows and opportunistic CAM++ matching according to `sheddingLevel`.
    /// Returns any newly created or retroactively relabeled speakers.
    public func appendSamples(
        _ samples: [Float],
        for trackId: String,
        sheddingLevel: LiveSheddingLevel
    ) -> [LiveSpeakerInfo] {
        guard !samples.isEmpty else { return [] }
        lock.lock()
        defer { lock.unlock() }

        let state = tracks[trackId] ?? {
            let created = TrackDiarizationState(trackId: trackId, windowSamples: config.windowSamples)
            tracks[trackId] = created
            return created
        }()

        LiveDiarizationSnapshot.updatePCMHasher(&state.pcmHasher, samples: samples)
        state.pcmBuffer.append(contentsOf: samples)
        state.totalSamples += samples.count

        // Shedding ladder: if diarization is shed, record it and drop rolling window work
        // without degrading audio capture or live ASR.
        guard sheddingLevel.allowsDiarization else {
            state.wasShed = true
            trimPCMBufferLocked(state)
            return []
        }

        var updatedSpeakers: [LiveSpeakerInfo] = refreshSavedVoicesLocked()
        while state.totalSamples >= state.nextWindowEndSample {
            let windowEnd = state.nextWindowEndSample
            let windowStart = max(0, windowEnd - config.windowSamples)
            if windowStart < state.pcmBufferStartSample {
                // Buffer was trimmed while diarization was shed; record interruption so
                // Stop-time batch-equivalence falls back to offline diarization, and
                // advance to the earliest available full window to resume live diarization.
                state.wasInterrupted = true
                let earliestAvailableEnd = state.pcmBufferStartSample + config.windowSamples
                state.nextWindowEndSample = max(windowEnd + config.stepSamples, earliestAvailableEnd)
                continue
            }
            let localStart = windowStart - state.pcmBufferStartSample
            let localEnd = windowEnd - state.pcmBufferStartSample
            guard localStart >= 0, localEnd <= state.pcmBuffer.count, localEnd > localStart else {
                state.wasInterrupted = true
                break
            }
            let slice = Array(state.pcmBuffer[localStart..<localEnd])
            do {
                let rawSpans = try diarizer.diarize(samples: slice)
                let created = integrateWindowSpansLocked(
                    rawSpans,
                    windowStart: windowStart,
                    windowEnd: windowEnd,
                    windowPCM: slice,
                    state: state
                )
                updatedSpeakers.append(contentsOf: created)
                state.processedUpToSample = windowEnd
                state.nextWindowEndSample = windowEnd + config.stepSamples
            } catch {
                // Capture isolation: diarizer failure never propagates to capture or ASR.
                state.wasInterrupted = true
                break
            }
        }

        trimPCMBufferLocked(state)

        // Opportunistic live CAM++ voiceprint matching (only at `.full` shedding level).
        if sheddingLevel.allowsVoiceMatching, let voiceBackend, !savedVoices.isEmpty {
            let relabeled = runOpportunisticVoiceMatchingLocked(state: state, voiceBackend: voiceBackend)
            updatedSpeakers.append(contentsOf: relabeled)
        }

        return updatedSpeakers
    }

    /// Flushes any trailing un-diarized audio on Stop (when not shed) so the snapshot covers
    /// the complete track if the caller chooses to finalize live state.
    public func flushTrack(_ trackId: String, sheddingLevel: LiveSheddingLevel) -> [LiveSpeakerInfo] {
        lock.lock()
        defer { lock.unlock() }
        guard let state = tracks[trackId] else { return [] }
        guard sheddingLevel.allowsDiarization else {
            state.wasShed = true
            return []
        }
        guard state.totalSamples > state.processedUpToSample else { return [] }
        let windowEnd = state.totalSamples
        let windowStart = max(state.pcmBufferStartSample, windowEnd - config.windowSamples)
        let localStart = windowStart - state.pcmBufferStartSample
        let localEnd = windowEnd - state.pcmBufferStartSample
        guard localStart >= 0, localEnd <= state.pcmBuffer.count, localEnd > localStart else {
            state.wasInterrupted = true
            return []
        }
        let slice = Array(state.pcmBuffer[localStart..<localEnd])
        var updated: [LiveSpeakerInfo] = refreshSavedVoicesLocked()
        do {
            let rawSpans = try diarizer.diarize(samples: slice)
            updated.append(contentsOf: integrateWindowSpansLocked(
                rawSpans,
                windowStart: windowStart,
                windowEnd: windowEnd,
                windowPCM: slice,
                state: state
            ))
            state.processedUpToSample = windowEnd
        } catch {
            state.wasInterrupted = true
            return []
        }
        if sheddingLevel.allowsVoiceMatching, let voiceBackend, !savedVoices.isEmpty {
            updated.append(contentsOf: runOpportunisticVoiceMatchingLocked(state: state, voiceBackend: voiceBackend))
        }
        return updated
    }

    /// Marks `trackId` as shed (e.g., if the resource gate stepped down to `.asrOnly` or `.paused`).
    public func markShed(trackId: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if let trackId {
            tracks[trackId]?.wasShed = true
        } else {
            for state in tracks.values { state.wasShed = true }
        }
    }

    /// Returns the best-matching diarized speaker for `[startSample, endSample)` on `trackId`,
    /// or `nil` when no diarization spans cover that range.
    public func speakerForSegment(trackId: String, startSample: Int, endSample: Int) -> LiveSpeakerInfo? {
        guard endSample > startSample else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let state = tracks[trackId], !state.spans.isEmpty else { return nil }

        var overlapByCluster: [Int32: Int] = [:]
        for span in state.spans {
            if span.endSample <= startSample { continue }
            if span.startSample >= endSample { break }
            let overlap = min(endSample, span.endSample) - max(startSample, span.startSample)
            if overlap > 0 {
                overlapByCluster[span.speakerCluster, default: 0] += overlap
            }
        }
        guard let best = overlapByCluster.max(by: { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            return lhs.key > rhs.key
        }) else {
            return nil
        }
        return state.speakersByCluster[best.key]
    }

    /// Produces a validated-checksum Stop-time snapshot for `trackId`.
    public func snapshot(for trackId: String) -> LiveDiarizationSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard let state = tracks[trackId], state.totalSamples > 0 else { return nil }
        let pcmHash = state.pcmHasher.finalize().map { String(format: "%02x", $0) }.joined()
        return LiveDiarizationSnapshot(
            trackId: trackId,
            modelIdentity: diarizer.modelIdentity,
            config: config,
            groupedPCMSha256: pcmHash,
            groupedPCMSampleCount: state.totalSamples,
            wasShed: state.wasShed,
            wasInterrupted: state.wasInterrupted || state.processedUpToSample < state.totalSamples,
            isBatchEquivalent: false,
            spans: state.spans,
            speakerEmbeddings: state.embeddingsByCluster
        )
    }

    // MARK: - Private helpers

    private func refreshSavedVoicesLocked() -> [LiveSpeakerInfo] {
        guard let voicesDirectory else { return [] }
        guard let snapshot = SavedVoicesStore.readSnapshotIfChanged(
            directory: voicesDirectory,
            previousSignature: savedVoicesSignature
        ) else {
            return []
        }
        savedVoicesSignature = snapshot.fileSignature
        guard snapshot.generation != savedVoicesGeneration || snapshot.voices != savedVoices else {
            return []
        }
        let previousById = Dictionary(uniqueKeysWithValues: savedVoices.map { ($0.id, $0) })
        let currentById = Dictionary(uniqueKeysWithValues: snapshot.voices.map { ($0.id, $0) })
        savedVoices = snapshot.voices
        savedVoicesGeneration = snapshot.generation

        var updated: [LiveSpeakerInfo] = []
        for state in tracks.values {
            for (cluster, info) in state.speakersByCluster {
                if info.provenance == .auto {
                    if let voiceId = info.voiceId,
                       let currentVoice = currentById[voiceId],
                       previousById[voiceId]?.mean == currentVoice.mean {
                        if currentVoice.name != info.name {
                            let renamed = LiveSpeakerInfo(
                                id: info.id,
                                name: currentVoice.name,
                                provenance: .auto,
                                colourIndex: info.colourIndex,
                                voiceId: currentVoice.id
                            )
                            state.speakersByCluster[cluster] = renamed
                            updated.append(renamed)
                        }
                    } else {
                        // Voice was forgotten or its profile changed: revert to provisional
                        // "Speaker N" and allow re-matching against current saved voices.
                        let label = LibraryLocalization.shared.text(
                            "common.speaker.unnamed",
                            ["n": String(cluster)],
                            language: uiLanguage
                        )
                        let reverted = LiveSpeakerInfo(
                            id: info.id,
                            name: label,
                            provenance: .provisional,
                            colourIndex: 0,
                            voiceId: nil
                        )
                        state.speakersByCluster[cluster] = reverted
                        state.lastVoiceMatchClipCount.removeValue(forKey: cluster)
                        updated.append(reverted)
                    }
                } else if info.isProvisional {
                    // Allow previously unmatched speakers to re-match newly added/updated voices.
                    state.lastVoiceMatchClipCount.removeValue(forKey: cluster)
                }
            }
        }
        return updated
    }

    private func trimPCMBufferLocked(_ state: TrackDiarizationState) {
        // Retain at most one full window of recent audio for the next overlapping window.
        let keepFrom = max(0, state.totalSamples - config.windowSamples)
        let dropCount = keepFrom - state.pcmBufferStartSample
        if dropCount > 0 && dropCount <= state.pcmBuffer.count {
            state.pcmBuffer.removeFirst(dropCount)
            state.pcmBufferStartSample += dropCount
        }
    }

    private func integrateWindowSpansLocked(
        _ rawSpans: [LiveDiarizationSpan],
        windowStart: Int,
        windowEnd: Int,
        windowPCM: [Float],
        state: TrackDiarizationState
    ) -> [LiveSpeakerInfo] {
        let shifted = rawSpans.compactMap { span -> LiveDiarizationSpan? in
            let s = max(windowStart, windowStart + span.startSample)
            let e = min(windowEnd, windowStart + span.endSample)
            guard e > s else { return nil }
            return LiveDiarizationSpan(startSample: s, endSample: e, speakerCluster: span.speakerCluster)
        }
        guard !shifted.isEmpty else { return [] }

        // Align local window clusters to existing global clusters via overlap in [windowStart, processedUpToSample).
        let overlapEnd = state.processedUpToSample
        var overlapTable: [Int32: [Int32: Int]] = [:]
        if overlapEnd > windowStart && !state.spans.isEmpty {
            for local in shifted where local.startSample < overlapEnd {
                let lEnd = min(local.endSample, overlapEnd)
                for existing in state.spans {
                    if existing.endSample <= local.startSample { continue }
                    if existing.startSample >= lEnd { break }
                    let ov = min(lEnd, existing.endSample) - max(local.startSample, existing.startSample)
                    if ov > 0 {
                        overlapTable[local.speakerCluster, default: [:]][existing.speakerCluster, default: 0] += ov
                    }
                }
            }
        }

        // Greedy 1-to-1 assignment by largest overlap.
        struct Pair { let local: Int32; let global: Int32; let overlap: Int }
        var pairs: [Pair] = []
        for (local, globals) in overlapTable {
            for (global, ov) in globals {
                pairs.append(Pair(local: local, global: global, overlap: ov))
            }
        }
        pairs.sort {
            if $0.overlap != $1.overlap { return $0.overlap > $1.overlap }
            if $0.local != $1.local { return $0.local < $1.local }
            return $0.global < $1.global
        }
        var localToGlobal: [Int32: Int32] = [:]
        var usedGlobals = Set<Int32>()
        for pair in pairs {
            if localToGlobal[pair.local] == nil && !usedGlobals.contains(pair.global) {
                localToGlobal[pair.local] = pair.global
                usedGlobals.insert(pair.global)
            }
        }

        var newlyCreated: [LiveSpeakerInfo] = []
        let distinctLocals = Set(shifted.map(\.speakerCluster)).sorted()
        for local in distinctLocals where localToGlobal[local] == nil {
            let global = state.nextSpeakerOrdinal
            state.nextSpeakerOrdinal += 1
            localToGlobal[local] = global
            let label = LibraryLocalization.shared.text(
                "common.speaker.unnamed",
                ["n": String(global)],
                language: uiLanguage
            )
            let info = LiveSpeakerInfo(
                id: "live-\(state.trackId)-spk-\(global)",
                name: label,
                provenance: .provisional,
                colourIndex: 0
            )
            state.speakersByCluster[global] = info
            newlyCreated.append(info)
        }

        // Commit only the new non-overlapping tail [processedUpToSample, windowEnd).
        let commitStart = state.processedUpToSample
        let committed: [LiveDiarizationSpan] = shifted.compactMap { span in
            let s = max(commitStart, span.startSample)
            let e = span.endSample
            guard e > s, let global = localToGlobal[span.speakerCluster] else { return nil }
            return LiveDiarizationSpan(startSample: s, endSample: e, speakerCluster: global)
        }.sorted {
            if $0.startSample != $1.startSample { return $0.startSample < $1.startSample }
            return $0.endSample < $1.endSample
        }

        for span in committed {
            if let last = state.spans.last,
               last.speakerCluster == span.speakerCluster,
               last.endSample >= span.startSample {
                state.spans[state.spans.count - 1] = LiveDiarizationSpan(
                    startSample: last.startSample,
                    endSample: max(last.endSample, span.endSample),
                    speakerCluster: last.speakerCluster
                )
            } else {
                state.spans.append(span)
            }
        }

        // Accumulate clean (non-overlapping) speech samples into each speaker's VoiceClipCache.
        for (idx, span) in committed.enumerated() {
            var clipStart = span.startSample
            var clipEnd = span.endSample
            for (otherIdx, other) in committed.enumerated() where otherIdx != idx && other.speakerCluster != span.speakerCluster {
                if other.endSample <= clipStart || other.startSample >= clipEnd { continue }
                if other.startSample <= clipStart && other.endSample >= clipEnd {
                    clipEnd = clipStart
                    break
                } else if other.startSample <= clipStart {
                    clipStart = max(clipStart, other.endSample)
                } else if other.endSample >= clipEnd {
                    clipEnd = min(clipEnd, other.startSample)
                } else {
                    // Other speaker lies strictly inside; keep the longer clean half.
                    let leftLen = other.startSample - clipStart
                    let rightLen = clipEnd - other.endSample
                    if leftLen >= rightLen {
                        clipEnd = other.startSample
                    } else {
                        clipStart = other.endSample
                    }
                }
            }
            guard clipEnd > clipStart else { continue }
            let existingCount = state.voiceClipsByCluster[span.speakerCluster]?.count ?? 0
            let remainingCapacity = config.maxVoiceClipSamples - existingCount
            guard remainingCapacity > 0 else { continue }
            let localStart = clipStart - windowStart
            let localEnd = min(clipEnd - windowStart, localStart + remainingCapacity)
            guard localStart >= 0, localEnd <= windowPCM.count, localEnd > localStart else { continue }
            state.voiceClipsByCluster[span.speakerCluster, default: []].append(contentsOf: windowPCM[localStart..<localEnd])
        }

        return newlyCreated
    }

    private func runOpportunisticVoiceMatchingLocked(
        state: TrackDiarizationState,
        voiceBackend: any LiveVoiceEmbeddingBackend
    ) -> [LiveSpeakerInfo] {
        var prints: [VoiceMatcher.Print] = []
        let retryDelta = config.minCleanSpeechSamplesForVoiceMatch

        for (cluster, info) in state.speakersByCluster where info.isProvisional {
            guard let clip = state.voiceClipsByCluster[cluster],
                  clip.count >= config.minCleanSpeechSamplesForVoiceMatch else { continue }
            let lastTried = state.lastVoiceMatchClipCount[cluster] ?? 0
            if lastTried > 0 && clip.count - lastTried < retryDelta { continue }
            state.lastVoiceMatchClipCount[cluster] = clip.count

            let bounded = clip.count <= config.maxVoiceClipSamples ? clip : Array(clip.prefix(config.maxVoiceClipSamples))
            guard let rawEmbedding = try? voiceBackend.computeEmbedding(samples: bounded),
                  let embedding = Voiceprint.normalized(rawEmbedding) else { continue }
            state.embeddingsByCluster[cluster] = embedding
            prints.append(VoiceMatcher.Print(speaker: info.id, embedding: embedding))
        }

        guard !prints.isEmpty else { return [] }
        let matches = VoiceMatcher.assign(prints, voices: savedVoices)
        let voicesById = Dictionary(uniqueKeysWithValues: savedVoices.map { ($0.id, $0) })
        var relabeled: [LiveSpeakerInfo] = []

        for match in matches where match.automatic {
            guard let voice = voicesById[match.voiceID],
                  let entry = state.speakersByCluster.first(where: { $0.value.id == match.speaker }) else { continue }
            let colourIndex = nextNamedColourIndex
            nextNamedColourIndex += 1
            let upgraded = LiveSpeakerInfo(
                id: entry.value.id,
                name: voice.name,
                provenance: .auto,
                colourIndex: colourIndex,
                voiceId: voice.id
            )
            state.speakersByCluster[entry.key] = upgraded
            relabeled.append(upgraded)
        }

        return relabeled
    }
}
