// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import ObjectiveC
import SwiftUI
import CassiniLibrary

struct LibraryWindowTitleModifier: ViewModifier {
    let savedDetail: MeetingDetailModel?
    let showsFirstRun: Bool
    let searchVisible: Bool
    let format: LibraryFormat

    func body(content: Content) -> some View {
        let title: String
        let subtitle: String
        if let detail = savedDetail, !showsFirstRun, !searchVisible {
            title = detail.meeting.title ?? UXText.text("library.untitled")
            subtitle = format.previewSubtitle(
                detail.meeting.meetingTime,
                durationMs: detail.meeting.durationMs,
                received: detail.meeting.state.origin == .received,
                transcribedOnAnotherDevice: detail.meeting.transcribedOnAnotherDevice
            )
        } else {
            title = UXText.text("app.name")
            subtitle = ""
        }
        return content
            .navigationTitle(title)
            .navigationSubtitle(subtitle)
            .toolbar(removing: .title)
    }
}

/// Custom All / Starred segmented control (D-1197 item 4, L-107):
/// capsule track (ink at 6%, 2 pt padding), selected white/elevated capsule (22 pt tall,
/// 14 pt horizontal padding, 12 pt medium text, soft shadow and hairline), plain ink unselected.
/// Identical appearance in active and inactive windows; exposed as a single-choice radio group
/// for VoiceOver and arrow keys.
struct LibraryFilterSegmentedControl: NSViewRepresentable {
    @Binding var selection: LibraryPreferences.Filter

    func makeNSView(context: Context) -> FilterSegmentedView {
        let view = FilterSegmentedView()
        view.selection = selection
        view.onSelect = { newValue in
            selection = newValue
        }
        return view
    }

    func updateNSView(_ nsView: FilterSegmentedView, context: Context) {
        nsView.onSelect = { newValue in
            selection = newValue
        }
        nsView.update(selection: selection)
    }

    final class FilterSegmentedView: NSView {
        private static let segmentHeight: CGFloat = 22
        private static let trackPadding: CGFloat = 2
        private static let horizontalTextPadding: CGFloat = 14
        private static let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        private static let darkSelectedFill: NSColor = {
            let base = CassiniTokens.surfaceEntry.resolvedNSColor(dark: true)
            let lift = CassiniTokens.inkEntry.resolvedNSColor(dark: true)
            return base.blended(withFraction: 0.18, of: lift) ?? CassiniTokens.raisedEntry.resolvedNSColor(dark: true)
        }()
        private static let lightSelectedFill = CassiniTokens.surfaceEntry.resolvedNSColor(dark: false)

        var selection: LibraryPreferences.Filter = .all
        var onSelect: ((LibraryPreferences.Filter) -> Void)?

        private var allTitle: String { UXText.text("library.filter.all") }
        private var starredTitle: String { UXText.text("library.filter.starred") }
        private lazy var allAccessibilityElement = FilterSegmentAccessibilityElement(parent: self, filter: .all)
        private lazy var starredAccessibilityElement = FilterSegmentAccessibilityElement(parent: self, filter: .starred)

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            setAccessibilityElement(true)
            setAccessibilityRole(.radioGroup)
            setAccessibilityIdentifier("library-filters")
            setAccessibilityLabel(UXText.text("library.filters.a11y"))
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }

        func update(selection newSelection: LibraryPreferences.Filter) {
            let changed = selection != newSelection
            selection = newSelection
            setAccessibilityLabel(UXText.text("library.filters.a11y"))
            allAccessibilityElement.refreshTitles()
            starredAccessibilityElement.refreshTitles()
            invalidateIntrinsicContentSize()
            needsDisplay = true
            if changed {
                NSAccessibility.post(element: self, notification: .valueChanged)
            }
        }

        private func segmentWidth(for title: String) -> CGFloat {
            let textSize = (title as NSString).size(withAttributes: [.font: Self.font])
            return ceil(textSize.width) + Self.horizontalTextPadding * 2
        }

