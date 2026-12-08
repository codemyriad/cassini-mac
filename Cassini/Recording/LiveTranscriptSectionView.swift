// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import CassiniLibrary
import CassiniTranscription

/// Incremental live transcript preview shown below the recording sources card during
/// active recording and on the transcribing page before published words arrive (D-1335).
struct LiveTranscriptSectionView: View {
    let segments: [LiveTranscriptSegment]
    let durationMs: Int64?
    @State private var followingBottom = true

    private var scrollerHeight: CGFloat {
        min(320, max(68, CGFloat(segments.count) * 34 + 24))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(UXText.text("transcribing.transcriptSoFar"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(CassiniTheme.ink2)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("live-transcript-heading")

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(LibraryFormat.compactPosition(segment.startMs, durationMs: durationMs, locale: UXText.locale))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(CassiniTheme.secondaryInk)
                                    .monospacedDigit()
                                    .frame(width: 48, alignment: .leading)
                                Text(segment.text)
                                    .font(.system(size: 13))
                                    .foregroundStyle(CassiniTheme.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .id(segment.id)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("live-transcript-row-\(index)")
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .defaultScrollAnchor(.bottom)
                .frame(height: scrollerHeight)
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    let maxOffset = max(0, geometry.contentSize.height - geometry.containerSize.height)
                    return maxOffset <= 4 || geometry.contentOffset.y >= maxOffset - 24
                } action: { _, isAtBottom in
                    followingBottom = isAtBottom
                }
                .onChange(of: segments.last?.id) { _, lastID in
                    guard followingBottom, let lastID else { return }
                    proxy.scrollTo(lastID, anchor: .bottom)
                }
            }
            .background(CassiniTheme.surface, in: RoundedRectangle(cornerRadius: 10))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(CassiniTheme.cardStroke) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("live-transcript-section")
    }
}
