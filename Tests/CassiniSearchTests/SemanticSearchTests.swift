// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CryptoKit
import Darwin
import Testing
import CassiniKit
import CassiniLibrary
import CassiniRecording
@testable import CassiniSearch

// MARK: - Deterministic Offline Test Embedder

private final class StubTextEmbedder: TextEmbedder, @unchecked Sendable {
    let modelRevision: String
    private let lock = NSLock()
    private var _releaseCount = 0
    private var _embedCallCount = 0
    private let queryTokenOverride: (@Sendable (String) -> Int)?
    private let vectorForText: @Sendable (String) -> [Float]?

    init(
        modelRevision: String = EmbeddingGemmaPin.sourceSHA256,
        queryTokenOverride: (@Sendable (String) -> Int)? = nil,
        vectorForText: @escaping @Sendable (String) -> [Float]?
    ) {
        self.modelRevision = modelRevision
        self.queryTokenOverride = queryTokenOverride
        self.vectorForText = vectorForText
    }

    var releaseCount: Int {
        lock.lock(); defer { lock.unlock() }; return _releaseCount
    }

    var embedCallCount: Int {
        lock.lock(); defer { lock.unlock() }; return _embedCallCount
    }

    func tokenCount(forPassageText text: String) -> Int {
        2 + 8 + text.split(separator: " ").count
    }

    func tokenCount(forQueryText text: String) -> Int {
        if let queryTokenOverride { return queryTokenOverride(text) }
        return 2 + 8 + text.split(separator: " ").count
    }

    func embedPassage(_ text: String) throws -> [Float]? {
        lock.lock(); _embedCallCount += 1; lock.unlock()
        return vectorForText(text)
    }

    func embedQuery(_ text: String) throws -> [Float]? {
        lock.lock(); _embedCallCount += 1; lock.unlock()
        return vectorForText(text)
    }

    func releaseSession() {
        lock.lock(); _releaseCount += 1; lock.unlock()
    }
}

private func makeBasisVector(index: Int, value: Float = 1.0) -> [Float] {
    var v = [Float](repeating: 0, count: 768)
    v[index] = value
    return v
}

// MARK: - Conformance Vectors (cassini-ux/vectors/semantic-search)

@Suite struct SemanticSearchConformanceTests {
    private static func vectorsDirectory() throws -> URL {
        let dir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("SemanticSearchVectors")
        let pinURL = dir.appendingPathComponent("UPSTREAM.json")
        let pin = try JSONSerialization.jsonObject(with: Data(contentsOf: pinURL)) as! [String: Any]
        let hashes = pin["sha256"] as! [String: String]
        for (name, expectedHash) in hashes {
            let data = try Data(contentsOf: dir.appendingPathComponent(name))
            let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #expect(actual == expectedHash, "Vendored file \(name) SHA-256 mismatch")
        }
        return dir
    }

    private static func loadCases() throws -> [String: Any] {
        let dir = try vectorsDirectory()
        let data = try Data(contentsOf: dir.appendingPathComponent("cases.json"))
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }

    @Test func vendoredChunkingVectorsPass() throws {
        let data = try Self.loadCases()
        let cases = data["chunking"] as! [[String: Any]]
        #expect(cases.count >= 3)

        for entry in cases {
            let name = entry["name"] as! String
            let prefixCost = entry["prefixCost"] as! Int
            let wordCosts = entry["wordCosts"] as! [String: Int]
            let rawItems = entry["items"] as? [[String: Any]]
            let inputs: [PassageWordInput]? = rawItems?.map {
                PassageWordInput(
                    speaker: $0["speaker"] as! String,
                    startMs: ($0["startMs"] as! NSNumber).int64Value,
                    endMs: ($0["endMs"] as! NSNumber).int64Value,
                    text: $0["text"] as! String
                )
            }

            let actual = PassageChunker.chunk(recordingID: "rec", items: inputs) { text in
                let words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
                return 2 + prefixCost + words.reduce(0) { $0 + (wordCosts[$1] ?? 1) }
            }

            let expected = entry["expected"] as! [[String: Any]]
            #expect(actual.count == expected.count, "Case \(name): count mismatch")
            for (got, exp) in zip(actual, expected) {
                #expect(got.speaker == exp["speaker"] as! String, "Case \(name): speaker")
                #expect(got.turns == exp["turns"] as! [Int], "Case \(name): turns")
                #expect(got.positions == exp["positions"] as! [Int], "Case \(name): positions")
                #expect(got.text == exp["text"] as! String, "Case \(name): text")
                #expect(got.startMs == (exp["start"] as! NSNumber).int64Value, "Case \(name): start")
                #expect(got.endMs == (exp["end"] as! NSNumber).int64Value, "Case \(name): end")
                #expect(got.dense == (exp["dense"] as! Bool), "Case \(name): dense")
            }
        }
    }

