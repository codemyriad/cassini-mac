// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CassiniLibrary
@testable import CassiniModels
@testable import CassiniParakeet
@testable import CassiniRecording
@testable import CassiniTranscription
@testable import CassiniWhistle

/// Shared D24 / D121 diarization conformance vectors (`cassini-ux/vectors/diarization/assign-vectors.json`)
/// plus end-to-end tests for grouped finalization, inconclusive single-speaker preservation,
/// chronological tie-breaking / unrestricted nearest-turn fallback, and mid-recording saved-voice updates.
@Suite struct D24DiarizationConformanceTests {

    private final class StubDiarizer: LiveDiarizerBackend, @unchecked Sendable {
        let modelIdentity: String
        private let handler: ([Float]) -> [LiveDiarizationSpan]
        private let lock = NSLock()
        private var recordedSampleCounts: [Int] = []

        init(
            modelIdentity: String = "\(NemotronDiarizationPin.id)@\(NemotronDiarizationPin.sourceSHA256)",
            handler: @escaping ([Float]) -> [LiveDiarizationSpan]
        ) {
            self.modelIdentity = modelIdentity
            self.handler = handler
        }

        var invocationSampleCounts: [Int] {
            lock.lock()
            defer { lock.unlock() }
            return recordedSampleCounts
        }

        func diarize(samples: [Float]) throws -> [LiveDiarizationSpan] {
            lock.lock()
            recordedSampleCounts.append(samples.count)
            lock.unlock()
            return handler(samples)
        }
    }

    private final class StubVoiceBackend: LiveVoiceEmbeddingBackend, @unchecked Sendable {
        let handler: ([Float]) -> [Float]
        init(_ handler: @escaping ([Float]) -> [Float]) { self.handler = handler }
        func computeEmbedding(samples: [Float]) throws -> [Float] { handler(samples) }
    }

    private final class FixedSpeechDetector: SpeechProbabilityProvider, @unchecked Sendable {
        func reset() {}
        func probability(_ frame: [Float]) throws -> Float {
            let energy = frame.reduce(Float(0)) { $0 + abs($1) } / Float(max(1, frame.count))
            return energy > 0.05 ? 0.95 : 0.01
        }
    }

    private static func unitVector(axis: Int) -> [Float] {
        var v = [Float](repeating: 0, count: 512)
        v[axis % 512] = 1.0
        return v
    }

