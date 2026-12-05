// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import CassiniLibrary
import CassiniSpectrogram
import QuartzCore
import SwiftUI

/// Native macOS sidebar material (`HARMONY 10.14`, `L-42`: Mac keeps the native sidebar material;
/// `sidebar` / `sidebar-mac` are reference values for mocks and tests, never a sidebar fill).
struct NativeSidebarMaterial: NSViewRepresentable {
    final class BackdropView: NSVisualEffectView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = BackdropView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .sidebar
        nsView.blendingMode = .behindWindow
        nsView.state = .active
    }
}

/// Tinted macOS 15 sidebar backdrop layering the panel colour (`#F6F6F7` light / `#181A1F` dark)
/// over `NativeSidebarMaterial` at `CassiniTheme.legacySidebarTintOpacity` so cards stay on top
/// with subtle wallpaper bleed without overwhelming legibility. Animates both material and tint
/// together on AppKit `NSAnimationContext` when `fadeDuration > 0` so no raw-material flash occurs.
struct LegacyTintedSidebarBackground: NSViewRepresentable {
    var isVisible: Bool = true
    var fadeDuration: TimeInterval = 0

    final class BackdropEffectView: NSVisualEffectView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }
    }

    final class TintedBackdropView: NSView {
        private let visualEffect = BackdropEffectView()
        private let tintView = NSView()
        private var lastIsVisible: Bool?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            canDrawSubviewsIntoLayer = false

            visualEffect.material = .sidebar
            visualEffect.blendingMode = .behindWindow
            visualEffect.state = .active
            visualEffect.autoresizingMask = [.width, .height]
            visualEffect.frame = bounds
            addSubview(visualEffect)

            tintView.wantsLayer = true
            tintView.autoresizingMask = [.width, .height]
            tintView.frame = bounds
            addSubview(tintView)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateTintColor()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateTintColor()
        }

        override func layout() {
            super.layout()
            visualEffect.frame = bounds
            tintView.frame = bounds
        }

        func updateTintColor() {
            tintView.layer?.backgroundColor = CassiniTheme.nsLegacySidebarTint(for: effectiveAppearance).cgColor
        }

        func apply(isVisible: Bool, fadeDuration: TimeInterval) {
            updateTintColor()
            let target: CGFloat = isVisible ? 1.0 : 0.0
            if lastIsVisible == nil {
                lastIsVisible = isVisible
                if fadeDuration > 0 && isVisible {
                    visualEffect.alphaValue = 0.0
                    tintView.alphaValue = 0.0
                    Task { @MainActor [weak self] in
                        await Task.yield()
                        guard let self, self.lastIsVisible == true else { return }
                        self.animateBackdrop(to: 1.0, duration: fadeDuration)
                    }
                } else {
                    visualEffect.alphaValue = target
                    tintView.alphaValue = target
                }
                return
            }
            guard lastIsVisible != isVisible else { return }
            lastIsVisible = isVisible
            if fadeDuration > 0 {
                animateBackdrop(to: target, duration: fadeDuration)
            } else {
                visualEffect.alphaValue = target
                tintView.alphaValue = target
            }
        }

        private func animateBackdrop(to target: CGFloat, duration: TimeInterval) {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                visualEffect.animator().alphaValue = target
                tintView.animator().alphaValue = target
            }
        }
    }

    func makeNSView(context: Context) -> TintedBackdropView {
        let view = TintedBackdropView()
        view.apply(isVisible: isVisible, fadeDuration: fadeDuration)
        return view
    }

    func updateNSView(_ nsView: TintedBackdropView, context: Context) {
        nsView.apply(isVisible: isVisible, fadeDuration: fadeDuration)
    }
}

/// Semantic colour roles for the macOS app, backed by `CassiniTokens` (`brand/tokens.json` `5e0c34e`).
enum CassiniTheme {
    /// All decided roles from `brand/tokens.json` are wired in Phase 1 WP1: Foundations.
    static let unappliedDecidedTokens: Set<String> = []

    private static func adaptiveNS(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }

    // Scene tint: ignore macOS system accent colour (L-06, L-18, L-39)
    static let sceneTint: Color? = CassiniTokens.accent

    // Grounds, surfaces & text fields (L-16, L-17, L-18, L-19, L-42; HARMONY 10.9, 10.14)
    static let paneGround = CassiniTokens.ground
    static let nsPaneGround: NSColor = CassiniTokens.ns.ground
    static let windowGround = CassiniTokens.ground
    static let surface = CassiniTokens.surface
    /// Meeting & recording page background (D-1199 item 33): light mode stays white (`surface`),
    /// dark mode stays `ground` (`#0D1015`) so the sidebar reads as its own lighter layer.
    static let meetingPageBackground = Color(nsColor: NSColor(name: nil) { appearance in
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return dark
            ? CassiniTokens.groundEntry.resolvedNSColor(dark: true)
            : CassiniTokens.surfaceEntry.resolvedNSColor(dark: false)
    })
    static let raised = CassiniTokens.raised
    static let subtleWash = CassiniTokens.sunken
    static let cardRest = CassiniTokens.cardRest
    static let controlFill = CassiniTokens.surface
    static let field = CassiniTokens.field
    static let nsField: NSColor = CassiniTokens.ns.field
    static let fieldLine = CassiniTokens.fieldLine
    static let nsFieldLine: NSColor = CassiniTokens.ns.fieldLine
    /// Mock/test reference values only (HARMONY 10.14: live Mac sidebars use `NativeSidebarMaterial`).
    static let sidebarReference = CassiniTokens.sidebar
    static let sidebarMacReference = CassiniTokens.sidebarMac
    /// Tunable opacity for the macOS 15 sidebar tint over `NativeSidebarMaterial` (D-1199, Alex 4 Dec).
    static let legacySidebarTintOpacity: Double = 0.60
    private static let legacySidebarPanelLight: NSColor = {
        let base = CassiniTokens.sidebarEntry.resolvedNSColor(dark: false)
        let surface = CassiniTokens.surfaceEntry.resolvedNSColor(dark: false)
        return base.blended(withFraction: 0.53, of: surface) ?? base
    }()
    private static let legacySidebarPanelDark: NSColor = {
        let base = CassiniTokens.sidebarEntry.resolvedNSColor(dark: true)
        let ground = CassiniTokens.groundEntry.resolvedNSColor(dark: true)
        return base.blended(withFraction: 0.27, of: ground) ?? base
    }()
    static let legacySidebarTint = Color(nsColor: adaptiveNS(
        light: legacySidebarPanelLight,
        dark: legacySidebarPanelDark
    )).opacity(legacySidebarTintOpacity)
    static func nsLegacySidebarTint(for appearance: NSAppearance) -> NSColor {
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let panel = dark ? legacySidebarPanelDark : legacySidebarPanelLight
        return panel.withAlphaComponent(legacySidebarTintOpacity)
    }

    // Neutral pills & secondary buttons: `ink` at 10% over whatever is behind (L-46, L-54; HARMONY 10.15)
    static let neutralPillFill = CassiniTokens.ink.opacity(0.10)
    static let nsNeutralPillFill = adaptiveNS(
        light: CassiniTokens.inkEntry.resolvedNSColor(dark: false).withAlphaComponent(0.10),
        dark: CassiniTokens.inkEntry.resolvedNSColor(dark: true).withAlphaComponent(0.10)
    )
    static let nsChipFill: NSColor = nsNeutralPillFill
    static let chipFill = neutralPillFill
    static let ratePillFill = neutralPillFill

    // Lines & borders (L-16, L-18, L-42)
    static let cardStroke = CassiniTokens.line
    static let modelCardStroke = CassiniTokens.line
    static let tagStroke = CassiniTokens.line
    static let secondaryTagStroke = CassiniTokens.line
    static let lineSoft = CassiniTokens.lineSoft
    static let nsSeparator: NSColor = CassiniTokens.ns.line