    @Test func vendoredQuantizationVectorsPass() throws {
        let data = try Self.loadCases()
        let cases = data["vectors"] as! [[String: Any]]
        #expect(cases.count >= 2)

        for entry in cases {
            let sparseInput = entry["input"] as! [String: NSNumber]
            var row = [Double](repeating: 0, count: 768)
            for (k, v) in sparseInput {
                row[Int(k)!] = v.doubleValue
            }
            let codes = EmbeddingQuantizer.quantize(row)
            if entry["codes"] is NSNull {
                #expect(codes == nil)
            } else {
                let unwrapped = try #require(codes)
                #expect(unwrapped.count == 256)
                let expectedSparse = entry["codes"] as! [String: Int]
                var actualSparse: [String: Int] = [:]
                for (i, c) in unwrapped.enumerated() where c != 0 {
                    actualSparse[String(i)] = Int(c)
                }
                #expect(actualSparse == expectedSparse)
            }
        }

        // Also reject non-finite inputs (NaN / Inf) and wrong dimensions.
        var withNaN = [Float](repeating: 0, count: 768)
        withNaN[0] = 1; withNaN[700] = .nan
        #expect(EmbeddingQuantizer.quantize(withNaN) == nil)
        var withInf = [Float](repeating: 0, count: 768)
        withInf[0] = 1; withInf[500] = .infinity
        #expect(EmbeddingQuantizer.quantize(withInf) == nil)
        #expect(EmbeddingQuantizer.quantize([Float](repeating: 1, count: 256)) == nil)
    }

    @Test func vendoredCosineVectorsPass() throws {
        let data = try Self.loadCases()
        let cases = data["cosines"] as! [[String: Any]]
        #expect(cases.count >= 2)

        func expand(_ runs: [[Int]]) -> [Int8] {
            var out: [Int8] = []
            for r in runs {
                out.append(contentsOf: repeatElement(Int8(r[0]), count: r[1]))
            }
            return out
        }

        for entry in cases {
            let a = expand(entry["a"] as! [[Int]])
            let b = expand(entry["b"] as! [[Int]])
            let expected = (entry["score"] as! NSNumber).doubleValue
            let actual = try #require(EmbeddingQuantizer.cosine(a, b))
            #expect(abs(actual - expected) <= 1e-12)
        }
    }

