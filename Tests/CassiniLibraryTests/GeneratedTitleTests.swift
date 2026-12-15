// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CassiniLibrary

@Suite struct GeneratedTitleTests {
    private func word(_ text: String, _ speaker: String = "a") -> LibraryTranscriptItem {
        .init(speaker: speaker, startMs: 0, endMs: 100, text: text)
    }

    @Test func recurringTopics() {
        let english = word("I think we should, I think we should. Solar Panels launch. solar panels launch. Battery storage. Battery storage.")
        #expect(RecurringTopic.draft(items: [english], day: nil) == "Solar Panels · Battery storage")
        let italian = word("Allora cioè sì, allora cioè sì, parliamo dell’energia solare e l'energia solare.")
        #expect(RecurringTopic.draft(items: [italian], day: nil) == "energia solare")
        let labelled = word("12:45 Alex Smith: blue\n12:46 Alex Smith: bird\nblue\nbird")
        #expect(RecurringTopic.draft(items: [labelled], day: nil) == nil)
        #expect(RecurringTopic.draft(items: [word("AI safety. ai safety. AI SAFETY.")], day: nil) == "AI safety")
        #expect(RecurringTopic.draft(items: [word("co-op plan. CO-OP plan.")], day: nil) == "co-op plan")
        let boundary = [word("Solar"), word("panels", "b"), word("Solar"), word("panels", "b")]
        #expect(RecurringTopic.draft(items: boundary, day: nil) == nil)
        #expect(RecurringTopic.draft(items: [english], excluding: ["a"], day: "2026-12-15") == "2026-12-15")
        #expect(RecurringTopic.draft(items: [word("I don't think. I don't think. Hello!")],
                                     room: "  Blue   Room ", day: "2026-12-15") == "Blue Room · 2026-12-15")
    }

    @Test func longInput() {
        let items = Array(repeating: word("yeah okay Stripe Billing."), count: 25_000)
        #expect(RecurringTopic.draft(items: items, day: nil) == "Stripe Billing")
    }

    @Test func draftRefinementAndConcurrentRename() throws {
        let f = try Fixture()
        try f.editCapture { $0["title"] = "" }
        try f.metadata {
            $0["title"] = NSNull()
            $0["titleSource"] = "meeting-window"
            $0["transcript"] = ["status":"done", "reference":["kind":"sidecar", "file":"transcript.json", "format":"cassini.words.v1"]]
        }
        let body = #"{"language":"en","items":[{"speaker":"a","startMs":0,"endMs":100,"text":"Solar panels. Solar panels."}]}"#
        try Data(body.utf8).write(to: f.folder.appendingPathComponent("transcript.json"))
        func read() throws -> LibraryMeeting {
            try #require(LibraryScanner(root: f.root).meeting(at: f.folder))
        }
        try GeneratedTitle.publishDraft(for: read())
        let draft = try read()
        #expect(draft.title == "Solar panels")
        let sidecar = f.folder.appendingPathComponent("transcript.json")
        try Data(body.replacingOccurrences(of: "Solar", with: "Other").utf8).write(to: sidecar)
        try GeneratedTitle.commit("Stale result", stage: .refined, for: draft)
        #expect(try read().title == "Solar panels")
        try Data(body.utf8).write(to: sidecar)
        try GeneratedTitle.commit("Solar panels rollout", stage: .refined, for: draft)
        let refined = try read()
        #expect(refined.title == "Solar panels rollout")
        try MeetingRename.apply("Personal name", to: refined)
        try GeneratedTitle.commit("Late model result", stage: .refined, for: read())
        #expect(try read().title == "Personal name")
        try MeetingRename.apply("", to: read())
        try GeneratedTitle.commit("Late model result", stage: .refined, for: refined)
        #expect(try read().titleIsUntitled)
        let cleared = try read()
        try f.editCapture { $0["title"] = "Restored name" }
        try GeneratedTitle.publishDraft(for: cleared)
        #expect(try read().title == "Restored name")
        let data = try Data(contentsOf: f.folder.appendingPathComponent("meeting.json"))
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["titleGeneration"] == nil)
    }
}
