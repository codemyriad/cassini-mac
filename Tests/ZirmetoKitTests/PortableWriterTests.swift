// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import ZirmetoKit

struct PortableWriterTests {
    private func source() throws -> Data {
        let root = try #require(Bundle.module.url(forResource:"Conformance",withExtension:nil))
        return try Data(contentsOf:root.appendingPathComponent("opus/001-minimal-v1.opus"))
    }
    @Test func retagKeepsAudioAndPublishesAnEmptyReadableBody() throws {
        let input = try source(), original = try ZirmetoReader.read(input)
        let manifest = try #require(original.manifest?.raw)
        let tags = try PortableMeetingTags.make(manifest:manifest,transcript:Data("{\"language\":\"auto\",\"items\":[]}".utf8),wordCount:0)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".opus")
        defer { try? FileManager.default.removeItem(at:url) }
        let digest = try OpusStreamFile.rewrite(input,tags:tags,to:url)
        let output = try ZirmetoReader.read(contentsOf:url)
        #expect(output.state == .ok && output.errors.isEmpty)
        #expect(try output.audioDigest?.get() == digest)
        #expect(try original.audioDigest?.get() == digest)
        #expect(output.defaultTranscript?.load.transcript?.items.isEmpty == true)
        #expect(output.tags?["CASSINI_PAYLOAD_SHA256"] != original.tags?["CASSINI_PAYLOAD_SHA256"])
    }
    @Test func exactLacingAndAudioPageBoundariesFinishCleanly() throws {
        let overhead = try PortableMeetingTags.packet(comments:[.init(name:"X",value:"")]).count
        let tags = try PortableMeetingTags.packet(comments:[.init(name:"X",value:String(repeating:"a",count:65025 - overhead))])
        #expect(tags.count == 65025)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".opus")
        defer { try? FileManager.default.removeItem(at:url) }
        let writer = try OpusPacketWriter(url:url,head:OpusPacketWriter.monoHead(preSkip:312),tags:tags)
        for _ in 0..<50 { try writer.append(Data([0xf8,0xff,0xfe])) }
        try writer.finish(sampleCount:48000 - 312)
        let output = try ZirmetoReader.read(contentsOf:url)
        let digest = try #require(try output.audioDigest?.get())
        #expect(digest.packetCount == 50 && digest.sampleCount == 48000 - 312)
        #expect(output.tags?["X"]?.count == 65025 - overhead)
    }
    @Test func unknownExtensionNumbersSurviveWithoutFloatingPointRounding() throws {
        let value = try JSONParser.parse(Data("{\"x\":{\"other.example\":{\"integer\":9007199254740993,\"huge\":1e999}}}".utf8))
        #expect(try JSONParser.parse(value.encoded()) == value)
        #expect(throws:(any Error).self) { try JSON.number("1,\"injected\":true").encoded() }
        #expect(throws:(any Error).self) { try value.encoded(maximumBytes:10) }
    }
}

extension PortableWriterTests {
    @Test func identityFamiliesAndEdits() throws {
        let directory = try #require(Bundle.module.url(forResource:"Identity",withExtension:nil))
        func fixture(_ name: String) throws -> Data {
            try Data(contentsOf:directory.appendingPathComponent("identity-\(name).opus"))
        }
        let audio = try fixture("zirmeto")
        func rewrite(_ packet: Data) throws -> ZirmetoFile {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:url) }
            _ = try OpusStreamFile.rewrite(audio,tags:packet,to:url)
            return try ZirmetoReader.read(contentsOf:url)
        }
        for variant in ["legacy","zirmeto","edited"] {
            let file = try ZirmetoReader.read(fixture(variant))
            #expect(file.state == .ok)
            let manifest = try #require(file.manifest)
            #expect(manifest.meeting.id == "mtg_" + manifest.integrity.opusAudioSha256)
            #expect(manifest.meeting.createdAtUtc == "2026-11-23T13:37:00Z")
            #expect(manifest.raw["speakers"]?.array?.first?["label"]?.string == "Sam")
            let word = try #require(file.defaultTranscript?.load.transcript?.items.first)
            #expect(word.startMs == 1000 && word.endMs == 4000)
            #expect(word.text == (variant == "edited" ? "Buongiorno, José!" : "Ciao, José!"))
            let set = try PortableMeetingTags.transcripts(own:nil,carried:file)
            let tags = try PortableMeetingTags.make(manifest:manifest.raw,transcripts:set,
                carriedTags:[Comment(name:"ZiRmEtO_future",value:"old"),Comment(name:"cassini_future",value:"old")])
            let result = try rewrite(tags)
            #expect(result.state == .ok)
            #expect(result.tags?["CASSINI_FORMAT"] != nil)
            #expect(result.tags?["CASSINI_FUTURE"] == nil)
            #expect(result.tags?.comments.contains { $0.name.uppercased().hasPrefix("ZIRMETO_") } == false)
            #expect(result.defaultTranscript?.load.transcript?.items.first?.text == word.text)
        }
        let newer = try #require(try ZirmetoReader.read(audio).tags?.comments)
        let older = try #require(try ZirmetoReader.read(fixture("edited")).tags?.comments)
        for comments in [newer + older, older + newer] {
            let preferred = try rewrite(PortableMeetingTags.packet(comments:comments))
            #expect(preferred.manifest?.meeting.title == "Project sync")
            let incomplete = comments.filter { $0.name != "ZIRMETO_TX_MAIN_PAYLOAD_000" }
            let fallback = try rewrite(PortableMeetingTags.packet(comments:incomplete))
            #expect(fallback.manifest?.meeting.title == "Revised schedule")
            #expect(fallback.defaultTranscript?.load.transcript?.items.first?.text == "Buongiorno, José!")
        }
    }
}