        private func segmentRects() -> (all: NSRect, starred: NSRect) {
            let pad = Self.trackPadding
            let h = Self.segmentHeight
            let allW = segmentWidth(for: allTitle)
            let starredW = segmentWidth(for: starredTitle)
            let allRect = NSRect(x: pad, y: pad, width: allW, height: h)
            let starredRect = NSRect(x: allRect.maxX, y: pad, width: starredW, height: h)
            return (allRect, starredRect)
        }

        override var intrinsicContentSize: NSSize {
            let rects = segmentRects()
            return NSSize(
                width: rects.starred.maxX + Self.trackPadding,
                height: Self.segmentHeight + Self.trackPadding * 2
            )
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let trackRect = NSRect(origin: .zero, size: intrinsicContentSize)
            let trackRadius = trackRect.height / 2

            // Capsule track: ink at 6%
            let trackColor = CassiniTokens.inkEntry.resolvedNSColor(dark: isDark).withAlphaComponent(0.06)
            trackColor.setFill()
            NSBezierPath(roundedRect: trackRect, xRadius: trackRadius, yRadius: trackRadius).fill()

            let rects = segmentRects()
            let selectedRect = selection == .all ? rects.all : rects.starred
            let capsuleRadius = selectedRect.height / 2

            // Selected capsule with soft shadow and 0.5 pt hairline
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = CassiniTokens.shadowEntry.resolvedNSColor(dark: isDark)
            shadow.shadowBlurRadius = 1.5
            shadow.shadowOffset = NSSize(width: 0, height: -0.5)
            shadow.set()
            let selectedFill = isDark ? Self.darkSelectedFill : Self.lightSelectedFill
            selectedFill.setFill()
            NSBezierPath(roundedRect: selectedRect, xRadius: capsuleRadius, yRadius: capsuleRadius).fill()
            NSGraphicsContext.restoreGraphicsState()

            let hairlineColor = CassiniTokens.lineEntry.resolvedNSColor(dark: isDark)
            hairlineColor.setStroke()
            let strokePath = NSBezierPath(
                roundedRect: selectedRect.insetBy(dx: 0.25, dy: 0.25),
                xRadius: max(0, capsuleRadius - 0.25),
                yRadius: max(0, capsuleRadius - 0.25)
            )
            strokePath.lineWidth = 0.5
            strokePath.stroke()

            let inkColor = CassiniTokens.inkEntry.resolvedNSColor(dark: isDark)
            drawLabel(allTitle, in: rects.all, color: inkColor)
            drawLabel(starredTitle, in: rects.starred, color: inkColor)
        }

