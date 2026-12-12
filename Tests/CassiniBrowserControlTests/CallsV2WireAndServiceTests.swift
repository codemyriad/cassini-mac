// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Testing
import CassiniKit
@testable import CassiniBrowserControl

@Suite struct CallsV2WireAndServiceTests {
    private func pcm16Tone(amplitude: Double, sampleRate: Int = 48_000, channels: Int = 1, durationMs: Int) -> Data {
        let frames = (sampleRate * durationMs) / 1000
        var samples = [Int16](repeating: 0, count: frames * channels)
        for i in 0..<frames {
            // 440 Hz sine wave with RMS = amplitude / sqrt(2) -> scale by sqrt(2) so RMS == amplitude
            let v = sin(2.0 * Double.pi * 440.0 * Double(i) / Double(sampleRate)) * amplitude * sqrt(2.0)
            let clamped = max(-1.0, min(1.0, v))
            let s = Int16(clamped * 32767.0).littleEndian
            for c in 0..<channels { samples[i * channels + c] = s }
        }
        return samples.withUnsafeBytes { Data($0) }
    }

    @Test func remoteSpeechDetectorThresholdAndAccumulation() {
        var detector = RemoteSpeechDetector(sampleRate: 48_000, channels: 1)
        // -60 dBFS (below -50 dBFS threshold) for 2 seconds -> never triggers speech.
        let quiet = pcm16Tone(amplitude: pow(10.0, -60.0 / 20.0), durationMs: 2000)
        #expect(detector.feed(pcm16LE: quiet) == 0)
        #expect(!detector.hasSpeech)

        // -45 dBFS (above -50 dBFS threshold) for 600 ms -> not yet 1000 ms.
        let loud600 = pcm16Tone(amplitude: pow(10.0, -45.0 / 20.0), durationMs: 600)
        #expect(detector.feed(pcm16LE: loud600) == 600)
        #expect(!detector.hasSpeech)

        // Another 400 ms at -45 dBFS -> reaches 1000 ms -> speech detected!
        let loud400 = pcm16Tone(amplitude: pow(10.0, -45.0 / 20.0), durationMs: 400)
        #expect(detector.feed(pcm16LE: loud400) == 400)
        #expect(detector.hasSpeech)
    }

    @Test func ownedBrowserCaptureTracksRemoteSpeechAndIgnoresLocal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cassini-speech-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let capture = try OwnedBrowserCapture(parent: root, title: "Speech test", microphone: true, browser: true, captureLocal: true, managedBrowser: true)
        try capture.browserTrack(id: "local-1", label: "Me", kind: "local", sampleRate: 48_000, channels: 1)
        try capture.browserTrack(id: "remote-1", label: "Alice", kind: "remote", sampleRate: 48_000, channels: 1)

        // Loud local audio for 1.5 s must NOT count as remote speech.
        let loud = pcm16Tone(amplitude: pow(10.0, -30.0 / 20.0), durationMs: 1500)
        try capture.browserAudio(id: "local-1", sequence: 0, offsetMs: 0, pcm: loud)
        #expect(!capture.snapshot.hasRemoteSpeech)

