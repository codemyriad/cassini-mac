// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Active pipeline step reported by a transcription worker (D121 / D-1412).
public enum TranscriptionStage: String, Codable, Equatable, Sendable, CaseIterable {
    case reading
    case preparing
    case words
    case speakers
    case saving

    public var stepKey: String {
        "transcribing.step.\(rawValue)"
    }
}

/// Structured progress snapshot emitted by a transcription worker onto `TranscriptionQueue`
/// for `TranscribingStatusView` and `TranscribingPresentation` (D121 / D-1412).
public struct TranscriptionStageProgress: Codable, Equatable, Sendable {
    public let stage: TranscriptionStage
    public let hasSpeakerStage: Bool
    public let resuming: Bool
    public let fraction: Double
    public let audioDoneMs: Int64
    public let speakersDoneMs: Int64
    public let speakersTotalMs: Int64

    public init(
        stage: TranscriptionStage,
        hasSpeakerStage: Bool,
        resuming: Bool,
        fraction: Double,
        audioDoneMs: Int64,
        speakersDoneMs: Int64 = 0,
        speakersTotalMs: Int64 = 0
    ) {
        self.stage = stage
        self.hasSpeakerStage = hasSpeakerStage
        self.resuming = resuming
        self.fraction = fraction.isFinite ? min(1.0, max(0.0, fraction)) : 0.0
        self.audioDoneMs = max(0, audioDoneMs)
        self.speakersDoneMs = max(0, speakersDoneMs)
        self.speakersTotalMs = max(0, speakersTotalMs)
    }
}

/// L-45: desktop engines publish retained words, not a live draft for reading.
/// Do not infer audio processed or pipeline stages from word timings:
/// silence, overlapping tracks and resumed jobs make those estimates misleading.
public struct TranscribingPresentation: Sendable {
    public let isActive: Bool
    public let canStop: Bool
    public let status: String
    public let timeLeft: String
    public let wordsSoFar: String
    public let audioDone: String
    public let batteryAtFinish: String
    public static let steps = ["transcribing.step.reading", "transcribing.step.preparing", "transcribing.step.words", "transcribing.step.speakers", "transcribing.step.saving"]
    public static func isActive(_ state: MeetingState) -> Bool {
        state.lifecycle == .saved && [.queued, .running].contains(state.transcript)
    }
    /// Project the system's discharge estimate across the worker's remaining ETA.
    /// Unknown estimates, AC power and absent batteries are supplied as nil.
    public static func batteryAtFinish(etaMinutes: Int64?, chargePercent: Double?, secondsRemaining: Double?) -> Int? {
        guard let etaMinutes, etaMinutes >= 0, let chargePercent,
              chargePercent.isFinite, (0...100).contains(chargePercent),
              let secondsRemaining, secondsRemaining.isFinite, secondsRemaining > 0 else { return nil }
        let fraction = max(0, 1 - Double(etaMinutes) * 60 / secondsRemaining)
        return Int((chargePercent * fraction).rounded())
    }

    public init(state: MeetingState, readOnly: Bool, wordCount: Int, durationMs: Int64?,
                batteryPercentAtFinish: Int? = nil,
                language: CassiniLanguage = .system, locale: Locale = .current) {
        isActive = Self.isActive(state)
        canStop = isActive && !readOnly
        let catalog = LibraryLocalization.shared
        func text(_ id: String, _ values: [String:String] = [:]) -> String {
            catalog.text(id, values, language:language, locale:locale)
        }
        if let eta = state.etaMinutes, eta > 0 {
            status = text("transcribing.heading") + " · " + text("transcribing.eta.minutes", ["n":String(eta)])
            timeLeft = text("transcribing.stat.timeLeftValue", ["n":String(eta)])
        } else if state.etaMinutes == 0 {
            // Keep the provisional under-minute catalog wording (STATUS-BADGES.md).
            status = text("states.badge.transcribing.underMinute")
            timeLeft = text("transcribing.stat.timeLeftValue", ["n":"1"])
        } else {
            status = text("states.badge.transcribing.noEta")
            timeLeft = "—"
        }
        wordsSoFar = max(0, wordCount).formatted(.number.locale(locale))
        audioDone = durationMs.flatMap { $0 > 0 ? LibraryFormat.position($0) : nil }
            .map { text("transcribing.stat.audioDoneValue", ["done":"—", "total":$0]) } ?? "—"
        batteryAtFinish = batteryPercentAtFinish.flatMap { (0...100).contains($0) ? $0 : nil }
            .map { text("transcribing.stat.batteryValue", ["percent":String($0)]) } ?? "—"
    }
}
