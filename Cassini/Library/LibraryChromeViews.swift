// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import ObjectiveC
import QuartzCore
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

#if compiler(>=6.2)
struct ModernDockedSidebarCardMetrics: Equatable {
    struct LayerShadow: Equatable {
        var opacity: Float
        var radius: CGFloat
        var offset: CGSize
        var color: CGColor?
    }

    struct LayerBorder: Equatable {
        var width: CGFloat
        var color: CGColor?
    }

    var topInset: CGFloat
    var leftInset: CGFloat
    var bottomInset: CGFloat
    var rightInset: CGFloat
    var topLeftRadius: CGFloat
    var topRightRadius: CGFloat
    var bottomLeftRadius: CGFloat
    var bottomRightRadius: CGFloat
    var glassStyleRaw: Int
    var glassTintColor: NSColor?
    var glassVariant: Int?
    var useReducedShadowRadius: Bool?
    var layerShadow: LayerShadow?
    var layerBorder: LayerBorder?
    var isProvisionalFallback: Bool = false

    var uniformCornerRadius: CGFloat {
        max(topLeftRadius, max(topRightRadius, max(bottomLeftRadius, bottomRightRadius)))
    }

    var cornerShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            topLeadingRadius: topLeftRadius,
            bottomLeadingRadius: bottomLeftRadius,
            bottomTrailingRadius: bottomRightRadius,
            topTrailingRadius: topRightRadius,
            style: .continuous
        )
    }
}

