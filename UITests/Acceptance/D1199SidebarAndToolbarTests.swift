// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import XCTest

final class D1199SidebarAndToolbarTests: AcceptanceTestCase {
    /// Items 20–22 (replacing items 5 and 6): Closed sidebar toolbar keeps sidebar toggle,
    /// one Import, and one Record (no overflow »), and shows toolbar-live-pill (with no Record) while recording.
    @MainActor func testClosedSidebarToolbar() throws {
        var failures: [String] = []

        for size in ["1120x720", "900x720", "560x720"] {
            let app = try launchAcceptance("meeting", fixture: "main", size: size, dark: false, extra: ["-CassiniFixtureActivity", "none"])
            defer { app.terminate() }
            let window = app.windows["cassini-library-window"]
            XCTAssertTrue(window.waitForExistence(timeout: 20), app.debugDescription)

            if size == "1120x720" {
                app.typeKey("s", modifierFlags: [.command, .control])
            }
            _ = attachWindowScreenshot(window, name: "b19-item5-6-closed-\(size)-light")

            let toggles = window.buttons.matching(identifier: "toolbar-sidebar-toggle").allElementsBoundByIndex.filter(\.isHittable)
            if toggles.count != 1 {
                failures.append("Closed sidebar at \(size) had \(toggles.count) hittable toolbar-sidebar-toggle (expected 1)")
            }

            let imports = window.buttons.matching(identifier: "toolbar-import").allElementsBoundByIndex.filter(\.isHittable)
            if imports.count != 1 {
                failures.append("Closed sidebar at \(size) had \(imports.count) hittable toolbar-import (expected 1)")
            }

            let records = window.buttons.matching(identifier: "toolbar-record").allElementsBoundByIndex.filter(\.isHittable)
            if records.count != 1 {
                failures.append("Closed sidebar at \(size) had \(records.count) hittable toolbar-record (expected 1)")
            }

            let overflow = window.toolbars.buttons.matching(NSPredicate(format: "label CONTAINS %@ OR title CONTAINS %@", "»", "»"))
            if overflow.count != 0 {
                failures.append("Closed sidebar at \(size) showed toolbar overflow (»)")
            }
        }

        // While recording (hosted fixture): toolbar-live-pill and no toolbar-record.
        do {
            let recApp = try launchAcceptance(
                "library",
                fixture: "main",
                size: "900x720",
                dark: false,
                extra: seededRecordingArgs()
            )
            defer { recApp.terminate() }
            let recWin = recApp.windows["cassini-library-window"]
            XCTAssertTrue(recWin.waitForExistence(timeout: 20), recApp.debugDescription)
            let recordBtn = recWin.buttons["toolbar-record"].firstMatch
            XCTAssertTrue(recordBtn.waitForExistence(timeout: 10), recApp.debugDescription)
            recordBtn.click()
            if recWin.sheets.buttons["record-first-start"].waitForExistence(timeout: 3) {
                recWin.sheets.buttons["record-first-start"].click()
            }
            let pillAppeared = recWin.descendants(matching: .any)["toolbar-live-pill"].firstMatch.waitForExistence(timeout: 10)
            _ = attachWindowScreenshot(recWin, name: "b19-item5-6-recording-900x720-light")
            if !pillAppeared {
                failures.append("Closed sidebar while recording at 900x720 did not show toolbar-live-pill")
            }
            let recCount = recWin.buttons.matching(identifier: "toolbar-record").allElementsBoundByIndex.filter(\.isHittable).count
            if recCount != 0 {
                failures.append("Closed sidebar while recording at 900x720 still showed \(recCount) hittable toolbar-record")
            }
        }

        XCTAssertTrue(failures.isEmpty, "[D-1199-items5-6] \(failures.joined(separator: "; "))")
    }

