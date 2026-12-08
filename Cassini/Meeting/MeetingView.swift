// SPDX-License-Identifier: GPL-3.0-or-later
import CassiniLibrary
import AppKit
import SwiftUI

struct MeetingView: View {
    @Bindable var model: MeetingDetailModel
    let format: LibraryFormat
    @AppStorage("CassiniCompanionSuggestionDismissed", store: RecordingPreferences.defaults) private var suggestionDismissed = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var handScrolling = false
    @State private var expandedBackgroundRuns: Set<String> = []
    @State private var momentsExpanded = true
    @State private var rename = MeetingRenameCoordinator.shared
    @State private var scrollPosition = ScrollPosition(y: 0)
    @State private var findBarHeight: CGFloat = 52
    @State private var currentScrollOffset: CGFloat = 0
    @State private var currentRawOffset: CGFloat = 0
    @State private var currentTopInset: CGFloat = 0
    @State private var topFindHeaderPadding: CGFloat = 0
    @State private var maxScrollOffset: CGFloat = 0
    var showsCompanionSuggestion: Bool { !suggestionDismissed && !CaptureCollection.shared.connected }
    private var meeting: LibraryMeeting { model.meeting }
    private var isTranscribing: Bool {
        TranscribingPresentation.isActive(meeting.state) || TranscriptionQueue.shared.isQueuedOrActive(meeting.folder)
    }
    /// M11: paragraphs only; an aside is shown inside its host.
    private var visibleTurns: [MeetingPresentation.Turn] { model.visibleTurns }
    private func name(_ speaker: String) -> String { model.speakerName(speaker) }
    private func asides(_ turn: MeetingPresentation.Turn, includeBackground: Bool = false) -> [MeetingTranscriptText.Aside] {
        let backgroundIDs = meeting.backgroundSpeakerIDs
        return turn.asides.compactMap { aside in
            guard model.turns.indices.contains(aside.turn) else { return nil }
            let asideTurn = model.turns[aside.turn]
            if includeBackground {
                // Inside an expanded background host, foreground asides are promoted to their own rows.
                if !backgroundIDs.contains(asideTurn.speaker) { return nil }
            } else {
                if backgroundIDs.contains(asideTurn.speaker) { return nil }
            }
            let speaker = meeting.speaker(for:asideTurn.speaker)
            return .init(id:aside.turn,listeningWords:model.transcriptListening.words(in:aside.turn,listeningTo:model.listen.turn?.index),
                         after:aside.after,name:name(asideTurn.speaker),items:asideTurn.items,
                         speakerInk:CassiniTheme.nsSpeakerInk(speaker),speakerWash:CassiniTheme.nsSpeakerWash(speaker))
        }
    }
    /// D55.1 meeting.turn.over: the other speakers whose words overlap this turn.
    private var currentTurn: Int? {
        visibleTurns.last { turn in
            (turn.items + asides(turn).flatMap(\.items)).contains { $0.startMs <= model.positionMs && model.positionMs < $0.endMs }
        }?.id
    }
    private func colour(_ speaker: MeetingSpeaker?) -> Color {
        CassiniTheme.speakerInk(speaker)
    }
    private var hasCaptureFailure: Bool {
        CaptureCollection.shared.hasFailure
    }
    private var hasMeetingNotices: Bool {
        hasCaptureFailure || RecordingOverview.libraryDiskLine != nil || isTranscribing || issueLine != nil
    }
    private var meetingNotices: some View {
        VStack(alignment: .leading, spacing: 22) {
            if hasCaptureFailure {
                CaptureFailureBanner()
            }
            if let line = RecordingOverview.libraryDiskLine { Text(line).foregroundStyle(CassiniTheme.warningNotice) }
            if isTranscribing {
                TranscribingStatusView(meeting:meeting,horizontalPadding:0).accessibilityIdentifier("meeting-transcribing")
            }
            if let line = issueLine { InlineMeetingLine(id: line, actionID: meeting.state.transcript == .failed ? "common.tryAgain" : nil, action: meeting.state.transcript == .failed ? { TranscriptionQueue.shared.writeDown(model) } : nil).disabled(LibraryMoveCoordinator.shared.busy) }
        }
    }
    private var transcriptContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !isTranscribing && meeting.canWriteDown && meeting.state.transcript == .none {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(UXText.mac("imported.notTranscribed"))
                        .foregroundStyle(CassiniTheme.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("transcript-not-transcribed")
                    Button(UXText.text("common.writeDown")) {
                        TranscriptionQueue.shared.writeDown(model)
                    }
                    .buttonStyle(PageSecondaryButtonStyle())
                    .disabled(LibraryMoveCoordinator.shared.busy || TranscriptionQueue.shared.isStopping(meeting.folder))
                    .accessibilityIdentifier("meeting-write-down")
                }
            }
            if meeting.hasNoSpeech {
                // A Library move disables Write down again only (the line disables it); the
                // permission hint's Open System Settings stays available, as in Recording details.
                NoSpeechTranscriptLine(action:meeting.canWriteDown ? { TranscriptionQueue.shared.writeDown(model) } : nil,meeting:meeting)
            }
            if !isTranscribing, showsCompanionSuggestion { companionCard }
            if !meeting.moments.isEmpty { markedMomentsCard }
            MeetingTranscriptRows(model: model, expandedBackgroundRuns: $expandedBackgroundRuns)
        }
    }
    private var bottomPlayerBar: some View {
        VStack(spacing: 8) {
            if !isTranscribing, let presentation = model.listeningPresentation {
                ListeningBar(model:model,presentation:presentation,colour:colour(model.listen.speaker.flatMap { meeting.speaker(for:$0) }))
            }
            playerBar
                .animation(nil, value: model.listen.active)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 10)
    }
    private struct TranscriptScrollMetrics: Equatable {
        var offset: CGFloat
        var rawOffset: CGFloat
        var topInset: CGFloat
        var maxOffset: CGFloat
    }

    private func updateCompactHeader(forOffset offset: CGFloat) {
        // D-1199 item 25: fade in and rise 6 pt over the 30 pt in which the big title slides under the toolbar.
        let progress = min(1, max(0, (offset - 18) / 30))
        if abs(model.compactHeaderProgress - progress) > 0.002 {
            model.compactHeaderProgress = progress
        }
        let shouldShowCompact = progress > 0.5
        if model.compactHeader != shouldShowCompact {
            model.compactHeader = shouldShowCompact
        }
    }

    private func scrollToTurn(_ turnID: Int, animated: Bool = false) {
        let entryID = MeetingPresentation.TranscriptDisplayEntry.turn(turnID).id
        if animated {
            withAnimation {
                scrollPosition.scrollTo(id: entryID, anchor: .center)
            }
        } else {
            scrollPosition.scrollTo(id: entryID, anchor: .center)
        }
    }

    private func updateTopFindHeaderSpacing(visible: Bool) {
        if visible {
            if currentScrollOffset <= 1 {
                topFindHeaderPadding = findBarHeight
            }
        } else if topFindHeaderPadding > 0 {
            let remaining = min(topFindHeaderPadding, max(0, currentScrollOffset))
            topFindHeaderPadding = remaining <= 1 ? 0 : remaining
        }
    }

    var body: some View {
        Group {
            let scroll = ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    MeetingPaneHeader(model: model, format: format)
                    if hasMeetingNotices {
                        meetingNotices
                    }
                    transcriptContent
                }
                .padding(.horizontal, 44)
                .padding(.top, 12 + topFindHeaderPadding)
                .padding(.bottom, 16)
                .background {
                    LegacyScrollBarTopInsetBridge(topInset: model.find.visible ? findBarHeight : 0)
                }
            }
            .scrollPosition($scrollPosition)
            .contentMargins(.top, model.find.visible ? findBarHeight : 0, for: .scrollIndicators)
            .cassiniTopScrollEdge(
                fadeRampDistance: model.find.visible ? 18 : 30,
                extraTopInset: model.find.visible ? findBarHeight : 0
            )
            .modifier(MeetingScrollEdgeModifier())
            .accessibilityIdentifier("meeting-transcript")
            .onAppear {
                updateTopFindHeaderSpacing(visible: model.find.visible)
            }
            .onScrollPhaseChange { _,phase in
                handScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
            }
            .onScrollGeometryChange(for: TranscriptScrollMetrics.self) { geometry in
                let topInset = geometry.contentInsets.top
                let rawOffset = geometry.contentOffset.y
                let offset = max(0, rawOffset + topInset)
                let maxOffset = max(
                    0,
                    geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom - geometry.containerSize.height
                )
                return TranscriptScrollMetrics(offset: offset, rawOffset: rawOffset, topInset: topInset, maxOffset: maxOffset)
            } action: { _, metrics in
                maxScrollOffset = metrics.maxOffset
                currentScrollOffset = metrics.offset
                currentRawOffset = metrics.rawOffset
                currentTopInset = metrics.topInset
                if model.find.visible {
                    if topFindHeaderPadding < findBarHeight, metrics.offset < findBarHeight {
                        let needed = metrics.offset <= 1 ? findBarHeight : min(findBarHeight, max(topFindHeaderPadding, findBarHeight - metrics.offset))
                        if abs(needed - topFindHeaderPadding) > 0.5 {
                            topFindHeaderPadding = needed
                        }
                    }
                } else if topFindHeaderPadding > 0, metrics.offset < topFindHeaderPadding {
                    topFindHeaderPadding = metrics.offset <= 1 ? 0 : max(0, metrics.offset)
                }
                updateCompactHeader(forOffset: max(0, metrics.offset - topFindHeaderPadding))
                if handScrolling { model.handScrolledTranscript() }
            }
            .onChange(of: model.find.visible) { _, visible in
                updateTopFindHeaderSpacing(visible: visible)
            }
            .onChange(of: model.find.selected) { _, match in
                if let match {
                    model.handScrolledTranscript()
                    scrollToTurn(match.paragraph)
                }
            }
            .task(id: RevealRequest(tab: model.tab, revision: model.turnsRevision,
                                    turn: model.revealTurnID, position: model.revealPositionMs)) {
                guard model.tab == .transcript else { return }
                // A tab switch inserts lazy transcript rows; reveal only after they mount.
                await Task.yield()
                guard !Task.isCancelled else { return }
                if model.revealTurnID != nil || model.revealPositionMs != nil {
                    revealSearchHit()
                } else if let turn = model.listeningHost {
                    scrollToTurn(turn)
                }
            }
            .onChange(of:model.followRevision) { _,_ in
                if let host = model.listeningHost {
                    scrollToTurn(host, animated: !reduceMotion)
                }
            }
            .onChange(of:model.listen.turn?.index) { _,_ in
                if model.canFollowTranscript, let host = model.listeningHost {
                    scrollToTurn(host, animated: !reduceMotion)
                }
            }
            .onChange(of: currentTurn) { _, turn in
                if model.canFollowTranscript, let turn = model.transcriptListening.followHost(forReading:turn,listeningTo:model.listen.turn?.index) {
                    scrollToTurn(turn, animated: !reduceMotion)
                }
            }
            Group {
                #if compiler(>=6.2)
                if #available(macOS 26.0, *) {
                    scroll.safeAreaInset(edge: .bottom, spacing: 0) {
                        bottomPlayerBar
                    }
                } else {
                    VStack(spacing: 0) {
                        scroll
                        bottomPlayerBar.padding(.top, 6)
                    }
                }
                #else
                VStack(spacing: 0) {
                    scroll
                    bottomPlayerBar.padding(.top, 6)
                }
                #endif
            }
            .overlay(alignment: .topLeading) {
                #if DEBUG
                if ProcessInfo.processInfo.environment["CASSINI_HOSTED_SCREENSHOTS"] == "1" {
                    Text(verbatim: "offset=\(Int(currentScrollOffset.rounded()));max=\(Int(maxScrollOffset.rounded()));locked=0;sel=\(model.find.selected?.paragraph.description ?? "none");rawY=\(Int(currentRawOffset.rounded()));inTop=\(Int(currentTopInset.rounded()))")
                        .font(.system(size: 1))
                        .opacity(0.001)
                        .frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("meeting-transcript-scroll-state")
                }
                #endif
            }
            .overlay(alignment: .top) {
                if model.find.visible {
                    MeetingFindBar(model: model.find) { model.tab = .transcript }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            if height > 1, abs(findBarHeight - height) > 0.5 {
                                findBarHeight = height
                                if model.find.visible, topFindHeaderPadding > 0, currentScrollOffset <= 1 {
                                    topFindHeaderPadding = height
                                }
                            }
                        }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration:0.16),value:model.listen.active)
        .font(.system(size: 13)).foregroundStyle(CassiniTheme.ink)
        .background(CassiniTheme.meetingPageBackground)
        .accessibilityElement(children: .contain).accessibilityIdentifier("meeting-page")
        .focusedSceneValue(\.listeningMeeting,model)
        .task(id: FindRequest(query: model.find.query, revision: model.turnsRevision,
                              language: UXText.language.rawValue, locale: UXText.locale.identifier,
                              names: meeting.speakerDisplayNames, mergedInto: meeting.mergedInto,
                              background: meeting.backgroundSpeakerIDs)) {
            await model.find.search(turns: model.turns, meeting: meeting, language: UXText.language, locale: UXText.locale)
        }
        .task(id: MomentPreviewRequest(moments: meeting.moments, revision: model.turnsRevision,
                                       language: UXText.language.rawValue, locale: UXText.locale.identifier,
                                       names: meeting.speakerDisplayNames, background: meeting.backgroundSpeakerIDs)) {
            await model.refreshMomentPreviews()
        }
        .onChange(of: meeting.libraryKey) { _, _ in
            currentScrollOffset = 0
            currentRawOffset = 0
            currentTopInset = 0
            topFindHeaderPadding = 0
            maxScrollOffset = 0
            expandedBackgroundRuns = []
            model.compactHeader = false
            model.compactHeaderProgress = 0
        }
    }
    private func revealSearchHit() {
        guard model.tab == .transcript else { return }
        let exact = model.revealTurnID.flatMap { id in visibleTurns.first { $0.id == id } }
        let fallbackID = model.revealPositionMs.flatMap { MeetingPresentation.readingTurn(at: $0, in: model.turns, background: meeting.backgroundSpeakerIDs) }
        let fallback = fallbackID.flatMap { id in visibleTurns.first { $0.id == id } }
        guard let target = exact ?? fallback else { return }
        scrollToTurn(target.id)
        model.revealTurnID = nil; model.revealPositionMs = nil
    }
    private struct RevealRequest: Equatable {
        let tab: MeetingDetailModel.Tab
        let revision: Int
        let turn: Int?
        let position: Int64?
    }
    private struct FindRequest: Hashable {
        let query: String
        let revision: Int
        let language: String
        let locale: String
        let names: [String:String]
        let mergedInto: [String:String]
        let background: Set<String>
    }
    private struct MomentPreviewRequest: Hashable {
        let moments: [MeetingMoment]
        let revision: Int
        let language: String
        let locale: String
        let names: [String: String]
        let background: Set<String>
    }

    private var autoTag: some View {
        Text(UXText.text("common.autoTag")).font(.system(size: 10.5)).foregroundStyle(CassiniTheme.secondaryInk).padding(.horizontal, 4)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(CassiniTheme.secondaryTagStroke))
            .help(UXText.text("common.autoTag.tooltip"))
    }
    private var issueLine: String? {
        if meeting.state.transcript == .failed { return "errors.transcribeFailed.line" }
        if meeting.state.transcript == .damaged { return "errors.transcriptDamaged.line" }
        return nil
    }
    private var markedMomentsCard: some View {
        let heading = UXText.text("moments.card.heading", ["count": String(meeting.moments.count)])
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                momentsExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "bookmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CassiniTheme.ink2)
                        .accessibilityHidden(true)
                    Text(heading)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(CassiniTheme.ink)
                    Spacer(minLength: 8)
                    Image(systemName: momentsExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(CassiniTheme.ink3)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(UXText.text("moments.card.toggle.a11y"))
            .accessibilityValue(heading)
            .accessibilityIdentifier("meeting-moments-toggle")

            if momentsExpanded {
                Rectangle().fill(CassiniTheme.lineSoft).frame(height: 1)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(meeting.moments.enumerated()), id: \.element.id) { index, moment in
                        if index > 0 {
                            Rectangle().fill(CassiniTheme.lineSoft).frame(height: 1).padding(.leading, 14)
                        }
                        markedMomentRow(moment)
                    }
                }
            }
        }
        .background(CassiniTheme.surface, in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(CassiniTheme.cardStroke) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("meeting-moments-card")
    }
    private func markedMomentRow(_ moment: MeetingMoment) -> some View {
        let position = LibraryFormat.compactPosition(moment.atMs, durationMs: meeting.durationMs, locale: UXText.locale)
        let preview = model.momentPreviews[moment.id]
        return HStack(spacing: 10) {
            Button {
                model.seekToMoment(moment)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(position)
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(CassiniTheme.secondaryInk)
                        .frame(minWidth: 42, alignment: .leading)
                    if let preview {
                        if let speaker = preview.speaker {
                            (Text(speaker).fontWeight(.semibold).foregroundColor(CassiniTheme.ink)
                             + Text(": " + preview.text).foregroundColor(CassiniTheme.ink2))
                                .font(.system(size: 12.5))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Text(preview.text)
                                .font(.system(size: 12.5))
                                .foregroundStyle(CassiniTheme.ink2)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        Spacer(minLength: 0)
                    }
                }
                .padding(.vertical, 8)
                .padding(.leading, 14)
                .padding(.trailing, model.canMarkMoment ? 4 : 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.canPlay)
            .accessibilityLabel(UXText.text("moments.seek.a11y", ["position": position]))
            .accessibilityIdentifier("meeting-moment-" + moment.id)

            if model.canMarkMoment {
                Button {
                    model.removeMoment(id: moment.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(CassiniTheme.ink3)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 8)
                .help(UXText.text("moments.remove"))
                .accessibilityLabel(UXText.text("moments.remove"))
                .accessibilityIdentifier("meeting-moment-remove-" + moment.id)
            }
        }
    }
    private var companionCard: some View {
        HStack(alignment: .top, spacing: 15) {
            Image(systemName: "macwindow").foregroundStyle(CassiniTheme.accentInk).font(.system(size: 18)).padding(.top, 3).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(UXText.text("meeting.companionCard.title")).fontWeight(.semibold)
                Text(UXText.text("meeting.companionCard.body")).lineSpacing(4)
                HStack(spacing: 16) {
                    Button(UXText.text("meeting.companionCard.setUp")) {
                        CompanionSetup.shared.presenter = .library
                    }.buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(CassiniTheme.onAccent)
                        .padding(.horizontal, 14).frame(height: 32).background(CassiniTheme.accentStrong, in: RoundedRectangle(cornerRadius: 6))
                    Button(UXText.text("common.notNow")) { suggestionDismissed = true }.buttonStyle(.plain).foregroundStyle(CassiniTheme.accentInk)
                }.padding(.top, 6)
            }
            Spacer(minLength: 0)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(CassiniTheme.accentTint, in: RoundedRectangle(cornerRadius: 7))
            .accessibilityElement(children: .contain).accessibilityLabel(UXText.text("meeting.companionCard.a11y")).accessibilityIdentifier("meeting-companion-card")
    }
    private var playerTransport: some View {
        HStack(spacing: 6) {
            Button { model.skip(-10) } label: {
                Image(systemName: "gobackward.10")
                    .font(.system(size: 16))
                    .frame(width: 30, height: 30)
            }
            .help(UXText.text("player.back10")).accessibilityLabel(UXText.text("player.back10"))
            Button { model.toggle() } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(CassiniTheme.onAccent)
                    .frame(width: 34, height: 34)
                    .background(CassiniTheme.accentStrong, in: Circle())
            }.accessibilityLabel(UXText.text(model.isPlaying ? "player.pause" : "common.play")).accessibilityIdentifier("meeting-play")
            Button { model.skip(10) } label: {
                Image(systemName: "goforward.10")
                    .font(.system(size: 16))
                    .frame(width: 30, height: 30)
            }
            .help(UXText.text("player.forward10")).accessibilityLabel(UXText.text("player.forward10"))
        }.fixedSize()
    }
    private var playerTimeline: some View {
        let durationText = LibraryFormat.playerTime(Int64(model.durationMs), durationMs: Int64(model.durationMs), locale: UXText.locale)
        return HStack(spacing: 10) {
            ZStack(alignment: .trailing) {
                Text(durationText)
                    .monospacedDigit()
                    .font(.system(size: 11.5))
                    .hidden()
                    .accessibilityHidden(true)
                Text(LibraryFormat.playerTime(Int64(model.positionMs), durationMs: Int64(model.durationMs), locale: UXText.locale))
                    .monospacedDigit().foregroundStyle(CassiniTheme.secondaryInk)
                    .font(.system(size: 11.5)).accessibilityIdentifier("meeting-elapsed")
            }.fixedSize()
            MeetingPositionSlider(position:Binding(get:{ Double(model.positionMs) },set:{ model.seek(Int($0)) }),duration:Double(max(1,model.durationMs)),
                                  readout:isTranscribing ? TimelineReadout() : model.timelineReadout,
                                  names:isTranscribing ? [:] : meeting.speakerDisplayNames,
                                  timeline:isTranscribing ? ListeningTimeline() : model.listen.timeline)
                .frame(minWidth:80,maxWidth:.infinity).frame(height:22)
            Text(durationText)
                .monospacedDigit().foregroundStyle(CassiniTheme.secondaryInk)
                .font(.system(size: 11.5)).accessibilityIdentifier("meeting-duration").fixedSize()
        }
    }
    private var playerRate: some View {
        Button(UXText.text("format.playbackRate", ["rate": model.rate.formatted(.number.precision(.fractionLength(0...2)).locale(UXText.locale))])) { model.cycleRate() }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(CassiniTheme.ink)
            .padding(.horizontal, 4)
            .frame(height: 24)
            .fixedSize()
            .accessibilityIdentifier("meeting-speed")
            .accessibilityLabel(UXText.text("player.speed.a11y",["rate":UXText.text("format.playbackRate",["rate":model.rate.formatted(.number.precision(.fractionLength(0...2)).locale(UXText.locale))])]))
    }
    private var playerMarkMoment: some View {
        Button { model.markCurrentMoment() } label: {
            Image(systemName: "bookmark")
                .font(.system(size: 13))
                .foregroundStyle(CassiniTheme.ink)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .disabled(!model.canMarkMoment && !model.isFrozen)
        .allowsHitTesting(!model.isFrozen)
        .help(UXText.text("moments.markThisMoment"))
        .accessibilityLabel(UXText.text("moments.markThisMoment"))
        .accessibilityIdentifier("meeting-mark-moment")
        .fixedSize()
    }
    private var playerBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { playerTransport; playerTimeline; playerRate; playerMarkMoment }
            VStack(spacing: 6) {
                playerTimeline
                HStack { playerTransport; Spacer(minLength: 8); playerRate; playerMarkMoment }
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, 8)
        .padding(.trailing, 16)
        .frame(minHeight: 44)
        .modifier(FloatingGlassCapsuleModifier())
        .disabled(!model.canPlay)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(UXText.text("player.a11y"))
    }

}