    // Inks & placeholders (L-16, L-18, L-36, L-42; HARMONY 10.8)
    static let ink = CassiniTokens.ink
    static let nsInk: NSColor = CassiniTokens.ns.ink
    static let primaryInk = CassiniTokens.ink
    static let ink2 = CassiniTokens.ink2
    static let secondaryInk = CassiniTokens.ink2
    static let secondaryColor = CassiniTokens.ink2
    static let ink3 = CassiniTokens.ink3
    static let nsInk2: NSColor = CassiniTokens.ns.ink2
    static let nsInk3: NSColor = CassiniTokens.ns.ink3
    static let nsUpcomingWordInk: NSColor = CassiniTokens.ns.ink3
    static func nsInactiveChipFill(dark: Bool) -> NSColor {
        CassiniTokens.inkEntry.resolvedNSColor(dark: dark).withAlphaComponent(0.10)
    }

    // Accents (L-06, L-17, L-18, L-39)
    static let accent = CassiniTokens.accent
    static let nsAccent: NSColor = CassiniTokens.ns.accent
    static let accentStrong = CassiniTokens.accentStrong
    static let onAccent = CassiniTokens.onAccent
    static let onAccentDim = CassiniTokens.onAccent.opacity(0.82)
    static let accentInk = CassiniTokens.accentInk
    static let accentTint = CassiniTokens.accentTint
    static let activeModelWash = CassiniTokens.accentTint
    static let listeningRowWash = CassiniTokens.accent.opacity(0.08)
    static let selectedOptionWash = CassiniTokens.accentTint

    // Highlights (L-24)
    static let highlight = CassiniTokens.highlight
    static let nsHighlight: NSColor = CassiniTokens.ns.highlight
    static let nsSearchHighlight: NSColor = CassiniTokens.ns.highlight
    static let nsHighlightInk: NSColor? = CassiniTokens.ns.highlightInk
    static let nsSelectedSearchHighlight = adaptiveNS(
        light: CassiniTokens.onAccentEntry.resolvedNSColor(dark: false).withAlphaComponent(0.28),
        dark: CassiniTokens.onAccentEntry.resolvedNSColor(dark: true).withAlphaComponent(0.14)
    )
    static func nsLegacyMatchFill(dark: Bool, isCurrent: Bool) -> NSColor {
        CassiniTokens.highlightEntry.resolvedNSColor(dark: dark).withAlphaComponent(isCurrent ? 1.0 : 0.65)
    }

    // Record & spectrogram roles (L-07, L-20; HARMONY 10.2, 10.3)
    static let nsRecord: NSColor = CassiniTokens.ns.record
    static let record = CassiniTokens.record
    static let recordHover: Color = {
        let base = CassiniTokens.recordEntry.resolvedNSColor(dark: false).usingColorSpace(.sRGB) ?? CassiniTokens.ns.record
        let white = CassiniTokens.onRecordEntry.resolvedNSColor(dark: false).usingColorSpace(.sRGB) ?? NSColor.white
        return Color(nsColor: base.blended(withFraction: 0.10, of: white) ?? base)
    }()
    static let recordPressed: Color = {
        let base = CassiniTokens.recordEntry.resolvedNSColor(dark: false).usingColorSpace(.sRGB) ?? CassiniTokens.ns.record
        let black = NSColor.black.usingColorSpace(.sRGB) ?? NSColor.black
        return Color(nsColor: base.blended(withFraction: 0.12, of: black) ?? base)
    }()
    static let nsRecordInk: NSColor = CassiniTokens.ns.recordInk
    static let recordInk = CassiniTokens.recordInk
    static let recordTint = CassiniTokens.recordTint
    static let onRecord = CassiniTokens.onRecord
    static let nsOnRecord: NSColor = CassiniTokens.ns.onRecord
    static func nsLivePillInk(dark: Bool) -> NSColor {
        CassiniTokens.recordInkEntry.resolvedNSColor(dark: dark)
    }
    static func nsLivePillStopFill(dark: Bool) -> NSColor {
        CassiniTokens.recordEntry.resolvedNSColor(dark: dark)
    }
    static func nsLivePillWash(dark: Bool) -> NSColor {
        CassiniTokens.recordTintEntry.resolvedNSColor(dark: dark)
    }
    static let spectrogramColors = SpectrogramThemeColors(
        pillInkLight: CassiniTokens.recordInkEntry.lightRGB,
        pillInkDark: CassiniTokens.recordInkEntry.darkRGB,
        rowInkLight: CassiniTokens.inkEntry.lightRGB,
        rowInkDark: CassiniTokens.inkEntry.darkRGB,
        pillSilentLight: CassiniTokens.warnInkEntry.lightRGB,
        pillSilentDark: CassiniTokens.warnInkEntry.darkRGB,
        rowSilentLight: CassiniTokens.warnInkEntry.lightRGB,
        rowSilentDark: CassiniTokens.warnInkEntry.darkRGB
    )

