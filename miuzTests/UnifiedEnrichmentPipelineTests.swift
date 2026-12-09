import AppKit
import Foundation
import XCTest
@testable import miuz

@MainActor
final class UnifiedEnrichmentPipelineTests: XCTestCase {

    // MARK: - Cover Art Archive

    func testCoverArtArchiveFrontURLValidatesUUIDAndFormatsSize() {
        let mbid = "A1B2C3D4-E5F6-4789-ABCD-0123456789AB"
        let url500 = CoverArtArchiveService.frontCoverURL(releaseMBID: mbid, size: 500)
        XCTAssertEqual(
            url500?.absoluteString,
            "https://coverartarchive.org/release/a1b2c3d4-e5f6-4789-abcd-0123456789ab/front-500"
        )
        let urlFull = CoverArtArchiveService.frontCoverURL(releaseMBID: mbid, size: 0)
        XCTAssertEqual(
            urlFull?.absoluteString,
            "https://coverartarchive.org/release/a1b2c3d4-e5f6-4789-abcd-0123456789ab/front"
        )
        XCTAssertNil(CoverArtArchiveService.frontCoverURL(releaseMBID: "not-a-uuid"))
    }

    func testCoverArtArchiveParseBestReleasePrefersStudioAlbumOverCompilation() throws {
        let json = """
        {
          "releases": [
            {
              "id": "11111111-1111-4111-8111-111111111111",
              "title": "Greatest Hits",
              "score": 100,
              "release-group": { "secondary-types": ["Compilation"] },
              "artist-credit": [{ "name": "Various Artists" }]
            },
            {
              "id": "22222222-2222-4222-8222-222222222222",
              "title": "Abbey Road",
              "score": 92,
              "release-group": { "secondary-types": [] },
              "artist-credit": [{ "name": "The Beatles" }]
            }
          ]
        }
        """
        let match = try XCTUnwrap(CoverArtArchiveService.parseBestRelease(from: Data(json.utf8)))
        XCTAssertEqual(match.releaseMBID, "22222222-2222-4222-8222-222222222222")
        XCTAssertEqual(match.title, "Abbey Road")
        XCTAssertFalse(match.isCompilation)
    }

    // MARK: - Multi-Artist Splitting & Duo Protection

    func testSuggestedPerformerNamesSplitsCommonCollaborationDelimiters() {
        XCTAssertEqual(
            TrackCredit.suggestedPerformerNames(from: "周杰伦 / 费玉清"),
            ["周杰伦", "费玉清"]
        )
        XCTAssertEqual(
            TrackCredit.suggestedPerformerNames(from: "林俊杰、蔡卓妍"),
            ["林俊杰", "蔡卓妍"]
        )
        XCTAssertEqual(
            TrackCredit.suggestedPerformerNames(from: "Daft Punk feat. Pharrell Williams"),
            ["Daft Punk", "Pharrell Williams"]
        )
        XCTAssertEqual(
            TrackCredit.suggestedPerformerNames(from: "YOASOBI × Ayase"),
            ["YOASOBI", "Ayase"]
        )
        XCTAssertEqual(
            TrackCredit.suggestedPerformerNames(from: "Artist A & Artist B"),
            ["Artist A", "Artist B"]
        )
    }

    func testSuggestedPerformerNamesProtectsKnownIndivisibleBandsAndDuos() {
        XCTAssertNil(TrackCredit.suggestedPerformerNames(from: "Simon & Garfunkel"))
        XCTAssertNil(TrackCredit.suggestedPerformerNames(from: "Earth, Wind & Fire"))
        XCTAssertNil(TrackCredit.suggestedPerformerNames(from: "K/DA"))
        XCTAssertNil(TrackCredit.suggestedPerformerNames(from: "AC/DC"))
    }

    // MARK: - Evidence-Backed Artist Alias Detection

    private func makeArtist(
        canonicalName: String,
        displayName: String,
        foreignName: String = "",
        qqMusicSingerMid: String? = nil,
        trackCount: Int
    ) -> ArtistEntry {
        let now = Date()
        return ArtistEntry(
            id: UUID(),
            canonicalName: canonicalName,
            displayName: displayName,
            foreignName: foreignName,
            qqMusicSingerMid: qqMusicSingerMid,
            createdAt: now,
            updatedAt: now,
            trackCount: trackCount,
            albumCount: 1,
            totalDuration: 200,
            isOrphaned: false
        )
    }

