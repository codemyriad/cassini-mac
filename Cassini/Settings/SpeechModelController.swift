// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Observation
import CassiniModels
import CassiniParakeet
import CassiniCohere
import CassiniTranscription

/// Persistent model choice and owned downloads survive Settings being closed.
/// Only an explicit Download action constructs a network client.
@MainActor @Observable final class SpeechModelController {
    static let shared = SpeechModelController()
    private static let preference = "CassiniSpeechModel"
    private static let adoptedPreference = "CassiniParakeetAdoptedRevision"
    private static let announcedPreference = "CassiniParakeetAnnouncedRevision"
    private static let pendingAnnouncementPreference = "CassiniParakeetPendingAnnouncement"
    private static let completedWhistlePreference = "CassiniCompletedWhistleTranscription"
    private static let afterFirstPreference = "CassiniParakeetAfterFirstShown"
    private static let dismissedPreference = "CassiniParakeetSuggestionDismissed"
    private var adoption: SpeechModelAdoption
    private var suggestion: SpeechModelSuggestion
    var choice: SpeechModelAdoption.Choice { adoption.choice }
    var usesWhistle: Bool { adoption.choice == .whistle }
    var usesParakeet: Bool { adoption.choice == .parakeet }
    var usesCohereNano: Bool { adoption.choice == .cohereNano }
    var canAnnounceDefault: Bool { adoption.canAnnounce }
    var hasAnnouncedDefault: Bool { adoption.announcedRevision == ParakeetPin.sourceSHA256 }
    private(set) var recommendationReady = false
    private(set) var recommendationMemoryBytes: UInt64 = 0
    private(set) var recommendationCapable = false
    private(set) var recommendationDiskAvailable = false
    var showsSettingsSuggestion: Bool { showsSuggestion(afterFirst:false) }
    var showsAfterFirstSuggestion: Bool { showsSuggestion(afterFirst:true) }
    var hasCompletedWhistle: Bool { suggestion.completedWhistle }
    var hasPresentedAfterFirst: Bool { suggestion.afterFirstShown }
    func takeAfterFirstSuggestion() -> Bool {
        guard showsAfterFirstSuggestion, suggestion.takeAfterFirst() else { return false }
        RecordingPreferences.defaults.set(true,forKey:Self.afterFirstPreference); return true
    }
    private(set) var downloaded = false
    private(set) var busy = false
    private(set) var progress: Double?
    private(set) var message: String?
    private(set) var failedDownload = false
    private var removalConfirmation = ModelRemovalConfirmation()
    var confirmingRemoval: Bool {
        get { removalConfirmation.pending }
        set { if !newValue { removalConfirmation.cancel() } }
    }
    var canRemove: Bool { downloaded && !busy && progress == nil }

    private(set) var cohereDownloaded = false
    private(set) var cohereBusy = false
    private(set) var cohereProgress: Double?
    private(set) var cohereFailedDownload = false
    private var cohereRemovalConfirmation = ModelRemovalConfirmation()
    var confirmingCohereRemoval: Bool {
        get { cohereRemovalConfirmation.pending }
        set { if !newValue { cohereRemovalConfirmation.cancel() } }
    }
    var canRemoveCohere: Bool { cohereDownloaded && !cohereBusy && cohereProgress == nil }
    var anyBusy: Bool { busy || cohereBusy }
    @ObservationIgnored private var recommendationSerial: UInt64 = 0
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var cohereGeneration = UUID()
    @ObservationIgnored private var refreshed = false
    @ObservationIgnored private var client: ModelDownloadClient?
    @ObservationIgnored private var operation: Task<Void,Never>?
    @ObservationIgnored private var cohereClient: ModelDownloadClient?
    @ObservationIgnored private var cohereOperation: Task<Void,Never>?
    @ObservationIgnored private var inventory: Task<(parakeetValid:Bool,parakeetExists:Bool,cohereValid:Bool,cohereExists:Bool),Never>?

