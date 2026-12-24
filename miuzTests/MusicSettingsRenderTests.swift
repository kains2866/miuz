import AppKit
import Combine
import SwiftUI
import XCTest
@testable import miuz

@MainActor
final class MusicSettingsRenderTests: XCTestCase {
    func testReviewFiltersAndRetriesOnlyVisibleSelectedSongCovers() {
        let rows = reviewFixture()
        var filter = EnrichmentReviewFilter()
        XCTAssertEqual(filter.visible(rows).count, 399)
        filter.query = "  singer  "
        XCTAssertEqual(filter.visible(rows).map(\.id), rows.prefix(4).map(\.id))
        let selected = Set(rows.prefix(4).map(\.id))
        XCTAssertEqual(filter.retryIDs(in: rows, selection: selected), [rows[1].id])
        filter.part = .lyrics
        XCTAssertEqual(filter.visible(rows).map(\.id), rows.prefix(2).map(\.id))
        filter.part = .albumArtwork
        XCTAssertEqual(filter.visible(rows).map(\.id), [rows[3].id])
        XCTAssertTrue(filter.retryIDs(in: rows, selection: selected).isEmpty)
        filter.query = "歌曲 2 긴"
        XCTAssertTrue(filter.visible(rows).isEmpty)
        filter.part = .motionArtwork
        XCTAssertEqual(filter.visible(rows).map(\.id), [rows[2].id])
    }

    func testReviewRendersFullAndEmptyListsInBothAppearances() async throws {
        let rows = reviewFixture()
        let original = ThemeStore.shared.colorScheme
        defer { ThemeStore.shared.updateColorScheme(original) }
        for scheme in [ColorScheme.light, .dark] {
            ThemeStore.shared.colorScheme = scheme
            await ThemeStore.shared.refreshPalette(reason: "reviewRenderTest")
            XCTAssertEqual(ThemeStore.shared.palette?.scheme, scheme)
            for sample in [rows, []] {
                let root = EnrichmentReviewList(rows: sample, selection: .constant([rows[1].id]))
                    .environmentObject(ThemeStore.shared)
                    .frame(width: 480, height: 300)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environment(\.colorScheme, scheme)
                let hosting = NSHostingView(rootView: root)
                hosting.frame = NSRect(x: 0, y: 0, width: 480, height: 300)
                hosting.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                XCTAssertGreaterThan(png.count, 1000)
                let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
                attachment.name = "review-\(scheme)-\(sample.count)"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testEnrichmentPanelClosesOnLibrarySwitch() throws {
        final class Session { @Published var generation: UInt64 = 1 }
        let session = Session()
        let fixture = try makeEnrichmentStatusFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let panel = EnrichmentStatusDialogPresenter.present(
            service: fixture.service, libraryGeneration: session.$generation, onEdit: { _ in }
        )
        defer { panel.close() }
        XCTAssertNotNil(panel.contentView?.subviews.first)
        session.generation += 1
        XCTAssertFalse(panel.isVisible)
        XCTAssertNil(panel.delegate)
    }

    private func reviewFixture() -> [EnrichmentReviewRow] {
        let findings: [[ImportEnrichmentPart: EnrichmentFindingReason]] = [
            [.lyrics: .unknown], [.lyrics: .ambiguous, .cover: .unmatched],
            [.motionArtwork: .lookupFailed], [.albumArtwork: .saveFailed]
        ]
        return (0..<399).map { index in
            EnrichmentReviewRow(
                id: UUID(), title: "歌曲 \(index) " + String(repeating: "긴 노래 제목 ", count: 8),
                artist: index < 4 ? "Singer" : "艺人", findings: findings[index % 4]
            )
        }
    }

    func testNativeEnrichmentStatusContentDoesNotRenderAnInnerSurface() throws {
        let fixture = try makeEnrichmentStatusFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let size = NSSize(width: 560, height: 520)
        let dialog = EnrichmentStatusDialogView(service: fixture.service, onClose: {})
        XCTAssertFalse(dialog.rendersSurface)

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let panel = AppPopupWindowChrome.makeUtilityPanel(title: "Enrichment", contentSize: size, closable: true)
            defer { panel.close() }
            panel.appearance = NSAppearance(named: appearance)
            let root = dialog
                .environmentObject(ThemeStore.shared)
                .preferredColorScheme(appearance == .darkAqua ? .dark : .light)
                .frame(width: size.width, height: size.height)
            let hosting = NSHostingView(rootView: root)
            hosting.sizingOptions = []
            panel.contentView = hosting
            hosting.layoutSubtreeIfNeeded()

            let image = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: image)
            let topCenter = try XCTUnwrap(image.colorAt(x: image.pixelsWide / 2, y: 4))
            XCTAssertEqual(topCenter.alphaComponent, 0, accuracy: 0.01, "\(appearance.rawValue) content top edge")
        }
    }

    func testLongPathContentRendersNonblankAt500Points() throws {
        let size = NSSize(width: 500, height: 620)
        let root = MusicSettingsContent(model: MusicSettingsContent.longPathFixture)
            .frame(width: size.width)
            .padding(16)
            .environmentObject(ThemeStore.shared)
            .foregroundStyle(Color.black)
            .background(Color.white)
        let hosting = NSHostingView(rootView: root.preferredColorScheme(.light))
        hosting.appearance = NSAppearance(named: .aqua)
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()

        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let bitmap = try XCTUnwrap(rep.bitmapData)
        let byteCount = rep.bytesPerRow * rep.pixelsHigh
        let bytes = UnsafeBufferPointer(start: bitmap, count: byteCount)
        let samplingStride = max(1, byteCount / 20_000)
        let sampledBytes = stride(from: 0, to: byteCount, by: samplingStride).map { bytes[$0] }

        XCTAssertEqual(hosting.bounds.width, 500)
        XCTAssertEqual(rep.pixelsWide, 500 * Int(NSScreen.main?.backingScaleFactor ?? 2))
        XCTAssertGreaterThan(Set(sampledBytes).count, 8)
        XCTAssertGreaterThan(png.count, 10_000)

        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = "music-settings-500pt"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func makeEnrichmentStatusFixture() throws -> (root: URL, service: ImportEnrichmentService) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let paths = miuz.LibraryPaths(rootURL: root)
        try paths.createRequiredDirectories()
        let caches = LibraryCacheServices(paths: paths)
        let service = ImportEnrichmentService(
            repository: StubLibraryRepository(),
            qqMusicCoverService: caches.qqMusicCoverService,
            artistArtworkProviderCoordinator: caches.artistArtworkProviderCoordinator,
            lyricsSearchCoordinator: caches.lyricsSearchCoordinator,
            amllDBService: caches.amllDBService
        )
        return (root, service)
    }
}
