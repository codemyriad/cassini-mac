// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CassiniTranscription
import CassiniLibrary
@testable import CassiniRecording
import CassiniWhistle

struct LiveSpeakerDiarizationTests {
    private static let gib: UInt64 = 1024 * 1024 * 1024
    private static let mib: UInt64 = 1024 * 1024

    // MARK: - Helpers

    private final class MockDiarizerBackend: LiveDiarizerBackend, @unchecked Sendable {
        let modelIdentity: String
        private let lock = NSLock()
        private let handler: ([Float]) throws -> [LiveDiarizationSpan]
        private(set) var callCount = 0

        init(modelIdentity: String = "nemotron-3-diarization-int8@test", handler: @escaping ([Float]) throws -> [LiveDiarizationSpan]) {
            self.modelIdentity = modelIdentity
            self.handler = handler
        }

        func diarize(samples: [Float]) throws -> [LiveDiarizationSpan] {
            lock.lock()
            callCount += 1
            lock.unlock()
            return try handler(samples)
        }
    }

    private final class MockVoiceEmbeddingBackend: LiveVoiceEmbeddingBackend, @unchecked Sendable {
        private let lock = NSLock()
        private let handler: ([Float]) throws -> [Float]
        private(set) var callCount = 0

        init(handler: @escaping ([Float]) throws -> [Float]) {
            self.handler = handler
        }

        func computeEmbedding(samples: [Float]) throws -> [Float] {
            lock.lock()
            callCount += 1
            lock.unlock()
            return try handler(samples)
        }
    }

    private final class ConstantSpeechDetector: SpeechProbabilityProvider, @unchecked Sendable {
        func reset() {}
        func probability(_ frame: [Float]) throws -> Float {
            let energy = frame.reduce(0.0) { $0 + abs($1) } / Float(max(1, frame.count))
            return energy > 0.05 ? 0.95 : 0.01
        }
    }

    private static func unitVector(axis: Int) -> [Float] {
        var v = [Float](repeating: 0, count: 512)
        v[axis % 512] = 1.0
        return v
    }

    private static func savedVoice(id: String, name: String, axis: Int, slot: Int) -> SavedVoice {
        SavedVoice(
            id: id,
            name: name,
            model: Voiceprint.model,
            dim: 512,
            mean: unitVector(axis: axis),
            count: 1,
            seconds: 8.0,
            meetings: [],
            createdAt: 0,
            updatedAt: 0,
            colourSlot: slot
        )
    }