    init() {
        let defaults = RecordingPreferences.defaults
        let saved = defaults.string(forKey:Self.preference)
        let initialChoice: SpeechModelAdoption.Choice
        if saved == ParakeetPin.transcriptModel { initialChoice = .parakeet }
        else if saved == CoherePin.transcriptModel { initialChoice = .cohereNano }
        else { initialChoice = .whistle }
        adoption = .init(choice:initialChoice,
            adoptedRevision:defaults.string(forKey:Self.adoptedPreference),announcedRevision:defaults.string(forKey:Self.announcedPreference),
            pendingAnnouncementRevision:defaults.string(forKey:Self.pendingAnnouncementPreference))
        suggestion = .init(completedWhistle:defaults.bool(forKey:Self.completedWhistlePreference),dismissed:defaults.bool(forKey:Self.dismissedPreference),afterFirstShown:defaults.bool(forKey:Self.afterFirstPreference))
    }
    private func showsSuggestion(afterFirst: Bool) -> Bool {
        suggestion.show(capable:recommendationCapable,enoughDisk:recommendationDiskAvailable,installed:downloaded,busy:busy,afterFirst:afterFirst)
    }
    func dismissSuggestion() {
        suggestion.dismiss(); RecordingPreferences.defaults.set(true,forKey:Self.dismissedPreference)
    }
    func transcriptionFinished(engine: String, succeeded: Bool) {
        let wasCompleted = suggestion.completedWhistle
        suggestion.transcriptionFinished(engine:engine,succeeded:succeeded)
        if !wasCompleted, suggestion.completedWhistle {
            RecordingPreferences.defaults.set(true,forKey:Self.completedWhistlePreference)
            Task { await refreshRecommendation() }
        }
    }
    func takeDefaultAnnouncement() -> Bool {
        guard adoption.takeAnnouncement() else { return false }
        persistChoice(); return true
    }
    private func persistChoice() {
        let defaults = RecordingPreferences.defaults
        let stored: String
        switch adoption.choice {
        case .parakeet: stored = ParakeetPin.transcriptModel
        case .cohereNano: stored = CoherePin.transcriptModel
        case .whistle: stored = "whistle"
        }
        defaults.set(stored,forKey:Self.preference)
        defaults.set(adoption.adoptedRevision,forKey:Self.adoptedPreference)
        defaults.set(adoption.announcedRevision,forKey:Self.announcedPreference)
        defaults.set(adoption.pendingAnnouncementRevision,forKey:Self.pendingAnnouncementPreference)
    }
    private func adoptVerifiedInstallation() async {
        let token = generation
        adoption.verified(ParakeetPin.sourceSHA256); persistChoice()
        let legacy = ModelPin.parakeetUltraLegacy
        let old = Self.appData.appendingPathComponent("models/" + legacy.id + "/" + legacy.sourceSHA256)
        let partial = Self.appData.appendingPathComponent("model-downloads/" + legacy.id + "/" + legacy.sourceSHA256)
        guard FileManager.default.fileExists(atPath:old.path) || FileManager.default.fileExists(atPath:partial.path) else { return }
        do {
            let manifest = Bundle.main.url(forResource:"model-manifest",withExtension:"json",subdirectory:"Parakeet")!
            let plan = try ModelManifest.plan(Data(contentsOf:manifest),pin:.parakeetUltra)
            try await ModelDownloader(appData:Self.appData,userAgent:ModelUserAgent.app()).removeSuperseded(legacy,afterVerifying:plan)
        } catch {
            // v2 remains the verified default; retry old-id cleanup on the next
            // inventory instead of turning a cleanup failure into a download error.
            if generation == token { refreshed = false }
        }
    }
    func refreshRecommendation() async {
        recommendationSerial &+= 1; let serial = recommendationSerial
        recommendationReady = false
        let appData = Self.appData, manifest = Bundle.main.url(forResource:"model-manifest",withExtension:"json",subdirectory:"Parakeet")!
        let app = Bundle.main.bundleURL
        #if DEBUG
        let memory = SettingsFixture.speechMemory ?? ProcessInfo.processInfo.physicalMemory
        #else
        let memory = ProcessInfo.processInfo.physicalMemory
        #endif
        #if arch(arm64) || arch(x86_64)
        let architecture = true
        #else
        let architecture = false
        #endif
        let status = await Task.detached(priority:.utility) {
            let files = FileManager.default
            let runtime = ["Contents/MacOS/cassini-parakeet-worker","Contents/Frameworks/libsherpa-onnx-c-api.dylib","Contents/Frameworks/libonnxruntime.dylib"]
                .allSatisfy { files.isReadableFile(atPath:app.appendingPathComponent($0).path) }
            var volume = appData
            while !files.fileExists(atPath:volume.path), volume.path != "/" { volume.deleteLastPathComponent() }
            let values = try? files.attributesOfFileSystem(forPath:volume.path)
            let disk = (values?[.systemFreeSize] as? NSNumber).flatMap { free in
                (values?[.systemSize] as? NSNumber).map { ModelDiskSpace(free:free.uint64Value,total:$0.uint64Value) }
            }
            let plan = try? ModelManifest.plan(Data(contentsOf:manifest),pin:.parakeetUltra)
            return ParakeetSuggestionEligibility(physicalMemory:memory,architectureSupported:architecture,runtimeAvailable:runtime,
                disk:disk,requiredStorage:plan?.spaceRequired ?? UInt64.max)
        }.value
        guard recommendationSerial == serial else { return }
        recommendationMemoryBytes = memory
        recommendationCapable = status.capable; recommendationDiskAvailable = status.enoughDisk
        recommendationReady = true
    }
    static var appData: URL {
        #if DEBUG
        if let id = SettingsFixture.id {
            return SettingsFixture.temporaryDirectory.appendingPathComponent("CassiniSpeechModels-" + id.uuidString)
        }
        #endif
        return ModelStorage.appData
    }
    static var modelDirectory: URL { appData.appendingPathComponent("models/" + ParakeetPin.id + "/" + ParakeetPin.sourceSHA256) }
    static var cohereModelDirectory: URL { appData.appendingPathComponent("models/" + CoherePin.id + "/" + CoherePin.sourceSHA256) }
    static var jobsDirectory: URL { appData.appendingPathComponent("speech-jobs") }
    nonisolated static var downloadBytes: Int64 {
        // Pinned dist manifest snapshot, included at build time. Opening Settings
        // never fetches metadata or a model.
        let url = Bundle.main.url(forResource:"model-manifest",withExtension:"json",subdirectory:"Parakeet")!
        return Int64(try! ModelManifest.plan(Data(contentsOf:url),pin:.parakeetUltra).compressedBytes)
    }
    nonisolated static var installedBytes: Int64 {
        let url = Bundle.main.url(forResource:"model-manifest",withExtension:"json",subdirectory:"Parakeet")!
        return Int64(try! ModelManifest.plan(Data(contentsOf:url),pin:.parakeetUltra).rawBytes)
    }
    nonisolated static var cohereDownloadBytes: Int64 {
        if let url = Bundle.main.url(forResource:"model-manifest",withExtension:"json",subdirectory:"Cohere"),
           let data = try? Data(contentsOf:url),
           let plan = try? ModelManifest.plan(data,pin:.cohereNano) {
            return Int64(plan.compressedBytes)
        }
        return 297_453_684
    }
    nonisolated static var cohereInstalledBytes: Int64 {
        if let url = Bundle.main.url(forResource:"model-manifest",withExtension:"json",subdirectory:"Cohere"),
           let data = try? Data(contentsOf:url),
           let plan = try? ModelManifest.plan(data,pin:.cohereNano) {
            return Int64(plan.rawBytes)
        }
        return 334_728_224
    }
    func refresh() async {
        await refreshRecommendation()
        guard !refreshed,!busy,!cohereBusy else { return }
        if inventory == nil {
            let model = Self.modelDirectory, cohereModel = Self.cohereModelDirectory
            let jobs = Self.jobsDirectory, appData = Self.appData
            let parakeetManifest = Bundle.main.url(forResource:"model-manifest",withExtension:"json",subdirectory:"Parakeet")!
            let cohereManifest = Bundle.main.url(forResource:"model-manifest",withExtension:"json",subdirectory:"Cohere")
            let verifyParakeetHashes = adoption.adoptedRevision != ParakeetPin.sourceSHA256
            let verifyCohereHashes = adoption.cohereVerifiedRevision != CoherePin.sourceSHA256
            inventory = Task.detached(priority:.utility) {
                SpeechScratch.removeAbandoned(in:jobs)
                let parakeetPlan = try? ModelManifest.plan(Data(contentsOf:parakeetManifest),pin:.parakeetUltra)
                let parakeetValid = parakeetPlan.map { ModelStorage.isInstalled($0,in:appData,verifyHashes:verifyParakeetHashes) } ?? false
                let coherePlan = cohereManifest.flatMap { try? ModelManifest.plan(Data(contentsOf:$0),pin:.cohereNano) }
                let cohereValid = coherePlan.map { ModelStorage.isInstalled($0,in:appData,verifyHashes:verifyCohereHashes) } ?? false
                return (
                    parakeetValid,
                    FileManager.default.fileExists(atPath:model.path),
                    cohereValid,
                    FileManager.default.fileExists(atPath:cohereModel.path)
                )
            }
        }
        let token = generation, cohereToken = cohereGeneration
        let status = await inventory!.value
        guard token == generation, cohereToken == cohereGeneration else { return }
        inventory = nil; refreshed = true
        downloaded = status.parakeetValid
        cohereDownloaded = status.cohereValid
        if status.cohereValid {
            // Optional model: make selectable without auto-promoting.
            adoption.cohereVerified(CoherePin.sourceSHA256)
            persistChoice()
        } else if usesCohereNano || status.cohereExists {
            cohereRemovalConfirmation.cancel()
            await invalidCohereModel(generation:cohereToken)
        } else {
            cohereRemovalConfirmation.cancel()
            adoption.cohereUnavailable()
            persistChoice()
        }
        if status.parakeetValid { await adoptVerifiedInstallation() }
        else if usesParakeet || status.parakeetExists { removalConfirmation.cancel(); await invalidModel(generation:token) }
        else { removalConfirmation.cancel(); adoption.unavailable(); persistChoice() }
    }
    func choose(_ target: SpeechModelAdoption.Choice) {
        switch target {
        case .whistle:
            adoption.choose(.whistle)
        case .parakeet:
            guard downloaded else { return }
            adoption.choose(.parakeet)
        case .cohereNano:
            guard cohereDownloaded else { return }
            adoption.choose(.cohereNano)
        }
        persistChoice()
        TranscriptionQueue.shared.preemptFollowerForModelChange()
    }
    func chooseParakeet(_ value: Bool) {
        choose(value ? .parakeet : .whistle)
    }
    func download() {
        guard !busy else { return }
        removalConfirmation.cancel()
        invalidateInventory()
        generation = UUID(); let token = generation
        busy = true; progress = 0; message = nil; failedDownload = false
        let client = ModelDownloadClient { [weak self] value in
            Task { @MainActor in guard let self, self.generation == token else { return }; self.progress = value }
        }
        self.client = client
        operation = Task {
            defer {
                if self.client === client { progress = nil; self.client = nil; operation = nil }
                if generation == token { busy = false }
            }
            do {
                _ = try await client.install(appData:Self.appData,target:.parakeetUltra)
                guard generation == token else { return }
                downloaded = true; refreshed = true
                // D78: installation has verified all pinned files before adoption.
                await adoptVerifiedInstallation()
            } catch is CancellationError { }
            catch {
                guard generation == token else { return }
                failedDownload = true
                message = UXText.text("errors.modelDownloadFailed.line",["model":UXText.text("models.parakeetUltra.name")])
            }
        }
    }
    func cancelDownload() { operation?.cancel() }