    private static func makePCM16Speech(seconds: Double, freqHz: Double?) -> Data {
        let count = Int((seconds * 16_000.0).rounded())
        var data = Data(capacity: count * 2)
        for i in 0..<count {
            let sample: Int16
            if let freqHz {
                let s = sin(2.0 * Double.pi * freqHz * Double(i) / 16_000.0) * 0.45
                sample = Int16(max(-32767, min(32767, Int((s * 32767.0).rounded()))))
            } else {
                sample = 0
            }
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        return data
    }

    private static func makeSavedMeeting(
        in root: URL,
        tracks: [(id: String, kind: String, sourceTrackId: String?, label: String, labelSource: String?, startOffsetMs: Double, pcm: Data)]
    ) throws -> URL {
        let parent = root.appendingPathComponent("parent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let session = try RecordingSession(parent: parent, title: "Test", source: "macos")
        for track in tracks {
            try session.transition(starting: [
                RecordingSource(
                    id: track.id,
                    label: track.label,
                    kind: track.kind,
                    sampleRate: 16_000,
                    channels: 1,
                    sourceTrackId: track.sourceTrackId,
                    labelSource: track.labelSource,
                    boundaryMs: track.startOffsetMs
                ),
            ])
            try session.appendNative(id: track.id, pcm: track.pcm, offsetMs: track.startOffsetMs)
        }
        try session.finish()
        return session.directory
    }

    // MARK: - Shared D24 Assignment Vectors

    @Test func sharedD24AssignVectors() throws {
        // 1. majority-overlap
        let majority = try #require(D24Diarization.assignWords(
            groupId: "others",
            turns: [
                .init(speaker: 7, startMs: 0, endMs: 1000),
                .init(speaker: 3, startMs: 1000, endMs: 2000),
            ],
            words: [
                .init(startMs: 100, endMs: 400),
                .init(startMs: 900, endMs: 1300),
                .init(startMs: 1100, endMs: 1500),
            ]
        ))
        #expect(majority.nativeSpeakers == [7, 3, 3])
        #expect(majority.candidateWordSpeakerIds == ["others~1", "others~2", "others~2"])

        // 2. nearest-gap (including > 500 ms gap with no cutoff)
        let nearest = try #require(D24Diarization.assignWords(
            groupId: "others",
            turns: [
                .init(speaker: 0, startMs: 0, endMs: 1000),
                .init(speaker: 1, startMs: 2000, endMs: 3000),
            ],
            words: [
                .init(startMs: 1100, endMs: 1200),
                .init(startMs: 1700, endMs: 1800),
            ]
        ))
        #expect(nearest.nativeSpeakers == [0, 1])
        #expect(nearest.candidateWordSpeakerIds == ["others~1", "others~2"])

        // 3. no-turns & invalid-turns
        #expect(D24Diarization.assignWords(groupId: "others", turns: [], words: [.init(startMs: 0, endMs: 10)]) == nil)
        #expect(D24Diarization.assignWords(
            groupId: "others",
            turns: [
                .init(speaker: 0, startMs: -1, endMs: 10),
                .init(speaker: 1, startMs: 10, endMs: 0),
                .init(speaker: 1, startMs: 0, endMs: 0),
                .init(speaker: -1, startMs: 0, endMs: 20),
            ],
            words: [.init(startMs: 0, endMs: 10)]
        ) == nil)

        // 4. sum-disjoint-turns
        let disjoint = try #require(D24Diarization.assignWords(
            groupId: "others",
            turns: [
                .init(speaker: 0, startMs: 0, endMs: 100),
                .init(speaker: 1, startMs: 100, endMs: 200),
                .init(speaker: 0, startMs: 200, endMs: 400),
            ],
            words: [
                .init(startMs: 0, endMs: 50),
                .init(startMs: 110, endMs: 150),
                .init(startMs: 50, endMs: 300),
            ]
        ))
        #expect(disjoint.nativeSpeakers == [0, 1, 0])
        #expect(disjoint.candidateWordSpeakerIds == ["others~1", "others~2", "others~1"])

        // 5. union-overlapping-and-touching
        let unioned = try #require(D24Diarization.assignWords(
            groupId: "others",
            turns: [
                .init(speaker: 0, startMs: 0, endMs: 400),
                .init(speaker: 0, startMs: 200, endMs: 500),
                .init(speaker: 1, startMs: 1000, endMs: 1600),
                .init(speaker: 1, startMs: 1600, endMs: 1700),
            ],
            words: [
                .init(startMs: 0, endMs: 10),
                .init(startMs: 1010, endMs: 1020),
                .init(startMs: 0, endMs: 1700),
            ]
        ))
        #expect(unioned.nativeSpeakers == [0, 1, 1])
        #expect(unioned.candidateWordSpeakerIds == ["others~1", "others~2", "others~2"])

        // 6. ties-ignore-native-order (forward AND reversed turns)
        let tieTurns: [D24Diarization.Turn] = [
            .init(speaker: 1, startMs: 200, endMs: 300),
            .init(speaker: 8, startMs: 0, endMs: 100),
        ]
        let tieWords: [D24Diarization.WordSpan] = [
            .init(startMs: 0, endMs: 10),
            .init(startMs: 200, endMs: 210),
            .init(startMs: 50, endMs: 250),
            .init(startMs: 150, endMs: 150),
        ]
        for turns in [tieTurns, tieTurns.reversed()] {
            let res = try #require(D24Diarization.assignWords(groupId: "others", turns: turns, words: tieWords))
            #expect(res.nativeSpeakers == [8, 1, 8, 8])
            #expect(res.candidateWordSpeakerIds == ["others~1", "others~2", "others~1", "others~1"])
        }

        // 7. zero-length-word
        let zeroLen = try #require(D24Diarization.assignWords(
            groupId: "others",
            turns: [
                .init(speaker: 0, startMs: 0, endMs: 400),
                .init(speaker: 1, startMs: 900, endMs: 1400),
            ],
            words: [
                .init(startMs: 1000, endMs: 1200),
                .init(startMs: 0, endMs: 200),
                .init(startMs: 1200, endMs: 1200),
            ]
        ))
        #expect(zeroLen.nativeSpeakers == [1, 0, 1])
        #expect(zeroLen.candidateWordSpeakerIds == ["others~2", "others~1", "others~2"])
    }

    @Test func sharedD24NormalizeAndApplyGroupVectors() {
        // normalize-clamp-and-invalid
        let normalized = D24Diarization.normalizeTurns([
            .init(startSeconds: 1.2, endSeconds: 2.5, speaker: 1),
            .init(startSeconds: -0.5, endSeconds: 0.4, speaker: 0),
            .init(startSeconds: 9.0, endSeconds: 12.0, speaker: 0),
            .init(startSeconds: .nan, endSeconds: 1.0, speaker: 0),
            .init(startSeconds: 3.0, endSeconds: 3.0, speaker: 0),
            .init(startSeconds: 1.0, endSeconds: 2.0, speaker: -1),
            .init(startSeconds: 0.0, endSeconds: .infinity, speaker: 1),
            .init(startSeconds: -.infinity, endSeconds: 1.0, speaker: 1),
        ], durationMs: 10_000)
        #expect(normalized == [
            .init(speaker: 0, startMs: 0, endMs: 400),
            .init(speaker: 1, startMs: 1200, endMs: 2500),
            .init(speaker: 0, startMs: 9000, endMs: 10_000),
        ])

        // float32-truncate-not-round
        let truncated = D24Diarization.normalizeTurns([
            .init(startSeconds: 0.011, endSeconds: 1.01, speaker: 2),
        ], durationMs: 2000)
        #expect(truncated == [.init(speaker: 2, startMs: 10, endMs: 1009)])

        // numbering-from-turns-not-first-word
        let turns52: [D24Diarization.Turn] = [
            .init(speaker: 5, startMs: 0, endMs: 1000),
            .init(speaker: 2, startMs: 2000, endMs: 3000),
            .init(speaker: 5, startMs: 4000, endMs: 5000),
        ]
        let numbered = D24Diarization.applyGroup(
            groupId: "p",
            turns: turns52,
            words: [.init(startMs: 2100, endMs: 2500), .init(startMs: 4100, endMs: 4500)]
        )
        #expect(numbered.conclusive == true)
        #expect(numbered.nativeSpeakers == [2, 5])
        #expect(numbered.candidateWordSpeakerIds == ["p~2", "p~1"])
        #expect(numbered.wordSpeakerIds == ["p~2", "p~1"])
        #expect(numbered.voiceIds == ["p~1", "p~2"])

        // unused-first-voice-keeps-number-but-group-inconclusive
        let unusedFirst = D24Diarization.applyGroup(
            groupId: "p",
            turns: turns52,
            words: [.init(startMs: 2200, endMs: 2600)]
        )
        #expect(unusedFirst.conclusive == false)
        #expect(unusedFirst.nativeSpeakers == [2])
        #expect(unusedFirst.candidateWordSpeakerIds == ["p~2"])
        #expect(unusedFirst.wordSpeakerIds == ["p"])
        #expect(unusedFirst.voiceIds == ["p"])

        // one-voice-inconclusive
        let oneVoice = D24Diarization.applyGroup(
            groupId: "others",
            turns: [.init(speaker: 7, startMs: 0, endMs: 1000)],
            words: [.init(startMs: 0, endMs: 100), .init(startMs: 500, endMs: 600)]
        )
        #expect(oneVoice.conclusive == false)
        #expect(oneVoice.nativeSpeakers == [7, 7])
        #expect(oneVoice.candidateWordSpeakerIds == ["others~1", "others~1"])
        #expect(oneVoice.wordSpeakerIds == ["others", "others"])
        #expect(oneVoice.voiceIds == ["others"])
    }

    @Test func sharedD24GroupTracksAndRejoinVectors() {
        // source-track-id-off-on-group
        let offOn = D24Diarization.groupTracks(origin: "own", tracks: [
            .init(id: "mic", kind: "microphone", startOffsetMs: 0, frames: 240_000, sampleRate: 16_000),
            .init(id: "remote-first", kind: "remote", sourceTrackId: "remote-wire-1", startOffsetMs: 0, frames: 80_000, sampleRate: 16_000),
            .init(id: "remote-second", kind: "remote", sourceTrackId: "remote-wire-1", startOffsetMs: 10_000, frames: 80_000, sampleRate: 16_000),
        ])
        #expect(offOn == [
            .init(id: "me", tracks: ["mic"], eligible: false, durationMs: 15_000),
            .init(id: "track-remote-wire-1", tracks: ["remote-first", "remote-second"], eligible: true, durationMs: 15_000),
        ])

        // multi-remote-sfu-ineligible (D121)
        let multiRemote = D24Diarization.groupTracks(origin: "own", tracks: [
            .init(id: "mic", kind: "microphone", startOffsetMs: 0, frames: 16_000, sampleRate: 16_000),
            .init(id: "remote-a", kind: "remote", sourceTrackId: "remote-wire-1", startOffsetMs: 0, frames: 16_000, sampleRate: 16_000),
            .init(id: "remote-b", kind: "remote", sourceTrackId: "remote-wire-2", startOffsetMs: 0, frames: 16_000, sampleRate: 16_000),
        ])
        #expect(multiRemote.map(\.eligible) == [false, false, false])

        // dom-named-remote-ineligible (D121)
        let domNamed = D24Diarization.groupTracks(origin: "own", tracks: [
            .init(id: "mic", kind: "microphone", startOffsetMs: 0, frames: 16_000, sampleRate: 16_000),
            .init(id: "remote-alice", kind: "remote", sourceTrackId: "remote-wire-1", participantName: "Alice", labelSource: "dom", startOffsetMs: 0, frames: 16_000, sampleRate: 16_000),
        ])
        #expect(domNamed.map(\.eligible) == [false, false])

        // dom-named-later-span-remote-ineligible (D121)
        let domLater = D24Diarization.groupTracks(origin: "own", tracks: [
            .init(id: "mic", kind: "microphone", startOffsetMs: 0, frames: 240_000, sampleRate: 16_000),
            .init(id: "remote-first", kind: "remote", sourceTrackId: "remote-wire-1", startOffsetMs: 0, frames: 80_000, sampleRate: 16_000),
            .init(id: "remote-second", kind: "remote", sourceTrackId: "remote-wire-1", participantName: "Alice", labelSource: "dom", startOffsetMs: 10_000, frames: 80_000, sampleRate: 16_000),
        ])
        #expect(domLater == [
            .init(id: "me", tracks: ["mic"], eligible: false, durationMs: 15_000),
            .init(id: "track-remote-wire-1", tracks: ["remote-first", "remote-second"], eligible: false, durationMs: 15_000),
        ])

        // multi-remote-keeps-system-eligible (D121)
        let multiWithSys = D24Diarization.groupTracks(origin: "own", tracks: [
            .init(id: "mic", kind: "microphone", startOffsetMs: 0, frames: 16_000, sampleRate: 16_000),
            .init(id: "system", kind: "system", startOffsetMs: 0, frames: 16_000, sampleRate: 16_000),
            .init(id: "remote-a", kind: "remote", sourceTrackId: "remote-wire-1", startOffsetMs: 0, frames: 16_000, sampleRate: 16_000),
            .init(id: "remote-b", kind: "remote", sourceTrackId: "remote-wire-2", startOffsetMs: 0, frames: 16_000, sampleRate: 16_000),
        ])
        #expect(multiWithSys.map(\.eligible) == [false, true, false, false])

        // room-microphone-only
        let roomMic = D24Diarization.groupTracks(origin: "own", tracks: [
            .init(id: "mic", kind: "microphone", startOffsetMs: 0, frames: 16_000, sampleRate: 16_000),
        ])
        #expect(roomMic == [.init(id: "me", tracks: ["mic"], eligible: true, durationMs: 1000)])

        // native-system-and-whole-tab-eligible
        let systemAndTab = D24Diarization.groupTracks(origin: "own", tracks: [
            .init(id: "system", kind: "system", startOffsetMs: 0, frames: 16_000, sampleRate: 16_000),
            .init(id: "tab", kind: "tab", startOffsetMs: 0, frames: 16_000, sampleRate: 16_000),
            .init(id: "media", kind: "media", startOffsetMs: 0, frames: 16_000, sampleRate: 16_000),
            .init(id: "application", kind: "application", startOffsetMs: 0, frames: 16_000, sampleRate: 16_000),
        ])
        #expect(systemAndTab.map(\.id) == ["others", "track-tab", "track-media", "track-application"])
        #expect(systemAndTab.allSatisfy { $0.eligible })

        // received-stream-eligible
        let received = D24Diarization.groupTracks(origin: "received", tracks: [
            .init(id: "original", kind: "original", startOffsetMs: 0, frames: 16_000, sampleRate: 16_000),
        ])
        #expect(received == [.init(id: "track-original", tracks: ["original"], eligible: true, durationMs: 1000)])

        // rejoin-leading-silence-sum-and-short-input
        let rejoined = D24Diarization.rejoinPCM([
            .init(startOffsetMs: 1, sampleRate: 16_000, pcm: [32767, -32768, 16384, -16384]),
            .init(startOffsetMs: 1, sampleRate: 16_000, pcm: [1, 0, 16384, 16384]),
        ])
        #expect(rejoined.sampleRate == 16_000)
        #expect(rejoined.samples == [Float](repeating: 0, count: 16) + [1.0, -1.0, 1.0, 0.0])
        #expect(rejoined.durationMs == 1)
        #expect(rejoined.invokeModel == false)
        #expect(rejoined.turns.isEmpty)
    }

    @Test func diarizationSpanIndexFollowsChronologicalTieBreakAndUnrestrictedNearestFallback() {
        // Mirror `ties-ignore-native-order` at 16 kHz (16 samples/ms).
        let spans = [
            LiveDiarizationSpan(startSample: 0, endSample: 1_600, speakerCluster: 8),
            LiveDiarizationSpan(startSample: 3_200, endSample: 4_800, speakerCluster: 1),
        ]
        let index = MeetingTranscriber.DiarizationSpanIndex(sortedSpans: spans)
        let map: [Int32: String] = [8: "others~1", 1: "others~2"]

        // Equal overlap (50..250 ms = 800..4000 samples): speaker 8 appeared chronologically first.
        #expect(index.resolveSpeakerID(range: 800..<4_000, clusterMap: map, fallback: "others") == "others~1")

        // Word far beyond 500 ms after the last turn (e.g. 5 s later) still resolves to nearest turn, not fallback.
        #expect(index.resolveSpeakerID(range: 80_000..<81_600, clusterMap: map, fallback: "others") == "others~2")
    }

    // MARK: - End-to-End Grouped Finalization, Rejoin & Inconclusive Preservation

    @Test func finalDiarizationGroupsBrowserReconnectsAndMultipleSystemTracksAndPersistsCanonicalTurns() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cassini-d24-group-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let speech = Self.makePCM16Speech(seconds: 0.5, freqHz: nil)
            + Self.makePCM16Speech(seconds: 1.5, freqHz: 260)
            + Self.makePCM16Speech(seconds: 0.5, freqHz: nil)

        // Two browser reconnect spans sharing `sourceTrackId: "remote-wire-1"`, plus two system tracks.
        let meetingDir = try Self.makeSavedMeeting(in: root, tracks: [
            (id: "remote-1", kind: "remote", sourceTrackId: "remote-wire-1", label: "track-a", labelSource: "browser", startOffsetMs: 0, pcm: speech),
            (id: "remote-2", kind: "remote", sourceTrackId: "remote-wire-1", label: "track-b", labelSource: "browser", startOffsetMs: 4_000, pcm: speech),
            (id: "sys-1", kind: "system", sourceTrackId: nil, label: "System 1", labelSource: "device", startOffsetMs: 0, pcm: speech),
            (id: "sys-2", kind: "system", sourceTrackId: nil, label: "System 2", labelSource: "device", startOffsetMs: 4_000, pcm: speech),
        ])

        // Each group's timeline-aligned audio spans [0, 6.5 s) = 104_000 samples.
        // Assign cluster 9 to [0, 3.0 s) and cluster 2 to [3.5 s, 6.5 s).
        let diarizer = StubDiarizer { samples in
            guard samples.count >= 64_000 else { return [] }
            return [
                LiveDiarizationSpan(startSample: 0, endSample: 48_000, speakerCluster: 9),
                LiveDiarizationSpan(startSample: 56_000, endSample: samples.count, speakerCluster: 2),
            ]
        }

        try MeetingTranscriber.run(
            directory: meetingDir,
            detector: FixedSpeechDetector(),
            model: "test-model",
            modelIdentity: "test-model@1",
            initialETA: 0.1,
            me: "Me",
            others: "The others",
            uiLanguage: .en,
            diarization: MeetingTranscriber.FinalDiarizationContext(diarizer: diarizer),
            recognize: { samples in
                let dur = Double(samples.count) / 16_000.0
                return WhistleTranscript(
                    text: "hello",
                    language: "en",
                    words: [.init(word: "hello", start: 0.1, end: min(dur, 0.6), probability: 0.99)]
                )
            }
        )

        // Diarizer was invoked ONCE per group (2 groups total: `track-remote-wire-1` and `others`),
        // NOT once per WAV (4 WAVs), with full timeline-aligned 6.5 s group audio (104_000 samples).
        #expect(diarizer.invocationSampleCounts == [104_000, 104_000])

        let transcriptData = try Data(contentsOf: meetingDir.appendingPathComponent("transcript.json"))
        let transcriptJSON = try #require(JSONSerialization.jsonObject(with: transcriptData) as? [String: Any])
        let items = try #require(transcriptJSON["items"] as? [[String: Any]])
        let speakerIDs = Set(items.compactMap { $0["speaker"] as? String })
        #expect(speakerIDs == Set([
            "track-remote-wire-1~1",
            "track-remote-wire-1~2",
            "others~1",
            "others~2",
        ]))

        // Canonical `speaker-turns.json` is persisted with both grouped entries.
        let turnsDoc = try #require(D24Diarization.SpeakerTurnsDocument.load(from: meetingDir))
        #expect(turnsDoc.format == D24Diarization.SpeakerTurnsDocument.formatVersion)
        #expect(turnsDoc.groups.map(\.id) == ["track-remote-wire-1", "others"])
        #expect(turnsDoc.groups.allSatisfy { $0.durationMs == 6500 && $0.turns.count == 2 })
    }

    @Test func soloMicrophoneSingleSpeakerRetainsMeIdentityWhenDiarizationIsInconclusive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cassini-d24-solo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let speech = Self.makePCM16Speech(seconds: 0.5, freqHz: nil)
            + Self.makePCM16Speech(seconds: 1.5, freqHz: 240)
            + Self.makePCM16Speech(seconds: 0.5, freqHz: nil)
        let meetingDir = try Self.makeSavedMeeting(in: root, tracks: [
            (id: "mic", kind: "microphone", sourceTrackId: nil, label: "Mic", labelSource: "device", startOffsetMs: 0, pcm: speech),
        ])

        // Diarizer returns a single voice across the solo mic recording -> D24 inconclusive rule must retain `me` / "Me".
        let diarizer = StubDiarizer { samples in
            [LiveDiarizationSpan(startSample: 0, endSample: samples.count, speakerCluster: 0)]
        }

        try MeetingTranscriber.run(
            directory: meetingDir,
            detector: FixedSpeechDetector(),
            model: "test-model",
            modelIdentity: "test-model@1",
            initialETA: 0.1,
            me: "Me",
            others: "The others",
            uiLanguage: .en,
            diarization: MeetingTranscriber.FinalDiarizationContext(diarizer: diarizer),
            recognize: { samples in
                let dur = Double(samples.count) / 16_000.0
                return WhistleTranscript(
                    text: "solo note",
                    language: "en",
                    words: [
                        .init(word: "solo", start: 0.1, end: min(0.4, dur * 0.4), probability: 0.99),
                        .init(word: "note", start: min(0.5, dur * 0.5), end: min(dur, 0.9), probability: 0.99),
                    ]
                )
            }
        )

        let transcriptJSON = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: meetingDir.appendingPathComponent("transcript.json"))) as? [String: Any])
        let items = try #require(transcriptJSON["items"] as? [[String: Any]])
        #expect(!items.isEmpty)
        #expect(Set(items.compactMap { $0["speaker"] as? String }) == Set(["me"]))

        let meta = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: meetingDir.appendingPathComponent("meeting.json"))) as? [String: Any])
        let speakers = try #require(meta["speakers"] as? [[String: Any]])
        let meEntry = try #require(speakers.first { ($0["id"] as? String) == "me" })
        #expect(meEntry["name"] as? String == "Me")
        #expect(meEntry["provenance"] as? String == "source")
        #expect(speakers.contains { ($0["id"] as? String)?.hasPrefix("me~") == true } == false)
    }

    // MARK: - Mid-Recording Saved-Voice Rename & Forget Refresh

    @Test func savedVoiceRenameAndForgetDuringRecordingRefreshesLiveAndFinalPublication() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cassini-d24-voices-\(UUID().uuidString)", isDirectory: true)
        let voicesDir = root.appendingPathComponent("voices", isDirectory: true)
        try FileManager.default.createDirectory(at: voicesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = SavedVoicesStore(directory: voicesDir)
        let snap0 = try await store.snapshot()
        let aliceClip = VoiceClip(meeting: UUID().uuidString, speaker: "others~1", startMs: 0, endMs: 5000)
        let voiceId = try await store.enroll(
            name: "Alice",
            embedding: Self.unitVector(axis: 0),
            seconds: 5.0,
            generation: snap0.generation,
            clip: aliceClip
        )
        let snap1 = try await store.snapshot()
        let aliceVoice = try #require(snap1.voices.first { $0.id == voiceId })

        let diarizer = StubDiarizer { samples in
            let mid = samples.count / 2
            return [
                LiveDiarizationSpan(startSample: 0, endSample: mid, speakerCluster: 0),
                LiveDiarizationSpan(startSample: mid, endSample: samples.count, speakerCluster: 1),
            ]
        }
        // Distinguish speaker 0 (low energy / 250 Hz -> axis 0, matches Alice) from speaker 1 (high energy / 380 Hz -> axis 1, unnamed).
        let voiceBackend = StubVoiceBackend { clip in
            let avgAbs = clip.reduce(Float(0)) { $0 + abs($1) } / Float(max(1, clip.count))
            // For sine waves in finalization, distinguish by zero-crossing rate; for constant test clips, by amplitude.
            var zeroCrossings = 0
            for i in 1..<clip.count {
                if (clip[i - 1] < 0 && clip[i] >= 0) || (clip[i - 1] >= 0 && clip[i] < 0) {
                    zeroCrossings += 1
                }
            }
            if zeroCrossings > 10 {
                let approxFreqHz = Double(zeroCrossings) * 16_000.0 / (2.0 * Double(clip.count))
                return approxFreqHz < 500.0 ? Self.unitVector(axis: 0) : Self.unitVector(axis: 1)
            }
            return avgAbs < 0.4 ? Self.unitVector(axis: 0) : Self.unitVector(axis: 1)
        }
        let config = LiveDiarizationConfig(
            windowSamples: 32_000,
            stepSamples: 16_000,
            minCleanSpeechSamplesForVoiceMatch: 16_000,
            maxVoiceClipSamples: 64_000
        )

        // 1. Live coordinator created via WorkerDiarizationSupport.Loaded matches "Alice" initially.
        let loaded = WorkerDiarizationSupport.Loaded(
            diarizer: diarizer,
            voiceBackend: voiceBackend,
            savedVoices: [aliceVoice],
            voicesDirectory: voicesDir,
            config: config
        )
        let coordinator = loaded.makeCoordinator(uiLanguage: .en)
        let liveSamples = [Float](repeating: 0.2, count: 16_000) + [Float](repeating: 0.6, count: 16_000)
        let initialUpdates = coordinator.appendSamples(liveSamples, for: "sys", sheddingLevel: .full)
        let aliceLive = try #require(initialUpdates.first { $0.provenance == .auto })
        #expect(aliceLive.name == "Alice")
        #expect(aliceLive.voiceId == voiceId)

        // 2. User renames "Alice" -> "Alice Smith" during recording.
        try await store.rename(voiceId, to: "Alice Smith")
        let renameUpdates = coordinator.refreshSavedVoices()
        let renamedLive = try #require(renameUpdates.first { $0.id == aliceLive.id })
        #expect(renamedLive.name == "Alice Smith")
        #expect(renamedLive.provenance == .auto)

        // 3. Finalization context constructed before the rename still reads current store -> publishes "Alice Smith".
        let speech = Self.makePCM16Speech(seconds: 0.5, freqHz: nil)
            + Self.makePCM16Speech(seconds: 2.0, freqHz: 200)
            + Self.makePCM16Speech(seconds: 1.0, freqHz: nil)
            + Self.makePCM16Speech(seconds: 2.0, freqHz: 1200)
            + Self.makePCM16Speech(seconds: 0.5, freqHz: nil)
        let renamedMeetingDir = try Self.makeSavedMeeting(in: root, tracks: [
            (id: "sys", kind: "system", sourceTrackId: nil, label: "System", labelSource: "device", startOffsetMs: 0, pcm: speech),
        ])
        let finalCtxWithStaleInitial = loaded.makeFinalContext(liveSnapshots: [:])
        try MeetingTranscriber.run(
            directory: renamedMeetingDir,
            detector: FixedSpeechDetector(),
            model: "test-model",
            modelIdentity: "test-model@1",
            initialETA: 0.1,
            me: "Me",
            others: "The others",
            uiLanguage: .en,
            diarization: finalCtxWithStaleInitial,
            recognize: { samples in
                let dur = Double(samples.count) / 16_000.0
                return WhistleTranscript(text: "hello", language: "en", words: [.init(word: "hello", start: 0.1, end: min(dur, 0.5), probability: 0.99)])
            }
        )
        let renamedMeta = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: renamedMeetingDir.appendingPathComponent("meeting.json"))) as? [String: Any])
        let renamedSpeakers = try #require(renamedMeta["speakers"] as? [[String: Any]])
        #expect(renamedSpeakers.contains { ($0["name"] as? String) == "Alice Smith" && ($0["provenance"] as? String) == "recognised" })
        #expect(renamedSpeakers.contains { ($0["name"] as? String) == "Alice" } == false)

        // 4. User forgets "Alice Smith" during recording -> live speaker reverts to provisional "Speaker 1"
        //    and final publication no longer publishes the forgotten name.
        try await store.forget(voiceId)
        let forgetUpdates = coordinator.refreshSavedVoices()
        let revertedLive = try #require(forgetUpdates.first { $0.id == aliceLive.id })
        #expect(revertedLive.provenance == .provisional)
        #expect(revertedLive.voiceId == nil)
        #expect(revertedLive.name == "Speaker 1")

        let forgottenMeetingDir = try Self.makeSavedMeeting(in: root, tracks: [
            (id: "sys", kind: "system", sourceTrackId: nil, label: "System", labelSource: "device", startOffsetMs: 0, pcm: speech),
        ])
        try MeetingTranscriber.run(
            directory: forgottenMeetingDir,
            detector: FixedSpeechDetector(),
            model: "test-model",
            modelIdentity: "test-model@1",
            initialETA: 0.1,
            me: "Me",
            others: "The others",
            uiLanguage: .en,
            diarization: finalCtxWithStaleInitial,
            recognize: { samples in
                let dur = Double(samples.count) / 16_000.0
                return WhistleTranscript(text: "hello", language: "en", words: [.init(word: "hello", start: 0.1, end: min(dur, 0.5), probability: 0.99)])
            }
        )
        let forgottenMeta = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: forgottenMeetingDir.appendingPathComponent("meeting.json"))) as? [String: Any])
        let forgottenSpeakers = try #require(forgottenMeta["speakers"] as? [[String: Any]])
        #expect(forgottenSpeakers.contains { ($0["provenance"] as? String) == "recognised" } == false)
    }
}