        private func drawLabel(_ title: String, in rect: NSRect, color: NSColor) {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: Self.font,
                .foregroundColor: color,
            ]
            let size = (title as NSString).size(withAttributes: attrs)
            let drawRect = NSRect(
                x: rect.minX + (rect.width - size.width) / 2,
                y: rect.minY + (rect.height - size.height) / 2,
                width: size.width,
                height: size.height
            )
            (title as NSString).draw(in: drawRect, withAttributes: attrs)
        }

        func select(_ value: LibraryPreferences.Filter) {
            guard selection != value else { return }
            selection = value
            needsDisplay = true
            onSelect?(value)
            NSAccessibility.post(element: self, notification: .valueChanged)
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            let pt = convert(event.locationInWindow, from: nil)
            let rects = segmentRects()
            if rects.all.contains(pt) {
                select(.all)
            } else if rects.starred.contains(pt) {
                select(.starred)
            }
        }

        override func keyDown(with event: NSEvent) {
            switch event.keyCode {
            case 123: // Left arrow
                select(.all)
            case 124: // Right arrow
                select(.starred)
            case 49, 36: // Space or Return
                select(selection == .all ? .starred : .all)
            default:
                super.keyDown(with: event)
            }
        }

        override func accessibilityChildren() -> [Any]? {
            allAccessibilityElement.refreshTitles()
            starredAccessibilityElement.refreshTitles()
            return [allAccessibilityElement, starredAccessibilityElement]
        }

        override func accessibilityHitTest(_ point: NSPoint) -> Any? {
            guard let window else { return super.accessibilityHitTest(point) }
            let windowPoint = window.convertPoint(fromScreen: point)
            let localPoint = convert(windowPoint, from: nil)
            let rects = segmentRects()
            if rects.all.contains(localPoint) {
                return allAccessibilityElement
            }
            if rects.starred.contains(localPoint) {
                return starredAccessibilityElement
            }
            return self
        }

        final class FilterSegmentAccessibilityElement: NSAccessibilityElement {
            weak var owner: FilterSegmentedView?
            let filter: LibraryPreferences.Filter

            init(parent: FilterSegmentedView, filter: LibraryPreferences.Filter) {
                self.owner = parent
                self.filter = filter
                super.init()
                setAccessibilityParent(parent)
                setAccessibilityRole(.radioButton)
                setAccessibilityEnabled(true)
                refreshTitles()
            }

            func refreshTitles() {
                let title = filter == .all ? UXText.text("library.filter.all") : UXText.text("library.filter.starred")
                setAccessibilityTitle(title)
                setAccessibilityLabel(title)
            }

            override func accessibilityFrame() -> NSRect {
                guard let owner, let window = owner.window else { return .zero }
                let rects = owner.segmentRects()
                let localRect = filter == .all ? rects.all : rects.starred
                let inWindow = owner.convert(localRect, to: nil)
                return window.convertToScreen(inWindow)
            }

            override func accessibilityValue() -> Any? {
                NSNumber(value: owner?.selection == filter ? 1 : 0)
            }

            override func isAccessibilitySelected() -> Bool {
                owner?.selection == filter
            }

            override func accessibilityPerformPress() -> Bool {
                guard let owner else { return false }
                owner.window?.makeFirstResponder(owner)
                owner.select(filter)
                return true
            }
        }
    }
}

/// Window-wide click-away focus controller (D-1197 item 16, L-109):
/// clicking anywhere outside an actively edited text field ends editing by clearing the
/// window's first responder, while letting the click proceed normally to its target.
@MainActor final class WindowClickAwayFocusController {
    private static var associatedKey: UInt8 = 0
    private weak var window: NSWindow?
    private var monitor: Any?
    var onEndEditing: ((NSView) -> Void)?

    private init(window: NSWindow) {
        self.window = window
        installMonitor()
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    static func attach(to window: NSWindow, onEndEditing: @escaping (NSView) -> Void) {
        if let existing = objc_getAssociatedObject(window, &associatedKey) as? WindowClickAwayFocusController {
            existing.onEndEditing = onEndEditing
            return
        }
        let controller = WindowClickAwayFocusController(window: window)
        controller.onEndEditing = onEndEditing
        objc_setAssociatedObject(window, &associatedKey, controller, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private func installMonitor() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let window = self.window, event.window === window else { return event }
            if let editingView = Self.activeEditingView(in: window) {
                let point = editingView.convert(event.locationInWindow, from: nil)
                if !editingView.bounds.contains(point) {
                    window.makeFirstResponder(nil)
                    self.onEndEditing?(editingView)
                }
            }
            return event
        }
    }

    private static func activeEditingView(in window: NSWindow) -> NSView? {
        guard let responder = window.firstResponder else { return nil }
        if let textView = responder as? NSTextView, textView.isFieldEditor {
            if let delegateView = textView.delegate as? NSView {
                return delegateView
            }
            return textView
        }
        if let field = responder as? NSTextField, field.isEditable {
            return field
        }
        return nil
    }
}

/// Inline-editable meeting title and subtitle hosted in the detail toolbar's
/// leading `.navigation` placement. Clicking the title edits in place and routes
/// commits through `MeetingRenameCoordinator.renameInline` on both macOS 15 and 26.
struct MeetingWindowTitleView: View {
    let title: String
    let subtitle: String
    let canRename: Bool
    var maxWidth: CGFloat = 280
    let onCommit: (String) -> Void
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            InlineEditableTitle(
                title: title,
                fontSize: 13,
                weight: .semibold,
                singleLine: true,
                canRename: canRename,
                identifier: "meeting-window-title",
                editorIdentifier: "meeting-window-title-editor",
                maxWidth: maxWidth,
                editing: $editing,
                onCommit: onCommit
            )
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(CassiniTheme.secondaryInk)
                .lineLimit(1)
                .accessibilityIdentifier("meeting-window-subtitle")
        }
        .frame(maxWidth: maxWidth, alignment: .leading)
        .onChange(of: title) { _, _ in editing = false }
        .onChange(of: canRename) { _, allowed in if !allowed { editing = false } }
    }
}