    func downloadCohereNano() {
        guard !cohereBusy else { return }
        cohereRemovalConfirmation.cancel()
        invalidateInventory()
        cohereGeneration = UUID(); let token = cohereGeneration
        cohereBusy = true; cohereProgress = 0; message = nil; cohereFailedDownload = false
        let client = ModelDownloadClient { [weak self] value in
            Task { @MainActor in guard let self, self.cohereGeneration == token else { return }; self.cohereProgress = value }
        }
        self.cohereClient = client
        cohereOperation = Task {
            defer {
                if self.cohereClient === client { cohereProgress = nil; self.cohereClient = nil; cohereOperation = nil }
                if cohereGeneration == token { cohereBusy = false }
            }
            do {
                _ = try await client.install(appData:Self.appData,target:.cohereNano)
                guard cohereGeneration == token else { return }
                cohereDownloaded = true; refreshed = true
                // Cohere Nano never auto-promotes; make it selectable in the picker.
                adoption.cohereVerified(CoherePin.sourceSHA256)
                persistChoice()
            } catch is CancellationError { }
            catch {
                guard cohereGeneration == token else { return }
                cohereFailedDownload = true
                message = UXText.text("errors.modelDownloadFailed.line",["model":UXText.text("models.cohereNano.name")])
            }
        }
    }
    func cancelCohereDownload() { cohereOperation?.cancel() }