/// Samples the inset Liquid Glass sidebar card drawn by macOS 26 when docked
/// (`NSSplitViewItem` -> `_NSSplitViewItemViewWrapper` -> `NSGlassEffectView`)
/// so the floating panel on macOS 26 (`majorVersion == 26`) matches the docked card's
/// top/left/bottom insets, corner radius, glass style/variant, edge, and shadow.
@available(macOS 26.0, *)
@MainActor final class ModernDockedSidebarCardSampler {
    static let shared = ModernDockedSidebarCardSampler()
    static var isMacOS26Only: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26
    }

    private(set) var cachedMetrics: ModernDockedSidebarCardMetrics?

    private init() {}

    func resolveMetrics(for window: NSWindow?) -> ModernDockedSidebarCardMetrics? {
        guard Self.isMacOS26Only else { return nil }
        if let window, let live = sampleDockedCard(in: window) {
            cachedMetrics = live
            return live
        }
        if let cachedMetrics, !cachedMetrics.isProvisionalFallback {
            return cachedMetrics
        }
        if let probed = probeOffscreenDockedCard(matching: window) {
            cachedMetrics = probed
            return probed
        }
        return cachedMetrics
    }

    func sampleDockedCard(in window: NSWindow) -> ModernDockedSidebarCardMetrics? {
        guard Self.isMacOS26Only,
              let themeFrame = window.contentView?.superview,
              let (wrapper, contentView) = findDockedSidebarWrapper(in: themeFrame),
              let glassView = findGlassEffectView(in: wrapper) else {
            return nil
        }
        return extractMetrics(
            wrapper: wrapper,
            glassView: glassView,
            sidebarContentView: contentView,
            in: window,
            allowConcentricFallback: false
        )
    }

    private func probeOffscreenDockedCard(matching referenceWindow: NSWindow?) -> ModernDockedSidebarCardMetrics? {
        let splitVC = NSSplitViewController()
        let sidebarVC = NSViewController()
        sidebarVC.view = NSView()
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sidebarItem.minimumThickness = 390
        sidebarItem.maximumThickness = 420

        let detailVC = NSViewController()
        detailVC.view = NSView()
        detailVC.view.widthAnchor.constraint(greaterThanOrEqualToConstant: 520).isActive = true
        detailVC.view.heightAnchor.constraint(greaterThanOrEqualToConstant: 480).isActive = true
        let detailItem = NSSplitViewItem(viewController: detailVC)

        splitVC.addSplitViewItem(sidebarItem)
        splitVC.addSplitViewItem(detailItem)

        let probeSize = NSSize(width: 1120, height: 720)
        let probeWindow = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: probeSize.width, height: probeSize.height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        probeWindow.isReleasedWhenClosed = false
        probeWindow.appearance = referenceWindow?.appearance ?? NSApp.effectiveAppearance
        probeWindow.titleVisibility = .hidden
        probeWindow.titlebarAppearsTransparent = true
        probeWindow.titlebarSeparatorStyle = .none
        probeWindow.toolbar = NSToolbar(identifier: "cassini-docked-card-probe")
        probeWindow.toolbarStyle = .unified
        probeWindow.contentViewController = splitVC
        probeWindow.setFrame(
            NSRect(x: -10000, y: -10000, width: probeSize.width, height: probeSize.height),
            display: false
        )
        probeWindow.layoutIfNeeded()
        probeWindow.contentView?.superview?.layoutSubtreeIfNeeded()

        defer {
            probeWindow.contentViewController = nil
            probeWindow.toolbar = nil
            probeWindow.close()
        }

        guard let themeFrame = probeWindow.contentView?.superview,
              let (wrapper, contentView) = findDockedSidebarWrapper(in: themeFrame),
              let glassView = findGlassEffectView(in: wrapper) else {
            return nil
        }
        themeFrame.wantsLayer = true
        glassView.wantsLayer = true
        glassView.layoutSubtreeIfNeeded()

        if let sampled = extractMetrics(
            wrapper: wrapper,
            glassView: glassView,
            sidebarContentView: contentView,
            in: probeWindow,
            allowConcentricFallback: true
        ) {
            return sampled
        }

        // Defensive pre-docked fallback only if an unshown window deferred inset geometry.
        let topSidebarInset = Self.safeDoubleProperty(wrapper, selectorName: "topSidebarInset").flatMap { $0 > 0.5 ? CGFloat($0) : nil } ?? 8
        let themeCorner = themeFrameCornerRadius(in: probeWindow) ?? 24
        let concentricRadius = max(12, themeCorner - topSidebarInset)
        let (shadow, border) = extractChromeLayerEffects(wrapper: wrapper, glassView: glassView, sidebarContentView: contentView)
        return ModernDockedSidebarCardMetrics(
            topInset: topSidebarInset,
            leftInset: topSidebarInset,
            bottomInset: topSidebarInset,
            rightInset: 0,
            topLeftRadius: concentricRadius,
            topRightRadius: concentricRadius,
            bottomLeftRadius: concentricRadius,
            bottomRightRadius: concentricRadius,
            glassStyleRaw: glassView.style.rawValue,
            glassTintColor: glassView.tintColor,
            glassVariant: Self.safeIntIvar(glassView, named: "_variant") ?? Self.safeIntProperty(wrapper, selectorName: "_glassVariant"),
            useReducedShadowRadius: Self.safeBoolProperty(glassView, selectorName: "_useReducedShadowRadius"),
            layerShadow: shadow,
            layerBorder: border,
            isProvisionalFallback: true
        )
    }

    private func extractMetrics(
        wrapper: NSView,
        glassView: NSGlassEffectView,
        sidebarContentView: NSView?,
        in window: NSWindow,
        allowConcentricFallback: Bool
    ) -> ModernDockedSidebarCardMetrics? {
        let winSize = window.frame.size
        let wrapperRect = wrapper.convert(wrapper.bounds, to: nil)
        let glassRect = glassView.convert(glassView.bounds, to: nil)
        guard wrapperRect.width > 120,
              glassRect.width > 120,
              glassRect.height > 200,
              winSize.height > 200 else {
            return nil
        }

        let leftInset = max(0, glassRect.minX)
        let bottomInset = max(0, glassRect.minY)
        let topInset = max(0, winSize.height - glassRect.maxY)
        let rightInset = max(0, wrapperRect.maxX - glassRect.maxX)
        let hasInset = topInset > 0.5 || leftInset > 0.5 || bottomInset > 0.5
        if allowConcentricFallback && !hasInset {
            return nil
        }

        var radii = extractCornerRadii(glassView: glassView, wrapper: wrapper)
        if radii == nil && hasInset {
            let inset = max(topInset, leftInset)
            let themeCorner = themeFrameCornerRadius(in: window) ?? (16 + min(topInset, leftInset))
            let concentric = max(12, themeCorner - min(inset, max(0, themeCorner - 12)))
            radii = (concentric, concentric, concentric, concentric)
        }
        let resolvedRadii = radii ?? (0, 0, 0, 0)
        let (shadow, border) = extractChromeLayerEffects(wrapper: wrapper, glassView: glassView, sidebarContentView: sidebarContentView)

        return ModernDockedSidebarCardMetrics(
            topInset: topInset,
            leftInset: leftInset,
            bottomInset: bottomInset,
            rightInset: rightInset,
            topLeftRadius: resolvedRadii.0,
            topRightRadius: resolvedRadii.1,
            bottomLeftRadius: resolvedRadii.2,
            bottomRightRadius: resolvedRadii.3,
            glassStyleRaw: glassView.style.rawValue,
            glassTintColor: glassView.tintColor,
            glassVariant: Self.safeIntIvar(glassView, named: "_variant") ?? Self.safeIntProperty(wrapper, selectorName: "_glassVariant"),
            useReducedShadowRadius: Self.safeBoolProperty(glassView, selectorName: "_useReducedShadowRadius"),
            layerShadow: shadow,
            layerBorder: border,
            isProvisionalFallback: false
        )
    }

    private func extractCornerRadii(glassView: NSGlassEffectView, wrapper: NSView) -> (CGFloat, CGFloat, CGFloat, CGFloat)? {
        let effSel = NSSelectorFromString("effectiveCornerRadii")
        if glassView.responds(to: effSel),
           let effObj = glassView.value(forKey: "effectiveCornerRadii") as? NSObject,
           let tl = Self.safeDoubleProperty(effObj, selectorName: "topLeft"),
           let tr = Self.safeDoubleProperty(effObj, selectorName: "topRight"),
           let bl = Self.safeDoubleProperty(effObj, selectorName: "bottomLeft"),
           let br = Self.safeDoubleProperty(effObj, selectorName: "bottomRight") {
            let maxR = max(tl, max(tr, max(bl, br)))
            if maxR > 0.5 {
                return (CGFloat(tl), CGFloat(tr), CGFloat(bl), CGFloat(br))
            }
        }

        if glassView.cornerRadius > 0.5 {
            let r = glassView.cornerRadius
            return (r, r, r, r)
        }

        for key in ["cornerConfiguration", "_cornerConfiguration"] {
            if glassView.responds(to: NSSelectorFromString(key)),
               let cfg = glassView.value(forKey: key) as? NSObject {
                let tl = Self.safeFixedCornerRadius(cfg, key: "_topLeftRadius")
                let tr = Self.safeFixedCornerRadius(cfg, key: "_topRightRadius")
                let bl = Self.safeFixedCornerRadius(cfg, key: "_bottomLeftRadius")
                let br = Self.safeFixedCornerRadius(cfg, key: "_bottomRightRadius")
                let resolved = [tl, tr, bl, br].compactMap { $0 }
                if let fallback = resolved.first, resolved.max() ?? 0 > 0.5 {
                    return (tl ?? fallback, tr ?? fallback, bl ?? fallback, br ?? fallback)
                }
            }
        }

        if let layerRadius = Self.maxGlassLayerCornerRadius(in: glassView.layer), layerRadius > 0.5 {
            return (layerRadius, layerRadius, layerRadius, layerRadius)
        }

        if let wrapperRadius = Self.safeDoubleProperty(wrapper, selectorName: "cornerRadius"), wrapperRadius > 0.5 {
            let r = CGFloat(wrapperRadius)
            return (r, r, r, r)
        }

        return nil
    }

    private func themeFrameCornerRadius(in window: NSWindow) -> CGFloat? {
        guard let themeFrame = window.contentView?.superview else { return nil }
        let effSel = NSSelectorFromString("effectiveCornerRadii")
        if themeFrame.responds(to: effSel),
           let effObj = themeFrame.value(forKey: "effectiveCornerRadii") as? NSObject,
           let tl = Self.safeDoubleProperty(effObj, selectorName: "topLeft"),
           tl > 0.5 {
            return CGFloat(tl)
        }
        if let cr = Self.safeDoubleProperty(themeFrame, selectorName: "cornerRadius"), cr > 0.5 {
            return CGFloat(cr)
        }
        if let cr = Self.safeDoubleProperty(themeFrame, selectorName: "_cornerRadius"), cr > 0.5 {
            return CGFloat(cr)
        }
        return nil
    }

    private func extractChromeLayerEffects(
        wrapper: NSView,
        glassView: NSGlassEffectView,
        sidebarContentView: NSView?
    ) -> (ModernDockedSidebarCardMetrics.LayerShadow?, ModernDockedSidebarCardMetrics.LayerBorder?) {
        var foundShadow: ModernDockedSidebarCardMetrics.LayerShadow?
        var foundBorder: ModernDockedSidebarCardMetrics.LayerBorder?

        func recordEffects(from layer: CALayer) {
            if foundShadow == nil && layer.shadowOpacity > 0.001 {
                foundShadow = ModernDockedSidebarCardMetrics.LayerShadow(
                    opacity: layer.shadowOpacity,
                    radius: layer.shadowRadius,
                    offset: layer.shadowOffset,
                    color: layer.shadowColor
                )
            }
            if foundBorder == nil && layer.borderWidth > 0.001 {
                foundBorder = ModernDockedSidebarCardMetrics.LayerBorder(
                    width: layer.borderWidth,
                    color: layer.borderColor
                )
            }
        }

        func inspectLayer(_ layer: CALayer) {
            let cls = NSStringFromClass(type(of: layer))
            if cls.contains("ContentHolder") || cls.contains("Portal") || cls.contains("Hosting") {
                return
            }
            if let contentLayer = sidebarContentView?.layer, layer === contentLayer {
                return
            }
            recordEffects(from: layer)
            for sub in layer.sublayers ?? [] {
                inspectLayer(sub)
            }
        }

        if let wrapperLayer = wrapper.layer {
            recordEffects(from: wrapperLayer)
        }

        if let glassLayer = glassView.layer {
            inspectLayer(glassLayer)
        }

        for sub in wrapper.subviews where sub !== glassView && sub !== sidebarContentView && sub !== glassView.contentView {
            let cls = NSStringFromClass(type(of: sub))
            if cls.contains("Alleyway") || cls.contains("Accessory") || cls.contains("VisualEffect") || cls.contains("Hosting") {
                continue
            }
            if let sidebarContentView, sidebarContentView.isDescendant(of: sub) {
                continue
            }
            if let l = sub.layer {
                inspectLayer(l)
            }
        }

        return (foundShadow, foundBorder)
    }

    private func findDockedSidebarWrapper(in root: NSView) -> (wrapper: NSView, contentView: NSView?)? {
        guard let splitView = findSplitView(in: root) else { return nil }
        if let splitController = splitView.delegate as? NSSplitViewController,
           let sidebarItem = splitController.splitViewItems.first(where: { $0.behavior == .sidebar })
            ?? splitController.splitViewItems.first {
            guard !sidebarItem.isCollapsed else { return nil }
            let content = sidebarItem.viewController.view
            var candidate = content
            while let parent = candidate.superview, parent !== splitView {
                candidate = parent
            }
            if candidate.superview === splitView, !candidate.isHiddenOrHasHiddenAncestor {
                return (candidate, content)
            }
        }

        for sub in splitView.subviews where NSStringFromClass(type(of: sub)) == "_NSSplitViewItemViewWrapper" {
            guard !sub.isHiddenOrHasHiddenAncestor else { continue }
            if Self.safeBoolProperty(sub, selectorName: "isSidebar") == true {
                return (sub, nil)
            }
        }
        return nil
    }

    private func findSplitView(in root: NSView) -> NSSplitView? {
        if let split = root as? NSSplitView { return split }
        for sub in root.subviews {
            if let found = findSplitView(in: sub) { return found }
        }
        return nil
    }

    private func findGlassEffectView(in wrapper: NSView) -> NSGlassEffectView? {
        for sub in wrapper.subviews {
            if let glass = sub as? NSGlassEffectView { return glass }
            if let found = findGlassEffectView(in: sub) { return found }
        }
        return nil
    }

    private static func maxGlassLayerCornerRadius(in layer: CALayer?) -> CGFloat? {
        guard let layer else { return nil }
        var best: CGFloat = 0
        func walk(_ l: CALayer) {
            let cls = NSStringFromClass(type(of: l))
            if cls == "CASDFElementLayer", l.cornerRadius > 0.5 {
                best = max(best, l.cornerRadius)
            } else if l.cornerRadius > 0.5, !cls.contains("ContentHolder") {
                best = max(best, l.cornerRadius)
            }
            for s in l.sublayers ?? [] { walk(s) }
        }
        walk(layer)
        return best > 0.5 ? best : nil
    }

    private static func safeFixedCornerRadius(_ config: NSObject, key: String) -> CGFloat? {
        guard config.responds(to: NSSelectorFromString(key)),
              let radiusObj = config.value(forKey: key) as? NSObject,
              let val = safeDoubleProperty(radiusObj, selectorName: "_radius"),
              val > 0.5 else {
            return nil
        }
        return CGFloat(val)
    }

    private static func safeDoubleProperty(_ obj: NSObject, selectorName: String) -> Double? {
        guard obj.responds(to: NSSelectorFromString(selectorName)) else { return nil }
        return (obj.value(forKey: selectorName) as? NSNumber)?.doubleValue
    }

    private static func safeBoolProperty(_ obj: NSObject, selectorName: String) -> Bool? {
        guard obj.responds(to: NSSelectorFromString(selectorName)) else { return nil }
        return (obj.value(forKey: selectorName) as? NSNumber)?.boolValue
    }

    private static func safeIntProperty(_ obj: NSObject, selectorName: String) -> Int? {
        guard obj.responds(to: NSSelectorFromString(selectorName)) else { return nil }
        return (obj.value(forKey: selectorName) as? NSNumber)?.intValue
    }

    fileprivate static func safeIntIvar(_ obj: NSObject, named name: String) -> Int? {
        var cls: AnyClass? = type(of: obj)
        while let current = cls {
            if let ivar = class_getInstanceVariable(current, name),
               let enc = ivar_getTypeEncoding(ivar) {
                let code = Int(enc.pointee)
                // Scalar integer encodings only: 'B','c','i','l','q','s','I','L','Q'
                if [66, 99, 105, 108, 113, 115, 73, 76, 81].contains(code) {
                    return (obj.value(forKey: name) as? NSNumber)?.intValue
                }
                return nil
            }
            cls = class_getSuperclass(current)
        }
        return nil
    }
}