struct FloatingSidebarGlassModifier: ViewModifier {
    var isPresented: Bool = true
    var fadeDuration: TimeInterval = 0

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content
                .clipShape(Rectangle())
                .glassEffect(.regular, in: Rectangle())
                .opacity(isPresented ? 1 : 0)
                .animation(.easeInOut(duration: fadeDuration), value: isPresented)
        } else {
            content
                .background(LegacyTintedSidebarBackground(isVisible: isPresented, fadeDuration: fadeDuration))
                .clipShape(Rectangle())
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(CassiniTheme.cardStroke)
                        .frame(width: 1)
                        .opacity(isPresented ? 1 : 0)
                        .animation(.easeInOut(duration: fadeDuration), value: isPresented)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
        }
        #else
        content
            .background(LegacyTintedSidebarBackground(isVisible: isPresented, fadeDuration: fadeDuration))
            .clipShape(Rectangle())
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(CassiniTheme.cardStroke)
                    .frame(width: 1)
                    .opacity(isPresented ? 1 : 0)
                    .animation(.easeInOut(duration: fadeDuration), value: isPresented)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        #endif
    }
}

/// Ensures AppKit's docked-sidebar titlebar `NSVisualEffectView` (top 52 pt on macOS 15) keeps
/// `state = .active` and our 60% `LegacyTintedSidebarBackground` tint in active, inactive,
/// scrolled, search, open, and reopened states so no 52 pt lighter strip or edge ever appears.
@MainActor final class LegacyDockedSidebarTitlebarChrome {
    private static var associatedKey: UInt8 = 0
    private weak var window: NSWindow?
    private var observers: [NSObjectProtocol] = []

    private final class TintOverlayView: NSView {
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            autoresizingMask = [.width, .height]
            updateTintColor()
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
            updateTintColor()
        }