    /// Item 7: Floating sidebar at 900 and 560 matches docked sidebar at 1120.
    @MainActor func testFloatingSidebarMatchesDocked() throws {
        var failures: [String] = []

        let dockedSearchType: XCUIElement.ElementType
        let dockedSearchHeight: CGFloat
        let dockedFilterSize: CGSize
        let dockedShot: XCUIScreenshot
        do {
            let dockedApp = try launchAcceptance("meeting", fixture: "main", size: "1120x720", dark: false, extra: ["-CassiniFixtureActivity", "none"])
            defer { dockedApp.terminate() }
            let dockedWin = dockedApp.windows["cassini-library-window"]
            XCTAssertTrue(dockedWin.waitForExistence(timeout: 20), dockedApp.debugDescription)
            let dockedSearch = sidebarSearchField(in: dockedWin)
            XCTAssertTrue(dockedSearch.waitForExistence(timeout: 10), dockedApp.debugDescription)
            let dockedFilters = dockedWin.descendants(matching: .any)["library-filters"].firstMatch
            XCTAssertTrue(dockedFilters.waitForExistence(timeout: 10), dockedApp.debugDescription)

            dockedSearchType = dockedSearch.elementType
            dockedSearchHeight = dockedSearch.frame.height
            dockedFilterSize = dockedFilters.frame.size
            dockedShot = attachWindowScreenshot(dockedWin, name: "b19-item7-docked-light")
        }

        for size in ["900x720", "560x720"] {
            let app = try launchAcceptance("meeting", fixture: "main", size: size, dark: false, extra: ["-CassiniFixtureActivity", "none"])
            defer { app.terminate() }
            let win = app.windows["cassini-library-window"]
            XCTAssertTrue(win.waitForExistence(timeout: 20), app.debugDescription)

            openFloatingSidebar(in: app, window: win)

            let search = sidebarSearchField(in: win)
            XCTAssertTrue(search.waitForExistence(timeout: 10), app.debugDescription)
            let filters = win.descendants(matching: .any)["library-filters"].firstMatch
            XCTAssertTrue(filters.waitForExistence(timeout: 10), app.debugDescription)

            let floatShot = attachWindowScreenshot(win, name: "b19-item7-floating-\(size)-light")
            attachSideBySide(dockedShot, floatShot, name: "b19-item7-compare-\(size)-light")

            if search.elementType != dockedSearchType {
                failures.append("Floating search field type \(search.elementType) != docked \(dockedSearchType) at \(size)")
            }
            if abs(search.frame.height - dockedSearchHeight) > 0.5 {
                failures.append("Floating search height \(search.frame.height) != docked \(dockedSearchHeight) ±0.5 at \(size)")
            }
            if abs(filters.frame.width - dockedFilterSize.width) > 1.0 || abs(filters.frame.height - dockedFilterSize.height) > 1.0 {
                failures.append("Floating filters size \(filters.frame.size) != docked \(dockedFilterSize) ±1 at \(size)")
            }

            let imports = win.buttons.matching(identifier: "toolbar-import").allElementsBoundByIndex.filter(\.isHittable)
            let records = win.buttons.matching(identifier: "toolbar-record").allElementsBoundByIndex.filter(\.isHittable)
            if imports.count != 1 {
                failures.append("Floating sidebar at \(size) had \(imports.count) hittable Import (expected 1)")
            }
            if records.count != 1 {
                failures.append("Floating sidebar at \(size) had \(records.count) hittable Record (expected 1)")
            }
            if let imp = imports.first, let rec = records.first, imp.frame.intersects(rec.frame) {
                failures.append("Import and Record overlapped at \(size)")
            }

            win.typeKey(.escape, modifierFlags: [])
            if !waitFor({ !win.descendants(matching: .any)["floating-sidebar"].exists }, timeout: 5) {
                failures.append("Esc did not close floating sidebar at \(size)")
            }
        }

        XCTAssertTrue(failures.isEmpty, "[D-1199-item7] \(failures.joined(separator: "; "))")
    }

