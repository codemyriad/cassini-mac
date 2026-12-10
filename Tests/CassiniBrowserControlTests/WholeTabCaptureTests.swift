// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
import CassiniKit
import CassiniRecording
import CassiniSpectrogram
@testable import CassiniBrowserControl

/// D-1419: whole-tab (`mode == "tab"` / `kind == "tab"`) browser captures started as
/// `independent: true` service captures are exempt from `BrowserCallPolicy` call-lifecycle
/// stops (`sourceCount == 0` / `callEnded` / `fallback`) and deliver live `"others"`
/// spectrogram frames.
@Suite struct WholeTabCaptureTests {
    private final class VirtualClock: @unchecked Sendable {
        private let lock = NSLock()
        private var ms = 0.0
        func set(_ value: Double) { lock.withLock { ms = value } }
        func read() -> Double { lock.withLock { ms } }
    }

    private func tempDir() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cassini-wholetab-" + UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        return root
    }

    private func tone(frames: Int = 4800, channels: Int = 2, sampleRate: Double = 48000) -> Data {
        var values = [Int16](repeating:0,count:frames*channels)
        for index in 0..<frames {
            let sample = Int16(8000*sin(2*Double.pi*440*Double(index)/sampleRate)).littleEndian
            for channel in 0..<channels { values[index*channels+channel] = sample }
        }
        return values.withUnsafeBytes { Data($0) }
    }

    private func drain(_ session: SpectrogramSession, at ms: Double) async -> SpectrogramSession.Frame {
        await withCheckedContinuation { continuation in
            session.requestFrame(nowMs:ms) { continuation.resume(returning:$0) }
        }
    }

    @Test func wholeTabDetectionAndFollowsCallExemption() {
        #expect(BrowserCallPolicy.isWholeTab(mode:"tab"))
        #expect(BrowserCallPolicy.isWholeTab(trackKinds:["tab"]))
        #expect(BrowserCallPolicy.isWholeTab(discoveredKinds:["tab"]))
        #expect(!BrowserCallPolicy.isWholeTab(mode:"tracks",trackKinds:["remote"],discoveredKinds:["remote"]))
        #expect(!BrowserCallPolicy.isWholeTab())

        #expect(!BrowserCallPolicy.followsCall(source:"chromium",keyed:true,events:[],wholeTab:true))
        #expect(BrowserCallPolicy.followsCall(source:"chromium",keyed:true,events:[],wholeTab:false))
        #expect(BrowserCallPolicy.followsCall(source:"chromium",keyed:true,events:[]))
    }

    @Test func discoveryOnlyWholeTabRefreshesSnapshotWithoutModeOrTrack() async throws {
        let root = try tempDir(); defer { try? FileManager.default.removeItem(at:root) }
        let notified = AsyncStream<OwnedCaptureSnapshot>.makeStream()
        let capture = try OwnedBrowserCapture(parent:root,title:"Discovery only tab",microphone:false,browser:true,captureLocal:false,managedBrowser:true) { snapshot in
            notified.continuation.yield(snapshot)
        }
        capture.enableSourceOutcomes()

        // Before discovery, snapshot has no discovered sources and is not yet whole-tab.
        let before = capture.snapshot
        #expect(before.manifest.tracks.isEmpty)
        #expect(!BrowserCallPolicy.isWholeTab(mode:nil,trackKinds:before.manifest.tracks.map(\.kind),
                                              discoveredKinds:before.manifest.captureOutcome?.sources.map(\.kind) ?? []))

        // Discover a kind="tab" source alone — no track declared, no mode="tab" supplied.
        try capture.discover([.init(sourceTrackId:"tab-src-only",kind:"tab",label:"Tab audio",failed:false)])

        let snap = capture.snapshot
        #expect(snap.manifest.tracks.isEmpty,"No track has been declared yet")
        #expect(snap.manifest.captureOutcome?.sources.map(\.kind) == ["tab"],
                "OwnedBrowserCapture.discover() must refresh the cached snapshot immediately")

        let wholeTab = BrowserCallPolicy.isWholeTab(mode:nil,trackKinds:snap.manifest.tracks.map(\.kind),
                                                    discoveredKinds:snap.manifest.captureOutcome?.sources.map(\.kind) ?? [])
        #expect(wholeTab,"Discovery alone must identify a whole-tab capture when mode is omitted and no track is declared")
        #expect(!BrowserCallPolicy.followsCall(source:snap.manifest.source,keyed:true,events:snap.manifest.events ?? [],wholeTab:wholeTab))

        // A control gap / zero-source observation must not trigger system fallback or callEnded.
        var policy = BrowserCallPolicy(resumeCapture:true,heard:true)
        let committed = CaptureSourceState(events:snap.manifest.events ?? [],atMs:.infinity)
        let gapObservation = BrowserCallPolicy.Observation(
            page:nil,rowPresent:false,sourceCount:0,sourceCountKnown:true,
            heard:true,controlAlive:false,pcmLive:false,transportAlive:snap.transportAlive
        )
        #expect(BrowserCallPolicy.decide(pending:false,policy:&policy,now:0,gapObservation,
            source:committed.source,reason:committed.reason,others:snap.others,restoreReady:false,wholeTab:wholeTab) == nil)
        #expect(BrowserCallPolicy.decide(pending:false,policy:&policy,now:45,gapObservation,
            source:committed.source,reason:committed.reason,others:snap.others,restoreReady:false,wholeTab:wholeTab) == nil)

        // The changed callback also receives the refreshed snapshot with captureOutcome populated.
        var iterator = notified.stream.makeAsyncIterator()
        let published = try #require(await iterator.next())
        #expect(published.manifest.captureOutcome?.sources.map(\.kind) == ["tab"])

        notified.continuation.finish()
        try await capture.finish()
    }

    @Test func wholeTabPolicyExemptsCallLifecycleAndHonoursTabCloseAndNavigation() {
        // Non-WebRTC tab (no meeting row, zero sources, even with heard=true or control/transport gaps)
        // never triggers fallback, callEnded, pageGone, or resume asks.
        var policy = BrowserCallPolicy(resumeCapture:true,callGeneration:"call-A",heard:true)
        var resumeAsks = 0
        let observations: [(TimeInterval,BrowserCallPolicy.Observation)] = [
            (0,   .init(page:.present,rowPresent:false,sourceCount:nil,sourceCountKnown:false,heard:false)),
            (2.5, .init(page:.present,rowPresent:true,sourceCount:0,sourceCountKnown:true,heard:true)),
            (10,  .init(page:.present,rowPresent:false,sourceCount:0,sourceCountKnown:true,heard:false)),
            (35,  .init(page:.present,rowPresent:true,sourceCount:0,sourceCountKnown:true,heard:true)),
            (60,  .init(page:nil,rowPresent:false,sourceCount:nil,sourceCountKnown:false,controlAlive:false,pcmLive:false,transportAlive:false)),
            (180, .init(page:nil,rowPresent:false,sourceCount:nil,sourceCountKnown:false,controlAlive:false,pcmLive:false,transportAlive:false)),
        ]
        for (now, observation) in observations {
            let action = BrowserCallPolicy.decide(pending:false,policy:&policy,now:now,observation,
                source:"browser",reason:"start",others:true,restoreReady:false,wholeTab:true) { resumeAsks += 1 }
            #expect(action == nil,"Whole-tab capture must survive without fallback or callEnded at t=\(now)")
        }
        #expect(resumeAsks == 0)

        // Tab close honours tabClosedGrace (2 s) and stops with .tabClosed.
        let closedAt200 = BrowserCallPolicy.Observation(page:.closed,rowPresent:false,sourceCount:nil,sourceCountKnown:false,pageObservedAt:200)
        #expect(BrowserCallPolicy.decide(pending:false,policy:&policy,now:201,closedAt200,
            source:"browser",reason:"start",others:true,restoreReady:false,wholeTab:true) == nil)
        #expect(BrowserCallPolicy.decide(pending:false,policy:&policy,now:202,closedAt200,
            source:"browser",reason:"start",others:true,restoreReady:false,wholeTab:true) == .stop(.tabClosed))
        #expect(BrowserCallPolicy.decide(pending:false,policy:&policy,now:205,closedAt200,
            source:"browser",reason:"start",others:true,restoreReady:false,wholeTab:true) == nil,"Terminal stop fires once")

        // Navigation stops a whole-tab capture with .pageGone.
        var navPolicy = BrowserCallPolicy()
        #expect(BrowserCallPolicy.decide(pending:false,policy:&navPolicy,now:5,
            .init(page:.present,rowPresent:false,sourceCount:0,sourceCountKnown:true),
            source:"browser",reason:"start",others:true,restoreReady:false,wholeTab:true) == nil)
        #expect(BrowserCallPolicy.decide(pending:false,policy:&navPolicy,now:6,
            .init(page:.navigating,rowPresent:false,sourceCount:nil,sourceCountKnown:false),
            source:"browser",reason:"start",others:true,restoreReady:false,wholeTab:true) == .stop(.pageGone))
        #expect(BrowserCallPolicy.decide(pending:false,policy:&navPolicy,now:7,
            .init(page:.navigating,rowPresent:false,sourceCount:nil,sourceCountKnown:false),
            source:"browser",reason:"start",others:true,restoreReady:false,wholeTab:true) == nil)
    }

    @Test func callOwnershipDoesNotEndWholeTabOnCallGenerationChange() {
        let peerID = UUID(), captureUUID = UUID()
        let key = BrowserMeetingKey(peer:peerID,tabID:42)
        var ownership = CallOwnership()
        ownership.bind(captureUUID,.init(key:key,callGeneration:"call-A",
            follows:BrowserCallPolicy.followsCall(source:"chromium",keyed:true,events:[],wholeTab:true),recording:true))
        let peer = BrowserControlPeerSnapshot(
            id:peerID,browser:"Google Chrome",browserInstance:nil,reconciled:true,independent:true,
            meetings:[.init(key:key,title:"Tab",url:"https://example.com",sourceCount:0,heard:false,pageState:.present,callGeneration:"call-B")],
            captures:[.init(key:key,captureID:"tab-cap",path:nil,recording:true,stopping:false,tracks:1,pageState:.present,callGeneration:"call-A",mode:"tab")],
            interrupted:[]
        )
        let follow = ownership.follow(captureUUID,captureID:"tab-cap",peers:[peer])
        #expect(follow.end == nil,"Whole-tab capture must not end on callGeneration change")
        #expect(ownership.lostCalls.isEmpty)
    }

    @Test func controlRegistryParsesWholeTabModeFromStatus() throws {
        var registry = BrowserControlRegistry(clock:{ 10 })
        let peer = BrowserPeer(id:UUID(),role:.control,browser:"Google Chrome",browserInstance:nil)
        try registry.connect(peer)
        let hello = try JSONSerialization.data(withJSONObject:[
            "type":"hello","version":1,"capabilities":["independent-sessions-v1","multi-stream-v1","page-state-v1"]
        ])
        _ = try registry.receive(hello,from:peer.id)
        let status = try JSONSerialization.data(withJSONObject:[
            "type":"status","recording":true,"tabId":7,"path":NSNull(),"message":"Recording the whole tab",
            "sessions":[[
                "recording":true,"tabId":7,"path":NSNull(),"message":"Recording the whole tab",
                "captureId":"tab-session-7","mode":"tab","pageState":"present","tracks":1
            ]]
        ])
        _ = try registry.receive(status,from:peer.id)
        let capture = try #require(registry.snapshots.first?.captures.first)
        #expect(capture.mode == "tab")
        #expect(capture.captureID == "tab-session-7")
    }

    @Test func nonWebRTCWholeTabRecordingSurvivesPastTenSecondsAndDeliversOthersSpectrogramFrames() async throws {
        let root = try tempDir(); defer { try? FileManager.default.removeItem(at:root) }
        let capture = try OwnedBrowserCapture(parent:root,title:"YouTube video",microphone:false,browser:true,captureLocal:false,managedBrowser:true)
        capture.enableSourceOutcomes()

        let clock = VirtualClock()
        let spectrogram = SpectrogramSession(clock:{ clock.read() })
        spectrogram.setVisible(true)
        capture.pcmObservers.set(spectrogram)

        try capture.discover([.init(sourceTrackId:"tab-src-1",kind:"tab",label:"Tab audio",failed:false)])
        try capture.browserTrack(id:"tab-wire-1",label:"Tab audio",kind:"tab",sampleRate:48000,channels:2,sourceTrackId:"tab-src-1")

        let pcm = tone(frames:4800,channels:2,sampleRate:48000) // 100 ms per chunk
        var policy = BrowserCallPolicy()
        var othersColumns = 0
        var othersNonZeroEnergy = false
        var meColumns = 0

        // Simulate 12 seconds (> 10 s) of a non-WebRTC whole-tab recording (zero WebRTC sources).
        for step in 0..<120 {
            let offsetMs = Double(step) * 100.0
            let nowSec = offsetMs / 1000.0
            clock.set(offsetMs + 100.0)
            try capture.browserAudio(id:"tab-wire-1",sequence:step,offsetMs:offsetMs,pcm:pcm)

            let snap = capture.snapshot
            let wholeTab = BrowserCallPolicy.isWholeTab(
                mode:"tab",
                trackKinds:snap.manifest.tracks.map(\.kind),
                discoveredKinds:snap.manifest.captureOutcome?.sources.map(\.kind) ?? []
            )
            #expect(wholeTab)
            #expect(!BrowserCallPolicy.followsCall(source:snap.manifest.source,keyed:true,events:snap.manifest.events ?? [],wholeTab:wholeTab))

            let committed = CaptureSourceState(events:snap.manifest.events ?? [],atMs:.infinity)
            let observation = BrowserCallPolicy.Observation(
                page:.present,rowPresent:false,sourceCount:0,sourceCountKnown:true,
                heard:false,controlAlive:true,pcmLive:true,transportAlive:snap.transportAlive
            )
            let action = BrowserCallPolicy.decide(pending:false,policy:&policy,now:nowSec,observation,
                source:committed.source,reason:committed.reason,others:snap.others,restoreReady:false,wholeTab:wholeTab)
            #expect(action == nil,"Whole-tab capture must not stop or fall back at \(nowSec)s")

            if step % 10 == 9 {
                let frame = await drain(spectrogram,at:offsetMs + 100.0)
                othersColumns += frame.others.count
                meColumns += frame.me.count
                if frame.others.contains(where:{ $0.bands.contains { $0 > 0 } }) {
                    othersNonZeroEnergy = true
                }
            }
        }

        let finalFrame = await drain(spectrogram,at:12_200.0)
        othersColumns += finalFrame.others.count
        meColumns += finalFrame.me.count
        if finalFrame.others.contains(where:{ $0.bands.contains { $0 > 0 } }) {
            othersNonZeroEnergy = true
        }

        let liveSnap = capture.snapshot
        #expect(liveSnap.phase == .recording)
        #expect(liveSnap.browserAlive)
        #expect(!liveSnap.isSystemFallback)
        #expect(othersColumns > 0,"Whole-tab recording must deliver spectrogram columns to the 'others' lane")
        #expect(othersNonZeroEnergy,"Whole-tab 'others' spectrogram columns must reflect the tab audio energy")
        #expect(meColumns == 0,"Whole-tab recording with microphone off must not emit 'me' spectrogram columns")

        // Tab close after 12 s is still honoured after tabClosedGrace (2 s).
        let closed = BrowserCallPolicy.Observation(page:.closed,rowPresent:false,sourceCount:nil,sourceCountKnown:false,pageObservedAt:12.0)
        #expect(BrowserCallPolicy.decide(pending:false,policy:&policy,now:13.0,closed,
            source:"browser",reason:"start",others:true,restoreReady:false,wholeTab:true) == nil)
        #expect(BrowserCallPolicy.decide(pending:false,policy:&policy,now:14.0,closed,
            source:"browser",reason:"start",others:true,restoreReady:false,wholeTab:true) == .stop(.tabClosed))

        capture.pcmObservers.set(nil)
        try await capture.finish()
        let savedTrack = try #require(capture.snapshot.manifest.tracks.first { $0.kind == "tab" })
        #expect(savedTrack.frames >= 48_000 * 10)
    }
}
