import AppKit
import Darwin
import Observation
import os

@main
struct MainSidebarTransitionRegressionTests {
    @MainActor
    static func main() {
        _ = NSApplication.shared
        let layout = HomeWindowLayoutState.shared
        var failures: [String] = []

        for (windowWidth, inspectorWidth) in [(980.0, 0.0), (1080, 280), (1440, 280), (1600, 0)] {
            let size = CGSize(width: windowWidth, height: 600)
            let rightEdge = windowWidth - inspectorWidth
            let sidebarWidth = Constants.Layout.sidebarDefaultWidth
            let leftEdges: [CGFloat] = [186, 121, 48, 0, 48, 121, 186, sidebarWidth]
            layout.setGeometry(
                windowSize: size,
                centerRect: CGRect(x: sidebarWidth, y: 0, width: rightEdge - sidebarWidth, height: size.height),
                commitDiscreteImmediately: true
            )
            let tier = layout.discreteSnapshot.mode

            for edge in leftEdges {
                layout.setGeometry(
                    windowSize: size,
                    centerRect: CGRect(x: edge, y: 0, width: rightEdge - edge, height: size.height),
                    commitDiscreteImmediately: true
                )
                let snapshot = layout.discreteSnapshot
                if abs(CGFloat(snapshot.leftInset) - edge) > 0.75
                    || abs(CGFloat(snapshot.rightInset) - inspectorWidth) > 0.75 {
                    failures.append("Home inset drift at width \(windowWidth), divider \(edge)")
                }
                if abs(snapshot.contentWidth - (rightEdge - edge)) > 1.5 {
                    failures.append("Home content width drift at width \(windowWidth), divider \(edge)")
                }
                if snapshot.mode != tier {
                    failures.append("Home changed card sizes at width \(windowWidth), divider \(edge)")
                }
            }
        }

        for sidebarWidth in [CGFloat(0), Constants.Layout.sidebarDefaultWidth] {
            let size = CGSize(width: 1440, height: 600)
            layout.setGeometry(
                windowSize: size,
                centerRect: CGRect(x: sidebarWidth, y: 0, width: size.width - sidebarWidth, height: size.height),
                commitDiscreteImmediately: true
            )
            let modeBeforeToggle = layout.discreteSnapshot.mode
            let lyricsWidths: [CGFloat] = [48, 121, 186, 280]
            for lyricsWidth in lyricsWidths {
                let centerWidth = size.width - sidebarWidth - lyricsWidth
                layout.setGeometry(
                    windowSize: size,
                    centerRect: CGRect(x: sidebarWidth, y: 0, width: centerWidth, height: size.height),
                    commitDiscreteImmediately: true,
                    preserveLayoutMode: true
                )
                let snapshot = layout.discreteSnapshot
                if snapshot.mode != modeBeforeToggle {
                    failures.append("Home changed card sizes during the lyrics transition")
                }
                if abs(CGFloat(snapshot.leftInset) - sidebarWidth) > 0.75
                    || abs(CGFloat(snapshot.rightInset) - lyricsWidth) > 0.75
                    || abs(snapshot.contentWidth - centerWidth) > 1.5 {
                    failures.append("Home inset drift at lyrics width \(lyricsWidth), sidebar width \(sidebarWidth)")
                }
            }
            layout.commitDiscreteSnapshotImmediately()
            if layout.discreteSnapshot.mode == modeBeforeToggle {
                failures.append("Home did not update card sizes after the lyrics transition")
            }
        }

        let settled = layout.discreteSnapshot
        let size = CGSize(width: 1250, height: 600)
        let intermediate = CGRect(x: 180, y: 0, width: 1070, height: 600)
        let final = CGRect(x: 0, y: 0, width: 1250, height: 600)
        layout.setGeometry(windowSize: size, centerRect: intermediate)
        if layout.discreteSnapshot != settled {
            failures.append("Ordinary resize bypassed the existing Home debounce")
        }
        layout.setGeometry(windowSize: size, centerRect: final, commitDiscreteImmediately: true)
        let committed = layout.discreteSnapshot
        if committed.leftInset != 0 {
            failures.append("Immediate sidebar layout did not reach the final divider")
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        if layout.discreteSnapshot != committed {
            failures.append("A pending resize changed the Home layout after the sidebar finished")
        }

        let item = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("sidebar-toggle-test"))
        item.label = "Sidebar"
        item.image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: item.label)
        let originalImage = item.image
        AppKitMainToolbarPresentation.syncSidebarToggle(item: item, isSidebarVisible: false)
        let collapsedToolTip = item.toolTip
        AppKitMainToolbarPresentation.syncSidebarToggle(item: item, isSidebarVisible: true)
        if originalImage == nil || item.image !== originalImage {
            failures.append("Sidebar visibility replaced the toolbar toggle image")
        }
        if collapsedToolTip == nil || item.toolTip == nil || collapsedToolTip == item.toolTip {
            failures.append("Sidebar visibility did not update the toolbar toggle tooltip")
        }