    // Status, destructive/success fills & inverse roles (L-16, L-26, L-37, L-38, L-40, L-46; HARMONY 10.4–10.7, 10.15)
    static let warnInk = CassiniTokens.warnInk
    static let warnTint = CassiniTokens.warnTint
    static let inlineWarnInk = CassiniTokens.warnInk
    static let inlineWarnTint = CassiniTokens.warnTint
    static let warningNotice = CassiniTokens.warnInk
    static let neutralInk = CassiniTokens.neutralInk
    static let neutralTint = CassiniTokens.neutralTint
    static let success = CassiniTokens.success
    static let successTint = CassiniTokens.successTint
    static let successFill = CassiniTokens.successFill
    static let stepDoneFill = CassiniTokens.successFill
    static let onSuccess = CassiniTokens.onRecord
    static let error = CassiniTokens.error
    static let errorTint = CassiniTokens.errorTint
    static let errorFill = CassiniTokens.errorFill
    static let nsErrorFill: NSColor = CassiniTokens.ns.errorFill
    static let onErrorFill = CassiniTokens.onRecord
    static let inverse = CassiniTokens.inverse
    static let onInverse = CassiniTokens.onInverse
    static let inverseAccent = CassiniTokens.inverseAccent
    static let scrim = CassiniTokens.scrim
    static let shadow = CassiniTokens.shadow
    /// Floating sidebar right-edge-only shadow (D-1199 item 11: rgba(20,22,28,.16) light, rgba(0,0,0,.55) dark).
    static let floatingSidebarRightShadow: Color = {
        let light = CassiniTokens.inkEntry.resolvedNSColor(dark: false)
            .blended(withFraction: 0.38, of: CassiniTokens.groundEntry.resolvedNSColor(dark: true))
            ?? CassiniTokens.shadowEntry.resolvedNSColor(dark: false)
        let dark = CassiniTokens.shadowEntry.resolvedNSColor(dark: true)
        return Color(nsColor: adaptiveNS(
            light: light.withAlphaComponent(0.16),
            dark: dark.withAlphaComponent(0.55)
        ))
    }()
    static let toastUsesInverse = true

    // Speaker & avatar roles (L-14, L-41; HARMONY 10.10–10.12)
    static func speakerSlot(colourIndex: Int, unnamed: Bool) -> Int {
        guard !unnamed else { return 0 }
        return ((colourIndex % 6) + 6) % 6 + 1
    }

    static func speakerSlot(_ speaker: MeetingSpeaker?) -> Int {
        guard let speaker else { return 0 }
        let unnamed = speaker.provenance == .unnamed
            || (speaker.provenance == nil && speaker.name == nil && speaker.label == nil)
        return speakerSlot(colourIndex: speaker.colourIndex, unnamed: unnamed)
    }

    /// Saved-voice avatar/ink slot (HARMONY 10.12, L-41): assigned once in 0-based save order, invariant under sorting.
    static func savedVoiceSlot(saveOrder: Int) -> Int {
        ((saveOrder % 6) + 6) % 6 + 1
    }

    private static let speakerInks: [Color] = [
        CassiniTokens.speaker0,
        CassiniTokens.speaker1,
        CassiniTokens.speaker2,
        CassiniTokens.speaker3,
        CassiniTokens.speaker4,
        CassiniTokens.speaker5,
        CassiniTokens.speaker6,
    ]