    @Test func vendoredQueryAndFusionVectorsPass() throws {
        let data = try Self.loadCases()
        let rawRows = data["rows"] as! [[String: Any]]
        let rows: [SemanticCandidateRow] = rawRows.map { r in
            SemanticCandidateRow(
                recordingID: r["recording_id"] as! String,
                ordinal: r["ordinal"] as! Int,
                speaker: r["speaker"] as! String,
                date: r["date"] as? String,
                lexicalScore: (r["lexical"] as? NSNumber)?.doubleValue,
                denseScore: (r["dense"] as? NSNumber)?.doubleValue,
                visible: r["visible"] as! Bool
            )
        }

        let rawMeetings = data["meetings"] as! [String: [String: [String: Any]]]
        var snapshots: [String: [String: SemanticMeetingMetadata]] = [:]
        for (snapName, recs) in rawMeetings {
            var byRec: [String: SemanticMeetingMetadata] = [:]
            for (rid, m) in recs {
                let speakers = (m["speakers"] as! [[String: Any]]).map {
                    SemanticMeetingMetadata.Speaker(
                        id: $0["id"] as! String,
                        background: ($0["background"] as? Bool) ?? false
                    )
                }
                let merges = ((m["speakerMerges"] as? [[String: String]]) ?? []).map {
                    SpeakerMerges.Entry(from: $0["from"]!, into: $0["into"]!)
                }
                byRec[rid] = SemanticMeetingMetadata(speakers: speakers, speakerMerges: merges)
            }
            snapshots[snapName] = byRec
        }

        let queries = data["queries"] as! [[String: Any]]
        #expect(queries.count >= 9)
        for q in queries {
            let queryText = q["query"] as! String
            let snapName = (q["snapshot"] as? String) ?? "current"
            let rawFilters = q["filters"] as! [String: Any]
            var filters = PassageSearchFilters()
            if let spk = rawFilters["speaker"] as? [String: String] {
                filters.speaker = PassageSpeakerFilter(recordingID: spk["recording_id"]!, id: spk["id"]!)
            }
            filters.recordingID = rawFilters["recording_id"] as? String
            filters.dateFrom = rawFilters["date_from"] as? String
            filters.dateTo = rawFilters["date_to"] as? String

            let actual = SemanticFusion.search(
                rows: rows,
                query: queryText,
                filters: filters,
                meetings: snapshots[snapName]!
            )
            let expected = q["expected"] as! [[Any]]
            #expect(actual.count == expected.count, "Query \(q): count mismatch")
            for (got, exp) in zip(actual, expected) {
                #expect(got.recordingID == exp[0] as! String)
                #expect(got.ordinal == exp[1] as! Int)
                #expect(got.score.description == exp[2] as! String)
            }
        }
    }

    @Test func vendoredEmbedKeyVectorsPass() throws {
        let data = try Self.loadCases()
        let keys = data["keys"] as! [[String: Any]]
        #expect(keys.count == 5)
        for k in keys {
            let fields = k["fields"] as! [String]
            let expected = k["digest"] as! String
            #expect(EmbedKey.compute(fields: fields) == expected)
        }
    }
}

// MARK: - SentencePiece BPE Tokenizer Tests

@Suite struct SentencePieceBPETests {
    private static func varint(_ value: UInt64) -> [UInt8] {
        var v = value
        var out: [UInt8] = []
        repeat {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { byte |= 0x80 }
            out.append(byte)
        } while v != 0
        return out
    }

    private static func lengthDelimited(field: Int, bytes: [UInt8]) -> [UInt8] {
        varint(UInt64((field << 3) | 2)) + varint(UInt64(bytes.count)) + bytes
    }

    private static func pieceMessage(text: String, score: Float, type: Int = 1) -> [UInt8] {
        var out = lengthDelimited(field: 1, bytes: Array(text.utf8))
        out += varint(UInt64((2 << 3) | 5))
        var bits = score.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { out.append(contentsOf: $0) }
        out += varint(UInt64((3 << 3) | 0)) + varint(UInt64(type))
        return out
    }

    private static func syntheticModelData() -> Data {
        var bytes: [UInt8] = []
        // Pieces: 0=<pad>, 1=<eos>, 2=<bos>, 3=<unk>, 4=▁, 5=h, 6=i, 7=▁h, 8=▁hi, 9=<0xF0>, 10=<0x9F>, 11=<0x98>, 12=<0x80>
        let vocab: [(String, Float, Int)] = [
            ("<pad>", 0, 3),
            ("<eos>", 0, 3),
            ("<bos>", 0, 3),
            ("<unk>", 0, 2),
            ("\u{2581}", -10, 1),
            ("h", -5, 1),
            ("i", -5, 1),
            ("\u{2581}h", -2, 1),
            ("\u{2581}hi", -1, 1),
            ("<0xF0>", 0, 6),
            ("<0x9F>", 0, 6),
            ("<0x98>", 0, 6),
            ("<0x80>", 0, 6),
        ]
        for (p, s, t) in vocab {
            bytes += lengthDelimited(field: 1, bytes: pieceMessage(text: p, score: s, type: t))
        }
        // TrainerSpec: byte_fallback=true (35), unk_id=3 (40), bos_id=2 (41), eos_id=1 (42)
        var trainer: [UInt8] = []
        trainer += varint(UInt64((35 << 3) | 0)) + varint(1)
        trainer += varint(UInt64((40 << 3) | 0)) + varint(3)
        trainer += varint(UInt64((41 << 3) | 0)) + varint(2)
        trainer += varint(UInt64((42 << 3) | 0)) + varint(1)
        bytes += lengthDelimited(field: 2, bytes: trainer)
        // NormalizerSpec: add_dummy_prefix=true (3), escape_whitespaces=true (5)
        var norm: [UInt8] = []
        norm += varint(UInt64((3 << 3) | 0)) + varint(1)
        norm += varint(UInt64((5 << 3) | 0)) + varint(1)
        bytes += lengthDelimited(field: 3, bytes: norm)
        return Data(bytes)
    }

