// SPDX-License-Identifier: GPL-3.0-or-later
import CassiniLibrary
import CassiniModels
import Foundation

/// Supplied by an explicit optional model download. Inventory only: this path
/// cannot fetch a manifest, install a model or fall back to a hosted service.
public struct DownloadedTitleRefiner: Sendable {
    private let plan: ModelPlan
    private let open: @Sendable (URL, LocalLLMTierSelection) async throws -> any LocalLLMBackend

    public init(explicitDownload plan: ModelPlan,
                openLocalBackend: @escaping @Sendable (URL, LocalLLMTierSelection) async throws -> any LocalLLMBackend) {
        self.plan = plan
        self.open = openLocalBackend
    }

    static func selection(for modelID: String, hardware: HardwareProfile) throws -> LocalLLMTierSelection? {
        let catalog = try LocalLLMTierCatalog.loadBundled()
        guard let tier = catalog.tiers.first(where: {
            $0.defaultModel.id == modelID || $0.defaultModel.idHighRam == modelID
        }), LocalLLMTierSelector.isEligible(tier, for: hardware) else { return nil }
        let selected = LocalLLMTierSelector.select(hardware: hardware, catalog: catalog, overrideTierID: tier.id)
        return selected.recommendedModel == modelID ? selected : nil
    }

    public func refine(folder: URL, id: UUID) async throws {
        let root = ModelStorage.appData
        let hardware = await MacOSHardwareProbe.probe(diskPath: root)
        guard !Task.isCancelled,
              let selection = try Self.selection(for: plan.pin.id, hardware: hardware),
              let asset = plan.files.first(where: { $0.path.hasSuffix(".gguf") && $0.rawSHA256 == plan.pin.sourceSHA256 }),
              let meeting = LibraryScanner().meeting(at: folder), meeting.id == id,
              meeting.state.transcript == .done, meeting.titleGeneration == .instant,
              ModelStorage.isInstalled(plan, in: root, verifyHashes: true) else { return }

        let labels = Dictionary(uniqueKeysWithValues: meeting.visibleSpeakers.map { ($0.id, $0.displayName) })
        let transcript = meeting.speakerTurns.compactMap { turn in
            labels[turn.speaker].map { "\($0): \(turn.text)" }
        }.joined(separator: "\n")
        guard !transcript.isEmpty, !Task.isCancelled else { return }
        let weights = root.appendingPathComponent("models").appendingPathComponent(plan.pin.id)
            .appendingPathComponent(plan.pin.sourceSHA256).appendingPathComponent(asset.path)
        let backend = try await open(weights, selection)
        try Task.checkCancellation()
        let result = try await ProgressiveTitleEngine.refineTranscript(
            backend: backend, transcript: transcript, language: meeting.transcriptLanguage,
            ctxSize: selection.ctxSize ?? 24576, thinkingBudget: selection.thinkingBudget)
        try Task.checkCancellation()
        if let title = result.refinedTitle {
            try GeneratedTitle.commit(title, stage: .refined, for: meeting)
        }
    }
}