        // Regression test: mutating HomeWindowLayoutState from AppKit layout callbacks
        // must not register Observation read dependencies on the caller. Under macOS 26+,
        // AppKit wraps NSView.layout()/viewDidLayout() in ObservationTracking, so a
        // tracked read inside a setter causes synchronous setNeedsLayout(true) feedback loops.
        let mutatorTrackedChange = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            layout.setGeometry(
                windowSize: CGSize(width: 1320, height: 760),
                centerRect: CGRect(x: 220, y: 0, width: 820, height: 760),
                commitDiscreteImmediately: false
            )
            layout.setGeometry(
                windowSize: CGSize(width: 1320, height: 760),
                centerRect: CGRect(x: 220, y: 0, width: 820, height: 760),
                commitDiscreteImmediately: true,
                preserveLayoutMode: true
            )
            layout.setWindowSize(CGSize(width: 1360, height: 760))
            layout.setWindowSize(CGSize(width: 1360, height: 760))
            layout.setCenterRect(CGRect(x: 220, y: 0, width: 860, height: 760))
            layout.setCenterRect(CGRect(x: 220, y: 0, width: 860, height: 760))
            layout.commitDiscreteSnapshotImmediately(preserveLayoutMode: true)
            layout.commitDiscreteSnapshotImmediately()
            layout.setHomeMode(true)
            layout.setHomeMode(true)
            layout.setEmbeddedFullscreenActive(true)
            layout.setEmbeddedFullscreenActive(true)
            layout.setHomeSearchActive(true)
            layout.setHomeSearchActive(true)
            layout.setMiniPlayerFrame(CGRect(x: 300, y: 680, width: 520, height: 64))
            layout.setMiniPlayerFrame(CGRect(x: 300, y: 680, width: 520, height: 64))
        } onChange: {
            mutatorTrackedChange.withLock { $0 = true }
        }

        layout.setGeometry(
            windowSize: CGSize(width: 1400, height: 800),
            centerRect: CGRect(x: 0, y: 0, width: 1400, height: 800),
            commitDiscreteImmediately: true
        )
        layout.setHomeMode(false)
        layout.setEmbeddedFullscreenActive(false)
        layout.setHomeSearchActive(false)
        layout.setMiniPlayerFrame(CGRect(x: 320, y: 720, width: 540, height: 64))

        if mutatorTrackedChange.withLock({ $0 }) {
            failures.append("HomeWindowLayoutState mutators registered Observation read tracking on caller")
        }

        // Verify external readers independently observe every tracked property.
        func assertObservedChange(
            _ label: String,
            read: () -> Void,
            mutate: () -> Void
        ) {
            let observed = OSAllocatedUnfairLock(initialState: false)
            withObservationTracking {
                read()
            } onChange: {
                observed.withLock { $0 = true }
            }
            mutate()
            if !observed.withLock({ $0 }) {
                failures.append("HomeWindowLayoutState.\(label) stopped notifying external Observation readers")
            }
        }

        assertObservedChange("geometry") {
            _ = layout.geometry
        } mutate: {
            layout.setGeometry(
                windowSize: CGSize(width: 1280, height: 720),
                centerRect: CGRect(x: 220, y: 0, width: 780, height: 720),
                commitDiscreteImmediately: true
            )
        }

        assertObservedChange("discreteSnapshot (immediate)") {
            _ = layout.discreteSnapshot
        } mutate: {
            layout.setGeometry(
                windowSize: CGSize(width: 1360, height: 720),
                centerRect: CGRect(x: 220, y: 0, width: 860, height: 720),
                commitDiscreteImmediately: true
            )
        }

        assertObservedChange("discreteSnapshot (debounced)") {
            _ = layout.discreteSnapshot
        } mutate: {
            layout.setGeometry(
                windowSize: CGSize(width: 1480, height: 720),
                centerRect: CGRect(x: 220, y: 0, width: 980, height: 720),
                commitDiscreteImmediately: false
            )
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        }

        assertObservedChange("isHomeMode") {
            _ = layout.isHomeMode
        } mutate: {
            layout.setHomeMode(true)
        }

        // With isHomeMode == true and blockers false, allowsHomeInteraction reads all three flags.
        assertObservedChange("allowsHomeInteraction (embeddedFullscreen)") {
            _ = layout.allowsHomeInteraction
        } mutate: {
            layout.setEmbeddedFullscreenActive(true)
        }

        layout.setEmbeddedFullscreenActive(false)
        assertObservedChange("allowsHomeInteraction (homeSearch)") {
            _ = layout.allowsHomeInteraction
        } mutate: {
            layout.setHomeSearchActive(true)
        }

        assertObservedChange("isEmbeddedFullscreenActive") {
            _ = layout.isEmbeddedFullscreenActive
        } mutate: {
            layout.setEmbeddedFullscreenActive(true)
        }

        assertObservedChange("isHomeSearchActive") {
            _ = layout.isHomeSearchActive
        } mutate: {
            layout.setHomeSearchActive(false)
        }

        assertObservedChange("miniPlayerFrameInWindow") {
            _ = layout.miniPlayerFrameInWindow
        } mutate: {
            layout.setMiniPlayerFrame(CGRect(x: 340, y: 740, width: 560, height: 64))
        }

        guard failures.isEmpty else {
            failures.forEach { print("FAIL: \($0)") }
            exit(EXIT_FAILURE)
        }
        print("PASS: Home sidebar geometry, sizing tiers, pending resize, observation isolation, and toolbar presentation")
    }
}

@MainActor
final class HomeArtworkPreheater {
    static let shared = HomeArtworkPreheater()
    func cancel() {}
}