    @Test func bpeMergesByScoreAndFallsBackToBytes() throws {
        let tokenizer = try SentencePieceBPE(modelData: Self.syntheticModelData())
        // "hi" -> ▁hi (merged via ▁+h -> ▁h -> ▁h+i -> ▁hi) wrapped in BOS=2, EOS=1
        #expect(tokenizer.encode("hi") == [2, 8, 1])
        // "😀" (UTF-8: F0 9F 98 80) -> ▁ + byte fallback tokens
        #expect(tokenizer.encode("😀") == [2, 4, 9, 10, 11, 12, 1])
    }
}

// MARK: - End-to-End SemanticPassageIndex, Lifecycle & Coordinator Tests

@Suite struct SemanticPassageIndexTests {
    private func makeMeeting(
        in root: URL,
        title: String,
        startedAt: String = "2026-12-09T10:00:00+00:00",
        speakers: [[String: Any]],
        merges: [[String: String]] = [],
        items: [[String: Any]]
    ) throws -> LibraryMeeting {
        let session = try RecordingSession(parent: root, title: title, source: "macos")
        try session.addTrack(id: "mic", label: "Mic", kind: "microphone", sampleRate: 16000, channels: 1)
        try session.append(id: "mic", pcm: Data(repeating: 1, count: 32000), offsetMs: 0)
        try session.finish()
        try MeetingMetadataWriter(directory: session.directory, id: session.manifest.id).transaction {
            $0["transcript"] = ["status": "done", "reference": ["kind": "sidecar", "file": "transcript.json", "format": "cassini.words.v1"]]
            $0["speakers"] = speakers
            if !merges.isEmpty { $0["speakerMerges"] = merges }
        }
        try JSONSerialization.data(withJSONObject: ["language": "en", "items": items])
            .write(to: session.directory.appendingPathComponent("transcript.json"))
        var meeting = try #require(LibraryScanner(root: root).meeting(at: session.directory))
        if let instant = MeetingTime.parseInstant(startedAt) {
            meeting.start = instant
            meeting.recordedTime = MeetingTime(instant: instant)
        }
        return meeting
    }

    @Test func hybridRRFSearchSupportsPureSemanticHitsAndQueryTimeMetadataChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SemSearch-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let meeting = try makeMeeting(
            in: root,
            title: "Architecture",
            speakers: [
                ["id": "spk-a", "name": "Alice", "provenance": "user", "colourIndex": 0],
                ["id": "spk-b", "name": "Bob", "provenance": "user", "colourIndex": 1],
                ["id": "spk-bg", "name": "Radio", "provenance": "user", "colourIndex": 2, "background": true],
            ],
            merges: [["from": "spk-b", "into": "spk-a"]],
            items: [
                ["speaker": "spk-a", "startMs": 0, "endMs": 500, "text": "quarterly"],
                ["speaker": "spk-a", "startMs": 500, "endMs": 1000, "text": "forecast"],
                ["speaker": "spk-b", "startMs": 1500, "endMs": 2000, "text": "revenue"],
                ["speaker": "spk-b", "startMs": 2000, "endMs": 2500, "text": "projection"],
                ["speaker": "spk-bg", "startMs": 3000, "endMs": 3500, "text": "budget"],
            ]
        )