    private static func writeWAV(url: URL, samples: [Float], sampleRate: Int = 16_000) throws {
        var pcm = Data(capacity: samples.count * 2)
        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            let i16 = Int16((clamped * 32767.0).rounded()).littleEndian
            withUnsafeBytes(of: i16) { pcm.append(contentsOf: $0) }
        }
        var header = Data()
        header.append(contentsOf: "RIFF".utf8)
        let chunkSize = UInt32(36 + pcm.count).littleEndian
        withUnsafeBytes(of: chunkSize) { header.append(contentsOf: $0) }
        header.append(contentsOf: "WAVEfmt ".utf8)
        let subchunk1 = UInt32(16).littleEndian
        withUnsafeBytes(of: subchunk1) { header.append(contentsOf: $0) }
        let audioFormat = UInt16(1).littleEndian
        withUnsafeBytes(of: audioFormat) { header.append(contentsOf: $0) }
        let channels = UInt16(1).littleEndian
        withUnsafeBytes(of: channels) { header.append(contentsOf: $0) }
        let sr = UInt32(sampleRate).littleEndian
        withUnsafeBytes(of: sr) { header.append(contentsOf: $0) }
        let byteRate = UInt32(sampleRate * 2).littleEndian
        withUnsafeBytes(of: byteRate) { header.append(contentsOf: $0) }
        let blockAlign = UInt16(2).littleEndian
        withUnsafeBytes(of: blockAlign) { header.append(contentsOf: $0) }
        let bitsPerSample = UInt16(16).littleEndian
        withUnsafeBytes(of: bitsPerSample) { header.append(contentsOf: $0) }
        header.append(contentsOf: "data".utf8)
        let dataSize = UInt32(pcm.count).littleEndian
        withUnsafeBytes(of: dataSize) { header.append(contentsOf: $0) }
        try (header + pcm).write(to: url, options: .atomic)
    }

    private static func writeSessionJSON(directory: URL, id: UUID, tracks: [RecordingTrack]) throws {
        let manifest = RecordingManifest(
            version: 1,
            id: id,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            title: "Test Call",
            source: "chromium",
            state: "recording",
            problem: nil,
            tracks: tracks
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(manifest)
        try data.write(to: directory.appendingPathComponent("session.json"), options: .atomic)
    }

    // MARK: - Tier 1 Zero-ML Track Resolution

    @Test func tier1ResolvesYouCompanionParticipantAndOthersAndClassifiesMixedTracks() {
        let mic = RecordingTrack(id: "mic", label: "MacBook Pro Mic", kind: "microphone", file: "track-mic.wav", sampleRate: 16_000, channels: 1, startOffsetMs: 0, frames: 16_000, labelSource: "device")
        let alex = RecordingTrack(id: "r1", label: "Alex Rivera", kind: "media", file: "track-r1.wav", sampleRate: 16_000, channels: 1, startOffsetMs: 0, frames: 16_000, labelSource: "dom", sourceTrackId: "remote-alex")
        let unnamedRemote = RecordingTrack(id: "r2", label: "tab-audio-2", kind: "media", file: "track-r2.wav", sampleRate: 16_000, channels: 1, startOffsetMs: 0, frames: 16_000, labelSource: "browser", sourceTrackId: "remote-2")
        let system = RecordingTrack(id: "sys", label: "System Audio", kind: "system", file: "track-sys.wav", sampleRate: 16_000, channels: 1, startOffsetMs: 0, frames: 16_000, labelSource: "device")

        let multiTrackManifest = RecordingManifest(
            version: 1, id: UUID(), createdAt: Date(), title: "Call", source: "chromium", state: "recording", problem: nil,
            tracks: [mic, alex, unnamedRemote, system]
        )
        let roomMicManifest = RecordingManifest(
            version: 1, id: UUID(), createdAt: Date(), title: "Room", source: "native", state: "recording", problem: nil,
            tracks: [mic]
        )

        let youInfo = LiveSpeakerTrackResolver.resolveTrackSpeaker(track: mic, youLabel: "You", othersLabel: "Others", colourIndex: 0)
        #expect(youInfo.id == "me")
        #expect(youInfo.name == "You")
        #expect(youInfo.provenance == .track)

        let alexInfo = LiveSpeakerTrackResolver.resolveTrackSpeaker(track: alex, youLabel: "You", othersLabel: "Others", colourIndex: 1)
        #expect(alexInfo.id == "track-remote-alex")
        #expect(alexInfo.name == "Alex Rivera")
        #expect(alexInfo.provenance == .track)

        let unnamedInfo = LiveSpeakerTrackResolver.resolveTrackSpeaker(track: unnamedRemote, youLabel: "You", othersLabel: "Others", colourIndex: 2)
        #expect(unnamedInfo.id == "track-remote-2")
        #expect(unnamedInfo.name == "Others")

        let sysInfo = LiveSpeakerTrackResolver.resolveTrackSpeaker(track: system, youLabel: "You", othersLabel: "Others", colourIndex: 3)
        #expect(sysInfo.id == "others")
        #expect(sysInfo.name == "Others")

        // Mixed-track eligibility: system and unnamed media are mixed; per-participant DOM track is NOT mixed.
        #expect(!LiveSpeakerTrackResolver.isMixedAudioTrack(mic, in: multiTrackManifest))
        #expect(!LiveSpeakerTrackResolver.isMixedAudioTrack(alex, in: multiTrackManifest))
        #expect(LiveSpeakerTrackResolver.isMixedAudioTrack(unnamedRemote, in: multiTrackManifest))
        #expect(LiveSpeakerTrackResolver.isMixedAudioTrack(system, in: multiTrackManifest))
        // Single-track room-mic IS eligible for Tier 2 mixed-audio diarization.
        #expect(LiveSpeakerTrackResolver.isMixedAudioTrack(mic, in: roomMicManifest))
    }

    // MARK: - Canonical Shedding Ladder (D118 / HARMONY §3.1)

    @Test func sheddingLadderDropsCAMPlusThenSortformerThenLiveASRStrictlyInOrder() {
        var gate = LiveTranscriptionGate()
        let fullHeadroom = SystemResourceSample(thermal: .nominal, processorCount: 8, freeCPUs: 5.0, availableMemoryBytes: 4 * Self.gib)
        let mildPressure = SystemResourceSample(thermal: .fair, processorCount: 8, freeCPUs: 3.7, availableMemoryBytes: 2200 * Self.mib)
        let moderatePressure = SystemResourceSample(thermal: .fair, processorCount: 8, freeCPUs: 2.5, availableMemoryBytes: 1600 * Self.mib)
        let heavyPressure = SystemResourceSample(thermal: .fair, processorCount: 8, freeCPUs: 1.0, availableMemoryBytes: 1600 * Self.mib)

        // Roomy start enters `.full` (ASR + Sortformer + CAM++).
        #expect(gate.evaluateLevel(fullHeadroom) == .full)
        #expect(gate.sheddingLevel.allowsASR && gate.sheddingLevel.allowsDiarization && gate.sheddingLevel.allowsVoiceMatching)

        // Step 1: shed live CAM++ first (keep Sortformer + ASR).
        #expect(gate.evaluateLevel(mildPressure) == .noVoiceMatch)
        #expect(gate.sheddingLevel.allowsASR && gate.sheddingLevel.allowsDiarization && !gate.sheddingLevel.allowsVoiceMatching)

        // Step 2: shed live Sortformer second (keep live ASR + Tier 1 track labels).
        #expect(gate.evaluateLevel(moderatePressure) == .asrOnly)
        #expect(gate.sheddingLevel.allowsASR && !gate.sheddingLevel.allowsDiarization && !gate.sheddingLevel.allowsVoiceMatching)

        // Step 3: heavy CPU pressure pauses live ASR after busySamplesToPause (2) samples.
        #expect(gate.evaluateLevel(heavyPressure) == .asrOnly)
        #expect(gate.evaluateLevel(heavyPressure) == .paused)
        #expect(!gate.sheddingLevel.allowsASR)

        // Recovery requires roomySamplesToResume (2) consecutive roomy samples.
        #expect(gate.evaluateLevel(fullHeadroom) == .paused)
        #expect(gate.evaluateLevel(fullHeadroom) == .full)

        // Even under sudden moderate pressure from `.full`, ladder steps strictly one rung at a time:
        // full -> noVoiceMatch -> asrOnly (never skips CAM++ before Sortformer).
        #expect(gate.evaluateLevel(moderatePressure) == .noVoiceMatch)
        #expect(gate.evaluateLevel(moderatePressure) == .asrOnly)

        // Thermal serious sheds everything immediately on a single sample.
        let hot = SystemResourceSample(thermal: .serious, processorCount: 8, freeCPUs: 6.0, availableMemoryBytes: 4 * Self.gib)
        #expect(gate.evaluateLevel(hot) == .paused)
    }

    // MARK: - Tier 2 Streaming Sortformer + Opportunistic Live CAM++ Relabeling

    @Test func streamingSortformerAndLiveCAMPlusRelabelsProvisionalSpeakerInPlace() {
        let alex = Self.savedVoice(id: "v-alex", name: "Alex", axis: 3, slot: 0)
        let marta = Self.savedVoice(id: "v-marta", name: "Marta", axis: 7, slot: 1)

        // Small deterministic window (2 s window, 1 s step, 4 s clean speech threshold) for fast offline testing.
        let config = LiveDiarizationConfig(
            sampleRate: 16_000,
            windowSamples: 2 * 16_000,
            stepSamples: 1 * 16_000,
            minCleanSpeechSamplesForVoiceMatch: 4 * 16_000,
            maxVoiceClipSamples: 10 * 16_000
        )

        // Audio amplitude encodes which speaker is talking: +0.4 -> cluster 0 (Alex), -0.4 -> cluster 1 (Marta).
        let diarizer = MockDiarizerBackend { samples in
            var spans: [LiveDiarizationSpan] = []
            let chunk = 16_000 // 1 second
            var pos = 0
            while pos < samples.count {
                let end = min(samples.count, pos + chunk)
                let avg = samples[pos..<end].reduce(0.0, +) / Float(end - pos)
                let cluster: Int32 = avg >= 0 ? 0 : 1
                spans.append(LiveDiarizationSpan(startSample: pos, endSample: end, speakerCluster: cluster))
                pos = end
            }
            return spans
        }
        let voiceBackend = MockVoiceEmbeddingBackend { samples in
            let avg = samples.reduce(0.0, +) / Float(max(1, samples.count))
            return avg >= 0 ? Self.unitVector(axis: 3) : Self.unitVector(axis: 7)
        }

        let coordinator = LiveDiarizationCoordinator(
            config: config,
            diarizer: diarizer,
            voiceBackend: voiceBackend,
            savedVoices: [alex, marta],
            uiLanguage: .en
        )

        let store = LiveTranscriptStore()
        let folder = "/tmp/live-tier2-relabel"

        // Feed 2 seconds of Speaker 1 (Alex) -> provisional Speaker 1 appears, CAM++ NOT yet triggered (< 4 s).
        let twoSecAlex = [Float](repeating: 0.4, count: 2 * 16_000)
        let updates1 = coordinator.appendSamples(twoSecAlex, for: "sys", sheddingLevel: .full)
        #expect(updates1.count == 1)
        #expect(updates1[0].name == "Speaker 1")
        #expect(updates1[0].isProvisional)
        #expect(voiceBackend.callCount == 0)

        let provisionalSpk = coordinator.speakerForSegment(trackId: "sys", startSample: 0, endSample: 16_000)
        #expect(provisionalSpk?.name == "Speaker 1")
        #expect(provisionalSpk?.isProvisional == true)

        // Append an early live transcript segment under provisional Speaker 1.
        let earlySeg = LiveTranscriptSegment(key: "k1", trackId: "sys", startMs: 0, endMs: 2_000, text: "Hello everyone", speaker: provisionalSpk)
        store.append(earlySeg, for: folder)
        #expect(store.resolvedSpeaker(for: earlySeg, in: folder)?.name == "Speaker 1")

        // Feed 2 more seconds of Alex (now 4 s clean speech total) -> CAM++ matches Alex and relabels retroactively!
        let updates2 = coordinator.appendSamples(twoSecAlex, for: "sys", sheddingLevel: .full)
        #expect(voiceBackend.callCount == 1)
        #expect(updates2.contains { $0.id == updates1[0].id && $0.name == "Alex" && $0.isAutoRecognised && $0.voiceId == "v-alex" })

        for update in updates2 {
            store.updateSpeaker(update, for: folder)
        }

        // Retroactive in-place relabeling: segment ID is unchanged, but resolved speaker is now Alex (`auto`).
        let snap = store.snapshot(for: folder)
        #expect(snap.count == 1)
        #expect(snap[0].id == earlySeg.id)
        let resolved = store.resolvedSpeaker(for: snap[0], in: folder)
        #expect(resolved?.name == "Alex")
        #expect(resolved?.isAutoRecognised == true)
        #expect(resolved?.isProvisional == false)
    }

    @Test func sheddingToNoVoiceMatchKeepsSortformerAndDropsCAMPlusWhileASROnlyDropsSortformer() {
        let alex = Self.savedVoice(id: "v-alex", name: "Alex", axis: 3, slot: 0)
        let config = LiveDiarizationConfig(
            sampleRate: 16_000,
            windowSamples: 2 * 16_000,
            stepSamples: 1 * 16_000,
            minCleanSpeechSamplesForVoiceMatch: 2 * 16_000
        )
        let diarizer = MockDiarizerBackend { samples in
            [LiveDiarizationSpan(startSample: 0, endSample: samples.count, speakerCluster: 0)]
        }
        let voiceBackend = MockVoiceEmbeddingBackend { _ in Self.unitVector(axis: 3) }
        let coordinator = LiveDiarizationCoordinator(
            config: config,
            diarizer: diarizer,
            voiceBackend: voiceBackend,
            savedVoices: [alex],
            uiLanguage: .en
        )

        // At `.noVoiceMatch`, Sortformer runs (provisional Speaker 1), CAM++ is skipped.
        let updates = coordinator.appendSamples([Float](repeating: 0.3, count: 2 * 16_000), for: "sys", sheddingLevel: .noVoiceMatch)
        #expect(diarizer.callCount == 1)
        #expect(voiceBackend.callCount == 0)
        #expect(updates.first?.isProvisional == true)

        // At `.asrOnly`, Sortformer is skipped and snapshot records `wasShed == true`.
        let shedUpdates = coordinator.appendSamples([Float](repeating: 0.3, count: 2 * 16_000), for: "sys", sheddingLevel: .asrOnly)
        #expect(diarizer.callCount == 1)
        #expect(voiceBackend.callCount == 0)
        #expect(shedUpdates.isEmpty)
        let snap = coordinator.snapshot(for: "sys")
        #expect(snap?.wasShed == true)
    }

    // MARK: - Stop-Time Batch-Equivalence Gate & Cold-vs-Live Parity

    @Test func stopTimeBatchEquivalenceGateReusesValidatedStateAndFallsBackDeterministically() throws {
        let config = LiveDiarizationConfig(
            sampleRate: 16_000,
            windowSamples: 2 * 16_000,
            stepSamples: 1 * 16_000,
            minCleanSpeechSamplesForVoiceMatch: 4 * 16_000
        )
        let diarizer = MockDiarizerBackend { samples in
            [LiveDiarizationSpan(startSample: 0, endSample: samples.count, speakerCluster: 0)]
        }
        let coordinator = LiveDiarizationCoordinator(config: config, diarizer: diarizer, uiLanguage: .en)
        let fullAudio = [Float](repeating: 0.25, count: 3 * 16_000)

        _ = coordinator.appendSamples(fullAudio, for: "sys", sheddingLevel: .noVoiceMatch)
        let liveSnapshot = try #require(coordinator.snapshot(for: "sys"))
        #expect(!liveSnapshot.wasShed)
        #expect(!liveSnapshot.wasInterrupted)

        // 1. Exact match -> reuses live spans without invoking offline diarizer!
        var offlineCalls = 0
        let reused = try LiveDiarizationBatchEquivalenceGate.resolveFinalSpans(
            snapshot: liveSnapshot,
            expectedModelIdentity: diarizer.modelIdentity,
            expectedConfig: config,
            groupedPCM: fullAudio,
            runOffline: { pcm in
                offlineCalls += 1
                return [LiveDiarizationSpan(startSample: 0, endSample: pcm.count, speakerCluster: 1)]
            }
        )
        #expect(reused.reusedLive)
        #expect(reused.fallbackReason == nil)
        #expect(offlineCalls == 0)
        // Cold-versus-live span parity: single continuous speaker span covering [0, fullAudio.count).
        #expect(reused.spans == [LiveDiarizationSpan(startSample: 0, endSample: fullAudio.count, speakerCluster: 1)])

        // 2. Tail PCM appended after live snapshot -> deterministic fallback to offline (`.pcmMismatch`).
        let extendedAudio = fullAudio + [Float](repeating: 0.25, count: 16_000)
        let pcmMiss = try LiveDiarizationBatchEquivalenceGate.resolveFinalSpans(
            snapshot: liveSnapshot,
            expectedModelIdentity: diarizer.modelIdentity,
            expectedConfig: config,
            groupedPCM: extendedAudio,
            runOffline: { pcm in
                offlineCalls += 1
                return [LiveDiarizationSpan(startSample: 0, endSample: pcm.count, speakerCluster: 1)]
            }
        )
        #expect(!pcmMiss.reusedLive)
        #expect(pcmMiss.fallbackReason == .pcmMismatch)
        #expect(offlineCalls == 1)

        // 3. Model identity mismatch -> `.modelMismatch`.
        let modelMiss = LiveDiarizationBatchEquivalenceGate.validate(
            snapshot: liveSnapshot,
            expectedModelIdentity: "other-model@sha",
            expectedConfig: config,
            groupedPCMSha256: liveSnapshot.groupedPCMSha256,
            groupedPCMSampleCount: liveSnapshot.groupedPCMSampleCount
        )
        #expect(modelMiss == .fallbackToOffline(.modelMismatch))

        // 4. Config mismatch -> `.configMismatch`.
        var differentConfig = config
        differentConfig.minDurationOnSeconds = 0.25
        let configMiss = LiveDiarizationBatchEquivalenceGate.validate(
            snapshot: liveSnapshot,
            expectedModelIdentity: diarizer.modelIdentity,
            expectedConfig: differentConfig,
            groupedPCMSha256: liveSnapshot.groupedPCMSha256,
            groupedPCMSampleCount: liveSnapshot.groupedPCMSampleCount
        )
        #expect(configMiss == .fallbackToOffline(.configMismatch))

        // 5. Tampered checksum -> `.checksumMismatch`.
        let tampered = LiveDiarizationSnapshot(
            schemaVersion: liveSnapshot.schemaVersion,
            trackId: liveSnapshot.trackId,
            modelIdentity: liveSnapshot.modelIdentity,
            config: liveSnapshot.config,
            groupedPCMSha256: liveSnapshot.groupedPCMSha256,
            groupedPCMSampleCount: liveSnapshot.groupedPCMSampleCount,
            wasShed: false,
            wasInterrupted: false,
            spans: liveSnapshot.spans,
            speakerEmbeddings: [:],
            stateChecksum: "deadbeef"
        )
        let checksumMiss = LiveDiarizationBatchEquivalenceGate.validate(
            snapshot: tampered,
            expectedModelIdentity: diarizer.modelIdentity,
            expectedConfig: config,
            groupedPCMSha256: liveSnapshot.groupedPCMSha256,
            groupedPCMSampleCount: liveSnapshot.groupedPCMSampleCount
        )
        #expect(checksumMiss == .fallbackToOffline(.checksumMismatch))

        // 6. Shed during recording -> `.shedDuringRecording`.
        let shedSnap = LiveDiarizationSnapshot(
            trackId: "sys",
            modelIdentity: diarizer.modelIdentity,
            config: config,
            groupedPCMSha256: liveSnapshot.groupedPCMSha256,
            groupedPCMSampleCount: liveSnapshot.groupedPCMSampleCount,
            wasShed: true,
            wasInterrupted: false,
            spans: liveSnapshot.spans,
            speakerEmbeddings: [:]
        )
        #expect(
            LiveDiarizationBatchEquivalenceGate.validate(
                snapshot: shedSnap,
                expectedModelIdentity: diarizer.modelIdentity,
                expectedConfig: config,
                groupedPCMSha256: liveSnapshot.groupedPCMSha256,
                groupedPCMSampleCount: liveSnapshot.groupedPCMSampleCount
            ) == .fallbackToOffline(.shedDuringRecording)
        )
    }

    // MARK: - SessionFollower Tier 1 Emission & Retroactive DOM Rename

    @Test func sessionFollowerEmitsTier1SpeakersAndPropagatesLateCompanionParticipantName() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cassini-live-tier1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sessionId = UUID()
        // 1 s silence + 1 s speech + 1 s silence at 16 kHz so SpeechGate closes a segment cleanly.
        let speechWave = [Float](repeating: 0.0, count: 16_000)
            + [Float](repeating: 0.3, count: 16_000)
            + [Float](repeating: 0.0, count: 16_000)
        try Self.writeWAV(url: dir.appendingPathComponent("track-mic.wav"), samples: speechWave)
        try Self.writeWAV(url: dir.appendingPathComponent("track-remote.wav"), samples: speechWave)

        let micTrack = RecordingTrack(id: "mic", label: "Mic", kind: "microphone", file: "track-mic.wav", sampleRate: 16_000, channels: 1, startOffsetMs: 0, frames: UInt64(speechWave.count), labelSource: "device")
        let remoteBefore = RecordingTrack(id: "remote", label: "track-1", kind: "media", file: "track-remote.wav", sampleRate: 16_000, channels: 1, startOffsetMs: 100, frames: UInt64(speechWave.count), labelSource: "browser", sourceTrackId: "remote-1")
        try Self.writeSessionJSON(directory: dir, id: sessionId, tracks: [micTrack, remoteBefore])

        let store = LiveTranscriptStore()
        let folderKey = dir.path
        let follower = try SessionFollower(
            directory: dir,
            modelIdentity: "test-asr@v1",
            youLabel: "You",
            othersLabel: "Others",
            makeDetector: { ConstantSpeechDetector() },
            recognize: { _ in WhistleTranscript(text: "Hello from track", language: "en", words: []) },
            onSegment: { seg in store.append(seg, for: folderKey) },
            onSpeakerUpdate: { info in store.updateSpeaker(info, for: folderKey) }
        )

        while try follower.step() {}

        let initialSnap = store.snapshot(for: folderKey)
        #expect(initialSnap.count == 2)
        let micSeg = try #require(initialSnap.first { $0.trackId == "mic" })
        let remoteSeg = try #require(initialSnap.first { $0.trackId == "remote" })
        #expect(store.resolvedSpeaker(for: micSeg, in: folderKey)?.name == "You")
        #expect(store.resolvedSpeaker(for: remoteSeg, in: folderKey)?.name == "Others")

        // Browser Companion discovers DOM participant name "Chris" mid-recording.
        let remoteAfter = RecordingTrack(id: "remote", label: "Chris", kind: "media", file: "track-remote.wav", sampleRate: 16_000, channels: 1, startOffsetMs: 100, frames: UInt64(speechWave.count), labelSource: "dom", sourceTrackId: "remote-1")
        try Self.writeSessionJSON(directory: dir, id: sessionId, tracks: [micTrack, remoteAfter])
        _ = try follower.step()

        // Existing segment's ID is unchanged, and its speaker resolves retroactively to "Chris".
        #expect(store.resolvedSpeaker(for: remoteSeg, in: folderKey)?.name == "Chris")
        #expect(store.snapshot(for: folderKey).map(\.id) == initialSnap.map(\.id))
    }

    @Test func stopTimeRetainsValidASRCacheWhenLiveDiarizationFallsBackAfterShedding() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cassini-stop-parity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sessionId = UUID()
        // 1 s silence + 1 s speech + 1 s silence at 16 kHz.
        let speechWave = [Float](repeating: 0.0, count: 16_000)
            + [Float](repeating: 0.3, count: 16_000)
            + [Float](repeating: 0.0, count: 16_000)
        try Self.writeWAV(url: dir.appendingPathComponent("track-sys.wav"), samples: speechWave)
        let sysTrack = RecordingTrack(id: "sys", label: "System Audio", kind: "system", file: "track-sys.wav", sampleRate: 16_000, channels: 1, startOffsetMs: 0, frames: UInt64(speechWave.count), labelSource: "device")
        try Self.writeSessionJSON(directory: dir, id: sessionId, tracks: [sysTrack])

        let config = LiveDiarizationConfig(sampleRate: 16_000, windowSamples: 2 * 16_000, stepSamples: 1 * 16_000)
        let diarizer = MockDiarizerBackend { samples in
            [LiveDiarizationSpan(startSample: 0, endSample: samples.count, speakerCluster: 0)]
        }
        let coordinator = LiveDiarizationCoordinator(config: config, diarizer: diarizer, uiLanguage: .en)
        let asrModel = "test-asr@parity-v1"

        var liveRecognizeCalls = 0
        let follower = try SessionFollower(
            directory: dir,
            modelIdentity: asrModel,
            youLabel: "You",
            othersLabel: "Others",
            diarizationCoordinator: coordinator,
            makeDetector: { ConstantSpeechDetector() },
            recognize: { _ in
                liveRecognizeCalls += 1
                return WhistleTranscript(text: "Cached live turn", language: "en", words: [
                    .init(word: "Cached", start: 0.0, end: 0.3, probability: 1.0),
                    .init(word: "live", start: 0.3, end: 0.6, probability: 1.0),
                    .init(word: "turn", start: 0.6, end: 0.9, probability: 1.0),
                ])
            }
        )

        // Shed Tier 2 diarization to `.asrOnly` while live ASR stays active.
        follower.setSheddingLevel(.asrOnly)
        while try follower.step() {}
        #expect(liveRecognizeCalls == 1)

        // At Stop: live diarization snapshot was shed -> batch-equivalence gate falls back to offline diarization.
        let snapshots = follower.takeLiveDiarizationSnapshots()
        var offlineDiarCalls = 0
        let finalDiar = try LiveDiarizationBatchEquivalenceGate.resolveFinalSpans(
            snapshot: snapshots["sys"],
            expectedModelIdentity: diarizer.modelIdentity,
            expectedConfig: config,
            groupedPCM: speechWave,
            runOffline: { pcm in
                offlineDiarCalls += 1
                return [LiveDiarizationSpan(startSample: 0, endSample: pcm.count, speakerCluster: 1)]
            }
        )
        #expect(!finalDiar.reusedLive)
        #expect(finalDiar.fallbackReason == .shedDuringRecording)
        #expect(offlineDiarCalls == 1)

        // Meanwhile, `cassini.recognition-cache.v2` retained the live ASR cache entry on disk!
        let persistedCache = SegmentRecognitionCache.Store.load(directory: dir, modelIdentity: asrModel)
        #expect(persistedCache.count == 1)
    }

    // MARK: - Long-Input Retroactive Relabeling (BUG-CLASSES #1, #17)

    @Test func retroactiveSpeakerUpdateOnTenThousandSegmentsPreservesIDsAndBoundedSnapshot() {
        let store = LiveTranscriptStore()
        let folder = "/tmp/long-live-speakers"
        let provisional = LiveSpeakerInfo(id: "live-sys-spk-1", name: "Speaker 1", provenance: .provisional, colourIndex: 0)
        for i in 0..<10_000 {
            let startMs = Int64(i * 4_000)
            store.append(
                LiveTranscriptSegment(key: "k\(i)", trackId: "sys", startMs: startMs, endMs: startMs + 3_000, text: "Turn \(i)", speaker: provisional),
                for: folder
            )
        }
        let beforeIDs = store.snapshot(for: folder, limit: 300).map(\.id)

        let named = LiveSpeakerInfo(id: "live-sys-spk-1", name: "Alex", provenance: .auto, colourIndex: 1, voiceId: "v-alex")
        #expect(store.updateSpeaker(named, for: folder))

        let after = store.snapshot(for: folder, limit: 300)
        #expect(after.count == 300)
        #expect(after.map(\.id) == beforeIDs)
        #expect(store.resolvedSpeaker(for: after[0], in: folder)?.name == "Alex")
        #expect(store.resolvedSpeaker(for: after[299], in: folder)?.isAutoRecognised == true)
    }
}