    /// Item 13: Gap from Import circle right edge to Record (or live pill) left edge is 8 pt ±1.
    @MainActor func testImportRecordGap() throws {
        let app = try launchAcceptance("library", fixture: "main", size: "1120x720", dark: false, extra: ["-CassiniFixtureActivity", "none"])
        defer { app.terminate() }
        let window = app.windows["cassini-library-window"]
        let importBtn = window.buttons["toolbar-import"].firstMatch
        let recordBtn = window.buttons["toolbar-record"].firstMatch
        XCTAssertTrue(importBtn.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(recordBtn.waitForExistence(timeout: 10), app.debugDescription)

        let shot = attachWindowScreenshot(window, name: "b19-item13-idle-light")
        let img = try PixelImage(screenshot: shot, windowFrame: window.frame)
        let impRect = img.windowRect(for: importBtn.frame)
        let recRect = img.windowRect(for: recordBtn.frame)
        let ground = img.color(atPoint: CGPoint(x: impRect.maxX + 4, y: impRect.midY))
        let impBounds = img.drawnHorizontalBounds(inPointRect: impRect, against: ground, threshold: 8)
        let impRight = impBounds?.right ?? impRect.maxX
        let gap = recRect.minX - impRight

        XCTAssertEqual(gap, 8.0, accuracy: 1.0, "[D-1199-item13] Import-to-Record gap must be 8 pt ±1 (measured \(gap))")
    }

    /// Item 14: Sidebar glass stays translucent when inactive (mean colour diff <= 4, variance not near zero).
    @MainActor func testSidebarGlassWhenInactive() throws {
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        var failures: [String] = []

        for dark in [false, true] {
            let scheme = dark ? "dark" : "light"
            let app = try launchAcceptance("library", fixture: "main", size: "1120x720", dark: dark)
            defer { app.terminate() }
            let window = app.windows["cassini-library-window"]
            XCTAssertTrue(window.waitForExistence(timeout: 20), app.debugDescription)

            let activeShot = attachWindowScreenshot(window, name: "b19-item14-active-\(scheme)")
            let activeImg = try PixelImage(screenshot: activeShot, windowFrame: window.frame)

            finder.activate()
            let inactiveShot = attachWindowScreenshot(window, name: "b19-item14-inactive-\(scheme)")
            let inactiveImg = try PixelImage(screenshot: inactiveShot, windowFrame: window.frame)
            app.activate()

            let sampleRect = CGRect(x: 12, y: 120, width: 120, height: 180)
            let activeMean = activeImg.meanColor(inPointRect: sampleRect)
            let inactiveMean = inactiveImg.meanColor(inPointRect: sampleRect)
            let inactiveVar = inactiveImg.colorVariance(inPointRect: sampleRect)
            let diff = activeMean.maxChannelDiff(to: inactiveMean)
            if diff > 4.0 {
                failures.append("Sidebar mean colour diff \(diff) > 4 active vs inactive (\(scheme))")
            }
            if inactiveVar <= 2.0 {
                failures.append("Inactive sidebar became flat grey (variance=\(inactiveVar), \(scheme))")
            }
        }

        XCTAssertTrue(failures.isEmpty, "[D-1199-item14] \(failures.joined(separator: "; "))")
    }

    /// Sidebar width: 390 pt ±2 at 1120 and 920 (meeting pane >= 520 at 920).
    @MainActor func testSidebarWidth() throws {
        var failures: [String] = []

        for size in ["1120x720", "920x720"] {
            let app = try launchAcceptance("meeting", fixture: "main", size: size, dark: false)
            defer { app.terminate() }
            let window = app.windows["cassini-library-window"]
            let meetingPane = window.descendants(matching: .any)["meeting-page"].firstMatch
            XCTAssertTrue(meetingPane.waitForExistence(timeout: 20), app.debugDescription)
            let shot = attachWindowScreenshot(window, name: "b19-sidebar-width-\(size)-light")

            let axSidebarWidth = meetingPane.frame.minX - window.frame.minX
            let sidebarWidth: CGFloat
            let visibleMeetingWidth: CGFloat
            if axSidebarWidth > 1.0 {
                sidebarWidth = axSidebarWidth
                visibleMeetingWidth = meetingPane.frame.width
            } else {
                // On macOS 26/27 (Liquid Glass), NavigationSplitView extends the detail column
                // underneath the translucent sidebar so meetingPane.frame.minX == window.frame.minX.
                // Measure the rendered sidebar-to-meeting boundary directly in the screenshot from
                // the meeting pane's leading white margin leftward to the sidebar edge.
                let inlineTitle = window.descendants(matching: .any)["meeting-inline-title"].firstMatch
                XCTAssertTrue(inlineTitle.waitForExistence(timeout: 10), app.debugDescription)
                let img = try PixelImage(screenshot: shot, windowFrame: window.frame)
                let startXPt = max(10.0, min(window.frame.width - 16.0, inlineTitle.frame.minX - window.frame.minX - 4.0))
                let startPx = Int((startXPt * img.scale).rounded(.down))
                var edges: [CGFloat] = []
                for yPt in [CGFloat(120), 200, 300, 400, 500] {
                    let py = max(0, min(img.height - 1, Int((yPt * img.scale).rounded())))
                    let ground = img.pixelColor(px: startPx, py: py)
                    for px in stride(from: startPx - 1, through: 0, by: -1) {
                        if img.pixelColor(px: px, py: py).maxChannelDiff(to: ground) > 4.0 {
                            edges.append(CGFloat(px + 1) / img.scale)
                            break
                        }
                    }
                }
                edges.sort()
                sidebarWidth = edges.isEmpty ? 0.0 : edges[edges.count / 2]
                visibleMeetingWidth = window.frame.width - sidebarWidth
            }

            if abs(sidebarWidth - 390.0) > 2.0 {
                failures.append("Sidebar width at \(size) was \(sidebarWidth), expected 390 ±2")
            }
            if size == "920x720" && visibleMeetingWidth < 520.0 {
                failures.append("Meeting pane width at 920 was \(visibleMeetingWidth), expected >= 520")
            }
        }

        XCTAssertTrue(failures.isEmpty, "[D-1199-sidebar-width] \(failures.joined(separator: "; "))")
    }

    /// Item 11 (live pill): toolbar-live-pill always appears reliably in sidebar toolbar across
    /// all 5 D-1195 scenarios x 5 iterations at 1120x720 and 920x720.
    @MainActor func testLivePillAlwaysInSidebarToolbar() throws {
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        var failures: [String] = []

        for size in ["1120x720", "920x720"] {
            let app = try launchAcceptance(
                "library",
                fixture: "main",
                size: size,
                dark: false,
                extra: seededRecordingArgs()
            )
            defer { app.terminate() }
            let window = app.windows["cassini-library-window"]
            let importBtn = window.buttons["toolbar-import"].firstMatch
            let recordBtn = window.buttons["toolbar-record"].firstMatch
            let cards = meetingCardRows(in: window)
            XCTAssertTrue(recordBtn.waitForExistence(timeout: 20), app.debugDescription)
            XCTAssertTrue(importBtn.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(waitFor({ cards.count >= 2 }, timeout: 10), "Expected at least 2 meeting cards")

            let sidebarToggle = window.toolbars.buttons.matching(
                NSPredicate(format: "identifier CONTAINS[c] %@ OR label CONTAINS[c] %@", "Sidebar", "Sidebar")
            ).firstMatch
            let idleImportFrame = importBtn.frame
            let idleRecordFrame = recordBtn.frame
            let idleSidebarFrame = sidebarToggle.exists ? sidebarToggle.frame : nil

            func dismissRecordFirstSheetIfNeeded() {
                if window.sheets.buttons["record-first-start"].waitForExistence(timeout: 2) {
                    window.sheets.buttons["record-first-start"].click()
                }
            }

            func stopRecording() {
                let stopBtn = window.buttons["recording-stop"].firstMatch
                let pageStopBtn = window.buttons["recording-page-stop"].firstMatch
                if stopBtn.exists && stopBtn.isHittable {
                    stopBtn.click()
                } else if pageStopBtn.exists && pageStopBtn.isHittable {
                    pageStopBtn.click()
                } else {
                    let pill = window.descendants(matching: .any)["toolbar-live-pill"].firstMatch
                    if pill.exists && pill.isHittable {
                        pill.click()
                    }
                    if stopBtn.waitForExistence(timeout: 5) {
                        stopBtn.click()
                    } else if pageStopBtn.waitForExistence(timeout: 5) {
                        pageStopBtn.click()
                    }
                }
                XCTAssertTrue(recordBtn.waitForExistence(timeout: 10), "toolbar-record should return after stopping (\(size))")
            }

            func checkLivePill(scenario: String, iteration: Int) {
                let pill = window.descendants(matching: .any)["toolbar-live-pill"].firstMatch
                if !pill.waitForExistence(timeout: 10) {
                    failures.append("toolbar-live-pill missing (\(scenario) iter \(iteration) \(size))")
                    return
                }
                if !pill.isHittable {
                    failures.append("toolbar-live-pill not hittable (\(scenario) iter \(iteration) \(size))")
                }
                if pill.frame.width < 40.0 {
                    failures.append("toolbar-live-pill width \(pill.frame.width) < 40 (\(scenario) iter \(iteration) \(size))")
                }
                let gap = pill.frame.minX - importBtn.frame.maxX
                if abs(gap - 8.0) > 1.0 {
                    failures.append("Live pill gap \(gap) != 8 ±1 after Import (\(scenario) iter \(iteration) \(size))")
                }
                // On macOS 15 the sidebar toolbar group stays leading-aligned (Import minX stays fixed).
                // On macOS 26/27 (Liquid Glass) the sidebar toolbar group sits at the trailing edge next
                // to the sidebar toggle (matching the approved mock), so the wider live pill shifts Import
                // left by the pill's extra width while keeping the trailing edge anchored to idleRecordFrame.maxX.
                let importStayedFixed = abs(importBtn.frame.minX - idleImportFrame.minX) <= 1.0
                let trailingAnchored = abs(pill.frame.maxX - idleRecordFrame.maxX) <= 2.0
                    && importBtn.frame.minX >= window.frame.minX + 76.0
                if !importBtn.isHittable || abs(importBtn.frame.minY - idleImportFrame.minY) > 1.0 || (!importStayedFixed && !trailingAnchored) {
                    failures.append("Import button moved unexpectedly from idle frame \(idleImportFrame) to \(importBtn.frame) (pill \(pill.frame), idle record \(idleRecordFrame)) (\(scenario) iter \(iteration) \(size))")
                }
                if let expectedSidebar = idleSidebarFrame, sidebarToggle.exists {
                    if abs(sidebarToggle.frame.minX - expectedSidebar.minX) > 1.0 || abs(sidebarToggle.frame.minY - expectedSidebar.minY) > 1.0 {
                        failures.append("Sidebar button moved from idle frame \(expectedSidebar) to \(sidebarToggle.frame) (\(scenario) iter \(iteration) \(size))")
                    }
                }
            }

            for iteration in 1...5 {
                // Scenario 1: start and stop twice from toolbar-record.
                for sub in 1...2 {
                    recordBtn.click()
                    dismissRecordFirstSheetIfNeeded()
                    checkLivePill(scenario: "start-stop-\(sub)", iteration: iteration)
                    if iteration == 1 && sub == 1 {
                        _ = attachWindowScreenshot(window, name: "b19-item11-live-pill-\(size)-light")
                    }
                    stopRecording()
                }

                // Scenario 2: start with another meeting open.
                cards.element(boundBy: 1).click()
                recordBtn.click()
                dismissRecordFirstSheetIfNeeded()
                checkLivePill(scenario: "start-other-meeting", iteration: iteration)
                stopRecording()

                // Scenario 3: switch meetings while recording.
                recordBtn.click()
                dismissRecordFirstSheetIfNeeded()
                checkLivePill(scenario: "switch-before", iteration: iteration)
                cards.element(boundBy: 0).click()
                checkLivePill(scenario: "switch-to-0", iteration: iteration)
                cards.element(boundBy: 1).click()
                checkLivePill(scenario: "switch-to-1", iteration: iteration)
                stopRecording()

                // Scenario 4: close and reopen the sidebar while recording.
                recordBtn.click()
                dismissRecordFirstSheetIfNeeded()
                checkLivePill(scenario: "sidebar-before-close", iteration: iteration)
                app.typeKey("s", modifierFlags: [.command, .control])
                app.typeKey("s", modifierFlags: [.command, .control])
                XCTAssertTrue(importBtn.waitForExistence(timeout: 10), "toolbar-import must reappear after reopening sidebar")
                checkLivePill(scenario: "sidebar-reopened", iteration: iteration)
                stopRecording()

                // Scenario 5: ⌘R with Finder active.
                finder.activate()
                app.typeKey("r", modifierFlags: .command)
                dismissRecordFirstSheetIfNeeded()
                checkLivePill(scenario: "cmd-r-finder-active", iteration: iteration)
                stopRecording()
            }
        }

        XCTAssertTrue(failures.isEmpty, "[D-1199-item11-live-pill] \(failures.joined(separator: "; "))")
    }

    /// Item 28: Clicking × in the sidebar search field clears the query, closes search results,
    /// and restores the meeting list; Esc does the same.
    @MainActor func testSearchCancelButtonClearsSearch() throws {
        var failures: [String] = []

        for dark in [false, true] {
            let scheme = dark ? "dark" : "light"
            let app = try launchAcceptance("library", fixture: "main", size: "1120x720", dark: dark, extra: ["-CassiniFixtureActivity", "none"])
            defer { app.terminate() }
            let window = app.windows["cassini-library-window"]
            XCTAssertTrue(window.waitForExistence(timeout: 20), app.debugDescription)

            let field = sidebarSearchField(in: window)
            XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)

            // 1. Type query and click ×
            field.click()
            field.typeText("budget")
            let hits = window.descendants(matching: .any).matching(
                NSPredicate(format: "identifier BEGINSWITH %@", "search-hit-")
            )
            if !waitFor({ hits.count > 0 }, timeout: 10) {
                failures.append("Search hits did not appear after typing 'budget' (\(scheme))")
                continue
            }
            _ = attachWindowScreenshot(window, name: "d1199-item28-before-cancel-\(scheme)")

            let cancelBtn = field.buttons.matching(
                NSPredicate(format: "label CONTAINS[c] %@ OR title CONTAINS[c] %@ OR identifier CONTAINS[c] %@", "cancel", "cancel", "cancel")
            ).firstMatch
            if cancelBtn.exists && cancelBtn.isHittable {
                cancelBtn.click()
            } else {
                // Click the × centre 14 pt from the trailing end of the 28 pt search field.
                let dx = max(0.05, (field.frame.width - 14.0) / max(1.0, field.frame.width))
                field.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.5)).click()
            }

            if !waitFor({ (field.value as? String ?? "").isEmpty && hits.count == 0 }, timeout: 10) {
                failures.append("Clicking × did not clear search field and close results (value='\(field.value as? String ?? "")', hits=\(hits.count), \(scheme))")
            }
            let cards = meetingCardRows(in: window)
            if !waitFor({ cards.count > 0 }, timeout: 10) {
                failures.append("Meeting list did not return after clicking × (\(scheme))")
            }
            _ = attachWindowScreenshot(window, name: "d1199-item28-after-cancel-\(scheme)")

            // 2. Type query and press Esc
            field.click()
            field.typeText("budget")
            if !waitFor({ hits.count > 0 }, timeout: 10) {
                failures.append("Search hits did not appear before Esc (\(scheme))")
                continue
            }
            window.typeKey(.escape, modifierFlags: [])
            if !waitFor({ (field.value as? String ?? "").isEmpty && hits.count == 0 && cards.count > 0 }, timeout: 10) {
                failures.append("Pressing Esc did not clear search field and restore meeting list (\(scheme))")
            }
        }

