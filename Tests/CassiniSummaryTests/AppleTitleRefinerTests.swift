// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
import CassiniLibrary
@testable import CassiniSummary

@Suite struct AppleTitleRefinerTests {
    typealias Model = AppleTitleRefiner.Model
    private static let draft = "Solar panels"
    private static let refined = "Solar panels installation"
    private static let transcript = #"{"language":"en","items":[{"speaker":"a","startMs":0,"endMs":100,"text":"Hello welcome. Solar panels installation. Solar panels installation. Project update and next steps."}]}"#

    private struct Meeting: Sendable {
        let id = UUID(uuidString: "9037a57c-c501-44e6-8f1a-56f4c9317695")!
        let folder: URL
        var sidecar: URL { folder.appendingPathComponent("transcript.json") }

        init(user: Bool = false) throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            folder = root.appendingPathComponent("Recording-" + id.uuidString.lowercased())
            let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: repo.appendingPathComponent("browser-protocol/conformance/native-session"), to: folder)
            let session = folder.appendingPathComponent("session.json")
            var capture = try JSONSerialization.jsonObject(with: Data(contentsOf: session)) as! [String: Any]
            capture["title"] = ""
            try JSONSerialization.data(withJSONObject: capture).write(to: session)
            try Data(transcript.utf8).write(to: sidecar)
            try MeetingMetadataWriter(directory: folder, id: id).transaction {
                $0["title"] = draft
                $0["titleSource"] = user ? "user" : "meeting-window"
                $0["titleGeneration"] = "instant"
                $0["transcript"] = ["status": "done", "reference": ["kind": "sidecar", "file": "transcript.json", "format": "cassini.words.v1"]]
            }
        }

        func cleanup() { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        func read() throws -> LibraryMeeting { try #require(LibraryScanner().meeting(at: folder)) }
        func run(_ model: Model) async {
            _ = await AppleTitleRefiner.refine(folder: folder, id: id, model: model)
        }
    }

    @Test func available() async throws {
        let f = try Meeting()
        defer { f.cleanup() }
        await f.run(Model(availability: .available, supports: { $0.identifier == "en" }) { excerpt, language in
            #expect(language == "en")
            #expect(excerpt.contains("installation"))
            return Self.refined
        })
        let result = try f.read()
        #expect(result.title == Self.refined)
        #expect(result.titleGeneration == .refined)
    }

    @Test func unavailableUnsupportedLanguageAndUserOwnership() async throws {
        for user in [false, true] {
            let f = try Meeting(user: user)
            defer { f.cleanup() }
            let revision = try f.read().metadataRevision
            for state: AppleTitleRefiner.Availability in [.disabled, .unsupported, .notReady, .unavailable, .available] {
                await f.run(Model(availability: state, supports: { _ in
                    #expect(state == .available && !user)
                    return user
                }) { _, _ in
                    Issue.record("Ineligible request reached generation")
                    return Self.refined
                })
            }
            #expect(try f.read().metadataRevision == revision)
        }
    }

    @Test func weakRefusedOrFailed() async throws {
        let f = try Meeting()
        defer { f.cleanup() }
        let revision = try f.read().metadataRevision
        for reply in ["", "Project update", "Next steps", "Hello welcome", "Solar update",
                      "Lunar panels installation", "Sorry, I cannot title Solar panels", "Solar panels\nNext steps"] {
            await f.run(Model(availability: .available, supports: { _ in true }) { _, _ in reply })
        }
        enum Failure: Error { case refusal, inference }
        for error in [Failure.refusal, Failure.inference] {
            await f.run(Model(availability: .available, supports: { _ in true }) { _, _ in throw error })
        }
        #expect(try f.read().title == Self.draft)
        #expect(try f.read().metadataRevision == revision)
    }

    @Test func staleCancelledRenamedAndDeleted() async throws {
        let f = try Meeting()
        defer { f.cleanup() }
        let task = Task {
            await f.run(Model(availability: .available, supports: { _ in true }) { _, _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return Self.refined
            })
        }
        await task.value
        #expect(try f.read().title == Self.draft)
        await f.run(Model(availability: .available, supports: { _ in true }) { _, _ in
            try Data((Self.transcript + " ").utf8).write(to: f.sidecar, options: .atomic)
            return Self.refined
        })
        #expect(try f.read().title == Self.draft)
        await f.run(Model(availability: .available, supports: { _ in true }) { _, _ in
            try MeetingRename.apply("Personal", to: f.read())
            return Self.refined
        })
        #expect(try f.read().title == "Personal")

        let deleted = try Meeting()
        defer { deleted.cleanup() }
        await deleted.run(Model(availability: .available, supports: { _ in true }) { _, _ in
            try FileManager.default.removeItem(at: deleted.folder)
            return Self.refined
        })
        #expect(!FileManager.default.fileExists(atPath: deleted.folder.path))
    }

    @Test func scalarBudgetAndSpeakerFiltering() {
        let items: [LibraryTranscriptItem] = [
            .init(speaker: "hidden", startMs: 0, endMs: 1, text: "hidden"),
            .init(speaker: "a", startMs: 1, endMs: 1, text: "silent"),
            .init(speaker: "a", startMs: 1, endMs: 2, text: String(repeating: "e\u{301}", count: 100_000))
        ]
        let excerpt = AppleTitleRefiner.excerpt(items, excluding: ["hidden"])
        #expect(excerpt.unicodeScalars.count == 1200)
        #expect(excerpt == String(repeating: "e\u{301}", count: 600))
    }
}