    #if DEBUG
    @ObservationIgnored var fixtureRemovalLockWaiting: (@Sendable () -> Void)?
    #endif
    func requestRemoval() {
        _ = removalConfirmation.request(removable:downloaded,idle:!busy && progress == nil,generation:generation)
    }
    func cancelRemoval() {
        removalConfirmation.cancel()
    }
    func confirmRemoval() {
        guard removalConfirmation.confirm(removable:downloaded,idle:!busy && progress == nil,generation:generation) else { return }
        remove()
    }
    func remove() {
        guard downloaded, !busy, progress == nil else { return }
        removalConfirmation.cancel()
        invalidateInventory()
        let previousAdoption = adoption
        generation = UUID(); busy = true; adoption.unavailable(); persistChoice(); dismissSuggestion()
        TranscriptionQueue.shared.preemptFollowerForModelChange()
        operation = Task {
            defer { busy = false; operation = nil }
            do {
                let downloader: ModelDownloader
                #if DEBUG
                if SettingsFixture.id != nil, let waiting = fixtureRemovalLockWaiting {
                    downloader = ModelDownloader(appData:Self.appData,userAgent:ModelUserAgent.app(),fixtureRemovalLockWaiting:waiting)
                } else { downloader = ModelDownloader(appData:Self.appData,userAgent:ModelUserAgent.app()) }
                #else
                downloader = ModelDownloader(appData:Self.appData,userAgent:ModelUserAgent.app())
                #endif
                try await downloader.remove(.parakeetUltra)
                downloaded = false; refreshed = true; failedDownload = false
                message = UXText.text("models.parakeetUltra.removedFallback")
            } catch {
                adoption = previousAdoption; adoption.choose(.whistle); persistChoice()
                refreshed = false; NSApp.presentError(error)
            }
        }
    }
    func requestCohereRemoval() {
        _ = cohereRemovalConfirmation.request(removable:cohereDownloaded,idle:!cohereBusy && cohereProgress == nil,generation:cohereGeneration)
    }
    func cancelCohereRemoval() {
        cohereRemovalConfirmation.cancel()
    }
    func confirmCohereRemoval() {
        guard cohereRemovalConfirmation.confirm(removable:cohereDownloaded,idle:!cohereBusy && cohereProgress == nil,generation:cohereGeneration) else { return }
        removeCohereNano()
    }
    func removeCohereNano() {
        guard cohereDownloaded, !cohereBusy, cohereProgress == nil else { return }
        cohereRemovalConfirmation.cancel()
        invalidateInventory()
        let previousAdoption = adoption
        let wasSelected = usesCohereNano
        cohereGeneration = UUID(); cohereBusy = true; adoption.cohereUnavailable(); persistChoice()
        if wasSelected { TranscriptionQueue.shared.preemptFollowerForModelChange() }
        cohereOperation = Task {
            defer { cohereBusy = false; cohereOperation = nil }
            do {
                try await ModelDownloader(appData:Self.appData,userAgent:ModelUserAgent.app()).remove(.cohereNano)
                cohereDownloaded = false; refreshed = true; cohereFailedDownload = false
                if wasSelected {
                    message = UXText.text("models.cohereNano.removedFallback")
                }
            } catch {
                adoption = previousAdoption; if wasSelected { adoption.choose(.whistle) }; persistChoice()
                refreshed = false; NSApp.presentError(error)
            }
        }
    }
    enum JobEngine: Sendable { case parakeet, cohereNano }
    enum JobLease: Sendable {
        case parakeet(ParakeetModelLease)
        case cohereNano(CohereModelLease)
        var directory: URL {
            switch self {
            case .parakeet(let lease): return lease.directory
            case .cohereNano(let lease): return lease.directory
            }
        }
    }
    struct JobModel: Sendable {
        let engine: JobEngine
        let lease: JobLease
        let generation: UUID
        var workerExecutableName: String {
            switch engine {
            case .parakeet: return "cassini-parakeet-worker"
            case .cohereNano: return "cassini-cohere-worker"
            }
        }
        var engineName: String {
            switch engine {
            case .parakeet: return "parakeet"
            case .cohereNano: return "cohere-nano"
            }
        }
    }
    /// The caller retains this lease until the worker exits. A concurrent Remove
    /// unlinks the installation, while this accepted job keeps its exact files.
    func modelForNewJob() async throws -> JobModel? {
        await refresh()
        if usesCohereNano, cohereDownloaded {
            let token = cohereGeneration, model = Self.cohereModelDirectory, jobs = Self.jobsDirectory
            do {
                let lease = try await Task.detached(priority:.userInitiated) {
                    try FileManager.default.createDirectory(at:jobs,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                    return try CohereModelLease(model:model,temporaryRoot:jobs)
                }.value
                return JobModel(engine:.cohereNano,lease:.cohereNano(lease),generation:token)
            } catch CohereFailure.invalidModel {
                await invalidCohereModel(generation:token); return nil
            }
        }
        guard usesParakeet, downloaded else { return nil }
        let token = generation, model = Self.modelDirectory, jobs = Self.jobsDirectory
        do {
            let lease = try await Task.detached(priority:.userInitiated) {
                try FileManager.default.createDirectory(at:jobs,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                return try ParakeetModelLease(model:model,temporaryRoot:jobs)
            }.value
            return JobModel(engine:.parakeet,lease:.parakeet(lease),generation:token)
        } catch ParakeetFailure.invalidModel {
            await invalidModel(generation:token); return nil
        }
    }
    func invalidModel(engine: JobEngine, generation token: UUID) async {
        switch engine {
        case .parakeet: await invalidModel(generation:token)
        case .cohereNano: await invalidCohereModel(generation:token)
        }
    }
    func invalidModel(generation token: UUID) async {
        // An old worker must not remove a replacement download or overwrite the
        // explicit Remove message after the person has changed the installation.
        guard token == generation else { return }
        removalConfirmation.cancel()
        invalidateInventory()
        let wasSelected = usesParakeet, previousAdoption = adoption
        generation = UUID(); adoption.unavailable(); persistChoice()
        TranscriptionQueue.shared.preemptFollowerForModelChange()
        let cleanupGeneration = generation
        busy = true
        defer { if cleanupGeneration == generation { busy = false } }
        do {
            let manifest = Bundle.main.url(forResource:"model-manifest",withExtension:"json",subdirectory:"Parakeet")!
            let plan = try ModelManifest.plan(Data(contentsOf:manifest),pin:.parakeetUltra)
            let removed = try await ModelDownloader(appData:Self.appData,userAgent:ModelUserAgent.app()).removeInvalid(plan)
            guard cleanupGeneration == generation else { return }
            downloaded = !removed; refreshed = true; failedDownload = false
            if !removed { adoption = previousAdoption; await adoptVerifiedInstallation() }
            else if wasSelected { message = UXText.text("models.parakeetUltra.invalidFallback") }
        } catch {
            guard cleanupGeneration == generation else { return }
            refreshed = false; NSApp.presentError(error)
        }
    }
    func invalidCohereModel(generation token: UUID) async {
        guard token == cohereGeneration else { return }
        cohereRemovalConfirmation.cancel()
        invalidateInventory()
        let wasSelected = usesCohereNano, previousAdoption = adoption
        cohereGeneration = UUID(); adoption.cohereUnavailable(); persistChoice()
        if wasSelected { TranscriptionQueue.shared.preemptFollowerForModelChange() }
        let cleanupGeneration = cohereGeneration
        cohereBusy = true
        defer { if cleanupGeneration == cohereGeneration { cohereBusy = false } }
        do {
            guard let manifest = Bundle.main.url(forResource:"model-manifest",withExtension:"json",subdirectory:"Cohere") else {
                cohereDownloaded = false; refreshed = true; cohereFailedDownload = false
                if wasSelected { message = UXText.text("models.cohereNano.invalidFallback") }
                return
            }
            let plan = try ModelManifest.plan(Data(contentsOf:manifest),pin:.cohereNano)
            let removed = try await ModelDownloader(appData:Self.appData,userAgent:ModelUserAgent.app()).removeInvalid(plan)
            guard cleanupGeneration == cohereGeneration else { return }
            cohereDownloaded = !removed; refreshed = true; cohereFailedDownload = false
            if !removed {
                adoption = previousAdoption
                adoption.cohereVerified(CoherePin.sourceSHA256)
                persistChoice()
            } else if wasSelected {
                message = UXText.text("models.cohereNano.invalidFallback")
            }
        } catch {
            guard cleanupGeneration == cohereGeneration else { return }
            refreshed = false; NSApp.presentError(error)
        }
    }
    private func invalidateInventory() { inventory?.cancel(); inventory = nil; refreshed = false }
    #if DEBUG
    func waitForOperation() async {
        await operation?.value
        await cohereOperation?.value
    }
    func reloadInventory() async { refreshed = false; await refresh() }
    #endif
}
