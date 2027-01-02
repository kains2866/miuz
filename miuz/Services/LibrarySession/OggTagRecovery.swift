import Foundation

/// Older codec builds emitted empty strings for every missing Ogg comment.
/// Capture only immutable inputs while resolving files outside the writer.
nonisolated struct OggTagRecovery: Sendable {
    let id: UUID
    private let locator: TrackMediaLocator
    private let original: EmbeddedMetadataSnapshot
    private let duration: Double
    private static let extensions: Set<String> = ["opus", "ogg", "oga"]

    static func isCandidate(_ track: Track) -> Bool {
        guard track.availability == .available, track.mediaSelection == nil,
              let tags = track.embeddedMetadataSnapshot,
              tags.title == "", tags.artistDisplay == "", tags.album == "", tags.albumArtist == "" else { return false }
        let path = track.mediaLocator.managedLibraryRelativePath ?? track.originalFilePath
        return extensions.contains((path as NSString).pathExtension.lowercased())
    }

    init?(_ track: Track) {
        guard Self.isCandidate(track), let tags = track.embeddedMetadataSnapshot else { return nil }
        id = track.id
        locator = track.mediaLocator
        original = tags
        duration = track.duration
    }

    @concurrent
    func read(using resolver: LocalAudioResourceResolver) async -> EmbeddedMetadataSnapshot? {
        guard let file = try? resolver.resolve(locator) else { return nil }
        defer { file.lease.release() }
        guard Self.extensions.contains(file.url.pathExtension.lowercased()) else { return nil }
        if let expected = locator.referencedFile?.fingerprint {
            guard let actual = try? ReferencedFileIdentityProvider().fingerprint(for: file.url),
                  TrackIdentityResolver.sameExactFingerprint(expected, actual) else { return nil }
        }
        let raw = await ImportMetadataExtractor.extractMetadata(from: file.url)
        guard raw.duration > 0, abs(raw.duration - duration) < 0.1,
              let tags = ImportPlanner.embeddedSnapshot(from: raw.tagFields, durationSeconds: raw.duration),
              [tags.title, tags.artistDisplay, tags.album, tags.albumArtist].contains(where: {
                  $0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
              }) else { return nil }
        return tags
    }

    @MainActor
    func apply(_ tags: EmbeddedMetadataSnapshot, to track: Track) -> Bool {
        guard track.id == id, track.mediaLocator == locator, track.embeddedMetadataSnapshot == original,
              track.duration == duration, Self.isCandidate(track) else { return false }
        let values = EffectiveMetadata.project(embedded: tags)
        let path = track.originalFilePath.isEmpty ? track.libraryRelativePath : track.originalFilePath
        let filename = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        if !track.isMetadataFieldManual("title"), !values.title.isEmpty,
           track.title.isEmpty || track.title == filename {
            track.title = values.title
        }
        if let artist = values.artistDisplay, !track.isMetadataFieldManual("artist"),
           !track.isMetadataFieldManual("artistCredits"), TrackCredit.structuredPerformers(for: track).isEmpty,
           ["", LibraryNormalization.unknownArtist, "Unknown Artist", NSLocalizedString("library.unknown_artist", comment: "")].contains(track.artist) {
            TrackCredit.applyDisplayArtistEdit(artist, to: track)
        }
        if !track.isMetadataFieldManual("album"), track.album.isEmpty, let album = values.album {
            track.album = album
        }
        if !track.isMetadataFieldManual("albumArtist"), (track.albumArtist ?? "").isEmpty, let artist = values.albumArtist {
            track.albumArtist = artist
        }
        track.embeddedMetadataSnapshot = tags
        return true
    }

    /// A pending editor can modify the live track while sidecar I/O is suspended.
    struct Fields {
        let title: String
        let artist: String
        let credits: [TrackCredit]
        let album: String
        let albumArtist: String?
        let snapshot: EmbeddedMetadataSnapshot?

        init(_ track: Track) {
            title = track.title
            artist = track.artist
            credits = track.artistCredits
            album = track.album
            albumArtist = track.albumArtist
            snapshot = track.embeddedMetadataSnapshot
        }

        func restore(_ track: Track, ifUnchangedFrom applied: Self) {
            if track.title == applied.title, !track.isMetadataFieldManual("title") { track.title = title }
            if track.artist == applied.artist, !track.isMetadataFieldManual("artist") { track.artist = artist }
            if track.artistCredits == applied.credits, !track.isMetadataFieldManual("artistCredits") { track.artistCredits = credits }
            if track.album == applied.album, !track.isMetadataFieldManual("album") { track.album = album }
            if track.albumArtist == applied.albumArtist, !track.isMetadataFieldManual("albumArtist") { track.albumArtist = albumArtist }
            if track.embeddedMetadataSnapshot == applied.snapshot { track.embeddedMetadataSnapshot = snapshot }
        }
    }

    @MainActor
    static func run(repository: SwiftDataLibraryRepository, resolver: LocalAudioResourceResolver,
                    mutations: LibraryMutationCoordinator) async throws {
        let candidates = await repository.fetchTracks(in: nil).compactMap(Self.init)
        for start in stride(from: 0, to: candidates.count, by: 24) {
            var updates: [UUID: (Self, EmbeddedMetadataSnapshot)] = [:]
            for item in candidates[start...].prefix(24) {
                try Task.checkCancellation()
                if let tags = await item.read(using: resolver) { updates[item.id] = (item, tags) }
            }
            try Task.checkCancellation()
            updates = updates.filter { !mutations.isTargetIsolated($0.key.uuidString) }
            guard !updates.isEmpty else { continue }
            try await mutations.run(kind: .maintenance, targetIDs: updates.keys.map(\.uuidString)) { [updates] in
                let current = await repository.fetchTracks(ids: Array(updates.keys))
                var undo: [UUID: () -> Void] = [:]
                let changed = current.filter { track in
                    guard let (item, tags) = updates[track.id] else { return false }
                    let before = Fields(track)
                    guard item.apply(tags, to: track) else { return false }
                    let applied = Fields(track)
                    undo[track.id] = { before.restore(track, ifUnchangedFrom: applied) }
                    return true
                }
                let result = await repository.persistTrackMetaOnly(changed, reason: "oggStreamTags")
                for id in result.failedTrackIDs { undo[id]?() }
            }
        }
    }
}
