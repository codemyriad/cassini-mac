// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CassiniModels

struct SpeechModelAdoptionTests {
    @Test func verifiedInstallationBecomesDefaultAndExplicitWhistleChoiceSurvivesRelaunch() {
        var model = SpeechModelAdoption()
        #expect(model.choice == .whistle)
        model.choose(.parakeet); #expect(model.choice == .whistle)
        model.verified("pin-A"); #expect(model.choice == .parakeet)
        model.choose(.whistle); model.verified("pin-A")
        #expect(model.choice == .whistle)
        var relaunched = SpeechModelAdoption(choice:model.choice,adoptedRevision:model.adoptedRevision)
        relaunched.verified("pin-A"); #expect(relaunched.choice == .whistle)
        relaunched.choose(.parakeet); #expect(relaunched.choice == .parakeet)
    }
    @Test func legacyWhistlePreferenceAdoptsOnceAndNewRevisionAdoptsAgain() {
        var model = SpeechModelAdoption(choice:.whistle)
        model.verified("pin-A"); #expect(model.choice == .parakeet)
        model.choose(.whistle); model.verified("pin-B")
        #expect(model.choice == .parakeet); #expect(model.adoptedRevision == "pin-B")
    }
    @Test func removalOrInvalidationFallsBackAndVerifiedReinstallAdopts() {
        var model = SpeechModelAdoption()
        model.verified("pin-A"); model.unavailable()
        #expect(model.choice == .whistle); #expect(model.adoptedRevision == nil)
        model.choose(.parakeet); #expect(model.choice == .whistle)
        model.verified("pin-A"); #expect(model.choice == .parakeet)
    }
    @Test func suggestionRequiresCapabilityDiskAndExplicitDownloadNotInstallationOrBusyState() {
        var suggestion = SpeechModelSuggestion()
        #expect(suggestion.show(capable:true,enoughDisk:true,installed:false,busy:false,afterFirst:false))
        #expect(!suggestion.show(capable:true,enoughDisk:true,installed:false,busy:false,afterFirst:true))
        suggestion.transcriptionFinished(engine:"whistle",succeeded:false)
        suggestion.transcriptionFinished(engine:"parakeet",succeeded:true)
        #expect(!suggestion.completedWhistle)
        suggestion.transcriptionFinished(engine:"whistle",succeeded:true)
        #expect(suggestion.show(capable:true,enoughDisk:true,installed:false,busy:false,afterFirst:true))
        #expect(!suggestion.show(capable:false,enoughDisk:true,installed:false,busy:false,afterFirst:true))
        #expect(!suggestion.show(capable:true,enoughDisk:false,installed:false,busy:false,afterFirst:true))
        #expect(!suggestion.show(capable:true,enoughDisk:true,installed:true,busy:false,afterFirst:true))
        #expect(!suggestion.show(capable:true,enoughDisk:true,installed:false,busy:true,afterFirst:true))
        let firstPresentation = suggestion.takeAfterFirst(), repeatedPresentation = suggestion.takeAfterFirst()
        #expect(firstPresentation); #expect(!repeatedPresentation)
        let seen = SpeechModelSuggestion(completedWhistle:true,afterFirstShown:true)
        #expect(!seen.show(capable:true,enoughDisk:true,installed:false,busy:false,afterFirst:true))
        #expect(seen.show(capable:true,enoughDisk:true,installed:false,busy:false,afterFirst:false))
        suggestion.dismiss()
        let relaunched = SpeechModelSuggestion(completedWhistle:suggestion.completedWhistle,dismissed:suggestion.dismissed)
        #expect(!relaunched.show(capable:true,enoughDisk:true,installed:false,busy:false,afterFirst:false))
        #expect(!relaunched.show(capable:true,enoughDisk:true,installed:false,busy:false,afterFirst:true))
    }
    @Test func announcementIsClaimedOnceAndNeverOverridesExplicitChoice() {
        var existing = SpeechModelAdoption(choice:.parakeet)
        existing.verified("pin-A"); #expect(!existing.canAnnounce)
        var model = SpeechModelAdoption()
        model.verified("pin-A"); #expect(model.canAnnounce)
        var relaunched = SpeechModelAdoption(choice:model.choice,adoptedRevision:model.adoptedRevision,
            announcedRevision:model.announcedRevision,pendingAnnouncementRevision:model.pendingAnnouncementRevision)
        #expect(!relaunched.canAnnounce)
        relaunched.verified("pin-A")
        let firstAnnouncement = relaunched.takeAnnouncement(), repeatedAnnouncement = relaunched.takeAnnouncement()
        #expect(firstAnnouncement); #expect(!repeatedAnnouncement)
        relaunched.unavailable(); relaunched.verified("pin-A"); #expect(!relaunched.canAnnounce)
        relaunched.unavailable(); relaunched.verified("pin-B"); #expect(relaunched.canAnnounce)
        relaunched.choose(.whistle)
        let declinedAnnouncement = relaunched.takeAnnouncement(); #expect(!declinedAnnouncement)
        var interrupted = SpeechModelAdoption(choice:.parakeet,adoptedRevision:"pin-A",
            announcedRevision:"pin-A",pendingAnnouncementRevision:"pin-A")
        interrupted.verified("pin-A")
        let interruptedAnnouncement = interrupted.takeAnnouncement(); #expect(!interruptedAnnouncement)
    }
    @Test func suggestionUsesEightGiBArchitectureRuntimeAndTheExistingReserve() {
        func eligibility(_ memory: UInt64 = 8 << 30, arch: Bool = true, runtime: Bool = true,
                         disk: ModelDiskSpace? = .init(free:4 << 30,total:100 << 30)) -> ParakeetSuggestionEligibility {
            .init(physicalMemory:memory,architectureSupported:arch,runtimeAvailable:runtime,disk:disk,requiredStorage:1 << 30)
        }
        #expect(eligibility().capable && eligibility().enoughDisk)
        #expect(!eligibility((8 << 30)-1).capable)
        #expect(!eligibility(arch:false).capable); #expect(!eligibility(runtime:false).capable)
        #expect(!eligibility(disk:nil).enoughDisk)
        #expect(!eligibility(disk:.init(free:2 << 30,total:100 << 30)).enoughDisk)
    }
    @Test func twoStepModelRemovalKeepsFilesUntilConfirmedAndGuardsStaleConfirmation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CassiniRemovalGate-\(UUID().uuidString)",isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }

        func installDummy(_ pin: ModelPin) throws -> URL {
            let dir = root.appendingPathComponent("models/\(pin.id)/\(pin.sourceSHA256)",isDirectory:true)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
            try Data("weights".utf8).write(to:dir.appendingPathComponent("weights.bin"))
            return dir
        }

        let downloader = ModelDownloader(appData:root,userAgent:"CassiniTest/1.0")

        // 1. Speech model (Parakeet Ultra): first step opens confirmation without deleting;
        //    Cancel and stale confirmations keep files intact; second step deletes and falls back to Whistle.
        let parakeetDir = try installDummy(.parakeetUltra)
        var adoption = SpeechModelAdoption()
        adoption.verified(ModelPin.parakeetUltra.sourceSHA256)
        #expect(adoption.choice == .parakeet)

        let gen = UUID()
        var gate = ModelRemovalConfirmation()
        let notRemovable = gate.request(removable:false,idle:true,generation:gen)
        let notIdle = gate.request(removable:true,idle:false,generation:gen)
        #expect(!notRemovable)
        #expect(!notIdle)
        #expect(!gate.pending)

        // First click: opens confirmation only, does not touch disk or selection.
        let opened = gate.request(removable:true,idle:true,generation:gen)
        #expect(opened)
        #expect(gate.pending)
        #expect(FileManager.default.fileExists(atPath:parakeetDir.appendingPathComponent("weights.bin").path))
        #expect(adoption.choice == .parakeet)

        // Cancel / Esc: dismisses confirmation and keeps files on disk.
        gate.cancel()
        #expect(!gate.pending)
        let afterCancel = gate.confirm(removable:true,idle:true,generation:gen)
        #expect(!afterCancel)
        #expect(FileManager.default.fileExists(atPath:parakeetDir.appendingPathComponent("weights.bin").path))
        #expect(adoption.choice == .parakeet)

        // Stale / late confirmation guards: no longer removable, not idle, or superseded generation.
        let reopenedForRemovable = gate.request(removable:true,idle:true,generation:gen)
        #expect(reopenedForRemovable)
        let staleRemovable = gate.confirm(removable:false,idle:true,generation:gen)
        #expect(!staleRemovable)
        #expect(!gate.pending)
        let reopenedForIdle = gate.request(removable:true,idle:true,generation:gen)
        #expect(reopenedForIdle)
        let staleIdle = gate.confirm(removable:true,idle:false,generation:gen)
        #expect(!staleIdle)
        #expect(!gate.pending)
        let reopenedForGen = gate.request(removable:true,idle:true,generation:gen)
        #expect(reopenedForGen)
        let staleGen = gate.confirm(removable:true,idle:true,generation:UUID())
        #expect(!staleGen)
        #expect(!gate.pending)
        #expect(FileManager.default.fileExists(atPath:parakeetDir.appendingPathComponent("weights.bin").path))
        #expect(adoption.choice == .parakeet)

        // Confirmed second step: deletes files cleanly and falls back to Whistle.
        let reopenedForConfirm = gate.request(removable:true,idle:true,generation:gen)
        #expect(reopenedForConfirm)
        let confirmed = gate.confirm(removable:true,idle:true,generation:gen)
        #expect(confirmed)
        #expect(!gate.pending)
        try await downloader.remove(.parakeetUltra)
        adoption.unavailable()
        #expect(!FileManager.default.fileExists(atPath:parakeetDir.path))
        #expect(adoption.choice == .whistle)
        #expect(adoption.adoptedRevision == nil)

        // 2. Speakers / diarization model (.savedVoices): same two-step contract.
        let voicesDir = try installDummy(.savedVoices)
        let voicesGen = UUID()
        var voicesGate = ModelRemovalConfirmation()
        let voicesOpened = voicesGate.request(removable:true,idle:true,generation:voicesGen)
        #expect(voicesOpened)
        #expect(FileManager.default.fileExists(atPath:voicesDir.appendingPathComponent("weights.bin").path))
        voicesGate.cancel()
        #expect(FileManager.default.fileExists(atPath:voicesDir.appendingPathComponent("weights.bin").path))
        let voicesReopened = voicesGate.request(removable:true,idle:true,generation:voicesGen)
        #expect(voicesReopened)
        let voicesConfirmed = voicesGate.confirm(removable:true,idle:true,generation:voicesGen)
        #expect(voicesConfirmed)
        try await downloader.remove(.savedVoices)
        #expect(!FileManager.default.fileExists(atPath:voicesDir.path))
    }

}