/// Renders the macOS 26 floating sidebar card using `NSGlassEffectView` configured identically
/// to macOS 26's docked card (glass style, tint, variant, corner radius, edge, and shadow),
/// fading smoothly as one layer over `0.45 s` with zero mount flash.
@available(macOS 26.0, *)
struct ModernFloatingSidebarGlassCardBackground: NSViewRepresentable {
    let metrics: ModernDockedSidebarCardMetrics
    let isPresented: Bool
    let fadeDuration: TimeInterval
    @Environment(\.colorScheme) private var colorScheme

    final class DockedGlassCardView: NSView {
        private var glassView = NSGlassEffectView(frame: .zero)
        private var appliedVariant: Int?
        private var appliedStyleRaw: Int?
        private var appliedColorScheme: ColorScheme?
        private var lastIsVisible: Bool?
        private var currentMetrics: ModernDockedSidebarCardMetrics?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            canDrawSubviewsIntoLayer = false
            layer?.masksToBounds = false
            installGlassView()
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }

        override func layout() {
            super.layout()
            glassView.frame = bounds
            updateLayerEffects()
        }

        private func installGlassView() {
            glassView.removeFromSuperview()
            let next = NSGlassEffectView(frame: bounds)
            next.wantsLayer = true
            next.layer?.masksToBounds = false
            next.autoresizingMask = [.width, .height]
            addSubview(next)
            glassView = next
        }

