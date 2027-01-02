import XCTest
@testable import miuz

final class OggTagRecoveryTests: XCTestCase {
    // 100 ms of synthetic mono silence with OpusTags, no container tags.
    private func fixture() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Legacy.opus")
        let bytes = Data(base64Encoded: """
        T2dnUwACAAAAAAAAAAAAAAAAAAAAAAIotXIBE09wdXNIZWFkAQE4AYC7AAAAAABPZ2dTAAAAAAAAAAAAAAAAAAABAAAA1jmfYAGl
        T3B1c1RhZ3MGAAAAZmZtcGVnBwAAABQAAABlbmNvZGVyPUxhdmMgbGlib3B1cxIAAABUSVRMRT1TdHJlYW0gVGl0bGUUAAAA
        QVJUSVNUPVN0cmVhbSBBcnRpc3QRAAAAQUxCVU1BUlRJU1Q9R3JvdXASAAAAQUxCVU09U3RyZWFtIEFsYnVtCQAAAERBVEU9
        MjAyNg0AAABUUkFDS05VTUJFUj0zT2dnUwAE+BMAAAAAAAAAAAAAAgAAACCVPFAGAwMDAwMD+P/++P/++P/++P/++P/++P/+
        """, options: .ignoreUnknownCharacters)
        try XCTUnwrap(bytes).write(to: url)
        return url
    }

    func testOpusImportReadsCommentsFromAudioStream() async throws {
        let url = try fixture()
        let probe = try AudioDecoderFactory.probe(url)
        XCTAssertEqual(probe.track, "3")
        let metadata = await ImportMetadataExtractor.extractMetadata(from: url)
        XCTAssertEqual(metadata.title, "Stream Title")
        XCTAssertEqual(metadata.artist, "Stream Artist")
        XCTAssertEqual(metadata.album, "Stream Album")
        XCTAssertEqual(metadata.albumArtist, "Group")
        XCTAssertEqual(metadata.tagFields.releaseYear, 2026)
    }

    private func legacyTrack(_ url: URL) throws -> Track {
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        return Track(title: "Legacy", artist: "Unknown Artist",
                     embeddedMetadataSnapshot: EmbeddedMetadataSnapshot(
                        title: "", artistDisplay: "", album: "", albumArtist: "", capturedAt: Date()),
                     duration: 0.1, fileBookmarkData: bookmark, originalFilePath: url.path,
                     libraryRootSnapshot: url.deletingLastPathComponent().path)
    }

    @MainActor
    func testRecoveryPersistsExistingTrackAndPlaylistOnlyOnce() async throws {
        let url = try fixture()
        let bytes = try Data(contentsOf: url)
        let track = try legacyTrack(url)
        let paths = miuz.LibraryPaths(rootURL: url.deletingLastPathComponent())
        try paths.createRequiredDirectories()
        let service = LocalLibraryService(paths: paths, preferenceStatsService: PreferenceStatsService())
        let repository = SwiftDataLibraryRepository(libraryService: service)
        let id = UUID()
        let mutations = LibraryMutationCoordinator(libraryID: id, sessionGeneration: 1,
            journal: LibraryMutationJournal(paths: paths, libraryID: id))
        let managedID = UUID()
        let relative = "Tracks/\(managedID.uuidString)/audio.opus"
        let managed = Track(id: managedID, title: "Legacy", artist: NSLocalizedString("library.unknown_artist", comment: ""),
                            embeddedMetadataSnapshot: track.embeddedMetadataSnapshot, duration: track.duration,
                            originalFilePath: url.path, libraryRelativePath: relative,
                            libraryRootSnapshot: paths.rootURL.path, audioFileName: "audio.opus")
        try FileManager.default.createDirectory(at: paths.trackFolderURL(for: managedID), withIntermediateDirectories: true)
        try bytes.write(to: paths.rootURL.appendingPathComponent(relative))
        await repository.addTrack(managed)
        await repository.addTrack(track)
        let playlist = try await repository.createPlaylist(name: "Favorites")
        try await repository.addTracks([managed, track], to: playlist)
        try await repository.reloadFromLibrary().requireLoaded()
        mutations.isolateTargets([managedID.uuidString])
        try await OggTagRecovery.run(repository: repository, resolver: .init(paths: paths), mutations: mutations)
        let initial = await repository.fetchTracks(ids: [track.id, managedID])
        XCTAssertEqual(initial.first { $0.id == track.id }?.artist, "Stream Artist")
        XCTAssertEqual(initial.first { $0.id == managedID }?.title, "Legacy")
        mutations.replaceIsolatedTargets([])
        try await OggTagRecovery.run(repository: repository, resolver: .init(paths: paths), mutations: mutations)
        let reloaded = SwiftDataLibraryRepository(libraryService: service)
        try await reloaded.reloadFromLibrary().requireLoaded()
        let fetched = await reloaded.fetchTracks(ids: [track.id])
        let saved = try XCTUnwrap(fetched.first)
        XCTAssertEqual(saved.title, "Stream Title")
        XCTAssertEqual(saved.artist, "Stream Artist")
        XCTAssertEqual(saved.artistCredits.map(\.displayName), ["Stream Artist"])
        XCTAssertEqual(saved.album, "Stream Album")
        XCTAssertEqual(saved.albumArtist, "Group")
        XCTAssertEqual(saved.embeddedMetadataSnapshot?.releaseYear, 2026)
        XCTAssertFalse(OggTagRecovery.isCandidate(saved))
        let playlists = await reloaded.fetchPlaylists()
        XCTAssertEqual(playlists.first { $0.id == playlist.id }?.tracks.map(\.id), [managedID, track.id])
        let copies = await reloaded.fetchTracks(ids: [managedID])
        XCTAssertEqual(copies.first?.title, "Stream Title")
        XCTAssertEqual(copies.first?.originalFilePath, url.path)
        let prior = try Data(contentsOf: paths.trackMetaURL(for: track.id))
        try await OggTagRecovery.run(repository: reloaded, resolver: .init(paths: paths), mutations: mutations)
        XCTAssertEqual(try Data(contentsOf: paths.trackMetaURL(for: track.id)), prior)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    @MainActor
    func testRecoveryRechecksLocationAndRespectsEditsAfterProbe() async throws {
        let url = try fixture()
        let track = try legacyTrack(url)
        track.mediaLocator = .managed(libraryRelativePath: url.lastPathComponent)
        let paths = miuz.LibraryPaths(rootURL: url.deletingLastPathComponent())
        let candidate = try XCTUnwrap(OggTagRecovery(track))
        let tags = await candidate.read(using: .init(paths: paths))
        let snapshot = try XCTUnwrap(tags)
        track.mediaLocator = .managed(libraryRelativePath: "Other.opus")
        XCTAssertFalse(candidate.apply(snapshot, to: track))
        track.mediaLocator = .managed(libraryRelativePath: url.lastPathComponent)
        track.markMetadataFieldsAsManual(["title", "albumArtist", "artistCredits"])
        track.album = "Existing album"
        XCTAssertTrue(candidate.apply(snapshot, to: track))
        XCTAssertEqual(track.title, "Legacy")
        XCTAssertNil(track.albumArtist)
        XCTAssertEqual(track.artist, "Unknown Artist")
        XCTAssertEqual(track.album, "Existing album")
        XCTAssertEqual(track.embeddedMetadataSnapshot?.artistDisplay, "Stream Artist")
        XCTAssertFalse(candidate.apply(snapshot, to: track))
    }

    @MainActor
    func testRecoverySkipsUnavailableReplacedOrUnrelatedTracks() async throws {
        let url = try fixture()
        let track = try legacyTrack(url)
        var location = try XCTUnwrap(track.mediaLocator.referencedFile)
        location.fingerprint = try ReferencedFileIdentityProvider().fingerprint(for: url)
        location.fingerprint?.modifiedAt -= 1
        track.mediaLocator = .referenced(location)
        let replaced = try XCTUnwrap(OggTagRecovery(track))
        let tags = await replaced.read(using: .init(paths: .init(rootURL: url.deletingLastPathComponent())))
        XCTAssertNil(tags)
        track.availability = .notDownloaded
        XCTAssertNil(OggTagRecovery(track))
        track.availability = .available
        track.mediaLocator = .managed(libraryRelativePath: "Missing.ogg")
        let candidate = try XCTUnwrap(OggTagRecovery(track))
        let result = await candidate.read(using: .init(paths: .init(rootURL: url.deletingLastPathComponent())))
        XCTAssertNil(result)
        track.mediaLocator = .managed(libraryRelativePath: "Other.m4a")
        XCTAssertNil(OggTagRecovery(track))
        track.mediaLocator = .managed(libraryRelativePath: "Other.OGA")
        track.embeddedMetadataSnapshot?.artistDisplay = "Original"
        XCTAssertNil(OggTagRecovery(track))
        track.embeddedMetadataSnapshot = nil
        XCTAssertNil(OggTagRecovery(track))
    }

    @MainActor
    func testFailedSaveOnlyRevertsUnchangedRecoveryFields() throws {
        let track = try legacyTrack(fixture())
        let candidate = try XCTUnwrap(OggTagRecovery(track))
        let tags = EmbeddedMetadataSnapshot(title: "Title", artistDisplay: "Artist", album: "Album",
                                            albumArtist: "Group", capturedAt: Date())
        let before = OggTagRecovery.Fields(track)
        XCTAssertTrue(candidate.apply(tags, to: track))
        let applied = OggTagRecovery.Fields(track)
        track.title = "My title"
        track.artistCredits = TrackCredit.fallback(for: "My credit")
        track.markMetadataFieldsAsManual(["title", "artistCredits", "albumArtist"])
        before.restore(track, ifUnchangedFrom: applied)
        XCTAssertEqual(track.title, "My title")
        XCTAssertEqual(track.artistCredits.map(\.displayName), ["My credit"])
        XCTAssertEqual(track.albumArtist, "Group")
        XCTAssertEqual(track.album, "")
        XCTAssertEqual(track.artist, "Unknown Artist")
        XCTAssertTrue(OggTagRecovery.isCandidate(track))
    }
}
