import AppKit
import Foundation
import XCTest
@testable import miuz

@MainActor
final class UnifiedEnrichmentPipelineTests: XCTestCase {
    private func cover(_ source: CoverSource = .qqmusic, album: String = "Record", artist: String = "Band",
                       title: String? = nil, corrupt: Bool = false) throws -> CoverCandidate {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        return CoverCandidate(imageData: corrupt ? Data([0]) : data, source: source, sourceItemId: "123",
            matchedTitle: title, matchedArtist: artist, matchedAlbum: album)
    }

    func testReleaseWithoutArchiveImageFallsBackOnlyWithVerifiedAlbum() async throws {
        let exact = try cover(.deezer)
        for album in ["Record", "Record (Deluxe)", ""] {
            let result = try await AutomaticCoverLookup.resolveMissing(title: "Song", artist: "Band", album: album,
                albumArtist: nil, duration: 200, releaseMBID: UUID().uuidString) { provider, _ in
                    provider == .deezer ? [exact] : []
                }
            if album == "Record" {
                guard case .matched(let found) = result else { return XCTFail("Lost exact album after CAA miss") }
                XCTAssertEqual(found.id, exact.id)
            } else if case .matched = result { XCTFail("Unverified fallback") }
        }
    }

    func testReleaseArchiveFailureDoesNotSilentlySubstituteAnotherEdition() async throws {
        let other = try cover()
        let result = try await AutomaticCoverLookup.resolveMissing(title: "Song", artist: "Band", album: "Record",
            albumArtist: nil, duration: 200, releaseMBID: UUID().uuidString) { provider, _ in
                if provider == .archive { throw URLError(.timedOut) }
                return [other]
            }
        guard case .lookupFailed = result else { return XCTFail("Expected retryable failure") }
    }

    func testCoverEditionAliasesPreserveLanguageAndDeluxe() async throws {
        for (expected, actual, allowed) in [("Record (Japanese Ver.)", "Record - Japanese Version", true),
            ("Record (Korean Ver.)", "Record (Korean Version)", true), ("Record (Deluxe)", "Record Deluxe Edition", true),
            ("Record (Japanese Ver.)", "Record (Korean Ver.)", false), ("Record", "Record (Deluxe)", false),
            ("Record (Live)", "Record", false), ("Record 2", "Record 3", false),
            ("Record+", "Record", false), ("+", "+", true), ("+", "-", false)] {
            let image = try cover(album: actual)
            let result = try await AutomaticCoverLookup.resolveMissing(title: "Song", artist: "Band", album: expected,
                albumArtist: nil, duration: 200) { provider, _ in provider == .qq ? [image] : [] }
            if case .matched = result { XCTAssertTrue(allowed, actual) } else { XCTAssertFalse(allowed, actual) }
        }
    }

