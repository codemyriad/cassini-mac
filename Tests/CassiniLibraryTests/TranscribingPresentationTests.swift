// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
@testable import CassiniLibrary

struct TranscribingPresentationTests {
    private func presentation(_ state: MeetingState, readOnly: Bool = false,
                              language: CassiniLanguage = .en) -> TranscribingPresentation {
        .init(state:state, readOnly:readOnly, wordCount:1234, durationMs:120_000,
              language:language, locale:Locale(identifier:"en_GB"))
    }
    @Test func activeStatesAndReadOnlyControlsRespectLifecycle() {
        for transcript in [TranscriptStatus.queued, .running] {
            let state = MeetingState(transcript:transcript)
            #expect(presentation(state).isActive)
            #expect(presentation(state).canStop)
            #expect(!presentation(state,readOnly:true).canStop)
            for lifecycle in [MeetingLifecycle.recording, .saving] {
                #expect(!presentation(.init(lifecycle:lifecycle,transcript:transcript)).isActive)
            }
        }
        for transcript in [TranscriptStatus.none, .done, .failed, .damaged] {
            #expect(!presentation(.init(transcript:transcript)).isActive)
            #expect(!presentation(.init(transcript:transcript)).canStop)
        }
    }
    @Test func etaUsesStatusLineCopyAndKeepsProvisionalFallbacks() {
        #expect(presentation(.init(transcript:.running,etaMinutes:4)).status == "Transcribing · about 4 min left")
        #expect(presentation(.init(transcript:.running,etaMinutes:1)).timeLeft == "About 1 min")
        #expect(presentation(.init(transcript:.running,etaMinutes:0)).status == "Transcribing, less than a minute left")
        for eta: Int64? in [nil, -1] {
            let value = presentation(.init(transcript:.running,etaMinutes:eta))
            #expect(value.status == "Transcribing…")
            #expect(value.timeLeft == "—")
        }
    }
    @Test func missingTelemetryDoesNotInventPercentagesOrBatteryEstimates() {
        let value = presentation(.init(transcript:.running))
        #expect(value.wordsSoFar == "1,234")
        #expect(value.audioDone == "— of 00:02:00")
        #expect(value.batteryAtFinish == "—")
        let unknown = TranscribingPresentation(state:.init(transcript:.queued),readOnly:false,
                                               wordCount:0,durationMs:nil)
        #expect(unknown.audioDone == "—")
    }
    @Test func statusAndDetailsUseEveryCatalogLanguage() {
        for language in CassiniLanguage.allCases {
            let value = presentation(.init(transcript:.running,etaMinutes:4),language:language)
            #expect(!value.status.contains("{"))
            #expect(!value.timeLeft.contains("{"))
            if language != .en { #expect(value.status != "Transcribing · about 4 min left") }
            let finalMinute = presentation(.init(transcript:.running,etaMinutes:0),language:language)
            #expect(finalMinute.timeLeft == LibraryLocalization.shared.text(
                "transcribing.stat.timeLeftValue",["n":"1"],language:language,locale:Locale(identifier:"en_GB")))
            #expect(finalMinute.timeLeft != finalMinute.status)
            for step in TranscribingPresentation.steps {
                let key = step
                #expect(LibraryLocalization.shared.text(key,language:language) != key)
            }
        }
    }
    @Test func batteryProjectionRequiresRealSystemInputsAndClampsAtEmpty() {
        #expect(TranscribingPresentation.batteryAtFinish(etaMinutes:15,chargePercent:80,secondsRemaining:3600) == 60)
        #expect(TranscribingPresentation.batteryAtFinish(etaMinutes:90,chargePercent:80,secondsRemaining:3600) == 0)
        #expect(TranscribingPresentation.batteryAtFinish(etaMinutes:Int64.max,chargePercent:80,secondsRemaining:1) == 0)
        #expect(TranscribingPresentation.batteryAtFinish(etaMinutes:nil,chargePercent:80,secondsRemaining:3600) == nil)
        #expect(TranscribingPresentation.batteryAtFinish(etaMinutes:1,chargePercent:nil,secondsRemaining:3600) == nil)
        for remaining in [-1.0, 0, .infinity, .nan] {
            #expect(TranscribingPresentation.batteryAtFinish(etaMinutes:1,chargePercent:80,secondsRemaining:remaining) == nil)
        }
        let value = TranscribingPresentation(state:.init(transcript:.running),readOnly:false,wordCount:0,
                                            durationMs:nil,batteryPercentAtFinish:60,language:.en)
        #expect(value.batteryAtFinish == "About 60%")
    }

    @Test func dynamicStepsAndStageStatesReflectStructuredProgress() {
        let withSpeakers = TranscriptionStageProgress(
            stage: .words,
            hasSpeakerStage: true,
            resuming: false,
            fraction: 0.45,
            audioDoneMs: 60_000
        )
        let pWith = TranscribingPresentation(
            state: .init(transcript: .running, etaMinutes: 3),
            readOnly: false,
            wordCount: 400,
            durationMs: 120_000,
            progress: withSpeakers,
            language: .en,
            locale: Locale(identifier: "en_GB")
        )
        #expect(pWith.progressFraction == 0.45)
        #expect(pWith.primaryStatLabelKey == "transcribing.stat.audioDone")
        #expect(pWith.primaryStatValue == "00:01:00 of 00:02:00")
        #expect(pWith.visibleSteps == [
            .init(stage: .reading, state: .done),
            .init(stage: .preparing, state: .done),
            .init(stage: .words, state: .active),
            .init(stage: .speakers, state: .upcoming),
            .init(stage: .saving, state: .upcoming),
        ])

        let withoutSpeakers = TranscriptionStageProgress(
            stage: .words,
            hasSpeakerStage: false,
            resuming: false,
            fraction: 0.50,
            audioDoneMs: 60_000
        )
        let pWithout = TranscribingPresentation(
            state: .init(transcript: .running, etaMinutes: 2),
            readOnly: false,
            wordCount: 400,
            durationMs: 120_000,
            progress: withoutSpeakers,
            language: .en,
            locale: Locale(identifier: "en_GB")
        )
        #expect(pWithout.visibleSteps.map(\.stage) == [.reading, .preparing, .words, .saving])
        #expect(!pWithout.visibleSteps.contains { $0.stage == .speakers })

        let finished = TranscriptionStageProgress(
            stage: .saving,
            hasSpeakerStage: false,
            resuming: false,
            fraction: 1.0,
            audioDoneMs: 120_000
        )
        let pDone = TranscribingPresentation(
            state: .init(transcript: .running),
            readOnly: false,
            wordCount: 900,
            durationMs: 120_000,
            progress: finished,
            language: .en,
            locale: Locale(identifier: "en_GB")
        )
        #expect(pDone.visibleSteps.allSatisfy { $0.state == .done })
    }

    @Test func speakersStageSwitchesPrimaryStatAndInterpolatesBar() {
        let speakersProgress = TranscriptionStageProgress(
            stage: .speakers,
            hasSpeakerStage: true,
            resuming: false,
            fraction: 0.945,
            audioDoneMs: 3_847_000,
            speakersDoneMs: 1_923_000,
            speakersTotalMs: 3_847_000
        )
        let value = TranscribingPresentation(
            state: .init(transcript: .running, etaMinutes: 2),
            readOnly: false,
            wordCount: 11_442,
            durationMs: 3_847_000,
            progress: speakersProgress,
            language: .en,
            locale: Locale(identifier: "en_GB")
        )
        #expect(value.primaryStatLabelKey == "transcribing.stat.speakersChecked")
        #expect(value.primaryStatValue == "00:32:03 of 01:04:07")
        #expect(value.progressFraction == 0.945)
        #expect(value.visibleSteps == [
            .init(stage: .reading, state: .done),
            .init(stage: .preparing, state: .done),
            .init(stage: .words, state: .done),
            .init(stage: .speakers, state: .active),
            .init(stage: .saving, state: .upcoming),
        ])
    }

    @Test func warmResumeUsesResumingCopyAndMonotonicAudioDoneAcrossAllLanguages() {
        let preparingProgress = TranscriptionStageProgress(
            stage: .preparing,
            hasSpeakerStage: false,
            resuming: true,
            fraction: 0.05,
            audioDoneMs: 0
        )
        let withRetained = TranscribingPresentation(
            state: .init(transcript: .running, etaMinutes: 4),
            readOnly: false,
            wordCount: 11_442,
            durationMs: 3_847_000,
            progress: preparingProgress,
            hasPartialProgress: true,
            retainedAudioDoneMs: 1_800_000,
            language: .en,
            locale: Locale(identifier: "en_GB")
        )
        #expect(withRetained.isResuming)
        #expect(withRetained.heading == "Resuming")
        #expect(withRetained.status == "Resuming · about 4 min left")
        #expect(withRetained.audioDone == "00:30:00 of 01:04:07")
        #expect(withRetained.primaryStatValue == "00:30:00 of 01:04:07")

        let cacheOnlyWithoutRetainedMs = TranscribingPresentation(
            state: .init(transcript: .running, etaMinutes: nil),
            readOnly: false,
            wordCount: 0,
            durationMs: 3_847_000,
            progress: preparingProgress,
            hasPartialProgress: true,
            retainedAudioDoneMs: nil,
            language: .en,
            locale: Locale(identifier: "en_GB")
        )
        #expect(cacheOnlyWithoutRetainedMs.status == "Resuming…")
        #expect(cacheOnlyWithoutRetainedMs.audioDone == "— of 01:04:07")

        let underMinute = TranscribingPresentation(
            state: .init(transcript: .queued, etaMinutes: 0),
            readOnly: false,
            wordCount: 500,
            durationMs: 120_000,
            hasPartialProgress: true,
            retainedAudioDoneMs: 90_000,
            language: .en,
            locale: Locale(identifier: "en_GB")
        )
        #expect(underMinute.status == "Resuming, less than a minute left")
        #expect(underMinute.audioDone == "00:01:30 of 00:02:00")

        // A normal mid-flight run that has already published words (progress.resuming == false
        // or static running fixture with no progress event) stays "Transcribing", not "Resuming".
        let normalMidFlight = TranscribingPresentation(
            state: .init(transcript: .running, etaMinutes: 4),
            readOnly: false,
            wordCount: 500,
            durationMs: 120_000,
            progress: TranscriptionStageProgress(stage: .words, hasSpeakerStage: false, resuming: false, fraction: 0.4, audioDoneMs: 48_000),
            hasPartialProgress: true,
            retainedAudioDoneMs: 45_000,
            language: .en,
            locale: Locale(identifier: "en_GB")
        )
        #expect(!normalMidFlight.isResuming)
        #expect(normalMidFlight.status == "Transcribing · about 4 min left")

        let staticRunningFixture = TranscribingPresentation(
            state: .init(transcript: .running, etaMinutes: 4),
            readOnly: false,
            wordCount: 500,
            durationMs: 120_000,
            progress: nil,
            hasPartialProgress: true,
            retainedAudioDoneMs: 45_000,
            language: .en,
            locale: Locale(identifier: "en_GB")
        )
        #expect(!staticRunningFixture.isResuming)
        #expect(staticRunningFixture.status == "Transcribing · about 4 min left")

        for language in CassiniLanguage.allCases {
            for eta: Int64? in [4, 0, nil] {
                let p = TranscribingPresentation(
                    state: .init(transcript: .running, etaMinutes: eta),
                    readOnly: false,
                    wordCount: 100,
                    durationMs: 60_000,
                    progress: preparingProgress,
                    hasPartialProgress: true,
                    language: language,
                    locale: Locale(identifier: "en_GB")
                )
                #expect(!p.status.contains("{"))
                #expect(!p.heading.contains("{"))
                #expect(p.isResuming)
            }
        }
    }

    @Test func recognitionCacheAndStoppedPartialStateDistinguishUntouchedFromResumable() throws {
        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("cassini-d1413-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        #expect(!LibraryScanner.hasValidRecognitionCache(in: tempRoot))

        // Invalid format or empty segments must not count as valid cache.
        let cacheURL = tempRoot.appendingPathComponent(".recognition-cache.json")
        try Data(#"{"format":"cassini.recognition-cache.v1","model":"w","segments":{"\#(String(repeating: "a", count: 64))":{}}}"#.utf8).write(to: cacheURL)
        #expect(!LibraryScanner.hasValidRecognitionCache(in: tempRoot))

        try Data(#"{"format":"cassini.recognition-cache.v2","model":"whistle-v1","segments":{}}"#.utf8).write(to: cacheURL)
        #expect(!LibraryScanner.hasValidRecognitionCache(in: tempRoot))

        let validKey = String(repeating: "a", count: 64)
        try Data(#"{"format":"cassini.recognition-cache.v2","model":"whistle-v1","segments":{"\#(validKey)":{"sampleCount":16000,"text":"hello","language":"en","relativeWords":[]}}}"#.utf8).write(to: cacheURL)
        #expect(LibraryScanner.hasValidRecognitionCache(in: tempRoot))

        var meeting = LibraryMeeting(
            id: UUID(),
            folder: tempRoot,
            state: .init(lifecycle: .saved, origin: .own, transcript: .none, audioAvailable: true),
            title: "Test",
            start: nil,
            durationMs: 60_000,
            speakers: [],
            quote: nil,
            notes: [],
            audioFiles: [tempRoot.appendingPathComponent("a.wav")],
            issues: []
        )
        #expect(!meeting.hasPartialTranscriptProgress)
        #expect(!meeting.isStoppedPartialTranscript)

        meeting.hasRecognitionCache = true
        #expect(meeting.hasPartialTranscriptProgress)
        #expect(meeting.isStoppedPartialTranscript)

        meeting.hasRecognitionCache = false
        meeting.transcriptItems = [.init(speaker: "me", startMs: 0, endMs: 1200, text: "Hello")]
        #expect(meeting.hasPartialTranscriptProgress)
        #expect(meeting.isStoppedPartialTranscript)

        meeting.state.transcript = .done
        #expect(!meeting.isStoppedPartialTranscript)
    }
}
