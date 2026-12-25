//
//  FallbackCoverTemplateTests.swift
//  miuzTests
//
//  Deterministic template cover selection for tracks and albums without artwork.
//

import Foundation
@testable import miuz
import XCTest

@MainActor
final class FallbackCoverTemplateTests: XCTestCase {
    func testProvidesMultipleCuratedTemplates() {
        XCTAssertGreaterThanOrEqual(FallbackCoverTemplate.allCases.count, 6)
    }

    func testSelectionIsDeterministicForSameSeed() {
        let seed = "E621E1F8-C36C-495A-93FC-0C247A3E6E5F"
        let first = FallbackCoverTemplate.template(forSeed: seed)
        let second = FallbackCoverTemplate.template(forSeed: seed)
        XCTAssertEqual(first, second)
        XCTAssertEqual(
            FallbackCoverTemplate.stableHash(for: seed),
            FallbackCoverTemplate.stableHash(for: seed)
        )
    }

    func testEmptyOrWhitespaceSeedFallsBackToFirstTemplate() {
        XCTAssertEqual(FallbackCoverTemplate.template(forSeed: ""), .resonanceRipples)
        XCTAssertEqual(FallbackCoverTemplate.template(forSeed: "   \n\t "), .resonanceRipples)
    }

    func testDistinctSeedsDistributeAcrossAllTemplates() {
        var covered = Set<FallbackCoverTemplate>()
        for index in 0..<200 {
            let seed = "track-\(index)-switchblade-wda"
            covered.insert(FallbackCoverTemplate.template(forSeed: seed))
        }
        XCTAssertEqual(covered.count, FallbackCoverTemplate.allCases.count)
    }

    func testResolvedSeedPrefersTrackIDOverFallbackTitle() {
        let trackID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        XCTAssertEqual(
            FallbackCoverTemplate.resolvedSeed(trackID: trackID, fallbackTitle: "SWITCHBLADE"),
            trackID.uuidString
        )
        XCTAssertEqual(
            FallbackCoverTemplate.resolvedSeed(trackID: nil, fallbackTitle: "  SWITCHBLADE  "),
            "SWITCHBLADE"
        )
        XCTAssertNil(
            FallbackCoverTemplate.resolvedSeed(trackID: nil, fallbackTitle: "   ")
        )
    }

    func testEveryTemplateHasDistinctValidPaletteChannels() {
        let palettes = FallbackCoverTemplate.allCases.map(\.palette)
        XCTAssertEqual(Set(palettes).count, FallbackCoverTemplate.allCases.count)

        for palette in palettes {
            for color in [
                palette.backgroundStart,
                palette.backgroundEnd,
                palette.primaryAccent,
                palette.secondaryAccent,
                palette.highlight
            ] {
                XCTAssertTrue((0.0...1.0).contains(color.red))
                XCTAssertTrue((0.0...1.0).contains(color.green))
                XCTAssertTrue((0.0...1.0).contains(color.blue))
            }
        }
    }

    func testTrackRowModelHasArtworkSourceDistinguishesRealCoverFromEmptyTrack() {
        let emptyRow = TrackRowModel(
            id: UUID(),
            title: "SWITCHBLADE (feat. Ty Dolla $ign)",
            artist: "Artist",
            lyricSnippetLine: nil,
            lyricSnippetStartTime: nil,
            lyricHighlightRanges: [],
            durationText: "3:12",
            artworkData: nil,
            artworkFileURL: nil,
            artworkIdentity: "empty",
            isMissing: false
        )
        XCTAssertFalse(emptyRow.hasArtworkSource)

        let dataBackedRow = TrackRowModel(
            id: UUID(),
            title: "UP (KARINA Solo)",
            artist: "aespa",
            lyricSnippetLine: nil,
            lyricSnippetStartTime: nil,
            lyricHighlightRanges: [],
            durationText: "2:46",
            artworkData: Data([0xFF, 0xD8, 0xFF]),
            artworkFileURL: nil,
            artworkIdentity: "data-backed",
            isMissing: false
        )
        XCTAssertTrue(dataBackedRow.hasArtworkSource)

        let fileBackedRow = TrackRowModel(
            id: UUID(),
            title: "File Backed",
            artist: "Artist",
            lyricSnippetLine: nil,
            lyricSnippetStartTime: nil,
            lyricHighlightRanges: [],
            durationText: "3:00",
            artworkData: nil,
            artworkFileURL: URL(fileURLWithPath: "/tmp/artwork.jpg"),
            artworkIdentity: "file-backed",
            isMissing: false
        )
        XCTAssertTrue(fileBackedRow.hasArtworkSource)
    }
}