        func updateTintColor() {
            layer?.backgroundColor = CassiniTheme.nsLegacySidebarTint(for: effectiveAppearance).cgColor
        }
    }

    private init(window: NSWindow) {
        self.window = window
        let nc = NotificationCenter.default
        for name in [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didResizeNotification,
            NSApplication.didBecomeActiveNotification,
            NSApplication.didResignActiveNotification,
        ] {
            let targetObj: Any? = name.rawValue.hasPrefix("NSApplication") ? NSApp : window
            observers.append(nc.addObserver(forName: name, object: targetObj, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.apply()
                    await Task.yield()
                    self?.apply()
                }
            })
        }
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    static func update(window: NSWindow) {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { return }
        #endif
        let controller: LegacyDockedSidebarTitlebarChrome
        if let existing = objc_getAssociatedObject(window, &associatedKey) as? LegacyDockedSidebarTitlebarChrome {
            controller = existing
        } else {
            let created = LegacyDockedSidebarTitlebarChrome(window: window)
            objc_setAssociatedObject(window, &associatedKey, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            controller = created
        }
        controller.apply()
        Task { @MainActor [weak controller] in
            await Task.yield()
            controller?.apply()
        }
    }

    func apply() {
        guard let window, let rootView = window.contentView?.superview else { return }
        var matching: [NSVisualEffectView] = []
        var allSystemEffectViews: [NSVisualEffectView] = []
        collectViews(in: rootView, windowSize: window.frame.size, matching: &matching, allSystemEffectViews: &allSystemEffectViews)
        let tintHost = matching.last
        for vev in allSystemEffectViews {
            let existingTints = vev.subviews.compactMap { $0 as? TintOverlayView }
            if vev === tintHost {
                vev.material = .sidebar
                vev.blendingMode = .behindWindow
                vev.state = .active
                let tint: TintOverlayView
                if let existing = existingTints.first {
                    tint = existing
                    for duplicate in existingTints.dropFirst() {
                        duplicate.removeFromSuperview()
                    }
                } else {
                    let created = TintOverlayView(frame: vev.bounds)
                    if let nonBackdrop = vev.subviews.first(where: {
                        !String(describing: type(of: $0)).contains("Backdrop")
                    }) {
                        vev.addSubview(created, positioned: .below, relativeTo: nonBackdrop)
                    } else {
                        vev.addSubview(created)
                    }
                    tint = created
                }
                tint.frame = vev.bounds
                tint.updateTintColor()
            } else {
                if matching.contains(where: { $0 === vev }) {
                    vev.material = .sidebar
                    vev.blendingMode = .behindWindow
                    vev.state = .active
                }
                for stale in existingTints {
                    stale.removeFromSuperview()
                }
            }
        }
    }

    private func collectViews(
        in view: NSView,
        windowSize: CGSize,
        matching: inout [NSVisualEffectView],
        allSystemEffectViews: inout [NSVisualEffectView]
    ) {
        if let vev = view as? NSVisualEffectView,
           !(vev is LegacyTintedSidebarBackground.BackdropEffectView),
           !(vev.superview is LegacyTintedSidebarBackground.TintedBackdropView) {
            allSystemEffectViews.append(vev)
            let rect = vev.convert(vev.bounds, to: nil)
            if !vev.isHiddenOrHasHiddenAncestor,
               vev.alphaValue > 0.01,
               rect.minX <= 2,
               rect.width >= 150,
               rect.width < windowSize.width - 10,
               rect.height > 20,
               rect.maxY >= windowSize.height - 2 {
                matching.append(vev)
            }
        }
        for subview in view.subviews {
            collectViews(in: subview, windowSize: windowSize, matching: &matching, allSystemEffectViews: &allSystemEffectViews)
        }
    }
}

/// Right-edge-only drop shadow for the full-height floating sidebar (D-1199 item 11:
/// 8px 0 22px, rgba(0,0,0,.55) dark / rgba(20,22,28,.16) light) with no spill behind
/// the translucent panel or onto the left, top, or bottom window edges.
struct FloatingSidebarRightShadow: View {
    private static let width: CGFloat = 36