private struct MeetingScrollEdgeModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content
                .scrollEdgeEffectStyle(.soft, for: .bottom)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private struct FloatingGlassCapsuleModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content
                .background(CassiniTokens.raised, in: Capsule())
                .overlay(Capsule().stroke(CassiniTokens.lineSoft, lineWidth: 1).allowsHitTesting(false))
                .shadow(color: CassiniTokens.shadow, radius: 10, y: 5)
        }
        #else
        content
            .background(CassiniTokens.raised, in: Capsule())
            .overlay(Capsule().stroke(CassiniTokens.lineSoft, lineWidth: 1).allowsHitTesting(false))
            .shadow(color: CassiniTokens.shadow, radius: 10, y: 5)
        #endif
    }
}

struct NoSpeechTranscriptLine: View {
    let action: (() -> Void)?
    /// The meeting page passes its meeting: when Recording details would show the D58.3 hint (a
    /// fully silent native This computer side), the same hint and action follow this line (L2).
    var meeting: LibraryMeeting? = nil
    @State private var permissionHint = false
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(alignment:.firstTextBaseline,spacing:12) {
                Text(UXText.text("transcript.noSpeech")).foregroundStyle(CassiniTheme.secondaryInk)
                    .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
                    .accessibilityIdentifier("transcript-no-speech")
                if let action {
                    Button(UXText.text("transcript.writeDownAgain"),action:action)
                        .buttonStyle(PageSecondaryButtonStyle())
                        .disabled(LibraryMoveCoordinator.shared.busy)
                        .accessibilityIdentifier("transcript-write-down-again")
                }
            }
            if permissionHint {
                HStack(alignment:.firstTextBaseline,spacing:12) {
                    Text(UXText.text("details.sources.silent.othersPermissionHint")).font(.callout).foregroundStyle(CassiniTheme.secondaryInk)
                        .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
                        .accessibilityIdentifier("transcript-no-speech-permission-hint")
                    Button(UXText.text("errors.othersPermission.action")) { CaptureSettings.open(.others) }
                        .buttonStyle(PageSecondaryButtonStyle())
                        .accessibilityIdentifier("transcript-no-speech-permission-settings")
                }
            }
        }
        .task(id:meeting.map { "\($0.folder.path)#\($0.state.transcript)" }) { await loadHint() }
    }
    /// The same derivation as Recording details, read off the main actor.
    private func loadHint() async {
        // A reused view never shows the previous meeting's hint while this one is read.
        permissionHint = false
        guard let meeting else { return }
        let folder = meeting.folder, lifecycle = RecordingDetailsReport.Lifecycle(meeting.state.lifecycle)
        let title = meeting.title ?? "", done = meeting.state.transcript == .done
        let shows = await Task.detached {
            RecordingDetailsReport(.load(folder:folder,lifecycle:lifecycle,title:title,transcriptDone:done)).showsPermissionHint
        }.value
        guard !Task.isCancelled else { return }
        permissionHint = shows
    }
}

