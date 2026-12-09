// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CryptoKit
import Darwin
import Testing
@testable import CassiniCohere
@testable import CassiniTranscription
import CassiniLibrary
import CassiniRecording
import CassiniWhistle

private struct PolicyFixture: Decodable {
    struct GroupCase: Decodable {
        let name: String
        let spans: [[Int]]
        let presence: [[Int]]?
        let ownershipWindows: [[Double?]]?
        let offsetMs: Double?
        let multiFile: Bool?
        let lengths: [Int]
    }
    struct CandidateWord: Decodable {
        let startMs: Int64
        let endMs: Int64
        let text: String

        init(from decoder: any Decoder) throws {
            var c = try decoder.unkeyedContainer()
            startMs = try c.decode(Int64.self)
            endMs = try c.decode(Int64.self)
            text = try c.decode(String.self)
        }
    }
    struct CandidateCase: Decodable {
        let name: String
        let words: [CandidateWord]
        let accept: Bool
    }
    struct CandidateFixture: Decodable {
        let spans: [[Int]]
        let offsetMs: Double
        let cases: [CandidateCase]
    }
    struct LanguageCase: Decodable {
        let tracks: [String]
        let label: String
    }

    let profile: String
    let groups: [GroupCase]
    let candidate: CandidateFixture
    let language: [LanguageCase]
}

private struct UpstreamFixturePin: Decodable {
    let repository: String
    let commit: String
    let path: String
    let files: [String: String]
}

private struct ItalianGoldenFixture: Decodable {
    struct TranscriptBody: Decodable, Equatable {
        let format: String?
        let language: String
        let items: [LibraryTranscriptItem]
    }

    let profile: String
    let model: String
    let vadSha256: String
    let wavSha256: String
    let segments: [SegmentEntry]
    let transcript: TranscriptBody

    struct SegmentEntry: Decodable, Equatable {
        let startSample: Int
        let endSample: Int
        let reason: String

        init(startSample: Int, endSample: Int, reason: String) {
            self.startSample = startSample
            self.endSample = endSample
            self.reason = reason
        }

        init(from decoder: any Decoder) throws {
            var c = try decoder.unkeyedContainer()
            startSample = try c.decode(Int.self)
            endSample = try c.decode(Int.self)
            reason = try c.decode(String.self)
        }
    }
}

/// Deterministic frame-indexed probability provider so SegmentedAudio produces exact VAD spans without ONNX.
private final class IndexedSpeechDetector: SpeechProbabilityProvider, @unchecked Sendable {
    private let speechRanges: [Range<Int>]
    private var frameIndex = 0

    init(speechRanges: [Range<Int>]) {
        self.speechRanges = speechRanges
    }

    func reset() {
        frameIndex = 0
    }

    func probability(_ frame: [Float]) throws -> Float {
        let start = frameIndex * 512
        let mid = start + 256
        frameIndex += 1
        return speechRanges.contains(where: { $0.contains(mid) }) ? 0.95 : 0.01
    }
}

private struct SavedTranscript: Decodable, Equatable {
    let language: String
    let items: [LibraryTranscriptItem]
}

struct CohereFinalTests {
    private static func fixtureDirectory() throws -> URL {
        let base = try #require(Bundle.module.url(forResource: "cohere-final-v1", withExtension: nil, subdirectory: "Fixtures"))
        return base
    }