    func testConflictingImagesForSameRecordingRequireReview() async throws {
        let a = try cover(title: "Song")
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let b = CoverCandidate(imageData: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])),
            source: .appleMusic, sourceItemId: "other", matchedTitle: "Song", matchedArtist: "Band", matchedAlbum: "Record")
        let result = try await AutomaticCoverLookup.resolveMissing(title: "Song", artist: "Band", album: "",
            albumArtist: nil, duration: 200) { provider, _ in provider == .qq ? [a] : provider == .appleWeb ? [b] : [] }
        guard case .ambiguous = result else { return XCTFail("Conflicting images were silently accepted") }
    }

    func testMissingCoverStopsAfterTrustedSmallCover() async throws {
        let image = try cover()
        let result = try await AutomaticCoverLookup.resolveMissing(title: "Song", artist: "Band", album: "Record",
            albumArtist: nil, duration: 200) { provider, query in
                XCTAssertEqual(query.title, "Song")
                XCTAssertEqual(query.album, "Record")
                XCTAssertFalse(provider == .deezer || provider == .archive)
                return provider == .qq ? [image] : []
            }
        guard case .matched(let best) = result else { return XCTFail("Expected a small cover") }
        XCTAssertEqual(best.imageData, image.imageData)
    }

    func testMissingCoverRecoversAlbumArtistAndChecksOriginalRecording() async throws {
        let image = try cover()
        let result = try await AutomaticCoverLookup.resolveMissing(title: "Song", artist: "Guest", album: "Record",
            albumArtist: "Band", duration: 200) { provider, query in
                provider == .qq && query.title == nil && query.artist == "Band" && query.album == "Record" ? [image] : []
            }
        guard case .matched = result else { return XCTFail("Expected album fallback") }
        for conflict in [try cover(album: "Record (Live)", title: "Song"), try cover(album: "", title: "Song"),
                         try cover(artist: "Other"), try cover(.sacad)] {
            let result = try await AutomaticCoverLookup.resolveMissing(title: "Song", artist: "Band", album: "Record",
                albumArtist: nil, duration: 200) { provider, query in
                    if provider == .archive { throw URLError(.timedOut) }
                    return provider == .qq && query.album.isEmpty ? [conflict] : []
                }
            guard case .ambiguous = result else { return XCTFail("Conflict must survive a source timeout") }
        }
    }

    func testMissingCoverRecordingWithoutAlbumRequiresEvidence() async throws {
        let recording = try cover(.deezer, title: "Song")
        for duration: Double? in [200, nil] {
            let result = try await AutomaticCoverLookup.resolveMissing(title: "Song", artist: "Band", album: "",
                albumArtist: nil, duration: duration) { provider, query in
                    XCTAssertNotEqual(provider, .archive)
                    XCTAssertEqual(query.duration, duration)
                    return provider == .deezer ? [recording] : []
                }
            switch (duration, result) {
            case (.some, .matched), (.none, .ambiguous): break
            default: XCTFail("Unexpected recording decision")
            }
        }
    }

    func testMissingCoverFailureEmptyAndCancellation() async throws {
        let broken = try cover(corrupt: true)
        for mode in 0...3 {
            do {
                let result = try await AutomaticCoverLookup.resolveMissing(title: "Song", artist: "Band", album: "Record",
                    albumArtist: nil, duration: nil) { provider, _ in
                        guard provider == .qq else { return [] }
                        switch mode {
                        case 1: return [broken]
                        case 2: throw URLError(.timedOut)
                        case 3: throw CancellationError()
                        default: return []
                        }
                    }
                switch (mode, result) {
                case (0, .unmatched), (1, .lookupFailed), (2, .lookupFailed): break
                default: XCTFail("Unexpected outcome for mode \(mode)")
                }
            } catch is CancellationError { XCTAssertEqual(mode, 3) }
        }
    }

    func testMissingCoverDoesNotStartAfterDeadline() async throws {
        let result = try await AutomaticCoverLookup.resolveMissing(title: "Song", artist: "Band", album: "Record",
            albumArtist: nil, duration: nil, deadline: .now) { _, _ in
                XCTFail("Expired lookup issued a request")
                return []
            }
        guard case .lookupFailed = result else { return XCTFail("Budget exhausted") }
    }

    func testArchiveDifferentCoversForSameReleaseTitleRequireReview() async throws {
        let a = "11111111-1111-4111-8111-111111111111"
        let b = "22222222-2222-4222-8222-222222222222"
        let json = """
        {"releases":[{"id":"\(a)","title":"Record","artist-credit":[{"name":"Band"}],"score":100},
                     {"id":"\(b)","title":"Record","artist-credit":[{"name":"Band"}],"score":98}]}
        """
        let image = try cover().imageData
        let other = try XCTUnwrap(NSBitmapImageRep(data: image)?.representation(using: .jpeg, properties: [:]))
        do {
            _ = try await CoverArtArchiveService.verifiedCovers(artist: "Band", album: "Record", releaseMBID: nil) { url in
                if url.host == "musicbrainz.org" { return Data(json.utf8) }
                return url.path.contains(a) ? image : other
            }
            XCTFail("Conflicting editions must not auto-select the top score")
        } catch CoverArtArchiveService.ArchiveError.ambiguous {}
        XCTAssertEqual(CoverArtArchiveService.retryDelay("120"), 120)
    }

    // MARK: - Cover Art Archive

    func testTrustedReleaseTakesPriorityOverSameNamedRecord() async throws {
        let id = UUID().uuidString
        let image = try cover()
        let release = CoverCandidate(imageData: image.imageData, source: .coverArtArchive, sourceItemId: id)
        let outcome = try await AutomaticCoverLookup.resolveMissing(title: "Song", artist: "Band", album: "Record",
            albumArtist: nil, duration: 200, releaseMBID: id) { provider, _ in
                provider == .archive ? [release] : [image]
            }
        guard case .matched(let selected) = outcome else { return XCTFail("Expected release") }
        XCTAssertEqual(selected.sourceItemId, id)
    }

    func testArchiveRejectsWrongEditionAndUsesTrustedIDWithoutTextSearch() async throws {
        let id = "11111111-1111-4111-8111-111111111111"
        let image = try cover().imageData
        let direct = try await CoverArtArchiveService.verifiedCovers(artist: "", album: "", releaseMBID: id) { url in
            XCTAssertEqual(url, CoverArtArchiveService.frontCoverURL(releaseMBID: id))
            return image
        }
        XCTAssertEqual(direct.first?.sourceItemId, id)
        let json = """
        {"releases":[{"id":"\(id)","title":"Record (Live)","artist-credit":[{"name":"Band"}],"score":100}]}
        """
        do {
            _ = try await CoverArtArchiveService.verifiedCovers(artist: "Band", album: "Record", releaseMBID: nil) { url in
                XCTAssertEqual(url.host, "musicbrainz.org")
                return Data(json.utf8)
            }
            XCTFail("A conflicting edition needs review")
        } catch CoverArtArchiveService.ArchiveError.ambiguous {}
    }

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