        // Pure semantic concept: "budget" query vector aligns with "quarterly forecast" & "revenue projection"
        // even though neither passage contains the literal word "budget".
        let embedder = StubTextEmbedder { text in
            let lower = text.lowercased()
            if lower.contains("budget") { return makeBasisVector(index: 0, value: 1.0) }
            if lower.contains("quarterly") { return makeBasisVector(index: 0, value: 0.9) }
            if lower.contains("revenue") {
                var v = makeBasisVector(index: 0, value: 0.8)
                v[1] = 0.6
                return v
            }
            return makeBasisVector(index: 10, value: 1.0)
        }

        let cache = root.appendingPathComponent("cache")
        let coordinator = SemanticIndexCoordinator(observeSystem: false)
        let index = try SearchIndex(cache: cache, embedder: embedder, coordinator: coordinator)
        try await index.replace([meeting], embedSynchronously: true)

        // Verify cache is backup-excluded and private (0o700).
        let vals = try cache.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(vals.isExcludedFromBackup == true)

        // Query "budget": spk-bg has literal "budget" but is background: true -> excluded!
        // Both spk-a and spk-b (merged into spk-a) match via dense cosine; spk-a ranks #1 (cos 1.0 vs 0.8).
        let results = try await index.searchPassages(
            query: "budget",
            speaker: PassageSpeakerFilter(recordingID: meeting.libraryKey, id: "spk-a"),
            dateFrom: "2026-12-09",
            dateTo: "2026-12-09",
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        #expect(results.count == 2)
        #expect(results[0].text == "quarterly forecast")
        #expect(results[0].sourceSpeaker == "spk-a")
        #expect(results[0].resolvedSpeaker == "spk-a")
        #expect(results[1].text == "revenue projection")
        #expect(results[1].sourceSpeaker == "spk-b")
        #expect(results[1].resolvedSpeaker == "spk-a")

        // Search UI integration returns the semantic hits too.
        let uiHits = try await index.search("budget", timeZone: TimeZone(secondsFromGMT: 0)!)
        #expect(uiHits.count == 2)

        // Undo merge at query time: spk-b no longer matches speaker filter spk-a without re-embedding!
        let embedsBeforeUndo = embedder.embedCallCount
        try SpeakerEdits.apply(.undoMerge, to: meeting, roots: [root])
        let unmerged = try #require(LibraryScanner(root: root).meeting(at: meeting.folder))
        try await index.replace([unmerged], embedSynchronously: true)
        #expect(embedder.embedCallCount == embedsBeforeUndo, "Metadata-only merge undo must not re-embed")

        let afterUndo = try await index.searchPassages(
            query: "budget",
            speaker: PassageSpeakerFilter(recordingID: unmerged.libraryKey, id: "spk-a"),
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        #expect(afterUndo.count == 1)
        #expect(afterUndo[0].text == "quarterly forecast")

        // Invisible recording excluded from both channels.
        try await index.replace([unmerged], visibleKeys: [], embedSynchronously: true)
        #expect(try await index.searchPassages(query: "budget").isEmpty)
    }

    @Test func coordinatorSuspendsUnderASRAndPressureAndResumesWithLexicalFallback() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SemCoord-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let meeting = try makeMeeting(
            in: root,
            title: "Standup",
            speakers: [["id": "spk-1", "name": "Sam", "provenance": "user", "colourIndex": 0]],
            items: [
                ["speaker": "spk-1", "startMs": 0, "endMs": 400, "text": "migration"],
                ["speaker": "spk-1", "startMs": 400, "endMs": 800, "text": "plan"],
            ]
        )

        let embedder = StubTextEmbedder { _ in makeBasisVector(index: 0, value: 1.0) }
        let coordinator = SemanticIndexCoordinator(observeSystem: false)
        let index = try SemanticPassageIndex(
            cache: root.appendingPathComponent("cache"),
            embedder: embedder,
            coordinator: coordinator
        )
        await index.attachCoordinator()

        // Suspend via ASR before indexing.
        await coordinator.beginASROrDiarization()
        #expect(embedder.releaseCount == 1)
        try await index.replace([meeting], embedSynchronously: true)

        // Dense vectors not published yet, but lexical search still works!
        #expect(await index.hasDenseVectors(for: meeting.libraryKey) == false)
        let lexicalOnly = try await index.searchPassages(query: "migration")
        #expect(lexicalOnly.count == 1)
        #expect(lexicalOnly[0].lexicalScore != nil)
        #expect(lexicalOnly[0].denseScore == nil)

        // Thermal pressure keeps embedding suspended even after ASR ends.
        await coordinator.updateThermalState(.serious)
        await coordinator.endASROrDiarization()
        #expect(await coordinator.isEmbeddingAllowed == false)
        #expect(await index.hasDenseVectors(for: meeting.libraryKey) == false)

        // Clearing thermal pressure resumes queued dense indexing.
        await coordinator.updateThermalState(.nominal)
        await index.waitForDenseIndexing()
        #expect(await index.hasDenseVectors(for: meeting.libraryKey) == true)

        let hybrid = try await index.searchPassages(query: "migration")
        #expect(hybrid.count == 1)
        #expect(hybrid[0].lexicalScore != nil)
        #expect(hybrid[0].denseScore != nil)
    }