    private static let nsSpeakerInks: [NSColor] = [
        CassiniTokens.ns.speaker0,
        CassiniTokens.ns.speaker1,
        CassiniTokens.ns.speaker2,
        CassiniTokens.ns.speaker3,
        CassiniTokens.ns.speaker4,
        CassiniTokens.ns.speaker5,
        CassiniTokens.ns.speaker6,
    ]

    private static let speakerWashes: [Color] = [
        CassiniTokens.avatar0,
        CassiniTokens.avatar1,
        CassiniTokens.avatar2,
        CassiniTokens.avatar3,
        CassiniTokens.avatar4,
        CassiniTokens.avatar5,
        CassiniTokens.avatar6,
    ]

    private static let nsSpeakerWashes: [NSColor] = [
        CassiniTokens.ns.avatar0,
        CassiniTokens.ns.avatar1,
        CassiniTokens.ns.avatar2,
        CassiniTokens.ns.avatar3,
        CassiniTokens.ns.avatar4,
        CassiniTokens.ns.avatar5,
        CassiniTokens.ns.avatar6,
    ]

    static func speakerInk(_ speaker: MeetingSpeaker?) -> Color {
        speakerInks[speakerSlot(speaker)]
    }

    static func nsSpeakerInk(_ speaker: MeetingSpeaker?) -> NSColor {
        nsSpeakerInks[speakerSlot(speaker)]
    }

    static func speakerWash(_ speaker: MeetingSpeaker?) -> Color {
        speakerWashes[speakerSlot(speaker)]
    }

    static func nsSpeakerWash(_ speaker: MeetingSpeaker?) -> NSColor {
        nsSpeakerWashes[speakerSlot(speaker)]
    }

    static func speakerInk(colourIndex: Int, unnamed: Bool = false) -> Color {
        speakerInks[speakerSlot(colourIndex: colourIndex, unnamed: unnamed)]
    }

    static func nsSpeakerInk(colourIndex: Int, unnamed: Bool = false) -> NSColor {
        nsSpeakerInks[speakerSlot(colourIndex: colourIndex, unnamed: unnamed)]
    }

    static func savedVoiceInk(saveOrder: Int) -> Color {
        speakerInks[savedVoiceSlot(saveOrder: saveOrder)]
    }

    static func savedVoiceWash(saveOrder: Int) -> Color {
        speakerWashes[savedVoiceSlot(saveOrder: saveOrder)]
    }
}

/// High-contrast pill button style for inverse toasts (`inverse` + `inverse-accent`, L-16/L-39/L-42)
/// and warning banners (`warn-tint` + `warn-ink`), avoiding AppKit `.bordered` label mismatch in dark mode.
struct ToastButtonStyle: ButtonStyle {
    var warning: Bool = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let useInverse = !warning && CassiniTheme.toastUsesInverse
        let fg = warning ? CassiniTheme.warnInk : (useInverse ? CassiniTheme.inverseAccent : CassiniTheme.ink)
        let fillBase = warning ? CassiniTheme.warnInk : (useInverse ? CassiniTheme.onInverse : CassiniTheme.ink)
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, 10)
            .frame(minHeight: 24)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(fillBase.opacity(configuration.isPressed ? 0.22 : 0.12))
            )
            .opacity(isEnabled ? 1 : 0.45)
    }
}

/// Secondary button style for page actions ("Transcribe again", "Open System Settings",
/// "Try again", "Check", etc.; D-1197 item 15). Drawn by the app using fixed token colours
/// so it stays identical in active and inactive windows in both light and dark mode.
struct PageSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    func makeBody(configuration: Configuration) -> some View {
        let small = controlSize == .small || controlSize == .mini
        let fontSize: CGFloat = small ? 11.5 : 13
        let horizontalPadding: CGFloat = small ? 10 : 14
        let height: CGFloat = small ? 24 : 30
        configuration.label
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(CassiniTheme.accentInk)
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: height)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(CassiniTheme.accent.opacity(configuration.isPressed ? 0.18 : 0.10))
            )
            .contentShape(RoundedRectangle(cornerRadius: 6))
            .opacity(isEnabled ? 1 : 0.45)
    }
}