        XCTAssertTrue(failures.isEmpty, "[D-1199-item28] \(failures.joined(separator: "; "))")
    }

    /// Step 1 visual capture: sequential transition frames during sidebar open and close
    /// at 1120, 900, and 560 pt, light and dark, idle and recording.
    @MainActor func testStep1SidebarTransitionFrames() throws {
        func captureStrip(window: XCUIElement, prefix: String, toggle: () -> Void) {
            _ = attachWindowScreenshot(window, name: "\(prefix)-f0-before")
            toggle()
            for frame in 1...6 {
                _ = attachWindowScreenshot(window, name: "\(prefix)-f\(frame)")
            }
        }

        for dark in [false, true] {
            let scheme = dark ? "dark" : "light"
            for size in ["1120x720", "900x720", "560x720"] {
                let app = try launchAcceptance("meeting", fixture: "main", size: size, dark: dark, extra: ["-CassiniFixtureActivity", "none"])
                defer { app.terminate() }
                let window = app.windows["cassini-library-window"]
                XCTAssertTrue(window.waitForExistence(timeout: 20), app.debugDescription)
                let toggle = window.buttons["toolbar-sidebar-toggle"].firstMatch
                XCTAssertTrue(toggle.waitForExistence(timeout: 10), app.debugDescription)

                if size == "1120x720" {
                    captureStrip(window: window, prefix: "d1199-step1-idle-close-\(size)-\(scheme)") { toggle.click() }
                    captureStrip(window: window, prefix: "d1199-step1-idle-open-\(size)-\(scheme)") { toggle.click() }
                } else {
                    captureStrip(window: window, prefix: "d1199-step1-idle-open-\(size)-\(scheme)") { toggle.click() }
                    captureStrip(window: window, prefix: "d1199-step1-idle-close-\(size)-\(scheme)") { toggle.click() }
                }
            }

            // Recording state at 1120 and 900
            for size in ["1120x720", "900x720"] {
                let recApp = try launchAcceptance("library", fixture: "main", size: size, dark: dark, extra: seededRecordingArgs())
                defer { recApp.terminate() }
                let recWin = recApp.windows["cassini-library-window"]
                XCTAssertTrue(recWin.waitForExistence(timeout: 20), recApp.debugDescription)
                let recordBtn = recWin.buttons["toolbar-record"].firstMatch
                XCTAssertTrue(recordBtn.waitForExistence(timeout: 10), recApp.debugDescription)
                recordBtn.click()
                if recWin.sheets.buttons["record-first-start"].waitForExistence(timeout: 3) {
                    recWin.sheets.buttons["record-first-start"].click()
                }
                _ = recWin.descendants(matching: .any)["toolbar-live-pill"].firstMatch.waitForExistence(timeout: 10)
                let toggle = recWin.buttons["toolbar-sidebar-toggle"].firstMatch
                XCTAssertTrue(toggle.waitForExistence(timeout: 10), recApp.debugDescription)

                if size == "1120x720" {
                    captureStrip(window: recWin, prefix: "d1199-step1-rec-close-\(size)-\(scheme)") { toggle.click() }
                    captureStrip(window: recWin, prefix: "d1199-step1-rec-open-\(size)-\(scheme)") { toggle.click() }
                } else {
                    captureStrip(window: recWin, prefix: "d1199-step1-rec-open-\(size)-\(scheme)") { toggle.click() }
                    captureStrip(window: recWin, prefix: "d1199-step1-rec-close-\(size)-\(scheme)") { toggle.click() }
                }
            }
        }
    }
}