    var body: some View {
        let base = CassiniTheme.floatingSidebarRightShadow
        LinearGradient(
            stops: [
                .init(color: base.opacity(0.77), location: 0.0),
                .init(color: base.opacity(0.64), location: 4.0 / Self.width),
                .init(color: base.opacity(0.50), location: 8.0 / Self.width),
                .init(color: base.opacity(0.36), location: 12.0 / Self.width),
                .init(color: base.opacity(0.23), location: 16.0 / Self.width),
                .init(color: base.opacity(0.10), location: 22.0 / Self.width),
                .init(color: base.opacity(0.03), location: 28.0 / Self.width),
                .init(color: .clear, location: 1.0),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .offset(x: Self.width)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct SidebarBottomScrollEdgeModifier: ViewModifier {
    let hasContentBelow: Bool
    var topScrollOffset: CGFloat = 0

    private func fadeStops(
        height: CGFloat,
        topClearEnd: CGFloat,
        footerTop: CGFloat,
        topStrength: CGFloat,
        hasTopFade: Bool,
        hasBottomFade: Bool
    ) -> [Gradient.Stop] {
        var stops: [Gradient.Stop] = []
        if hasTopFade {
            let topFadeSpan: CGFloat = 26
            let topFadeEnd = min(footerTop, topClearEnd + topFadeSpan)
            let topAlpha: (CGFloat) -> CGFloat = { curve in
                1 - topStrength * (1 - curve)
            }
            stops.append(.init(color: .black.opacity(topAlpha(0.00)), location: 0))
            if topClearEnd > 0.5 {
                stops.append(.init(color: .black.opacity(topAlpha(0.00)), location: min(1, topClearEnd / height)))
            }
            stops.append(.init(color: .black.opacity(topAlpha(0.32)), location: min(1, (topClearEnd + topFadeSpan * 0.25) / height)))
            stops.append(.init(color: .black.opacity(topAlpha(0.76)), location: min(1, (topClearEnd + topFadeSpan * 0.60) / height)))
            stops.append(.init(color: .black, location: min(1, topFadeEnd / height)))
        } else {
            stops.append(.init(color: .black, location: 0))
        }
        if hasBottomFade {
            let fadeStart = max(hasTopFade ? min(footerTop, topClearEnd + 26) : 0, footerTop - 52)
            let fadeMid = max(fadeStart, footerTop - 24)
            stops.append(.init(color: .black, location: min(1, fadeStart / height)))
            stops.append(.init(color: .black.opacity(0.28), location: min(1, fadeMid / height)))
            stops.append(.init(color: .clear, location: min(1, footerTop / height)))
            stops.append(.init(color: .clear, location: 1))
        } else {
            stops.append(.init(color: .black, location: 1))
        }
        return stops
    }

    private var edgeFadeMask: some View {
        GeometryReader { proxy in
            let height = max(1, proxy.size.height)
            let footerInset = max(36, proxy.safeAreaInsets.bottom)
            let footerTop = max(0, height - footerInset)
            let topClearEnd = max(0, proxy.safeAreaInsets.top)
            let topStrength: CGFloat = topScrollOffset > 1
                ? min(1, max(0, (topScrollOffset - 1) / 18.0))
                : 0
            let hasTopFade = topStrength > 0.001 && footerTop > topClearEnd + 26
            let hasBottomFade = hasContentBelow && footerTop > (hasTopFade ? topClearEnd + 50 : 24)

            if hasTopFade || hasBottomFade {
                LinearGradient(
                    stops: fadeStops(
                        height: height,
                        topClearEnd: topClearEnd,
                        footerTop: footerTop,
                        topStrength: topStrength,
                        hasTopFade: hasTopFade,
                        hasBottomFade: hasBottomFade
                    ),
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                Rectangle()
            }
        }
        .ignoresSafeArea(edges: [.top, .bottom])
    }

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content
                .scrollEdgeEffectHidden(true, for: .top)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                .clipped()
                .mask { edgeFadeMask }
        } else {
            content
                .clipped()
                .mask { edgeFadeMask }
        }
        #else
        content
            .clipped()
            .mask { edgeFadeMask }
        #endif
    }
}

/// D-1199 item 24 / macOS 15: hides the opaque Sequoia window toolbar backdrop in every
/// state (docked, closed, and floating) so the detail page shows its own page background
/// without a `#262626` dark toolbar band, while the docked sidebar keeps `NativeSidebarMaterial`
/// and the floating panel runs full height behind the window buttons and toolbar.
struct LegacyLibraryToolbarTransparencyModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content
        } else {
            content.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
        #else
        content.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        #endif
    }
}

/// Item 30 & Item 18: pins the sidebar top controls (`Search` + `All / Starred`) cleanly above
/// the scrolling list on both macOS 15 and macOS 26+ (docked & floating) so nothing from the
/// list ever draws behind or touches `All / Starred`, while `SidebarBottomScrollEdgeModifier`
/// fades scrolled content out over 26 pt immediately below `All / Starred`.
struct SidebarTopControlsModifier<Header: View>: ViewModifier {
    let header: () -> Header

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            header()
            content
        }
    }
}

struct SidebarDropFooterModifier<Footer: View>: ViewModifier {
    let footer: () -> Footer

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.safeAreaBar(edge: .bottom, spacing: 0) {
                footer()
            }
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                footer()
            }
        }
        #else
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            footer()
        }
        #endif
    }
}

struct UpdateReadyFooter: View {
    let updates: ApplicationUpdates
    var body: some View {
        if updates.readyWhenIdle {
            Text(UXText.text("updates.readyWhenIdle")).font(.system(size: 11.5)).foregroundStyle(CassiniTheme.ink2)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.vertical, 8)
                .accessibilityIdentifier("library-update-ready")
        }
    }
}