struct InlineMeetingLine: View {
    let id: String
    var info = false
    var actionID: String?
    let action: (() -> Void)?
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: info ? "info.circle" : "exclamationmark.triangle")
            Text(UXText.text(id)).fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .leading)
            if let actionID, let action { Button(UXText.text(actionID), action: action).buttonStyle(PageSecondaryButtonStyle()) }
        }.padding(12).foregroundStyle(info ? CassiniTheme.accentInk : CassiniTheme.inlineWarnInk)
            .background(info ? CassiniTheme.accentTint : CassiniTheme.inlineWarnTint, in: RoundedRectangle(cornerRadius: 7))
    }
}

struct SpeakerSidebarRow: View {
    let speaker: MeetingSpeaker
    let row: SpeakerRowPresentation
    let colour: Color
    let listening: Bool
    let canEdit: Bool
    let canPlay: Bool
    let onName: () -> Void
    let onToggleListen: () -> Void
    var body: some View {
        HStack(alignment:.top,spacing:10) {
            Circle().fill(colour).frame(width:10,height:10).padding(.top,5).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:3) {
                HStack(spacing:6) {
                    if canEdit {
                        Button(action:onName) {
                            HStack(spacing:6) {
                                Text(speaker.displayName).fontWeight(.semibold).foregroundStyle(CassiniTheme.primaryInk).lineLimit(1)
                                Spacer(minLength:2)
                                Text(row.share).font(.system(size:11.5)).monospacedDigit().foregroundStyle(CassiniTheme.secondaryInk).fixedSize()
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .accessibilityLabel(row.accessibilityLabel)
                            .accessibilityValue(row.share)
                            .accessibilityIdentifier("speaker-name-" + speaker.id)
                    } else {
                        Text(speaker.displayName).fontWeight(.semibold).foregroundStyle(CassiniTheme.primaryInk).lineLimit(1)
                        Spacer(minLength:2)
                        Text(row.share).font(.system(size:11.5)).monospacedDigit().foregroundStyle(CassiniTheme.secondaryInk).fixedSize()
                    }
                    Button(action:onToggleListen) {
                        Image(systemName:listening ? "stop.fill" : "play.fill").frame(width:24,height:24)
                    }.buttonStyle(.borderless)
                        .disabled(!canPlay)
                        .help(UXText.text(listening ? "common.stop" : "speakers.listen"))
                        .accessibilityLabel(listening ? UXText.text("common.stop") : row.playAccessibilityLabel)
                        .accessibilityIdentifier("speaker-listen-" + speaker.id)
                }
                if let caption = row.caption {
                    let captionRow = HStack(spacing:0) {
                        if let provenance = row.provenance, let suffix = row.captionSuffix {
                            Text(provenance).truncationMode(.tail)
                            Text(suffix).truncationMode(.head).layoutPriority(1)
                        } else { Text(caption).truncationMode(.head) }
                    }.font(.system(size:11.5)).monospacedDigit().foregroundStyle(CassiniTheme.secondaryInk).lineLimit(1)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .help(caption)
                        .accessibilityElement(children:.combine)
                        .accessibilityLabel(caption)
                        .accessibilityIdentifier("speaker-caption-" + speaker.id)
                    if canEdit {
                        captionRow.contentShape(Rectangle()).onTapGesture(perform:onName)
                    } else {
                        captionRow
                    }
                }
            }
        }.padding(.vertical,4).padding(.horizontal,5)
            .background(listening ? CassiniTheme.listeningRowWash : .clear)
            .overlay(alignment:.leading) {
                if listening { Rectangle().fill(CassiniTheme.accent).frame(width:3).accessibilityHidden(true) }
            }
            .accessibilityElement(children:.contain).accessibilityLabel(row.accessibilityLabel)
            .accessibilityIdentifier("speaker-row-" + speaker.id)
    }
}

#if DEBUG
extension SpeakerSidebarRow {
    @MainActor static func nativeSelfTest(baseSpeaker: MeetingSpeaker) -> [String:Bool] {
        var speaker = baseSpeaker
        speaker.id = "marta"; speaker.name = "Marta"; speaker.provenance = .user; speaker.colourIndex = 0; speaker.label = nil
        let turns = SpeakerTurn.grouping([
            .init(speaker:"marta",startMs:175_000,endMs:180_000,text:"First."),
            .init(speaker:"giulia",startMs:181_000,endMs:185_000,text:"Reply."),
            .init(speaker:"marta",startMs:200_000,endMs:205_000,text:"Second.")
        ]).filter { $0.speaker == "marta" }
        let presentation = SpeakerRowPresentation(
            speaker:speaker,
            turns:turns,
            percent:43,
            language:.en,
            locale:Locale(identifier:"en_GB")
        )
        func snapshot<Content: View>(_ content: Content, appearanceName: NSAppearance.Name) -> (rep: NSBitmapImageRep, size: CGSize)? {
            guard let appearance = NSAppearance(named:appearanceName) else { return nil }
            let wrapped = ZStack(alignment:.topLeading) {
                CassiniTheme.paneGround
                content.font(.system(size:13)).frame(width:222,alignment:.leading)
            }.environment(\.colorScheme,appearanceName == .darkAqua ? .dark : .light)
            let host = NSHostingView(rootView:wrapped)
            host.appearance = appearance
            var result: (NSBitmapImageRep, CGSize)?
            appearance.performAsCurrentDrawingAppearance {
                let fitting = host.fittingSize
                let size = CGSize(width:222,height:max(44,ceil(fitting.height)))
                host.frame = NSRect(origin:.zero,size:size)
                host.layoutSubtreeIfNeeded()
                guard let rep = host.bitmapImageRepForCachingDisplay(in:host.bounds) else { return }
                host.cacheDisplay(in:host.bounds,to:rep)
                result = (rep,size)
            }
            return result
        }
        func luminance(_ rep: NSBitmapImageRep, x: Int, y: Int) -> Double {
            guard let c = rep.colorAt(x:x,y:y)?.usingColorSpace(.sRGB) else { return 0.5 }
            return 0.2126 * Double(c.redComponent) + 0.7152 * Double(c.greenComponent) + 0.0722 * Double(c.blueComponent)
        }
        func nameInkExtremum(_ snap: (rep: NSBitmapImageRep, size: CGSize), dark: Bool) -> Double {
            let sx = Double(snap.rep.pixelsWide) / Double(snap.size.width)
            let x0 = max(0,Int(24 * sx)), x1 = min(snap.rep.pixelsWide - 1,Int(90 * sx))
            let y0 = 0, y1 = max(1,snap.rep.pixelsHigh / 2)
            var best = dark ? 0.0 : 1.0
            for y in y0..<y1 {
                for x in x0...x1 {
                    let lum = luminance(snap.rep,x:x,y:y)
                    best = dark ? max(best,lum) : min(best,lum)
                }
            }
            return best
        }
        func captionRightEdgePt(_ snap: (rep: NSBitmapImageRep, size: CGSize)) -> Double {
            let sx = Double(snap.rep.pixelsWide) / Double(snap.size.width)
            let bg = luminance(snap.rep,x:snap.rep.pixelsWide - 1,y:snap.rep.pixelsHigh - 1)
            let y0 = snap.rep.pixelsHigh / 2, y1 = snap.rep.pixelsHigh
            var maxX = 0
            for y in y0..<y1 {
                for x in 0..<snap.rep.pixelsWide where abs(luminance(snap.rep,x:x,y:y) - bg) > 0.06 {
                    if x > maxX { maxX = x }
                }
            }
            return Double(maxX) / sx
        }
        let readOnlyView = SpeakerSidebarRow(speaker:speaker,row:presentation,colour:CassiniTheme.speakerInk(speaker),listening:false,canEdit:false,canPlay:true,onName:{},onToggleListen:{})
        let editableView = SpeakerSidebarRow(speaker:speaker,row:presentation,colour:CassiniTheme.speakerInk(speaker),listening:false,canEdit:true,canPlay:true,onName:{},onToggleListen:{})
        let dimmedMutant = HStack(alignment:.top,spacing:10) {
            Circle().fill(CassiniTheme.speakerInk(speaker)).frame(width:10,height:10).padding(.top,5)
            Button {} label: {
                HStack(spacing:6) {
                    Text(speaker.displayName).fontWeight(.semibold).lineLimit(1)
                    Spacer(minLength:2)
                    Text(presentation.share).font(.system(size:11.5)).foregroundStyle(CassiniTheme.secondaryInk)
                }
            }.buttonStyle(.plain).disabled(true)
        }.padding(.vertical,4).padding(.horizontal,5)
        guard let roLight = snapshot(readOnlyView,appearanceName:.aqua),
              let edLight = snapshot(editableView,appearanceName:.aqua),
              let dimLight = snapshot(dimmedMutant,appearanceName:.aqua),
              let roDark = snapshot(readOnlyView,appearanceName:.darkAqua),
              let edDark = snapshot(editableView,appearanceName:.darkAqua),
              let dimDark = snapshot(dimmedMutant,appearanceName:.darkAqua) else {
            return ["speakerRowReadOnlyKeepsPrimaryInk":false,"speakerRowCaptionUsesFullRowWidth":false]
        }
        let roLightInk = nameInkExtremum(roLight,dark:false)
        let edLightInk = nameInkExtremum(edLight,dark:false)
        let dimLightInk = nameInkExtremum(dimLight,dark:false)
        let roDarkInk = nameInkExtremum(roDark,dark:true)
        let edDarkInk = nameInkExtremum(edDark,dark:true)
        let dimDarkInk = nameInkExtremum(dimDark,dark:true)
        let keepsPrimaryInk =
            abs(roLightInk - edLightInk) < 0.03 && roLightInk < 0.25 && dimLightInk > roLightInk + 0.10 &&
            abs(roDarkInk - edDarkInk) < 0.03 && roDarkInk > 0.75 && dimDarkInk < roDarkInk - 0.10
        // With Play on the name/share line, the 222pt sidebar leaves 5..217pt for the row and the
        // caption reaches past 188pt; if Play sat outside VStack (stealing 24 + 10 = 34pt), the
        // caption could never pass 183pt.
        let fullCaptionWidth = captionRightEdgePt(roLight) >= 188.0 && captionRightEdgePt(edLight) >= 188.0
        return [
            "speakerRowReadOnlyKeepsPrimaryInk":keepsPrimaryInk,
            "speakerRowCaptionUsesFullRowWidth":fullCaptionWidth
        ]
    }
}
#endif

/// Isolated from MeetingView's Find/chrome state so toggling Find or 1 Hz status ticks
/// do not re-evaluate realized transcript rows on macOS 15 or macOS 27.
private struct MeetingTranscriptRows: View {
    let model: MeetingDetailModel
    @Binding var expandedBackgroundRuns: Set<String>
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @State private var rename = MeetingRenameCoordinator.shared