        // Loud remote audio for 1.0 s MUST latch hasRemoteSpeech.
        let remote1s = pcm16Tone(amplitude: pow(10.0, -40.0 / 20.0), durationMs: 1000)
        try capture.browserAudio(id: "remote-1", sequence: 0, offsetMs: 0, pcm: remote1s)
        #expect(capture.snapshot.hasRemoteSpeech)
        try await capture.finish()
    }

    @Test func diagnosticHistory7DayRetentionSafetyCapContentFreeAndPurge() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cassini-diag-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("call-diagnostics.json")

        final class Clock: @unchecked Sendable {
            var wallMs: Int64 = 1_700_000_000_000
            var monoMs: Int64 = 1000
        }
        let clock = Clock()
        let history = CallDiagnosticHistory(storageURL: file, wallClockMs: { clock.wallMs }, monotonicClockMs: { clock.monoMs })

        let peer = UUID()
        let recA = UUID()
        let recB = UUID()

        let e1 = history.record(peer: peer, tabID: 42, event: .callStarted, reason: "connected", recordingID: recA)
        #expect(e1.tabAlias == 1, "Never exposes raw tabId 42")
        clock.monoMs += 500
        _ = history.record(peer: peer, tabID: 42, event: .recordingStarted, reason: "auto", recordingID: recA)
        clock.monoMs += 1000
        // Reason sanitization strips free-form URL/title characters.
        let e3 = history.record(peer: peer, tabID: 99, event: .callStarted, reason: "https://secret.example/room?x=1", recordingID: recB)
        #expect(!e3.reason.contains("/") && !e3.reason.contains(":") && !e3.reason.contains("?"))
        #expect(e3.tabAlias == 2)

        // Purge recording A removes only A's entries and keeps B's.
        history.purge(recordingID: recA)
        #expect(history.snapshot().count == 1)
        #expect(history.snapshot().first?.recordingID == recB)

        // Persistence across reload.
        history.flush()
        let reloaded = CallDiagnosticHistory(storageURL: file, wallClockMs: { clock.wallMs }, monotonicClockMs: { clock.monoMs })
        #expect(reloaded.snapshot().count == 1)
        let copyText = reloaded.formatForCopyDetails(recordingID: recB)
        #expect(copyText.contains("tab#2") && copyText.contains("callStarted"))

        // Advance past 7 days -> old entries pruned automatically.
        clock.wallMs += CallDiagnosticHistory.retentionMs + 1
        #expect(reloaded.snapshot().isEmpty)
    }

    @Test func registryParsesCallsV2WireMessagesAndRejectsLegacyDualStart() throws {
        var registry = BrowserControlRegistry()
        let peer = UUID()
        try registry.connect(.init(id: peer, role: .control, browser: "Chrome"))

        try registry.receive(try JSONSerialization.data(withJSONObject: [
            "type": "hello", "version": 1,
            "capabilities": ["independent-sessions-v1", "multi-stream-v1", "sender-me-v1", "page-state-v1", "calls-v2"]
        ]), from: peer)
        #expect(registry.snapshots.first?.supportsCallsV2 == true)
        #expect(registry.snapshots.first?.callsV2Configured == false)

        try registry.receive(try JSONSerialization.data(withJSONObject: [
            "type": "configured", "capabilities": ["calls-v2"]
        ]), from: peer)
        #expect(registry.snapshots.first?.callsV2Configured == true)

        // Health with `unavailable` state is accepted and never produces reloadTabs.
        try registry.receive(try JSONSerialization.data(withJSONObject: [
            "type": "status", "recording": false, "tabId": NSNull(), "path": NSNull(), "message": "Ready", "sessions": [],
            "browserHealth": [
                "worker": "ready", "nativeControl": "connected", "extensionVersion": "0.2.47", "extensionInstance": "inst-1",
                "state": "unavailable", "tabs": [["tabId": 5, "state": "unavailable", "hookSeen": false, "relayAlive": false]]
            ]
        ]), from: peer)
        let snap = try #require(registry.snapshots.first)
        #expect(snap.browserHealth?.state == .unavailable)
        #expect(snap.reloadTabs.isEmpty)
        #expect(!snap.automaticUnverified)

        // Pushed callStarted & callEnded events.
        try registry.receive(try JSONSerialization.data(withJSONObject: [
            "type": "callStarted", "tabId": 5, "callId": "call-xyz"
        ]), from: peer)
        try registry.receive(try JSONSerialization.data(withJSONObject: [
            "type": "callEnded", "tabId": 5, "callId": "call-xyz", "reason": "peersClosed"
        ]), from: peer)
        let events = registry.drainEvents()
        #expect(events == [
            .callStarted(key: .init(peer: peer, tabID: 5), callID: "call-xyz"),
            .callEnded(key: .init(peer: peer, tabID: 5), callID: "call-xyz", reason: .peersClosed)
        ])

        // calls-v2 meetings row with service, hook, callId.
        try registry.receive(try JSONSerialization.data(withJSONObject: [
            "type": "meetings", "meetings": [[
                "tabId": 5, "title": "Standup", "url": "https://meet.google.com/abc-defg-hij",
                "sourceCount": 1, "heard": true, "service": "Google Meet", "hook": "ready", "callId": "call-2"
            ]]
        ]), from: peer)
        let meeting = try #require(registry.snapshots.first?.meetings.first)
        #expect(meeting.service == "Google Meet")
        #expect(meeting.hook == "ready")
        #expect(meeting.callID == "call-2")

        // calls-v2 popup recordRequest (valid).
        _ = registry.drainEvents()
        try registry.receive(try JSONSerialization.data(withJSONObject: [
            "type": "recordRequest", "requestId": "popup-1", "action": "start", "tabId": 5, "callId": "call-2"
        ]), from: peer)
        #expect(registry.drainEvents() == [
            .recordRequest(.init(requestID: "popup-1", key: .init(peer: peer, tabID: 5), action: .start(callID: "call-2")))
        ])

        // Legacy dual Start shape (mixing title/url/callGeneration) is rejected under greenfield calls-v2.
        #expect(throws: BrowserControlStateError.self) {
            try registry.receive(try JSONSerialization.data(withJSONObject: [
                "type": "recordRequest", "requestId": "popup-bad", "action": "start", "tabId": 5, "title": "Old", "url": "https://meet.google.com/abc"
            ]), from: peer)
        }
    }

    @Test func serviceNegotiatesCallsV2AndPushesStartStopOverPipe() throws {
        let root = URL(fileURLWithPath: "/private/tmp/c2-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }

        let diagnostics = CallDiagnosticHistory(storageURL: nil)
        let service = BrowserControlService(
            changed: { _ in },
            completed: { _, _ in },
            diagnostics: diagnostics
        )
        try service.start(root: root)
        defer { service.stop() }
        service.setAutoRecord(true, microphone: true)

        let client = try PipeEndpoint(root: root, role: .control, browser: "Chrome")
        let send: ([String: Any]) throws -> Void = { obj in
            try client.send(try JSONSerialization.data(withJSONObject: obj))
        }
        let read: () throws -> JSON = {
            let data = try #require(try client.receive(deadline: DispatchTime.now().uptimeNanoseconds + 3_000_000_000))
            return try JSONParser.parse(data)
        }

        try send(["type": "hello", "version": 1, "capabilities": ["independent-sessions-v1", "multi-stream-v1", "sender-me-v1", "page-state-v1", "calls-v2"]])
        let configure = try read()
        #expect(configure["type"]?.string == "configure")
        #expect(configure["capabilities"]?.array == [.string("calls-v2")])

        try send(["type": "configured", "capabilities": ["calls-v2"]])
        try send(["type": "status", "recording": false, "tabId": NSNull(), "path": NSNull(), "message": "Ready", "sessions": []])

        // Pushed callStarted triggers automatic Start immediately!
        try send(["type": "callStarted", "tabId": 9, "callId": "call-live-1"])
        let startCmd = try read()
        #expect(startCmd["type"]?.string == "command")
        #expect(startCmd["action"]?.string == "start")
        #expect(startCmd["tabId"]?.int == 9)

        // Pushed callEnded (peersClosed) triggers Stop with reason callEnded!
        try send(["type": "callEnded", "tabId": 9, "callId": "call-live-1", "reason": "peersClosed"])
        let stopCmd = try read()
        #expect(stopCmd["type"]?.string == "command")
        #expect(stopCmd["action"]?.string == "stop")
        #expect(stopCmd["tabId"]?.int == 9)
        #expect(stopCmd["reason"]?.string == "callEnded")

        // Diagnostic history recorded content-free transitions.
        let events = diagnostics.snapshot().map(\.event)
        #expect(events.contains(.callStarted))
        #expect(events.contains(.recordingStarted))
        #expect(events.contains(.callEnded))
        #expect(events.contains(.recordingStopped))
    }
}