    func testArtistAliasDetectorFindsSharedCatalogIDAndForeignNameMatches() throws {
        let gdChinese = makeArtist(
            canonicalName: "权志龙",
            displayName: "权志龙",
            foreignName: "G-DRAGON",
            qqMusicSingerMid: "000t2G2K123456",
            trackCount: 12
        )
        let gdEnglish = makeArtist(
            canonicalName: "g-dragon",
            displayName: "G-DRAGON",
            qqMusicSingerMid: "000t2G2K123456",
            trackCount: 3
        )
        let jay = makeArtist(
            canonicalName: "周杰伦",
            displayName: "周杰伦",
            foreignName: "Jay Chou",
            trackCount: 20
        )
        let jayEn = makeArtist(
            canonicalName: "jay chou",
            displayName: "Jay Chou",
            trackCount: 2
        )
        let unrelated = makeArtist(
            canonicalName: "陈奕迅",
            displayName: "陈奕迅",
            trackCount: 8
        )

        let suggestions = ArtistAliasDetector.detectSuggestions(in: [gdChinese, gdEnglish, jay, jayEn, unrelated])
        XCTAssertEqual(suggestions.count, 2)

        let gdSuggestion = try XCTUnwrap(suggestions.first { $0.primaryCanonicalName == "权志龙" })
        XCTAssertEqual(gdSuggestion.aliasCanonicalName, "g-dragon")
        XCTAssertEqual(gdSuggestion.reason, .sharedCatalogID)

        let jaySuggestion = try XCTUnwrap(suggestions.first { $0.primaryCanonicalName == "周杰伦" })
        XCTAssertEqual(jaySuggestion.aliasCanonicalName, "jay chou")
        XCTAssertEqual(jaySuggestion.reason, .foreignNameMatch)
    }

    func testArtistAliasDetectorSkipsSupersededCredits() {
        var superseded = makeArtist(
            canonicalName: "g-dragon",
            displayName: "G-DRAGON",
            qqMusicSingerMid: "000t2G2K123456",
            trackCount: 3
        )
        superseded.isSupersededCredit = true
        let active = makeArtist(
            canonicalName: "权志龙",
            displayName: "权志龙",
            foreignName: "G-DRAGON",
            qqMusicSingerMid: "000t2G2K123456",
            trackCount: 12
        )

        XCTAssertTrue(ArtistAliasDetector.detectSuggestions(in: [active, superseded]).isEmpty)
    }

    func testMergedArtistPayloadPreservesPrimaryAndBackfillsMissingMetadataFromAlias() {
        var primary = makeArtist(
            canonicalName: "权志龙",
            displayName: "权志龙",
            foreignName: "",
            qqMusicSingerMid: nil,
            trackCount: 12
        )
        primary.description = "Primary bio"
        primary.genreTags = ["K-Pop"]

        var alias = makeArtist(
            canonicalName: "g-dragon",
            displayName: "G-DRAGON",
            foreignName: "",
            qqMusicSingerMid: "000t2G2K123456",
            trackCount: 3
        )
        alias.description = "Alias bio"
        alias.region = "Korea"
        alias.artworkFileName = "artist.jpg"
        alias.artworkData = Data([0xAA, 0xBB])

        let merged = ArtistAliasDetector.mergedArtistPayload(primary: primary, alias: alias)
        XCTAssertEqual(merged.id, primary.id)
        XCTAssertEqual(merged.canonicalName, "权志龙")
        XCTAssertEqual(merged.displayName, "权志龙")
        XCTAssertEqual(merged.description, "Primary bio")
        XCTAssertEqual(merged.genreTags, ["K-Pop"])
        XCTAssertEqual(merged.region, "Korea")
        XCTAssertEqual(merged.foreignName, "G-DRAGON")
        XCTAssertEqual(merged.qqMusicSingerMid, "000t2G2K123456")
        XCTAssertEqual(merged.artworkFileName, "artist.jpg")
        XCTAssertEqual(merged.artworkData, Data([0xAA, 0xBB]))
    }