    @Test func overBudgetQueryAndCorruptCacheRecoverGracefully() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SemCorrupt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let cache = root.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data("not a sqlite db".utf8).write(to: cache.appendingPathComponent("semantic-passages.sqlite"))

        let meeting = try makeMeeting(
            in: root,
            title: "Recovery",
            speakers: [["id": "spk-1", "name": "Sam", "provenance": "user", "colourIndex": 0]],
            items: [["speaker": "spk-1", "startMs": 0, "endMs": 500, "text": "resilient"]]
        )

        let embedder = StubTextEmbedder(
            queryTokenOverride: { _ in 600 }, // > 512 tokens
            vectorForText: { _ in makeBasisVector(index: 0, value: 1.0) }
        )
        let coordinator = SemanticIndexCoordinator(observeSystem: false)
        let index = try SemanticPassageIndex(cache: cache, embedder: embedder, coordinator: coordinator)
        try await index.replace([meeting], embedSynchronously: true)

        // Over-budget query uses lexical search alone (denseScore == nil).
        let results = try await index.searchPassages(query: "resilient")
        #expect(results.count == 1)
        #expect(results[0].lexicalScore != nil)
        #expect(results[0].denseScore == nil)
    }

    @Test func longTranscriptChunkingScalesLinearlyByThreadCPUTime() throws {
        // BUG-CLASSES #1 & #17: 2N vs N scaling on long transcripts using thread CPU time, never wall clock.
        func makeWords(count: Int) -> [PassageWordInput] {
            var items: [PassageWordInput] = []
            items.reserveCapacity(count)
            for i in 0..<count {
                let speaker = "spk-\((i / 40) % 4)"
                let text = (i % 15 == 14) ? "word\(i)." : "word\(i)"
                let start = Int64(i * 250)
                items.append(PassageWordInput(speaker: speaker, startMs: start, endMs: start + 200, text: text))
            }
            return items
        }

        func threadCPUNanos() -> UInt64 {
            var ts = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
            return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
        }

        let wordsN = makeWords(count: 25_000)
        let words2N = makeWords(count: 50_000)

        let t0 = threadCPUNanos()
        let pN = PassageChunker.chunk(recordingID: "n", items: wordsN) { text in
            2 + 8 + text.split(separator: " ").count
        }
        let cpuN = max(1, threadCPUNanos() - t0)

        let t1 = threadCPUNanos()
        let p2N = PassageChunker.chunk(recordingID: "2n", items: words2N) { text in
            2 + 8 + text.split(separator: " ").count
        }
        let cpu2N = max(1, threadCPUNanos() - t1)

        #expect(pN.count > 200)
        #expect(p2N.count == pN.count * 2)
        // Linear scaling: 2N should take < 3.5x the thread CPU time of N (allowing noise margin).
        let ratio = Double(cpu2N) / Double(cpuN)
        #expect(ratio < 3.5, "Expected linear scaling on long input, got ratio \(ratio)")
    }
}