struct ConditionalNativeSidebarSearch: ViewModifier {
    let enabled: Bool
    @Binding var query: String
    @Binding var isPresented: Bool
    let prompt: String

    func body(content: Content) -> some View {
        if enabled {
            content.searchable(
                text: $query,
                isPresented: $isPresented,
                placement: .sidebar,
                prompt: prompt
            )
        } else {
            content
        }
    }
}

private struct ShowMeetingsButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        let fillAlpha = configuration.isPressed ? 0.14 : (isHovered ? 0.10 : 0.06)
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(CassiniTheme.ink)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(CassiniTheme.ink.opacity(fillAlpha), in: Capsule())
            .overlay {
                Capsule().strokeBorder(CassiniTheme.cardStroke, lineWidth: 1)
            }
            .contentShape(Capsule())
            .onHover { isHovered = $0 }
    }
}

/// Centered "No meeting selected" + optional "Show Meetings" group (D-1199 item 35 / Item 9).
/// Keeps the button in the same centered VStack with an animated vertical slot so the line and
/// button never drift horizontally or linger in a detached transition across sidebar toggles.
struct LibraryEmptySelectionView: View {
    let isSidebarVisible: Bool
    let hasFailure: Bool
    let animation: Animation
    let onShowMeetings: () -> Void
    @State private var buttonSlotHeight: CGFloat = 40
    @State private var buttonMounted = false
    @State private var buttonVisualVisible = false
    @State private var buttonMountToken = 0

    private var showsButton: Bool { !isSidebarVisible }

    var body: some View {
        VStack(spacing: 0) {
            if hasFailure {
                CaptureFailureBanner()
                    .padding(.horizontal, 44)
                    .padding(.top, 12)
            }
            VStack(spacing: 0) {
                Text(UXText.text("meeting.emptySelection"))
                    .foregroundStyle(CassiniTheme.ink2)
                    .fixedSize()
                    .accessibilityIdentifier("meeting-empty-selection")
                Group {
                    if buttonMounted {
                        Button(action: onShowMeetings) {
                            HStack(spacing: 6) {
                                Image(systemName: "sidebar.left")
                                    .accessibilityHidden(true)
                                Text(UXText.mac("meeting.showMeetings"))
                            }
                        }
                        .buttonStyle(ShowMeetingsButtonStyle())
                        .fixedSize()
                        .disabled(!showsButton)
                        .help("\(UXText.mac("meeting.showMeetings")) (⌃⌘S)")
                        .accessibilityHidden(!showsButton)
                        .accessibilityIdentifier(showsButton ? "meeting-show-meetings" : "")
                        .padding(.top, 12)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured in
                            if measured > 0, abs(buttonSlotHeight - measured) > 0.5 {
                                buttonSlotHeight = measured
                            }
                        }
                        .opacity(buttonVisualVisible ? 1 : 0)
                        .allowsHitTesting(showsButton)
                    }
                }
                .frame(height: buttonVisualVisible ? buttonSlotHeight : 0, alignment: .top)
                .clipped()
            }
            .animation(animation, value: buttonVisualVisible)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CassiniTheme.paneGround)
        .onChange(of: showsButton, initial: true) { oldValue, visible in
            buttonMountToken &+= 1
            let token = buttonMountToken
            if visible {
                if !buttonMounted {
                    buttonVisualVisible = false
                    buttonMounted = true
                    if oldValue != visible {
                        Task { @MainActor in
                            await Task.yield()
                            guard buttonMountToken == token, showsButton else { return }
                            withAnimation(animation) {
                                buttonVisualVisible = true
                            }
                        }
                    } else {
                        buttonVisualVisible = true
                    }
                } else {
                    withAnimation(animation) {
                        buttonVisualVisible = true
                    }
                }
            } else {
                withAnimation(animation) {
                    buttonVisualVisible = false
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(480))
                    guard buttonMountToken == token, !showsButton else { return }
                    buttonMounted = false
                }
            }
        }
    }
}
