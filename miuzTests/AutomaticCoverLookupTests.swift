import CryptoKit
import ImageIO
import XCTest
@testable import miuz

final class AutomaticCoverLookupTests: XCTestCase {
    private func candidate(_ id: String, source: CoverSource = .appleMusic, confidence: Double = 0.9,
                           width: Int = 1200, height: Int = 1200) -> CoverCandidate {
        CoverCandidate(imageData: Data(id.utf8), source: source, sourceItemId: id,
                       width: width, height: height, confidence: confidence)
    }

    func testMatchThenSquareResolutionThenApplePriority() {
        let exactSmall = candidate("exact", source: .qqmusic, confidence: 0.99, width: 600, height: 600)
        let lessMatchedLarge = candidate("large", confidence: 0.80, width: 3000, height: 3000)
        XCTAssertEqual(CoverCandidateSorter.sorted([lessMatchedLarge, exactSmall]).first, exactSmall)
        let apple = candidate("apple")
        let other = candidate("other", source: .netease)
        XCTAssertEqual(CoverCandidateSorter.sorted([other, apple]).first, apple)
        let larger = candidate("larger", source: .qqmusic, width: 1600, height: 1600)
        XCTAssertEqual(CoverCandidateSorter.sorted([apple, larger]).first, larger)
        XCTAssertEqual(CoverSource.netease.defaultConfidence, CoverSource.qqmusic.defaultConfidence)
        XCTAssertEqual(CoverSource.sacad.priority, CoverSource.netease.priority)
    }

    func testNetEaseRetainsOriginalURLAndOtherQueryParameters() {
        XCTAssertEqual(NetEaseCoverService.makeLargeCoverURLString(from: "https://example.test/cover.jpg"), "https://example.test/cover.jpg")
        XCTAssertEqual(NetEaseCoverService.makeLargeCoverURLString(from: "https://example.test/cover.jpg?param=1200y1200&v=2"), "https://example.test/cover.jpg?v=2")
    }

    func testSmallCoverWaitsForOtherProvidersAndBannerDoesNotEndSearch() async throws {
        let low = candidate("low", confidence: 0.99, width: 600, height: 600)
        let banner = candidate("banner", confidence: 0.99, width: 2000, height: 400)
        let high = candidate("high", source: .qqmusic, confidence: 0.92)
        let selected = try await AutomaticCoverLookup.select(providers: [
            .init(source: .appleMusic, timeout: 2, search: { [low, banner] in [low, banner] }),
            .init(source: .qqmusic, timeout: 2, search: { [high] in [high] })
        ], fallbackDelay: .milliseconds(10))
        XCTAssertEqual(selected, high)
    }

    func testHighResolutionResultCancelsDelayedFallback() async throws {
        let high = candidate("high")
        let calls = CoverLookupCallCounter()
        let selected = try await AutomaticCoverLookup.select(providers: [
            .init(source: .appleMusic, timeout: 2, search: { [high] in [high] }),
            .init(source: .qqmusic, timeout: 2, search: { await calls.increment(); return [] })
        ], fallbackDelay: .seconds(30))
        XCTAssertEqual(selected, high)
        let count = await calls.count
        XCTAssertEqual(count, 0)
    }

    func testLowResolutionFallbackStillUsesMatchBeforePixels() async throws {
        let matched = candidate("matched", source: .qqmusic, confidence: 0.99, width: 600, height: 600)
        let larger = candidate("larger", confidence: 0.8, width: 1000, height: 1000)
        let selected = try await AutomaticCoverLookup.select(providers: [
            .init(source: .appleMusic, timeout: 2, search: { [larger] in [larger] }),
            .init(source: .qqmusic, timeout: 2, search: { [matched] in [matched] })
        ], fallbackDelay: .zero)
        XCTAssertEqual(selected, matched)
    }

    func testFailureIsNotRecordedAsAnEmptySuccessfulSearch() async {
        do {
            _ = try await AutomaticCoverLookup.select(providers: [
                .init(source: .appleMusic, timeout: 2, search: { throw URLError(.notConnectedToInternet) })
            ])
            XCTFail("A transient failure must remain retryable")
        } catch { XCTAssertFalse(error is CancellationError) }
    }
}

private actor CoverLookupCallCounter {
    var count = 0
    func increment() { count += 1 }
}

