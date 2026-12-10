// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
import XCTest
@testable import CassiniSearch

@Suite struct SemanticRuntimeTests {
    private func runtime() throws -> URL {
        let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let assets = ProcessInfo.processInfo.environment["CASSINI_PIPELINE_ASSETS"].map { URL(fileURLWithPath:$0) } ?? root.appendingPathComponent("build/Whistle")
        let runtime = assets.appendingPathComponent("libonnxruntime.1.23.2.dylib")
        guard FileManager.default.fileExists(atPath:runtime.path) else { throw XCTSkip("Pinned private ONNX Runtime supplied by build assets") }
        return runtime
    }
    @Test func requiredEmptyFeaturesSentenceOutputAndMRLQuantization() throws {
        let ort = try runtime()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SemanticRuntime-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at:root) }
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        try SentencePieceBPETests.syntheticModelData().write(to:root.appendingPathComponent(EmbeddingGemmaPin.tokenizerFilename))
        let graph = try #require(Bundle.module.url(forResource:"constant-768",withExtension:"onnx",subdirectory:"RuntimeFixtures"))
        try FileManager.default.copyItem(at:graph,to:root.appendingPathComponent(EmbeddingGemmaPin.modelFilename))
        let embedder = try EmbeddingGemmaRuntime(ortLibraryURL:ort,modelDirectory:root)
        let vector = try #require(try embedder.embedPassage("hi"))
        #expect(vector.count == 768)
        #expect(Array(vector.prefix(3)) == [1,-2,3])
        #expect(vector[256] == 999)
        let codes = try #require(EmbeddingQuantizer.quantize(vector))
        #expect(codes.count == 256)
        #expect(Array(codes.prefix(3)) == [42,-85,127])
        embedder.releaseSession()
        #expect(try embedder.embedQuery("hi") == vector,"Session can be recreated after ASR handoff")
        #expect(try embedder.embedQuery("  \t\n") == nil)
        #expect(try embedder.embedQuery(String(repeating:"hi ",count:600)) == nil)
        embedder.releaseSession()
        try FileManager.default.removeItem(at:root.appendingPathComponent(EmbeddingGemmaPin.modelFilename))
        let invalid = try #require(Bundle.module.url(forResource:"constant-256",withExtension:"onnx",subdirectory:"RuntimeFixtures"))
        try FileManager.default.copyItem(at:invalid,to:root.appendingPathComponent(EmbeddingGemmaPin.modelFilename))
        #expect(throws:SemanticEmbedderError.self) { try embedder.embedPassage("hi") }
    }
}