        private func updateLayerEffects() {
            guard let layer, let metrics = currentMetrics else { return }
            let r = metrics.uniformCornerRadius
            if let shadow = metrics.layerShadow, shadow.opacity > 0.001 {
                layer.masksToBounds = false
                layer.shadowOpacity = shadow.opacity
                layer.shadowRadius = shadow.radius
                layer.shadowOffset = shadow.offset
                layer.shadowColor = shadow.color
                layer.shadowPath = CGPath(roundedRect: bounds, cornerWidth: r, cornerHeight: r, transform: nil)
            } else {
                layer.shadowOpacity = 0
                layer.shadowPath = nil
            }
            if let border = metrics.layerBorder, border.width > 0.001 {
                layer.borderWidth = border.width
                layer.borderColor = border.color
                layer.cornerRadius = r
                layer.cornerCurve = .continuous
            } else {
                layer.borderWidth = 0
                layer.borderColor = nil
            }
        }

        func apply(
            metrics: ModernDockedSidebarCardMetrics,
            isVisible: Bool,
            fadeDuration: TimeInterval,
            colorScheme: ColorScheme
        ) {
            let needsRebuild = appliedVariant != metrics.glassVariant || appliedStyleRaw != metrics.glassStyleRaw
            let metricsChanged = currentMetrics != metrics || needsRebuild
            let schemeChanged = appliedColorScheme != colorScheme
            currentMetrics = metrics

            if schemeChanged {
                appliedColorScheme = colorScheme
                switch colorScheme {
                case .dark: appearance = NSAppearance(named: .darkAqua)
                case .light: appearance = NSAppearance(named: .aqua)
                @unknown default: appearance = nil
                }
            }

            if needsRebuild {
                installGlassView()
                appliedVariant = metrics.glassVariant
                appliedStyleRaw = metrics.glassStyleRaw
            }

            if metricsChanged {
                glassView.style = NSGlassEffectView.Style(rawValue: metrics.glassStyleRaw) ?? .regular
                glassView.tintColor = metrics.glassTintColor
                glassView.cornerRadius = metrics.uniformCornerRadius
                if let variant = metrics.glassVariant,
                   ModernDockedSidebarCardSampler.safeIntIvar(glassView, named: "_variant") != nil {
                    glassView.setValue(variant, forKey: "_variant")
                }
                if let reduced = metrics.useReducedShadowRadius,
                   glassView.responds(to: NSSelectorFromString("set_useReducedShadowRadius:")) {
                    glassView.setValue(reduced, forKey: "_useReducedShadowRadius")
                }
                glassView.frame = bounds
                updateLayerEffects()
            }

            let target: CGFloat = isVisible ? 1.0 : 0.0
            if lastIsVisible == nil {
                lastIsVisible = isVisible
                if fadeDuration > 0 && isVisible {
                    alphaValue = 0.0
                    Task { @MainActor [weak self] in
                        await Task.yield()
                        guard let self, self.lastIsVisible == true else { return }
                        self.animateOpacity(to: 1.0, duration: fadeDuration)
                    }
                } else {
                    alphaValue = target
                }
                return
            }
            guard lastIsVisible != isVisible else { return }
            lastIsVisible = isVisible
            if fadeDuration > 0 {
                animateOpacity(to: target, duration: fadeDuration)
            } else {
                alphaValue = target
            }
        }

        private func animateOpacity(to target: CGFloat, duration: TimeInterval) {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = duration
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                animator().alphaValue = target
            }
        }
    }

    func makeNSView(context: Context) -> DockedGlassCardView {
        let view = DockedGlassCardView(frame: .zero)
        view.apply(metrics: metrics, isVisible: isPresented, fadeDuration: fadeDuration, colorScheme: colorScheme)
        return view
    }

    func updateNSView(_ nsView: DockedGlassCardView, context: Context) {
        nsView.apply(metrics: metrics, isVisible: isPresented, fadeDuration: fadeDuration, colorScheme: colorScheme)
    }
}

@available(macOS 26.0, *)
struct ModernFloatingSidebarCardModifier: ViewModifier {
    let metrics: ModernDockedSidebarCardMetrics
    let isPresented: Bool
    let fadeDuration: TimeInterval