extension AutomaticCoverLookupTests {
    private func artwork(_ id: String = "release", title: String? = nil, artist: String = "Singer",
                         album: String = "Spectrum", duration: Int? = nil, image: String = "cover") -> QQMusicArtworkCandidate {
        QQMusicArtworkCandidate(source: "qqmusic", title: title, artist: artist, album: album,
                                albumMid: id, imageURL: "https://example.test/\(image)", duration: duration, confidence: 1)
    }

    private func lookup(tracks: [QQMusicArtworkCandidate] = [], albums: [QQMusicArtworkCandidate] = [],
                        manual: Bool = false, stop: Bool = false) async throws -> [CoverCandidate] {
        struct Entry: Encodable {
            let fetchedAt = Date()
            let candidates: [QQMusicArtworkCandidate]
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let metadata = root.appendingPathComponent("Metadata")
        try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
        for (key, rows) in [("track|colors|singer|spectrum|180|8", tracks), ("album||singer|spectrum||8", albums)] {
            let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
            try JSONEncoder().encode(Entry(candidates: rows)).write(to: metadata.appendingPathComponent("\(hash).json"))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [QQCoverFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let service = QQMusicCoverService(session: session, cacheRootURL: root)
        return try await service.searchCoverCandidates(title: "Colors", artist: "Singer", album: "Spectrum",
                                                       duration: 180, limit: 8, stopAtTarget: stop, manualSuggestions: manual)
    }

    func testQQAlbumSurvivesWrongTrackWithSameMID() async throws {
        for tracks in [[], [artwork(title: "Closer", duration: 180)]] {
            let results = try await lookup(tracks: tracks, albums: [artwork()], stop: true)
            let best = try XCTUnwrap(CoverCandidateSorter.bestAutomaticCandidate(from: results))
            XCTAssertEqual(best.sourceItemId, "release")
            XCTAssertNil(best.matchedTitle)
            XCTAssertGreaterThanOrEqual(best.confidence, 0.74)
        }
    }

    func testQQConflictsRemainManualOnly() async throws {
        let tracks = [artwork(title: "Closer", duration: 180), artwork(title: "Colors", duration: 210),
                      artwork(title: "Colors (Live)", duration: 180), artwork(title: "Colors", album: "Other", duration: 180),
                      artwork(title: "Colors", artist: "Singer Two", duration: 180), artwork()]
        let albums = [artwork(artist: "Singer Two"), artwork(album: "Spectrum (Deluxe Edition)"), artwork(album: "Other")]
        for (songs, releases) in tracks.map({ ([$0], [QQMusicArtworkCandidate]()) }) + albums.map({ ([], [$0]) }) {
            do {
                let results = try await lookup(tracks: songs, albums: releases)
                XCTAssertNil(CoverCandidateSorter.bestAutomaticCandidate(from: results))
            } catch QQMusicCoverError.noResults {}
            let suggestions = try await lookup(tracks: songs, albums: releases, manual: true)
            XCTAssertEqual(suggestions.count, 1)
            XCTAssertNil(CoverCandidateSorter.bestAutomaticCandidate(from: suggestions))
        }
    }

    func testQQDeduplicatesSuccessfulTargetsAndImageURLs() async throws {
        let results = try await lookup(tracks: [artwork(title: "Colors", duration: 180)],
                                       albums: [artwork(image: "alternate"), artwork("second")])
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results.first?.matchedTitle, "Colors")
    }

    func testQQFailedImageAllowsAlternateAndAllFailuresThrow() async throws {
        for image in ["broken", "truncated"] {
            let broken = artwork(title: "Colors", duration: 180, image: image)
            do {
                _ = try await lookup(tracks: [broken])
                XCTFail("A failed image must remain retryable")
            } catch QQMusicCoverError.imageDownloadFailed {}
            let results = try await lookup(tracks: [broken], albums: [artwork(image: "large"), artwork("second")], stop: true)
            XCTAssertEqual(results.map(\.imageURL), ["https://example.test/large"])
        }
    }
}

private nonisolated final class QQCoverFixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let largeImage: Data = {
        let context = CGContext(data: nil, width: 1200, height: 1200, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let bytes = NSMutableData()
        let destination = CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        return bytes as Data
    }()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if request.url?.lastPathComponent == "broken" {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let data = request.url?.lastPathComponent == "truncated" ? Self.largeImage.dropLast(100) : Self.largeImage
        let response = URLResponse(url: request.url!, mimeType: "image/jpeg", expectedContentLength: data.count, textEncodingName: nil)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