    func testLibraryViewModelMergeArtistAliasMergesEntriesAndPreservesAllArtistsSelection() async throws {
        let primary = makeArtist(
            canonicalName: "权志龙",
            displayName: "权志龙",
            foreignName: "G-DRAGON",
            qqMusicSingerMid: "000t2G2K123456",
            trackCount: 12
        )
        let alias = makeArtist(
            canonicalName: "g-dragon",
            displayName: "G-DRAGON",
            qqMusicSingerMid: "000t2G2K123456",
            trackCount: 3
        )

        let repository = StubLibraryRepository()
        repository.stubbedArtistEntries = [primary, alias]
        let viewModel = LibraryViewModel.preview(repository: repository)
        viewModel.currentSelection = .allArtists

        let suggestion = try XCTUnwrap(ArtistAliasDetector.detectSuggestions(in: [primary, alias]).first)
        let merged = await viewModel.mergeArtistAlias(suggestion)

        XCTAssertTrue(merged)
        XCTAssertEqual(repository.appliedArtistEdits.count, 1)
        XCTAssertEqual(repository.appliedArtistEdits[0].original.id, alias.id)
        XCTAssertEqual(repository.appliedArtistEdits[0].updated.displayName, "权志龙")
        XCTAssertEqual(repository.appliedArtistEdits[0].updated.canonicalName, "权志龙")
        XCTAssertEqual(viewModel.currentSelection, .allArtists)
        XCTAssertEqual(viewModel.artistEntries.map(\.canonicalName), ["权志龙"])
    }

    func testLibraryViewModelMergeArtistAliasRedirectsWhenViewingAliasArtist() async throws {
        let primary = makeArtist(
            canonicalName: "周杰伦",
            displayName: "周杰伦",
            foreignName: "Jay Chou",
            trackCount: 20
        )
        let alias = makeArtist(
            canonicalName: "jay chou",
            displayName: "Jay Chou",
            trackCount: 2
        )

        let repository = StubLibraryRepository()
        repository.stubbedArtistEntries = [primary, alias]
        let viewModel = LibraryViewModel.preview(repository: repository)
        viewModel.currentSelection = .artist(alias.canonicalName)

        let suggestion = try XCTUnwrap(ArtistAliasDetector.detectSuggestions(in: [primary, alias]).first)
        let merged = await viewModel.mergeArtistAlias(suggestion)

        XCTAssertTrue(merged)
        XCTAssertEqual(viewModel.currentSelection, .artist(primary.canonicalName))
    }

    // MARK: - Popup Contrast & TTML Lyrics Preview

    func testAppPopupColorContrastSelectsDarkForegroundForLightAccentsAndWhiteForDarkAccents() {
        let lightGold = NSColor(srgbRed: 0.89, green: 0.77, blue: 0.58, alpha: 1.0)
        let darkNavy = NSColor(srgbRed: 0.11, green: 0.24, blue: 0.55, alpha: 1.0)

        let lightForeground = NSColor(AppPopupColorContrast.accentForeground(for: lightGold))
            .usingColorSpace(.sRGB)
        let darkForeground = NSColor(AppPopupColorContrast.accentForeground(for: darkNavy))
            .usingColorSpace(.sRGB)

        XCTAssertLessThan(lightForeground?.redComponent ?? 1.0, 0.2)
        XCTAssertGreaterThan(darkForeground?.redComponent ?? 0.0, 0.9)
    }

    func testTrackInfoLyricsFormatterExtractsReadableLinesFromTTMLAndIgnoresPlainLRC() {
        let ttml = """
        <tt xmlns="http://www.w3.org/ns/ttml">
          <head><metadata><amll:meta key="musicName" value="Test"/></metadata></head>
          <body><div>
            <p begin="00:01.00" end="00:04.00"><span>Baby,</span> <span>Don&apos;t Cry</span></p>
            <p begin="00:05.00" end="00:08.00">人鱼的眼泪 &amp; 星光</p>
          </div></body>
        </tt>
        """
        XCTAssertEqual(
            TrackInfoLyricsFormatter.readableTTMLPreview(from: ttml),
            "Baby, Don't Cry\n人鱼的眼泪 & 星光"
        )
        XCTAssertNil(TrackInfoLyricsFormatter.readableTTMLPreview(from: "[00:01.00]Plain LRC line"))
        XCTAssertEqual(TrackInfoEditorLayout.scrollGutter, 0)
    }
}