    func body(content: Content) -> some View {
        content
            .clipShape(metrics.cornerShape)
            .opacity(isPresented ? 1 : 0)
            .animation(.easeInOut(duration: fadeDuration), value: isPresented)
            .background {
                ModernFloatingSidebarGlassCardBackground(
                    metrics: metrics,
                    isPresented: isPresented,
                    fadeDuration: fadeDuration
                )
            }
    }
}
#endif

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

/// Fills the content area strictly below `window.contentLayoutRect.maxY` with `CassiniTheme.scrim`
/// so the transparent titlebar strip above `contentLayoutRect.maxY` is dimmed solely by
/// `SpeakerTitlebarShade`, producing one even dim layer top-to-bottom.
struct SpeakerContentScrimView: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme

    final class ScrimView: NSView {
        private let fillLayer = CALayer()
        private var resizeObservers: [NSObjectProtocol] = []
        var preferredColorScheme: ColorScheme? {
            didSet { updateColor() }
        }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            setAccessibilityElement(false)
            layer?.addSublayer(fillLayer)
            updateColor()
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        deinit {
            for token in resizeObservers {
                NotificationCenter.default.removeObserver(token)
            }
        }

        override var isFlipped: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColor()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            rebuildObservers()
            updateColor()
            layoutFillLayer()
        }

        override func layout() {
            super.layout()
            layoutFillLayer()
        }

        private func rebuildObservers() {
            for token in resizeObservers {
                NotificationCenter.default.removeObserver(token)
            }
            resizeObservers.removeAll()
            guard let window else { return }
            resizeObservers.append(NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.layoutFillLayer() }
            })
        }

        private func updateColor() {
            let appearance: NSAppearance = switch preferredColorScheme {
            case .dark: NSAppearance(named: .darkAqua) ?? effectiveAppearance
            case .light: NSAppearance(named: .aqua) ?? effectiveAppearance
            case nil: effectiveAppearance
            @unknown default: effectiveAppearance
            }
            appearance.performAsCurrentDrawingAppearance {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                fillLayer.backgroundColor = NSColor(CassiniTheme.scrim).cgColor
                CATransaction.commit()
            }
        }

        private func layoutFillLayer() {
            let cutoff: CGFloat
            if let window {
                let localY = convert(NSPoint(x: 0, y: window.contentLayoutRect.maxY), from: nil).y
                cutoff = max(0, min(bounds.height, localY))
            } else {
                cutoff = bounds.height
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fillLayer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: cutoff)
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> ScrimView {
        let view = ScrimView()
        view.preferredColorScheme = colorScheme
        return view
    }

    func updateNSView(_ nsView: ScrimView, context: Context) {
        nsView.preferredColorScheme = colorScheme
        nsView.needsLayout = true
    }
}

enum ToolbarOverlayEdgeRole {
    case leadingEnd
    case trailingStart
}

/// Passive anchor inside leading (`Record` / live pill) and trailing (`Find` / `Star` / `More`)
/// toolbar controls so `MeetingTitlebarOverlayController` measures their exact window coordinates.
struct ToolbarOverlayEdgeAnchor: NSViewRepresentable {
    let role: ToolbarOverlayEdgeRole
    let window: NSWindow?

    final class AnchorView: NSView {
        var role: ToolbarOverlayEdgeRole = .leadingEnd
        weak var targetWindow: NSWindow?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            postsFrameChangedNotifications = true
            let controllerWindow = window ?? targetWindow
            if let controllerWindow {
                MeetingTitlebarOverlayController.controller(for: controllerWindow).register(anchor: self)
            }
        }

        override func layout() {
            super.layout()
            if let controllerWindow = window ?? targetWindow {
                MeetingTitlebarOverlayController.controller(for: controllerWindow).noteAnchorLayout()
            }
        }
    }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView(frame: .zero)
        view.role = role
        view.targetWindow = window
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        nsView.role = role
        nsView.targetWindow = window
        if let controllerWindow = nsView.window ?? window {
            MeetingTitlebarOverlayController.controller(for: controllerWindow).register(anchor: nsView)
        }
    }
}

struct MeetingTitlebarOverlayState: Equatable {
    var mounted: Bool = false
    var splitActive: Bool = true
    var meetingKey: String = ""
    var title: String = ""
    var subtitle: String = ""
    var canRename: Bool = false
    var progress: CGFloat = 0
    var modalOpen: Bool = false
    var colorScheme: ColorScheme? = nil
}

/// Bridges `LibraryView` compact-header state into a per-window AppKit titlebar overlay
/// hosted inside `NSToolbarView`. Positioning is recomputed synchronously on every split,
/// toolbar, and window layout change plus a short vsync display link during sidebar slides,
/// keeping the title anchored to `max(sidebarEdgeX + 12, leadingControlsMaxX + 12)` and
/// truncating or hiding before trailing buttons can overflow.
@MainActor final class MeetingTitlebarOverlayController: NSObject {
    private static var associatedKey: UInt8 = 0
    private static let minReadableTitleWidth: CGFloat = 52
    private static let maxDesiredTitleWidth: CGFloat = 320
    private static let horizontalEdgeSpacing: CGFloat = 12
    private static let hoverBleed: CGFloat = 4

    private struct HostedConfig: Equatable {
        var visible: Bool = false
        var meetingKey: String = ""
        var title: String = ""
        var subtitle: String = ""
        var canRename: Bool = false
        var maxWidth: CGFloat = 0
        var progress: CGFloat = 0
        var modalOpen: Bool = false
        var colorScheme: ColorScheme? = nil
    }

    private struct OverlayRootView: View {
        let config: HostedConfig
        let onCommit: (String) -> Void
        let onSizeChange: (CGSize) -> Void

        var body: some View {
            Group {
                if config.visible && config.maxWidth > 0 {
                    MeetingWindowTitleView(
                        title: config.title,
                        subtitle: config.subtitle,
                        canRename: config.canRename,
                        maxWidth: config.maxWidth,
                        onCommit: onCommit
                    )
                    .id(config.meetingKey)
                    .padding(MeetingTitlebarOverlayController.hoverBleed)
                    .background {
                        GeometryReader { proxy in
                            Color.clear
                                .onAppear { onSizeChange(proxy.size) }
                                .onChange(of: proxy.size) { _, next in onSizeChange(next) }
                        }
                    }
                    .opacity(config.progress)
                    .allowsHitTesting(!config.modalOpen && config.progress > 0.01)
                    .accessibilityHidden(config.modalOpen || config.progress <= 0.01)
                }
            }
            .preferredColorScheme(config.colorScheme)
        }
    }