    private static func sha256(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func writePCM16Wav(to url: URL, sampleCount: Int, sampleRate: Int = 16_000, amplitude: Int16 = 2000) throws {
        var data = Data()
        let dataSize = UInt32(sampleCount * 2)
        let riffSize = 36 + dataSize
        data.append(contentsOf: "RIFF".utf8)
        withUnsafeBytes(of: riffSize.littleEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        withUnsafeBytes(of: UInt32(16).littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(1).littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(sampleRate).littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(sampleRate * 2).littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(2).littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(16).littleEndian) { data.append(contentsOf: $0) }
        data.append(contentsOf: "data".utf8)
        withUnsafeBytes(of: dataSize.littleEndian) { data.append(contentsOf: $0) }
        var samples = [Int16](repeating: 0, count: sampleCount)
        for i in 0..<sampleCount {
            let phase = Double(i) * 2.0 * .pi * 440.0 / Double(sampleRate)
            samples[i] = Int16(Double(amplitude) * sin(phase))
        }
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        try data.write(to: url, options: .atomic)
    }

    private static func makeReceivedMeeting(root: URL, audioURL: URL) throws -> URL {
        let imported = try ReceivedAudioImport.copy(audioURL, into: root)
        try MeetingTranscriber.setStatus(directory: imported.folder, id: imported.id, status: "queued")
        return imported.folder
    }

    /// Reads raw PCM16LE bytes from a RIFF/WAVE file's `data` chunk (skipping LIST/INFO metadata chunks).
    private static func readWAVPCM16Data(_ url: URL) throws -> Data {
        let raw = try Data(contentsOf: url)
        func u32(_ at: Int) -> Int { raw.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self))) } }
        var offset = 12
        while offset + 8 <= raw.count {
            let tag = raw[offset..<(offset + 4)]
            let size = u32(offset + 4)
            let body = offset + 8
            if tag == Data("data".utf8) {
                return Data(raw[body..<min(raw.count, body + size)])
            }
            offset = body + size + (size & 1)
        }
        throw TranscriptionFailure.audioFormat
    }

    /// Creates a recorded meeting folder containing the exact unmodified 16 kHz PCM WAV track (no Opus transcoding),
    /// matching GNOME's `test_pinned_audio_reference` (`italian.wav` as one `source` track at offset 0).
    private static func makeRecordedWAVMeeting(root: URL, audioURL: URL, frameCount: Int) throws -> URL {
        let pcm = try readWAVPCM16Data(audioURL)
        #expect(pcm.count == frameCount * 2)
        let session = try RecordingSession(parent: root, title: "Cohere Golden", source: "macos")
        try session.addTrack(id: "source", label: "Source", kind: "media", sampleRate: 16_000, channels: 1)
        let chunkFrames = 4_000 // 250 ms
        var offset = 0
        while offset < frameCount {
            let count = min(chunkFrames, frameCount - offset)
            let chunk = Data(pcm[(offset * 2)..<((offset + count) * 2)])
            try session.appendNative(id: "source", pcm: chunk, offsetMs: Double(offset) * 1000.0 / 16_000.0)
            offset += count
        }
        try session.finish()
        try MeetingMetadataWriter(directory: session.directory, id: session.manifest.id).createIfNeeded()
        try MeetingTranscriber.setStatus(directory: session.directory, id: session.manifest.id, status: "queued")
        return session.directory
    }

    private static func readTranscript(_ meetingDir: URL) throws -> SavedTranscript {
        let data = try Data(contentsOf: meetingDir.appendingPathComponent("transcript.json"))
        return try JSONDecoder().decode(SavedTranscript.self, from: data)
    }

    private static func readRecognitionProfile(_ meetingDir: URL) throws -> String? {
        let data = try Data(contentsOf: meetingDir.appendingPathComponent("meeting.json"))
        let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let details = obj["recordingDetails"] as? [String: Any]
        let writing = details?["writingDown"] as? [String: Any]
        return writing?["recognitionProfile"] as? String
    }

    @Test func pinnedSharedParityFixturesAndLanguageModelMatchExpectedRevisionAndChecksums() throws {
        let dir = try Self.fixtureDirectory()
        let upstream = try JSONDecoder().decode(UpstreamFixturePin.self, from: Data(contentsOf: dir.appendingPathComponent("UPSTREAM.json")))
        #expect(upstream.repository == "codemyriad/cassini-ux")
        #expect(upstream.commit == "0c0b938f4eaaab048b07dd9f29fbde0dd6b5332b")
        #expect(upstream.path == "vectors/transcription-parity/cohere-final-v1")
        for (name, expectedHash) in upstream.files {
            #expect(try Self.sha256(dir.appendingPathComponent(name)) == expectedHash, "SHA-256 mismatch for \(name)")
        }

        let lidURL = try #require(CohereLanguageIdentifier.defaultModelURL())
        #expect(try Self.sha256(lidURL) == CohereLanguageIdentifier.modelSHA256)

        let golden = try JSONDecoder().decode(ItalianGoldenFixture.self, from: Data(contentsOf: dir.appendingPathComponent("italian-final.json")))
        #expect(golden.model == CoherePin.transcriptModel)
        #expect(golden.profile == CohereFinalProfile.finalV1.rawValue)
    }

    @Test func policyFixtureGroupCasesMatchExactly() throws {
        let dir = try Self.fixtureDirectory()
        let fixture = try JSONDecoder().decode(PolicyFixture.self, from: Data(contentsOf: dir.appendingPathComponent("policy.json")))
        #expect(fixture.profile == CohereFinalProfile.finalV1.rawValue)

        for testCase in fixture.groups {
            let spans = testCase.spans.map { SpeechSegment(startSample: $0[0], endSample: $0[1], reason: "vad") }
            let presence = testCase.presence?.map { $0[0]..<$0[1] }
            let ownership = testCase.ownershipWindows?.map {
                CohereFinalPolicy.OwnershipWindow(startMs: $0[0] ?? 0, endMs: $0[1])
            }
            let groups = CohereFinalPolicy.groups(
                spans: spans,
                presence: presence,
                ownershipWindows: ownership,
                offsetMs: testCase.offsetMs ?? 0,
                multiFile: testCase.multiFile ?? false
            )
            #expect(groups.map(\.count) == testCase.lengths, "Group case failed: \(testCase.name)")
        }

        // Physical-span ownership mask also prevents merging.
        let parts = [
            SpeechSegment(startSample: 0, endSample: 16_000, reason: "vad"),
            SpeechSegment(startSample: 24_000, endSample: 40_000, reason: "vad")
        ]
        let prevented = CohereFinalPolicy.groups(spans: parts, kept: nil, multiFile: false, physicalSpanHasOwnership: true)
        #expect(prevented.map(\.count) == [1, 1])
    }

    @Test func policyFixtureCandidateAndRepetitionCasesMatchExactly() throws {
        let dir = try Self.fixtureDirectory()
        let fixture = try JSONDecoder().decode(PolicyFixture.self, from: Data(contentsOf: dir.appendingPathComponent("policy.json")))
        let parts = fixture.candidate.spans.map { SpeechSegment(startSample: $0[0], endSample: $0[1], reason: "vad") }

        for testCase in fixture.candidate.cases {
            let words = testCase.words.map { RecognitionFallback.Word(text: $0.text, startMs: $0.startMs, endMs: $0.endMs) }
            let accepted = CohereFinalPolicy.accept(words: words, parts: parts, offsetMs: fixture.candidate.offsetMs)
            #expect(accepted == testCase.accept, "Candidate case failed: \(testCase.name)")
        }

        // Exact periodic repetition and >8 words/s rate bounds.
        func ok(_ tokens: [String]) -> Bool {
            let words = tokens.map { RecognitionFallback.Word(text: $0, startMs: 0, endMs: 100) }
            return CohereFinalPolicy.accept(words: words, parts: parts, offsetMs: 0)
        }
        #expect(ok(Array(repeating: "no", count: 7)))
        #expect(!ok(Array(repeating: "no", count: 8)))
        #expect(ok(["a", "b", "a", "b", "a", "b"]))
        #expect(!ok(["a", "b", "a", "b", "a", "b", "a", "b"]))
        #expect(ok(Array(repeating: ["x", "y", "z"], count: 3).flatMap { $0 }))
        #expect(!ok(Array(repeating: ["x", "y", "z"], count: 4).flatMap { $0 }))
        #expect(ok((0..<20).map(String.init)))
        #expect(!ok((0..<21).map(String.init)))
    }

    @Test func policyFixtureLanguageCasesAndDamagedAssetFallback() throws {
        let dir = try Self.fixtureDirectory()
        let fixture = try JSONDecoder().decode(PolicyFixture.self, from: Data(contentsOf: dir.appendingPathComponent("policy.json")))

        for testCase in fixture.language {
            for reversed in [false, true] {
                var evidence = CohereLanguageIdentifier.Evidence()
                let enumerated = Array(testCase.tracks.enumerated())
                for (track, text) in (reversed ? enumerated.reversed() : enumerated) {
                    for token in text.split(separator: " ") {
                        evidence.add(track: track, words: [String(token)])
                    }
                }
                #expect(evidence.finish() == testCase.label, "Language case failed for tracks: \(testCase.tracks)")
            }
        }

        // Corrupt/missing model degrades to "und" without throwing or discarding words.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cohere-corrupt-lid-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("not a valid fasttext model".utf8).write(to: tmp)
        var corruptEvidence = CohereLanguageIdentifier.Evidence(modelURL: tmp)
        corruptEvidence.add(track: 0, words: ["Buongiorno", "a", "tutti", "oggi", "parliamo", "della", "nostra", "prossima", "riunione"])
        #expect(corruptEvidence.finish() == "und")

        #expect(throws: CohereLanguageIdentifier.Failure.checksumMismatch) {
            _ = try CohereLanguageIdentifier.Classifier(data: Data("corrupt".utf8))
        }
    }

    @Test func profilePersistenceAndCacheEquivalenceForAcceptedAndRejectedJoins() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cohere-final-e2e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // 6.0 s audio with two short speech spans separated by a real uncovered gap after SpeechGate padding.
        let wavURL = root.appendingPathComponent("two-spans.wav")
        try Self.writePCM16Wav(to: wavURL, sampleCount: 96_000)
        let span1 = 0..<16_000        // 0.0 s .. 1.0 s
        let span2 = 44_800..<76_800   // 2.8 s .. 4.8 s

        // Discover the exact planned original spans first so the test stub targets their exact boundaries.
        let probeDetector = IndexedSpeechDetector(speechRanges: [span1, span2])
        let probeAudio = try SegmentedAudio(url: wavURL, detector: probeDetector)
        #expect(probeAudio.segments.count == 2)
        let seg0 = probeAudio.segments[0]
        let seg1 = probeAudio.segments[1]
        #expect(seg1.startSample > seg0.endSample)
        #expect(seg1.startSample - seg0.endSample <= CohereFinalPolicy.maxGapSamples)
        let seg0Samples = try probeAudio.samples(seg0)
        let seg1Samples = try probeAudio.samples(seg1)
        let joinedSeg = SpeechSegment(
            startSample: seg0.startSample,
            endSample: seg1.endSample,
            reason: CohereFinalPolicy.contextReason
        )
        let joinedSamples = try probeAudio.samples(joinedSeg)
        let gapMidSeconds = Double(seg0.endSample + seg1.startSample) / 32_000.0

        // Helper that returns deterministic transcripts keyed on exact segment sample count:
        // - joined: either valid Italian words OR gap-centered hallucination (when forceReject == true)
        // - original spans: distinct Italian phrases so we can verify rejected candidate never leaks alongside replacement!
        func makeRecognizer(forceReject: Bool, decodeLog: UnsafeMutablePointer<[Int]>?) -> ([Float]) throws -> WhistleTranscript {
            return { samples in
                decodeLog?.pointee.append(samples.count)
                if samples.count == joinedSamples.count {
                    if forceReject {
                        // Place a word whose midpoint falls strictly inside the uncovered gap [seg0.end, seg1.start).
                        return WhistleTranscript(
                            text: "REJECTED_HALLUCINATION",
                            language: "und",
                            words: [.init(word: "REJECTED_HALLUCINATION", start: gapMidSeconds - 0.02, end: gapMidSeconds + 0.02, probability: 1)]
                        )
                    }
                    let seg1Offset = Double(seg1.startSample - seg0.startSample) / 16_000.0
                    return WhistleTranscript(
                        text: "Buongiorno a tutti oggi parliamo della nostra prossima riunione",
                        language: "und",
                        words: [
                            .init(word: "Buongiorno", start: 0.05, end: 0.45, probability: 1),
                            .init(word: "a", start: 0.45, end: 0.55, probability: 1),
                            .init(word: "tutti.", start: 0.55, end: 0.95, probability: 1),
                            .init(word: "Oggi", start: seg1Offset + 0.05, end: seg1Offset + 0.35, probability: 1),
                            .init(word: "parliamo", start: seg1Offset + 0.35, end: seg1Offset + 0.80, probability: 1),
                            .init(word: "della", start: seg1Offset + 0.80, end: seg1Offset + 1.10, probability: 1),
                            .init(word: "nostra", start: seg1Offset + 1.10, end: seg1Offset + 1.50, probability: 1),
                            .init(word: "prossima", start: seg1Offset + 1.50, end: seg1Offset + 1.90, probability: 1),
                            .init(word: "riunione.", start: seg1Offset + 1.90, end: seg1Offset + 2.10, probability: 1)
                        ]
                    )
                } else if samples.count == seg0Samples.count {
                    return WhistleTranscript(
                        text: "Buongiorno a tutti.",
                        language: "und",
                        words: [
                            .init(word: "Buongiorno", start: 0.05, end: 0.45, probability: 1),
                            .init(word: "a", start: 0.45, end: 0.55, probability: 1),
                            .init(word: "tutti.", start: 0.55, end: 0.95, probability: 1)
                        ]
                    )
                } else {
                    return WhistleTranscript(
                        text: "Oggi parliamo della nostra prossima riunione.",
                        language: "und",
                        words: [
                            .init(word: "Oggi", start: 0.05, end: 0.35, probability: 1),
                            .init(word: "parliamo", start: 0.35, end: 0.80, probability: 1),
                            .init(word: "della", start: 0.80, end: 1.10, probability: 1),
                            .init(word: "nostra", start: 1.10, end: 1.50, probability: 1),
                            .init(word: "prossima", start: 1.50, end: 1.90, probability: 1),
                            .init(word: "riunione.", start: 1.90, end: 2.10, probability: 1)
                        ]
                    )
                }
            }
        }

        // 1) Default profile (`cohere-vad-final-v1`): does NOT join, persists profile, labels offline as "it".
        var vadDecodeCounts: [Int] = []
        let vadMeeting = try Self.makeReceivedMeeting(root: root, audioURL: wavURL)
        try MeetingTranscriber.run(
            directory: vadMeeting,
            detector: IndexedSpeechDetector(speechRanges: [span1, span2]),
            model: CoherePin.transcriptModel,
            modelIdentity: CoherePin.transcriptModel,
            initialETA: 0.25,
            initialLanguage: "und",
            cohereProfile: .vadFinalV1,
            recognize: makeRecognizer(forceReject: false, decodeLog: &vadDecodeCounts)
        )
        #expect(vadDecodeCounts.count == 2)
        #expect(try Self.readRecognitionProfile(vadMeeting) == "cohere-vad-final-v1")
        let vadTranscript = try Self.readTranscript(vadMeeting)
        #expect(vadTranscript.language == "it")
        #expect(vadTranscript.items.count == 9)

        // 2) Context profile (`cohere-final-v1`) accepted join: decoded ONCE, persists profile.
        // Prove identical finals across: empty cache, partial cache (span0 only), warm cache (both original spans + joined), and stale/corrupt cache.
        var coldAcceptedCounts: [Int] = []
        let coldAccepted = try Self.makeReceivedMeeting(root: root, audioURL: wavURL)
        try MeetingTranscriber.run(
            directory: coldAccepted,
            detector: IndexedSpeechDetector(speechRanges: [span1, span2]),
            model: CoherePin.transcriptModel,
            modelIdentity: CoherePin.transcriptModel,
            initialETA: 0.25,
            initialLanguage: "und",
            cohereProfile: .finalV1,
            recognize: makeRecognizer(forceReject: false, decodeLog: &coldAcceptedCounts)
        )
        #expect(coldAcceptedCounts.count == 1)
        #expect(try Self.readRecognitionProfile(coldAccepted) == "cohere-final-v1")
        let coldAcceptedTranscript = try Self.readTranscript(coldAccepted)
        #expect(coldAcceptedTranscript.language == "it")

        // 3) Context profile (`cohere-final-v1`) FORCED REJECTION across empty, partial, warm, and stale/corrupt cache:
        // Cold output is authoritative; rejected candidate NEVER appears alongside its replacement.
        var coldRejectedCounts: [Int] = []
        let coldRejected = try Self.makeReceivedMeeting(root: root, audioURL: wavURL)
        try MeetingTranscriber.run(
            directory: coldRejected,
            detector: IndexedSpeechDetector(speechRanges: [span1, span2]),
            model: CoherePin.transcriptModel,
            modelIdentity: CoherePin.transcriptModel,
            initialETA: 0.25,
            initialLanguage: "und",
            cohereProfile: .finalV1,
            recognize: makeRecognizer(forceReject: true, decodeLog: &coldRejectedCounts)
        )
        #expect(coldRejectedCounts.count == 3) // 1 rejected joined + 2 original fallback spans
        let coldRejectedTranscript = try Self.readTranscript(coldRejected)
        #expect(coldRejectedTranscript.language == "it")
        #expect(!coldRejectedTranscript.items.contains(where: { $0.text == "REJECTED_HALLUCINATION" }))
        #expect(coldRejectedTranscript == vadTranscript)

        let rawRecognizer = makeRecognizer(forceReject: false, decodeLog: nil)
        let entry0 = try #require(SegmentRecognitionCache.entry(from: try rawRecognizer(seg0Samples), sampleCount: seg0Samples.count))
        let entry1 = try #require(SegmentRecognitionCache.entry(from: try rawRecognizer(seg1Samples), sampleCount: seg1Samples.count))
        let entryJoined = try #require(SegmentRecognitionCache.entry(from: try rawRecognizer(joinedSamples), sampleCount: joinedSamples.count))
        let key0 = try #require(SegmentRecognitionCache.deriveKey(modelIdentity: CoherePin.transcriptModel, samples: seg0Samples))
        let key1 = try #require(SegmentRecognitionCache.deriveKey(modelIdentity: CoherePin.transcriptModel, samples: seg1Samples))
        let keyJoined = try #require(SegmentRecognitionCache.deriveKey(modelIdentity: CoherePin.transcriptModel, samples: joinedSamples))

        enum CacheMode { case partial, warm, staleWrongModel, corruptJSON }
        for mode in [CacheMode.partial, .warm, .staleWrongModel, .corruptJSON] {
            for forceReject in [false, true] {
                let dir = try Self.makeReceivedMeeting(root: root, audioURL: wavURL)
                switch mode {
                case .partial:
                    var cache = SegmentRecognitionCache.Store(modelIdentity: CoherePin.transcriptModel)
                    cache.insert(key: key0, entry: entry0)
                    try cache.saveAtomically(to: dir)
                case .warm:
                    var cache = SegmentRecognitionCache.Store(modelIdentity: CoherePin.transcriptModel)
                    cache.insert(key: key0, entry: entry0)
                    cache.insert(key: key1, entry: entry1)
                    if !forceReject { cache.insert(key: keyJoined, entry: entryJoined) }
                    try cache.saveAtomically(to: dir)
                case .staleWrongModel:
                    var cache = SegmentRecognitionCache.Store(modelIdentity: "cohere-transcribe-2-nano-q4km-v1@0000000000000000000000000000000000000000000000000000000000000000")
                    cache.insert(key: key0, entry: entry0)
                    try cache.saveAtomically(to: dir)
                case .corruptJSON:
                    try Data("{not valid json".utf8).write(to: dir.appendingPathComponent(SegmentRecognitionCache.filename))
                }

                try MeetingTranscriber.run(
                    directory: dir,
                    detector: IndexedSpeechDetector(speechRanges: [span1, span2]),
                    model: CoherePin.transcriptModel,
                    modelIdentity: CoherePin.transcriptModel,
                    initialETA: 0.25,
                    initialLanguage: "und",
                    cohereProfile: .finalV1,
                    recognize: makeRecognizer(forceReject: forceReject, decodeLog: nil)
                )
                let actual = try Self.readTranscript(dir)
                let expected = forceReject ? coldRejectedTranscript : coldAcceptedTranscript
                #expect(actual == expected, "Cache mode \(mode) (forceReject=\(forceReject)) diverged from cold output")
                #expect(!actual.items.contains(where: { $0.text == "REJECTED_HALLUCINATION" }))
            }
        }
    }

    @Test func afterStopAndLiveFollowerProduceIdenticalFinalsForBothProfiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cohere-live-vs-afterstop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let wavURL = root.appendingPathComponent("live.wav")
        try Self.writePCM16Wav(to: wavURL, sampleCount: 96_000)
        let pcm = try Self.readWAVPCM16Data(wavURL)
        let span1 = 0..<16_000
        let span2 = 44_800..<76_800

        // Pure PCM-keyed recognizer (depends strictly on input samples, never on live state or order).
        let recognize: @Sendable ([Float]) throws -> WhistleTranscript = { samples in
            let dur = Double(samples.count) / 16_000.0
            if samples.count > 50_000 {
                return WhistleTranscript(
                    text: "Buongiorno a tutti oggi parliamo della nostra prossima riunione",
                    language: "und",
                    words: [
                        .init(word: "Buongiorno", start: 0.05, end: 0.45, probability: 1),
                        .init(word: "a", start: 0.45, end: 0.55, probability: 1),
                        .init(word: "tutti.", start: 0.55, end: 0.95, probability: 1),
                        .init(word: "Oggi", start: max(0.95, dur - 2.00), end: max(1.00, dur - 1.70), probability: 1),
                        .init(word: "parliamo", start: max(1.00, dur - 1.70), end: max(1.10, dur - 1.30), probability: 1),
                        .init(word: "della", start: max(1.10, dur - 1.30), end: max(1.20, dur - 1.00), probability: 1),
                        .init(word: "nostra", start: max(1.20, dur - 1.00), end: max(1.30, dur - 0.65), probability: 1),
                        .init(word: "prossima", start: max(1.30, dur - 0.65), end: max(1.40, dur - 0.30), probability: 1),
                        .init(word: "riunione.", start: max(1.40, dur - 0.30), end: dur, probability: 1)
                    ]
                )
            }
            return WhistleTranscript(
                text: "Oggi parliamo della nostra prossima riunione.",
                language: "und",
                words: [
                    .init(word: "Oggi", start: 0.05, end: min(dur, 0.30), probability: 1),
                    .init(word: "parliamo", start: min(dur, 0.30), end: min(dur, 0.60), probability: 1),
                    .init(word: "della", start: min(dur, 0.60), end: min(dur, 0.85), probability: 1),
                    .init(word: "nostra", start: min(dur, 0.85), end: min(dur, 1.15), probability: 1),
                    .init(word: "prossima", start: min(dur, 1.15), end: min(dur, 1.45), probability: 1),
                    .init(word: "riunione.", start: min(dur, 1.45), end: min(dur, 1.80), probability: 1)
                ]
            )
        }

        let liveCacheIdentity = CoherePin.cacheModelIdentity(
            runtimeIdentity: "0.6.0@" + String(repeating: "a", count: 64),
            architecture: "arm64",
            backend: "metal"
        )

        for profile in CohereFinalProfile.allCases {
            // Path A: cold afterStop (no follower, empty cache).
            let coldDir = try Self.makeRecordedWAVMeeting(root: root, audioURL: wavURL, frameCount: 96_000)
            try MeetingTranscriber.run(
                directory: coldDir,
                detector: IndexedSpeechDetector(speechRanges: [span1, span2]),
                model: CoherePin.transcriptModel,
                modelIdentity: liveCacheIdentity,
                initialETA: 0.25,
                initialLanguage: "und",
                cohereProfile: profile,
                recognize: recognize
            )
            let coldTranscript = try Self.readTranscript(coldDir)
            #expect(try Self.readRecognitionProfile(coldDir) == profile.rawValue)

            // Path B: transcribeWhileRecording (SessionFollower incrementally grows WAV, populates live cache + prefixes, then finalizes).
            let liveSession = try RecordingSession(parent: root, title: "Cohere Live", source: "macos")
            try liveSession.addTrack(id: "source", label: "Source", kind: "media", sampleRate: 16_000, channels: 1)
            try MeetingMetadataWriter(directory: liveSession.directory, id: liveSession.manifest.id).createIfNeeded()
            let follower = try SessionFollower(
                directory: liveSession.directory,
                modelIdentity: liveCacheIdentity,
                makeDetector: { IndexedSpeechDetector(speechRanges: [span1, span2]) },
                recognize: recognize
            )
            let chunkFrames = 4_000
            var offset = 0
            while offset < 96_000 {
                let count = min(chunkFrames, 96_000 - offset)
                let chunk = Data(pcm[(offset * 2)..<((offset + count) * 2)])
                try liveSession.appendNative(id: "source", pcm: chunk, offsetMs: Double(offset) * 1000.0 / 16_000.0)
                if offset % 16_000 == 0 {
                    while try follower.step() {}
                }
                offset += count
            }
            try liveSession.finish()
            follower.cancel()
            let prefixes = follower.takeVerifiedPrefixes()
            try MeetingTranscriber.setStatus(directory: liveSession.directory, id: liveSession.manifest.id, status: "queued")
            try MeetingTranscriber.run(
                directory: liveSession.directory,
                detector: IndexedSpeechDetector(speechRanges: [span1, span2]),
                model: CoherePin.transcriptModel,
                modelIdentity: liveCacheIdentity,
                initialETA: 0.25,
                initialLanguage: "und",
                precomputedPrefixes: prefixes,
                cohereProfile: profile,
                recognize: recognize
            )
            let liveTranscript = try Self.readTranscript(liveSession.directory)
            #expect(try Self.readRecognitionProfile(liveSession.directory) == profile.rawValue)
            #expect(liveTranscript == coldTranscript, "Live follower diverged from cold afterStop for \(profile.rawValue)")
        }
    }

    @Test func cacheIdentityMismatchForcesDecodingWhileMatchingIdentityReusesComponentSpans() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cohere-cache-identity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let wavURL = root.appendingPathComponent("meeting.wav")
        try Self.writePCM16Wav(to: wavURL, sampleCount: 96_000)

        let span1 = 0..<16_000        // 1.0s
        let span2 = 44_800..<76_800   // 2.0s; after VAD padding, gap is within <= 1.5s so cohere-final-v1 joins them

        let probeAudio = try SegmentedAudio(url: wavURL, detector: IndexedSpeechDetector(speechRanges: [span1, span2]))
        #expect(probeAudio.segments.count == 2)
        let seg0 = probeAudio.segments[0]
        let seg1 = probeAudio.segments[1]
        #expect(seg1.startSample > seg0.endSample)
        #expect(seg1.startSample - seg0.endSample <= CohereFinalPolicy.maxGapSamples)
        let seg0Samples = try probeAudio.samples(seg0)
        let seg1Samples = try probeAudio.samples(seg1)
        let joinedSeg = SpeechSegment(
            startSample: seg0.startSample,
            endSample: seg1.endSample,
            reason: CohereFinalPolicy.contextReason
        )
        let joinedSamples = try probeAudio.samples(joinedSeg)
        let gapMidSeconds = Double(seg0.endSample + seg1.startSample) / 32_000.0

        let runtimeA = "0.6.0@" + String(repeating: "a", count: 64)
        let runtimeB = "0.6.0@" + String(repeating: "b", count: 64)
        let cachedIdentity = CoherePin.cacheModelIdentity(runtimeIdentity: runtimeA, architecture: "arm64", backend: "metal")

        // Cached component spans represent prior arm64/metal follower output (distinct timestamps from fresh decode).
        let cachedSeg0 = WhistleTranscript(
            text: "Buongiorno a tutti.",
            language: "und",
            words: [
                .init(word: "Buongiorno", start: 0.10, end: 0.40, probability: 1),
                .init(word: "a", start: 0.40, end: 0.50, probability: 1),
                .init(word: "tutti.", start: 0.50, end: 0.90, probability: 1)
            ]
        )
        let cachedSeg1 = WhistleTranscript(
            text: "Oggi parliamo della riunione.",
            language: "und",
            words: [
                .init(word: "Oggi", start: 0.10, end: 0.40, probability: 1),
                .init(word: "parliamo", start: 0.40, end: 0.90, probability: 1),
                .init(word: "della", start: 0.90, end: 1.30, probability: 1),
                .init(word: "riunione.", start: 1.30, end: 1.90, probability: 1)
            ]
        )
        let entry0 = try #require(SegmentRecognitionCache.entry(from: cachedSeg0, sampleCount: seg0Samples.count))
        let entry1 = try #require(SegmentRecognitionCache.entry(from: cachedSeg1, sampleCount: seg1Samples.count))
        let key0 = try #require(SegmentRecognitionCache.deriveKey(modelIdentity: cachedIdentity, samples: seg0Samples))
        let key1 = try #require(SegmentRecognitionCache.deriveKey(modelIdentity: cachedIdentity, samples: seg1Samples))

        func seedComponentCache(in dir: URL) throws {
            var cache = SegmentRecognitionCache.Store(modelIdentity: cachedIdentity)
            cache.insert(key: key0, entry: entry0)
            cache.insert(key: key1, entry: entry1)
            try cache.saveAtomically(to: dir)
        }

        final class DecodeLog: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: [Int] = []
            func append(_ count: Int) {
                lock.lock()
                storage.append(count)
                lock.unlock()
            }
            var counts: [Int] {
                lock.lock()
                defer { lock.unlock() }
                return storage
            }
        }

        // Fresh recognizer simulates shifted timestamps (e.g. CPU vs Metal) and rejects joined spans so
        // cohere-final-v1 falls back to the two component spans.
        func makeCountingRecognizer(log: DecodeLog) -> @Sendable ([Float]) throws -> WhistleTranscript {
            return { samples in
                log.append(samples.count)
                if samples.count == joinedSamples.count {
                    // Gap-centered word triggers CohereFinalPolicy.accept == false -> component span fallback.
                    return WhistleTranscript(
                        text: "REJECTED_JOIN",
                        language: "und",
                        words: [.init(word: "REJECTED_JOIN", start: gapMidSeconds - 0.02, end: gapMidSeconds + 0.02, probability: 1)]
                    )
                }
                if samples.count == seg0Samples.count {
                    return WhistleTranscript(
                        text: "Buongiorno a tutti.",
                        language: "und",
                        words: [
                            .init(word: "Buongiorno", start: 0.14, end: 0.44, probability: 1),
                            .init(word: "a", start: 0.44, end: 0.54, probability: 1),
                            .init(word: "tutti.", start: 0.54, end: 0.94, probability: 1)
                        ]
                    )
                }
                return WhistleTranscript(
                    text: "Oggi parliamo della riunione.",
                    language: "und",
                    words: [
                        .init(word: "Oggi", start: 0.14, end: 0.44, probability: 1),
                        .init(word: "parliamo", start: 0.44, end: 0.94, probability: 1),
                        .init(word: "della", start: 0.94, end: 1.34, probability: 1),
                        .init(word: "riunione.", start: 1.34, end: 1.94, probability: 1)
                    ]
                )
            }
        }

        // 1. Matching identity reuses cached component spans:
        //    - cohere-vad-final-v1: 0 decodes
        //    - cohere-final-v1 (joined rejected): 1 decode (joined only), 0 component decodes
        do {
            let vadDir = try Self.makeRecordedWAVMeeting(root: root, audioURL: wavURL, frameCount: 96_000)
            try seedComponentCache(in: vadDir)
            let vadLog = DecodeLog()
            try MeetingTranscriber.run(
                directory: vadDir,
                detector: IndexedSpeechDetector(speechRanges: [span1, span2]),
                model: CoherePin.transcriptModel,
                modelIdentity: cachedIdentity,
                initialETA: 0.25,
                initialLanguage: "und",
                cohereProfile: .vadFinalV1,
                recognize: makeCountingRecognizer(log: vadLog)
            )
            #expect(vadLog.counts.isEmpty)
            let vadTranscript = try Self.readTranscript(vadDir)
            #expect(vadTranscript.items.first?.startMs == 100)

            let finalDir = try Self.makeRecordedWAVMeeting(root: root, audioURL: wavURL, frameCount: 96_000)
            try seedComponentCache(in: finalDir)
            let finalLog = DecodeLog()
            try MeetingTranscriber.run(
                directory: finalDir,
                detector: IndexedSpeechDetector(speechRanges: [span1, span2]),
                model: CoherePin.transcriptModel,
                modelIdentity: cachedIdentity,
                initialETA: 0.25,
                initialLanguage: "und",
                cohereProfile: .finalV1,
                recognize: makeCountingRecognizer(log: finalLog)
            )
            #expect(finalLog.counts == [joinedSamples.count])
            let finalTranscript = try Self.readTranscript(finalDir)
            #expect(finalTranscript.items.first?.startMs == 100)
        }

        // 2. Mismatched identities (backend, architecture, runtime replacement, or checkpoint-only)
        //    must invalidate the cached component spans and force fresh decoding.
        let mismatchedIdentities: [(label: String, identity: String)] = [
            ("backend-cpu-vs-metal", CoherePin.cacheModelIdentity(runtimeIdentity: runtimeA, architecture: "arm64", backend: "cpu")),
            ("arch-x86_64-vs-arm64", CoherePin.cacheModelIdentity(runtimeIdentity: runtimeA, architecture: "x86_64", backend: "metal")),
            ("runtime-replaced", CoherePin.cacheModelIdentity(runtimeIdentity: runtimeB, architecture: "arm64", backend: "metal")),
            ("checkpoint-only", CoherePin.transcriptModel)
        ]

        for (label, identity) in mismatchedIdentities {
            let vadDir = try Self.makeRecordedWAVMeeting(root: root, audioURL: wavURL, frameCount: 96_000)
            try seedComponentCache(in: vadDir)
            let vadLog = DecodeLog()
            try MeetingTranscriber.run(
                directory: vadDir,
                detector: IndexedSpeechDetector(speechRanges: [span1, span2]),
                model: CoherePin.transcriptModel,
                modelIdentity: identity,
                initialETA: 0.25,
                initialLanguage: "und",
                cohereProfile: .vadFinalV1,
                recognize: makeCountingRecognizer(log: vadLog)
            )
            #expect(vadLog.counts == [seg0Samples.count, seg1Samples.count], "Expected fresh component decodes for \(label) in vadFinalV1")
            let vadTranscript = try Self.readTranscript(vadDir)
            #expect(vadTranscript.items.first?.startMs == 140, "Expected fresh timestamps for \(label) in vadFinalV1")

            let finalDir = try Self.makeRecordedWAVMeeting(root: root, audioURL: wavURL, frameCount: 96_000)
            try seedComponentCache(in: finalDir)
            let finalLog = DecodeLog()
            try MeetingTranscriber.run(
                directory: finalDir,
                detector: IndexedSpeechDetector(speechRanges: [span1, span2]),
                model: CoherePin.transcriptModel,
                modelIdentity: identity,
                initialETA: 0.25,
                initialLanguage: "und",
                cohereProfile: .finalV1,
                recognize: makeCountingRecognizer(log: finalLog)
            )
            #expect(finalLog.counts == [joinedSamples.count, seg0Samples.count, seg1Samples.count], "Expected fresh joined + component decodes for \(label) in finalV1")
            let finalTranscript = try Self.readTranscript(finalDir)
            #expect(finalTranscript.items.first?.startMs == 140, "Expected fresh timestamps for \(label) in finalV1")
        }
    }

    @Test func nativeItalianGoldenParityWhenLocalRuntimeAndWeightsProvided() throws {
        let env = ProcessInfo.processInfo.environment
        guard let runtimePath = env["CASSINI_TEST_COHERE_FINAL_RUNTIME"],
              let modelPath = env["CASSINI_TEST_COHERE_FINAL_MODEL"],
              let vadPath = env["CASSINI_TEST_COHERE_FINAL_VAD"] else {
            return
        }

        let dir = try Self.fixtureDirectory()
        let golden = try JSONDecoder().decode(ItalianGoldenFixture.self, from: Data(contentsOf: dir.appendingPathComponent("italian-final.json")))
        let audioURL = dir.appendingPathComponent("italian.wav")
        #expect(try Self.sha256(audioURL) == golden.wavSha256)

        let vadDir = URL(fileURLWithPath: vadPath)
        #expect(try Self.sha256(vadDir.appendingPathComponent("silero_vad.onnx")) == golden.vadSha256)

        let assets = try CohereAssets.standalone(runtime: URL(fileURLWithPath: runtimePath), model: URL(fileURLWithPath: modelPath))
        let vadAssets = try VADAssets.pinned(directory: vadDir)
        let detector = try SpeechDetector(assets: vadAssets)
        let useMetal = env["CASSINI_TEST_COHERE_CPU"] == "1" ? false : CohereEngine.defaultUseMetal
        let engine = try CohereEngine(assets: assets, useMetal: useMetal)

        // Verify VAD spans + grouping match golden segments before running full transcriber.
        let segmented = try SegmentedAudio(url: audioURL, detector: detector)
        let grouped = CohereFinalPolicy.groups(spans: segmented.segments, kept: [0..<segmented.sampleCount])
        let plannedSegments = grouped.compactMap { parts -> ItalianGoldenFixture.SegmentEntry? in
            guard let first = parts.first, let last = parts.last else { return nil }
            if parts.count > 1 {
                return ItalianGoldenFixture.SegmentEntry(startSample: first.startSample, endSample: last.endSample, reason: CohereFinalPolicy.contextReason)
            }
            return ItalianGoldenFixture.SegmentEntry(startSample: first.startSample, endSample: last.endSample, reason: first.reason)
        }
        #expect(plannedSegments == golden.segments)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cohere-italian-golden-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        func peakRSSBytes() -> Int64 {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            return Int64(usage.ru_maxrss)
        }

        for profile in [CohereFinalProfile.vadFinalV1, .finalV1] {
            let meetingDir = try Self.makeRecordedWAVMeeting(root: root, audioURL: audioURL, frameCount: segmented.sampleCount)
            let t0 = ProcessInfo.processInfo.systemUptime
            try MeetingTranscriber.run(
                directory: meetingDir,
                detector: detector,
                model: CoherePin.transcriptModel,
                modelIdentity: engine.cacheModelIdentity,
                initialETA: 0.25,
                initialLanguage: "und",
                cohereProfile: profile,
                recognize: { try engine.transcribe(samples: $0) }
            )
            let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - t0) * 1000)
            let transcript = try Self.readTranscript(meetingDir)
            #expect(try Self.readRecognitionProfile(meetingDir) == profile.rawValue)

            // Recorded media track "source" is attributed to "track-source" on Mac (GNOME fixture names the single source track "source").
            #expect(transcript.items.allSatisfy { $0.speaker == "track-source" })
            let normalizedItems = transcript.items.map {
                LibraryTranscriptItem(speaker: $0.speaker == "track-source" ? "source" : $0.speaker, startMs: $0.startMs, endMs: $0.endMs, text: $0.text)
            }
            fputs("[cohere-golden] profile=\(profile.rawValue) metal=\(engine.usesMetal) threads=\(engine.threads) elapsedMs=\(elapsedMs) peakRssBytes=\(peakRSSBytes()) lang=\(transcript.language) words=\(normalizedItems.count)\n", stderr)

            if profile == .finalV1 {
                #expect(transcript.language == golden.transcript.language)
                #expect(normalizedItems == golden.transcript.items)
            } else {
                #expect(transcript.language == "it")
                #expect(!normalizedItems.isEmpty)
            }
        }
    }
}