    private var meeting: LibraryMeeting { model.meeting }
    private func name(_ speaker: String) -> String { model.speakerName(speaker) }
    private func colour(_ speaker: MeetingSpeaker?) -> Color { CassiniTheme.speakerInk(speaker) }
    private func asides(_ turn: MeetingPresentation.Turn, includeBackground: Bool = false) -> [MeetingTranscriptText.Aside] {
        let backgroundIDs = meeting.backgroundSpeakerIDs
        return turn.asides.compactMap { aside in
            guard model.turns.indices.contains(aside.turn) else { return nil }
            let asideTurn = model.turns[aside.turn]
            if includeBackground {
                if !backgroundIDs.contains(asideTurn.speaker) { return nil }
            } else {
                if backgroundIDs.contains(asideTurn.speaker) { return nil }
            }
            let speaker = meeting.speaker(for: asideTurn.speaker)
            return .init(id: aside.turn, listeningWords: model.transcriptListening.words(in: aside.turn, listeningTo: model.listen.turn?.index),
                         after: aside.after, name: name(asideTurn.speaker), items: asideTurn.items,
                         speakerInk: CassiniTheme.nsSpeakerInk(speaker), speakerWash: CassiniTheme.nsSpeakerWash(speaker))
        }
    }
    private func over(_ turn: MeetingPresentation.Turn) -> String? {
        let names = meeting.overlappingSpeakerIDs(turn.over,excluding:turn.speaker).map(name)
        return names.isEmpty ? nil : UXText.text("meeting.turn.over",["names":LibraryFormat(locale:UXText.locale,language:UXText.language).list(names)])
    }
    /// The turn's words in reading order with each aside's text where its chip sits.
    private func spoken(_ turn: MeetingPresentation.Turn) -> String {
        let chips = asides(turn)
        var parts: [String] = []
        for (index,item) in turn.items.enumerated() {
            parts.append(item.text)
            for chip in chips where chip.after == index { parts.append(chip.label) }
        }
        return parts.joined(separator:" ")
    }
    private func turnLabel(_ turn: MeetingPresentation.Turn) -> String {
        var parts: [String] = [name(turn.speaker), LibraryFormat.compactPosition(turn.startMs, durationMs: meeting.durationMs, locale: UXText.locale)]
        if let over = over(turn) { parts.append(over) }
        parts.append(spoken(turn))
        return parts.joined(separator:", ")
    }
    /// One transcript turn. Its own function so Xcode 16.4 can type-check `body`.
    private func turnRow(_ turn: MeetingPresentation.Turn, background: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 20) {
            turnHeader(turn, background: background)
            turnText(turn, background: background)
                .frame(maxWidth:.infinity,alignment:.leading)
        }
            .overlay(alignment:.leading) {
                if !model.transcriptListening.words(in:turn.id,listeningTo:model.listen.turn?.index).isEmpty {
                    Rectangle().fill(CassiniTheme.accent).frame(width:3).padding(.leading,-8).accessibilityHidden(true)
                }
            }
            .focusable(isEnabled)
            .focusedValue(\.playTranscriptTurn,{
                if model.canUseTranscriptShortcuts { model.playFrom(Int(turn.startMs)) }
            })
            .onKeyPress(keys:[.return,KeyEquivalent("\u{03}")],phases:.down) { event in
                guard event.modifiers == .shift, model.canUseTranscriptShortcuts else { return .ignored }
                model.playFrom(Int(turn.startMs)); return .handled
            }
            .accessibilityElement(children:.contain)
            .accessibilityLabel(turnLabel(turn))
            .accessibilityHint(over(turn) == nil ? "" : UXText.text("meeting.turn.over.tooltip"))
            .accessibilityIdentifier("meeting-turn-" + String(turn.id))
            .accessibilityAction(named:Text(UXText.text("player.playFromHere"))) { model.playFrom(Int(turn.startMs)) }
            .contextMenu {
                if model.canMarkMoment {
                    Button(UXText.text("moments.markThisMoment")) {
                        model.markMoment(atMs: turn.startMs)
                    }
                }
            }
    }
    private func turnHeader(_ turn: MeetingPresentation.Turn, background: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    if background {
                        if rename.canEditSpeakers(meeting) {
                            Button { rename.showSpeaker(meeting, id: turn.speaker) } label: {
                                Text(name(turn.speaker)).fontWeight(.semibold)
                                    .foregroundStyle(CassiniTheme.ink3)
                                    .lineLimit(1)
                            }.buttonStyle(.borderless)
                                .help(UXText.text("meeting.nameSpeakers"))
                                .accessibilityLabel(name(turn.speaker))
                                .accessibilityIdentifier("background-turn-speaker-\(turn.id)")
                        } else {
                            Text(name(turn.speaker)).fontWeight(.semibold)
                                .foregroundStyle(CassiniTheme.ink3)
                                .lineLimit(1)
                        }
                    } else {
                        Button { model.listenFromReadingTurn(turn.id) } label: {
                            Text(name(turn.speaker)).fontWeight(.semibold)
                                .foregroundStyle(colour(meeting.speaker(for:turn.speaker)))
                                .lineLimit(1)
                        }.buttonStyle(.borderless).disabled(!model.canPlay)
                            .help(UXText.text("listen.speakerName.tooltip",["name":name(turn.speaker)]))
                            .accessibilityLabel(UXText.text("listen.speakerName.tooltip",["name":name(turn.speaker)]))
                            .accessibilityIdentifier("turn-listen-\(turn.id)")
                            .focusable(isEnabled)
                            .onKeyPress(keys:[.return,KeyEquivalent("\u{03}")],phases:.down) { event in
                                guard event.modifiers.isEmpty, model.canUseTranscriptShortcuts else { return .ignored }
                                model.listenFromReadingTurn(turn.id); return .handled
                            }
                        if meeting.speaker(for:turn.speaker)?.provenance == .recognised { autoTag }
                    }
                }.fixedSize(horizontal: false, vertical: true)
                let turnTime = LibraryFormat.compactPosition(turn.startMs, durationMs: meeting.durationMs, locale: UXText.locale)
                Button { model.playFrom(Int(turn.startMs)) } label: {
                    Text(turnTime).font(.system(size:11.5)).foregroundStyle(background ? CassiniTheme.ink3 : CassiniTheme.secondaryInk).monospacedDigit()
                }.buttonStyle(.borderless).disabled(!model.canPlay)
                    .help(UXText.text("player.playFromHere"))
                    .accessibilityLabel(UXText.text("player.playFromHere") + ", " + turnTime)
                    .accessibilityIdentifier("turn-play-\(turn.id)")
                    .focusable(isEnabled)
                    .onKeyPress(keys:[.return,KeyEquivalent("\u{03}")],phases:.down) { event in
                        guard event.modifiers.isEmpty, model.canUseTranscriptShortcuts else { return .ignored }
                        model.playFrom(Int(turn.startMs)); return .handled
                    }
                if !background, let over = over(turn) {
                    Text(over).font(.system(size: 11.5)).foregroundStyle(CassiniTheme.secondaryInk)
                        .help(UXText.text("meeting.turn.over.tooltip"))
                }
            }.frame(width: 110, alignment: .leading)
    }
    private func turnText(_ turn: MeetingPresentation.Turn, background: Bool = false) -> MeetingTranscriptText {
        MeetingTranscriptText(items:turn.items,asides:asides(turn, includeBackground: background),positionMs:model.positionMs,seek:model.seek,
                                  listeningWords:model.transcriptListening.words(in:turn.id,listeningTo:model.listen.turn?.index),
                                  canPlay:model.canPlay,findRanges:background ? [] : model.find.ranges[turn.id,default:[]],
                                  selectedFindRange:(!background && model.find.selected?.paragraph == turn.id) ? model.find.selected?.range : nil,
                                  dark:colorScheme == .dark,muted:background,listen:model.listenFromReadingTurn,playFromHere:{
                                      if model.canUseTranscriptShortcuts { model.playFrom(Int(turn.startMs)) }
                                  },markMoment: model.canMarkMoment ? { model.markMoment(atMs: turn.startMs) } : nil)
    }
    /// D112 (L-86): folded background run indented to the transcript text column (110 pt name + 20 pt gap).
    private func backgroundRunSection(id: String, turnIDs: [Int], distinctVoiceCount: Int) -> some View {
        let expanded = expandedBackgroundRuns.contains(id)
        let label = UXText.text("speakers.backgroundVoice.hidden", ["n": String(distinctVoiceCount)])
        return VStack(alignment: .leading, spacing: 14) {
            Button {
                if expanded { expandedBackgroundRuns.remove(id) } else { expandedBackgroundRuns.insert(id) }
            } label: {
                HStack(spacing: 5) {
                    Text(label)
                        .font(.system(size: 12.5))
                        .foregroundStyle(CassiniTheme.ink3)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(CassiniTheme.ink3)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 130)
            .accessibilityIdentifier("background-run-\(id)")
            .accessibilityLabel(label)
            .accessibilityValue(expanded ? "1" : "0")

            if expanded {
                ForEach(turnIDs, id: \.self) { turnID in
                    if model.turns.indices.contains(turnID) {
                        turnRow(model.turns[turnID], background: true)
                    }
                }
            }
        }
    }

    private var autoTag: some View {
        Text(UXText.text("common.autoTag")).font(.system(size: 10.5)).foregroundStyle(CassiniTheme.secondaryInk).padding(.horizontal, 4)
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(CassiniTheme.secondaryTagStroke))
            .help(UXText.text("common.autoTag.tooltip"))
    }
    var body: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            ForEach(model.displayEntries) { entry in
                switch entry {
                case .turn(let turnID):
                    if model.turns.indices.contains(turnID) { turnRow(model.turns[turnID]) }
                case .backgroundRun(let id, let turnIDs, let distinctVoiceCount):
                    backgroundRunSection(id: id, turnIDs: turnIDs, distinctVoiceCount: distinctVoiceCount)
                }
            }
        }
    }
}

/// On macOS 15, SwiftUI ignores `.contentMargins(.top, ..., for: .scrollIndicators)` on AppKit
/// `NSScrollView`; setting `scrollerInsets.top` directly keeps the scroll bar below the Find bar
/// without touching `contentInsets` or shifting the transcript scroll offset.
private struct LegacyScrollBarTopInsetBridge: NSViewRepresentable {
    let topInset: CGFloat

    private static var usesAppKitScrollerInsets: Bool {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { return false }
        return true
        #else
        return true
        #endif
    }

    final class ProbeView: NSView {
        var topInset: CGFloat = 0 {
            didSet { apply() }
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            apply()
        }
        func apply() {
            guard LegacyScrollBarTopInsetBridge.usesAppKitScrollerInsets else { return }
            var cursor: NSView? = self
            while let view = cursor {
                if let scrollView = view as? NSScrollView {
                    var insets = scrollView.scrollerInsets
                    if abs(insets.top - topInset) > 0.5 {
                        insets.top = topInset
                        scrollView.scrollerInsets = insets
                        scrollView.tile()
                    }
                    return
                }
                cursor = view.superview
            }
        }
    }

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView(frame: .zero)
        view.topInset = topInset
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.topInset = topInset
    }
}