    private final class ContainerView: NSView {
        var allowsInteraction = false
        var onNeedsLayout: (() -> Void)?

        override var isFlipped: Bool { false }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard allowsInteraction, !isHidden, alphaValue > 0.01 else { return nil }
            let local = convert(point, from: superview)
            guard bounds.contains(local) else { return nil }
            return super.hitTest(point)
        }

        override func layout() {
            super.layout()
            onNeedsLayout?()
        }
    }

    private weak var window: NSWindow?
    private weak var toolbarView: NSView?
    private var containerView: ContainerView?
    private var hostingView: NSHostingView<OverlayRootView>?
    private var state = MeetingTitlebarOverlayState()
    private var renderedConfig = HostedConfig()
    private var measuredContentSize: CGSize = .zero
    private var onCommit: (String) -> Void = { _ in }
    private var anchors: [ToolbarOverlayEdgeAnchor.AnchorView] = []
    private var cachedLeadingControlsMaxX: CGFloat = 0
    private var observedViews: Set<ObjectIdentifier> = []
    private var viewObserverTokens: [NSObjectProtocol] = []
    private var windowObserverTokens: [NSObjectProtocol] = []
    private var collapseObservation: NSKeyValueObservation?
    private weak var observedSplitView: NSSplitView?
    private weak var observedSidebarItem: NSSplitViewItem?
    nonisolated(unsafe) private var displayLink: CADisplayLink?
    private var transitionDeadline: CFTimeInterval = 0
    private var isUpdatingLayout = false

    private init(window: NSWindow) {
        self.window = window
        super.init()
        installWindowObservers(window)
    }

    deinit {
        displayLink?.invalidate()
        collapseObservation?.invalidate()
        for token in windowObserverTokens { NotificationCenter.default.removeObserver(token) }
        for token in viewObserverTokens { NotificationCenter.default.removeObserver(token) }
    }

    static func controller(for window: NSWindow) -> MeetingTitlebarOverlayController {
        if let existing = objc_getAssociatedObject(window, &associatedKey) as? MeetingTitlebarOverlayController {
            return existing
        }
        let created = MeetingTitlebarOverlayController(window: window)
        objc_setAssociatedObject(window, &associatedKey, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return created
    }

    func update(state: MeetingTitlebarOverlayState, onCommit: @escaping (String) -> Void) {
        self.onCommit = onCommit
        let splitChanged = self.state.splitActive != state.splitActive
        let mountedChanged = self.state.mounted != state.mounted
        if self.state.meetingKey != state.meetingKey || self.state.title != state.title || self.state.subtitle != state.subtitle {
            measuredContentSize = .zero
        }
        self.state = state
        if !state.splitActive || !state.mounted {
            if !state.splitActive { cachedLeadingControlsMaxX = 0 }
        }
        if splitChanged || mountedChanged {
            noteTransition(duration: 0.65)
        }
        layoutNow()
    }

    func noteTransition(duration: TimeInterval = 0.65) {
        transitionDeadline = max(transitionDeadline, CACurrentMediaTime() + duration)
        ensureDisplayLinkRunning()
        layoutNow()
    }

    func register(anchor: ToolbarOverlayEdgeAnchor.AnchorView) {
        anchors.removeAll { $0.window == nil && $0.targetWindow == nil }
        if !anchors.contains(where: { $0 === anchor }) {
            anchors.append(anchor)
        }
        observeViewFrame(anchor)
        layoutNow()
    }

    func noteAnchorLayout() {
        layoutNow()
    }

    private func installWindowObservers(_ window: NSWindow) {
        let nc = NotificationCenter.default
        windowObserverTokens.append(nc.addObserver(
            forName: NSWindow.didResizeNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.layoutNow() }
        })
        windowObserverTokens.append(nc.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopDisplayLink() }
        })
        windowObserverTokens.append(nc.addObserver(
            forName: .cassiniToggleSidebar,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.noteTransition(duration: 0.70) }
        })
    }

    private func ensureDisplayLinkRunning() {
        guard displayLink == nil, let hostView = toolbarView ?? window?.contentView?.superview else { return }
        let link = hostView.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func handleDisplayLink(_ sender: CADisplayLink) {
        layoutNow()
        if CACurrentMediaTime() >= transitionDeadline {
            stopDisplayLink()
        }
    }

    private func observeViewFrame(_ view: NSView) {
        let id = ObjectIdentifier(view)
        guard observedViews.insert(id).inserted else { return }
        view.postsFrameChangedNotifications = true
        viewObserverTokens.append(NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: view,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.layoutNow() }
        })
    }

    private func ensureSplitObservers(splitView: NSSplitView, sidebarItem: NSSplitViewItem?, watchedViews: [NSView]) {
        if observedSplitView !== splitView {
            observedSplitView = splitView
            let nc = NotificationCenter.default
            viewObserverTokens.append(nc.addObserver(
                forName: NSSplitView.willResizeSubviewsNotification,
                object: splitView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.noteTransition(duration: 0.70) }
            })
            viewObserverTokens.append(nc.addObserver(
                forName: NSSplitView.didResizeSubviewsNotification,
                object: splitView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.layoutNow() }
            })
        }
        if let sidebarItem, observedSidebarItem !== sidebarItem {
            observedSidebarItem = sidebarItem
            collapseObservation?.invalidate()
            collapseObservation = sidebarItem.observe(\.isCollapsed, options: [.old, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.noteTransition(duration: 0.70)
                }
            }
        }
        for v in watchedViews {
            observeViewFrame(v)
        }
    }

    func layoutNow() {
        guard !isUpdatingLayout else { return }
        isUpdatingLayout = true
        defer { isUpdatingLayout = false }

        guard let window, let themeFrame = window.contentView?.superview else { return }
        let toolbarView = Self.findToolbarView(in: themeFrame)
        if let toolbarView {
            self.toolbarView = toolbarView
            observeViewFrame(toolbarView)
        }
        guard let toolbarView = self.toolbarView else { return }

        ensureOverlayViews(attachedTo: toolbarView)
        guard let containerView, let hostingView else { return }

        guard state.mounted && state.progress > 0.001 else {
            hideOverlay(containerView: containerView, hostingView: hostingView)
            return
        }

        let sidebarEdgeX = measureSidebarEdgeX(in: window, themeFrame: themeFrame)
        let leadingControlsMaxX = measureLeadingControlsMaxX(in: window, toolbarView: toolbarView)
        let trailingMinX = measureTrailingButtonsMinX(in: window, toolbarView: toolbarView)

        let titleX = max(sidebarEdgeX, leadingControlsMaxX) + Self.horizontalEdgeSpacing
        let maxRightX = trailingMinX - Self.horizontalEdgeSpacing
        let availableWidth = max(0, maxRightX - titleX)

        guard availableWidth >= Self.minReadableTitleWidth else {
            hideOverlay(containerView: containerView, hostingView: hostingView)
            return
        }

        let allowedWidth = min(Self.maxDesiredTitleWidth, availableWidth)
        let nextConfig = HostedConfig(
            visible: true,
            meetingKey: state.meetingKey,
            title: state.title,
            subtitle: state.subtitle,
            canRename: state.canRename,
            maxWidth: allowedWidth,
            progress: state.progress,
            modalOpen: state.modalOpen,
            colorScheme: state.colorScheme
        )

        if renderedConfig != nextConfig {
            renderedConfig = nextConfig
            hostingView.rootView = makeRootView(config: nextConfig)
            hostingView.invalidateIntrinsicContentSize()
            hostingView.layoutSubtreeIfNeeded()
        }

        let fitting = hostingView.fittingSize
        let rawW = fitting.width > 1 ? fitting.width : measuredContentSize.width
        let rawH = fitting.height > 1 ? fitting.height : max(30, measuredContentSize.height)
        let clampedW = max(Self.minReadableTitleWidth, min(allowedWidth + Self.hoverBleed * 2, ceil(rawW)))
        let clampedH = max(28, min(toolbarView.bounds.height, ceil(rawH)))

        let titleOriginX = toolbarView.convert(NSPoint(x: titleX, y: 0), from: nil).x - Self.hoverBleed
        let centeredY = (toolbarView.bounds.height - clampedH) / 2
        let riseOffset = (1 - state.progress) * 6
        let originY = toolbarView.isFlipped ? (centeredY + riseOffset) : (centeredY - riseOffset)

        containerView.allowsInteraction = !state.modalOpen && state.progress > 0.01
        containerView.isHidden = false
        containerView.alphaValue = 1

        let targetFrame = NSRect(x: titleOriginX, y: originY, width: clampedW, height: clampedH)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if containerView.frame != targetFrame {
            containerView.frame = targetFrame
        }
        let hostBounds = NSRect(origin: .zero, size: targetFrame.size)
        if hostingView.frame != hostBounds {
            hostingView.frame = hostBounds
        }
        CATransaction.commit()
    }

    private func hideOverlay(containerView: ContainerView, hostingView: NSHostingView<OverlayRootView>) {
        containerView.allowsInteraction = false
        containerView.isHidden = true
        let hiddenConfig = HostedConfig(visible: false, colorScheme: state.colorScheme)
        if renderedConfig != hiddenConfig {
            renderedConfig = hiddenConfig
            hostingView.rootView = makeRootView(config: hiddenConfig)
        }
    }

    private func makeRootView(config: HostedConfig) -> OverlayRootView {
        OverlayRootView(
            config: config,
            onCommit: { [weak self] newTitle in
                self?.onCommit(newTitle)
            },
            onSizeChange: { [weak self] size in
                guard let self else { return }
                if abs(self.measuredContentSize.width - size.width) > 0.5 || abs(self.measuredContentSize.height - size.height) > 0.5 {
                    self.measuredContentSize = size
                    self.layoutNow()
                }
            }
        )
    }

    private func ensureOverlayViews(attachedTo toolbarView: NSView) {
        if containerView == nil || hostingView == nil {
            let container = ContainerView(frame: .zero)
            container.identifier = NSUserInterfaceItemIdentifier("cassini-titlebar-overlay-container")
            container.wantsLayer = true
            container.isHidden = true
            let root = makeRootView(config: HostedConfig(visible: false, colorScheme: state.colorScheme))
            let host = NSHostingView(rootView: root)
            host.translatesAutoresizingMaskIntoConstraints = true
            host.autoresizingMask = [.width, .height]
            container.addSubview(host)
            self.containerView = container
            self.hostingView = host
        }
        if let containerView,
           containerView.superview !== toolbarView || toolbarView.subviews.last !== containerView {
            toolbarView.addSubview(containerView, positioned: .above, relativeTo: nil)
        }
    }

    private func measureSidebarEdgeX(in window: NSWindow, themeFrame: NSView) -> CGFloat {
        guard state.splitActive,
              let contentView = window.contentView,
              let splitView = Self.findSplitView(in: contentView),
              let splitController = splitView.delegate as? NSSplitViewController,
              let sidebarItem = splitController.splitViewItems.first(where: { $0.behavior == .sidebar })
                ?? splitController.splitViewItems.first else {
            return 0
        }

        let sidebarContent = sidebarItem.viewController.view
        var wrapper = sidebarContent
        while let parent = wrapper.superview, parent !== splitView {
            wrapper = parent
        }
        guard wrapper.superview === splitView else { return 0 }

        var watched: [NSView] = [wrapper]
        let glassView = Self.findGlassView(in: wrapper)
        if let glassView { watched.append(glassView) }

        let detailItem = splitController.splitViewItems.first { $0 !== sidebarItem }
        var detailWrapper: NSView?
        if let detailContent = detailItem?.viewController.view {
            var dw = detailContent
            while let parent = dw.superview, parent !== splitView {
                dw = parent
            }
            if dw.superview === splitView {
                detailWrapper = dw
                watched.append(dw)
            }
        }
        ensureSplitObservers(splitView: splitView, sidebarItem: sidebarItem, watchedViews: watched)

        if wrapper.isHiddenOrHasHiddenAncestor { return 0 }
        let wrapperRect = Self.effectiveWindowRect(of: wrapper, in: window, themeFrame: themeFrame)
        if wrapperRect.width <= 0.5 || wrapperRect.maxX <= 0.5 { return 0 }

        if #available(macOS 26.0, *) {
            if let glassView {
                let glassRect = Self.effectiveWindowRect(of: glassView, in: window, themeFrame: themeFrame)
                return max(0, min(wrapperRect.maxX, glassRect.maxX))
            }
            return max(0, wrapperRect.maxX)
        } else {
            if let detailWrapper {
                let detailRect = Self.effectiveWindowRect(of: detailWrapper, in: window, themeFrame: themeFrame)
                if detailRect.minX >= wrapperRect.maxX - 0.5 {
                    return detailRect.minX
                }
            }
            return wrapperRect.maxX + (wrapperRect.maxX > 1 ? splitView.dividerThickness : 0)
        }
    }

    private func measureLeadingControlsMaxX(in window: NSWindow, toolbarView: NSView) -> CGFloat {
        anchors.removeAll { $0.window == nil && $0.targetWindow == nil }
        var maxX: CGFloat = 0
        for anchor in anchors where anchor.role == .leadingEnd && anchor.window === window {
            guard !anchor.isHiddenOrHasHiddenAncestor, anchor.bounds.width > 0 else { continue }
            let rect = Self.effectiveWindowRect(of: anchor, in: window, themeFrame: window.contentView?.superview)
            if rect.maxX > 1 {
                maxX = max(maxX, rect.maxX)
            }
        }
        if maxX > 1 {
            cachedLeadingControlsMaxX = maxX
            return maxX
        }
        if cachedLeadingControlsMaxX > 1 {
            return cachedLeadingControlsMaxX
        }
        // Fallback before anchor mounts: scan left non-spacer toolbar item viewers.
        let limitX = window.frame.width * 0.72
        for sub in toolbarView.subviews where NSStringFromClass(type(of: sub)).contains("ToolbarItemViewer") {
            guard !sub.isHidden else { continue }
            let r = Self.effectiveWindowRect(of: sub, in: window, themeFrame: window.contentView?.superview)
            if r.minX < limitX && r.width >= 20 && r.maxX < limitX {
                maxX = max(maxX, r.maxX)
            }
        }
        return maxX
    }

    private func measureTrailingButtonsMinX(in window: NSWindow, toolbarView: NSView) -> CGFloat {
        anchors.removeAll { $0.window == nil && $0.targetWindow == nil }
        var minX = window.frame.width - 16
        var found = false
        for anchor in anchors where anchor.role == .trailingStart && anchor.window === window {
            guard !anchor.isHiddenOrHasHiddenAncestor else { continue }
            let targetView = Self.enclosingToolbarButtonView(for: anchor, inside: toolbarView) ?? anchor
            let r = Self.effectiveWindowRect(of: targetView, in: window, themeFrame: window.contentView?.superview)
            if r.width >= 14 && r.minX > max(180, cachedLeadingControlsMaxX) {
                minX = min(minX, r.minX)
                found = true
            }
        }
        if found { return minX }

        let mid = max(200, cachedLeadingControlsMaxX)
        for sub in toolbarView.subviews where NSStringFromClass(type(of: sub)).contains("ToolbarItemViewer") {
            guard !sub.isHidden else { continue }
            let r = Self.effectiveWindowRect(of: sub, in: window, themeFrame: window.contentView?.superview)
            if r.minX > mid && r.width >= 20 && r.width <= 160 {
                minX = min(minX, r.minX)
            }
        }
        return minX
    }

    private static func enclosingToolbarButtonView(for view: NSView, inside toolbarView: NSView) -> NSView? {
        var glassOrControl: NSView?
        var viewer: NSView?
        var current: NSView? = view
        while let node = current, node !== toolbarView {
            let cls = NSStringFromClass(type(of: node))
            if glassOrControl == nil && (cls == "NSGlassEffectView" || node is NSControl) {
                glassOrControl = node
            }
            if cls.contains("ToolbarItemViewer") {
                viewer = node
                break
            }
            current = node.superview
        }
        return glassOrControl ?? viewer
    }

    private static func effectiveWindowRect(of view: NSView, in window: NSWindow, themeFrame: NSView?) -> NSRect {
        if let themeFrame,
           let rootLayer = themeFrame.layer,
           let viewLayer = view.layer,
           hasActiveLayerAnimation(from: viewLayer, upTo: rootLayer),
           let pres = viewLayer.presentation(),
           let rootPres = rootLayer.presentation() {
            let rectInRoot = pres.convert(pres.bounds, to: rootPres)
            return themeFrame.convert(rectInRoot, to: nil)
        }
        return view.convert(view.bounds, to: nil)
    }

    private static func hasActiveLayerAnimation(from leaf: CALayer, upTo root: CALayer) -> Bool {
        var current: CALayer? = leaf
        while let layer = current {
            if !(layer.animationKeys()?.isEmpty ?? true) {
                return true
            }
            if layer === root { break }
            current = layer.superlayer
        }
        return false
    }

    private static func findToolbarView(in root: NSView) -> NSView? {
        let cls = NSStringFromClass(type(of: root))
        if cls == "NSToolbarView" || cls.contains("ToolbarView") {
            return root
        }
        for sub in root.subviews {
            if let found = findToolbarView(in: sub) { return found }
        }
        return nil
    }

    private static func findSplitView(in root: NSView) -> NSSplitView? {
        if let split = root as? NSSplitView { return split }
        for sub in root.subviews {
            if let found = findSplitView(in: sub) { return found }
        }
        return nil
    }

    private static func findGlassView(in root: NSView) -> NSView? {
        if NSStringFromClass(type(of: root)) == "NSGlassEffectView" { return root }
        for sub in root.subviews {
            if let found = findGlassView(in: sub) { return found }
        }
        return nil
    }
}
