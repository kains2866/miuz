import Foundation
import ImageIO

nonisolated enum MissingCoverLookupOutcome: Sendable {
    case matched(CoverCandidate)
    case unmatched
    case ambiguous
    case lookupFailed
}

/// Shared by import, missing-cover completion and the one-time renovation.
/// Provider operations remain cancellable so an early result actually ends
/// network/process work when the structured group drains.
nonisolated enum AutomaticCoverLookup {
    struct Provider: Sendable {
        var source: CoverSource
        var timeout: TimeInterval
        var search: @Sendable () async throws -> [CoverCandidate]
    }

    private struct Batch: Sendable {
        var candidates: [CoverCandidate]
        var failed: Bool
    }

    static func select(
        providers: [Provider], fallbackDelay: Duration = .milliseconds(600),
        accepting: @escaping @Sendable (CoverCandidate) -> Bool = { _ in true }
    ) async throws -> CoverCandidate? {
        try Task.checkCancellation()
        return try await withThrowingTaskGroup(of: Batch.self) { group in
            for provider in providers {
                group.addTask {
                    do {
                        if provider.source != .appleMusic { try await Task.sleep(for: fallbackDelay) }
                        let candidates = try await withCoverLookupTimeout(provider.timeout, operation: provider.search)
                        return Batch(candidates: candidates, failed: false)
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        try Task.checkCancellation()
                        Log.info("[CoverLookup] provider=\(provider.source.shortLabel) event=failed errorType=\(String(describing: type(of: error)))", category: .import)
                        return Batch(candidates: [], failed: true)
                    }
                }
            }
            var candidates: [CoverCandidate] = []
            var failed = false
            while let batch = try await group.next() {
                try Task.checkCancellation()
                candidates += batch.candidates.filter(accepting)
                failed = failed || batch.failed
                if let ready = CoverCandidateSorter.bestAutomaticCandidate(from: candidates.filter(\.meetsAutomaticTarget)) {
                    group.cancelAll()
                    return ready
                }
            }
            let best = CoverCandidateSorter.bestAutomaticCandidate(from: candidates)
            if best == nil && failed { throw MusicEnrichmentHelperError.network("cover lookup failed") }
            return best
        }
    }

    static func search(
        title: String?, artist: String, album: String, duration: Double?,
        qqMusic: QQMusicCoverService, requiresMatchedAlbum: Bool = false
    ) async throws -> CoverCandidate? {
        // 未知艺人 / 群星 / 未知专辑 are not identities providers can match.
        let seedArtist = LibraryNormalization.searchSeedArtist(artist)
        let seedAlbum = LibraryNormalization.searchSeedAlbum(album)
        let hasAlbum = !seedAlbum.isEmpty
        let hasArtist = !seedArtist.isEmpty
        guard title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false || hasAlbum else { return nil }
        var providers = ["appleCache", "appleWeb"].map { provider in
            Provider(source: .appleMusic, timeout: CoverLookupConfiguration.appleMusicTimeout) {
                try await appleCandidates(provider: provider, title: title, artist: seedArtist, album: seedAlbum, duration: duration)
            }
        }
        providers.append(Provider(source: .qqmusic, timeout: CoverLookupConfiguration.qqMusicCandidatesTimeout) {
            do {
                return try await qqMusic.searchCoverCandidates(
                    title: title, artist: seedArtist, album: seedAlbum, duration: duration,
                    limit: CoverLookupConfiguration.qqMusicCandidateLimit, stopAtTarget: !requiresMatchedAlbum,
                    cancelsWithCaller: true
                )
            } catch QQMusicCoverError.noResults { return [] }
        })
        if hasAlbum {
            providers.append(Provider(source: .netease, timeout: CoverLookupConfiguration.netEaseCandidatesTimeout) {
                let service = await NetEaseCoverService()
                do { return try await service.searchCoverCandidates(artist: seedArtist, album: seedAlbum, stopAtTarget: !requiresMatchedAlbum) }
                catch NetEaseCoverError.noResults { return [] }
            })
        }
        if hasAlbum && hasArtist && !requiresMatchedAlbum {
            providers.append(Provider(source: .sacad, timeout: CoverLookupConfiguration.sacadTimeout) {
                let data = try await CoverDownloadService.downloadCoverData(artist: seedArtist, album: seedAlbum, size: 1200)
                return [CoverCandidate(imageData: data, source: .sacad, sourceItemId: "\(seedArtist):\(seedAlbum)",
                                       matchedArtist: seedArtist, matchedAlbum: seedAlbum)]
            })
        }
        return try await select(providers: providers) { candidate in
            guard requiresMatchedAlbum else { return true }
            let albumKey = ExternalPlaybackTextNormalizer.normalizedKey(seedAlbum)
            let artistKey = ExternalPlaybackTextNormalizer.normalizedKey(seedArtist)
            return !albumKey.isEmpty && !artistKey.isEmpty
                && ExternalPlaybackTextNormalizer.normalizedKey(candidate.matchedAlbum) == albumKey
                && ExternalPlaybackTextNormalizer.normalizedKey(candidate.matchedArtist) == artistKey
        }
    }

    static func appleCandidates(provider: String, title: String?, artist: String, album: String, duration: Double?) async throws -> [CoverCandidate] {
        try await appleCandidates(provider: provider, title: title, artist: artist, album: album, duration: duration, verifyRecording: false)
    }

    private static func appleCandidates(provider: String, title: String?, artist: String, album: String, duration: Double?, verifyRecording: Bool) async throws -> [CoverCandidate] {
        let client = MusicEnrichmentHelperClient()
        let query = MusicEnrichmentQuery(key: "coverSearch", title: title ?? "", artist: artist, album: album, duration: duration ?? 0)
        guard let result = try await client.fetch(provider: provider == "appleWeb" ? "appleArtwork" : provider, query: query),
              let artwork = (result.attributes?["artwork"] ?? result.attributes?["albumArtwork"])?.dictionary,
              let template = artwork["url"]?.text else { return [] }
        let width = max(1, Int(artwork["width"]?.text ?? "") ?? 1200)
        let height = max(1, Int(artwork["height"]?.text ?? "") ?? 1200)
        guard let url = URL(string: template.replacingOccurrences(of: "{w}", with: String(width))
            .replacingOccurrences(of: "{h}", with: String(height)).replacingOccurrences(of: "{f}", with: "jpg")
            .replacingOccurrences(of: "{c}", with: "bb")) else { return [] }
        let data = try await client.artworkData(from: url)
        try Task.checkCancellation()
        var confidence = result.confidence
        if verifyRecording, let duration {
            let seconds = (Double(result.attributes?["durationInMillis"]?.text ?? "") ?? 0) / 1000
            if seconds <= 0 || abs(seconds - duration) > 5 { confidence = 0 }
        }
        return [CoverCandidate(imageData: data, source: .appleMusic, sourceItemId: result.songID ?? result.albumID,
            confidence: confidence, matchedTitle: result.attributes?["name"]?.text,
            matchedArtist: result.attributes?["artistName"]?.text, matchedAlbum: result.attributes?["albumName"]?.text,
            imageURL: url.absoluteString)]
    }
}

nonisolated extension AutomaticCoverLookup {
    enum Endpoint: Sendable {
        case appleCache, appleWeb, qq, netEase, deezer, archive

        var timeout: TimeInterval {
            switch self {
            case .appleCache, .appleWeb: CoverLookupConfiguration.appleMusicTimeout
            case .qq: CoverLookupConfiguration.qqMusicCandidatesTimeout
            case .netEase, .deezer, .archive: CoverLookupConfiguration.netEaseCandidatesTimeout
            }
        }
    }

    struct MissingQuery: Sendable, Equatable {
        let title: String?
        let artist: String
        let album: String
        let duration: Double?
    }

    typealias Lookup = @Sendable (Endpoint, MissingQuery) async throws -> [CoverCandidate]
    // Scoped to the calling import and its child tasks. Tests can exercise the
    // actual workers and persistence without changing process-wide networking.
    @TaskLocal static var providerOverride: Lookup?

    static func missing(title: String?, artist: String, album: String, albumArtist: String?, duration: Double?,
                        qqMusic: QQMusicCoverService) async throws -> MissingCoverLookupOutcome {
        try await missing(title: title, artist: artist, album: album, albumArtist: albumArtist, duration: duration,
                          releaseMBID: nil, qqMusic: qqMusic)
    }

    static func missing(title: String?, artist: String, album: String, albumArtist: String?, duration: Double?,
                        releaseMBID: String?, qqMusic: QQMusicCoverService) async throws -> MissingCoverLookupOutcome {
        try await resolveMissing(title: title, artist: artist, album: album, albumArtist: albumArtist, duration: duration,
                                 releaseMBID: releaseMBID) { endpoint, query in
            if let providerOverride { return try await providerOverride(endpoint, query) }
            switch endpoint {
            case .appleCache, .appleWeb:
                return try await appleCandidates(provider: endpoint == .appleCache ? "appleCache" : "appleWeb",
                    title: query.title, artist: query.artist, album: query.album, duration: query.duration, verifyRecording: true)
            case .qq:
                do {
                    return try await qqMusic.searchCoverCandidates(title: query.title, artist: query.artist,
                        album: query.album, duration: query.duration, cancelsWithCaller: true)
                } catch QQMusicCoverError.noResults { return [] }
            case .netEase:
                do {
                    return try await NetEaseCoverService().searchCoverCandidates(artist: query.artist, album: query.album)
                } catch NetEaseCoverError.noResults { return [] }
            case .deezer:
                return try await DeezerCoverService.search(artist: query.artist, album: query.album, title: query.title, duration: query.duration)
            case .archive:
                return try await CoverArtArchiveService.verifiedCovers(artist: query.artist, album: query.album,
                    releaseMBID: releaseMBID, scope: ObjectIdentifier(qqMusic))
            }
        }
    }

    static func resolveMissing(title: String?, artist: String, album: String, albumArtist: String?, duration: Double?,
                               releaseMBID: String? = nil,
                               deadline: ContinuousClock.Instant = .now + .seconds(CoverLookupConfiguration.importPerTrackTimeout),
                               lookup: @escaping Lookup) async throws -> MissingCoverLookupOutcome {
        try Task.checkCancellation()
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = trimmed == LibraryNormalization.unknownTitle ? "" : trimmed
        let trackArtist = LibraryNormalization.searchSeedArtist(artist)
        let credit = LibraryNormalization.searchSeedArtist(albumArtist)
        let record = LibraryNormalization.searchSeedAlbum(album)
        let release = releaseMBID.flatMap(UUID.init(uuidString:))
        let original = MissingQuery(title: name.isEmpty ? nil : name, artist: trackArtist, album: record,
                                    duration: duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
        let albumQuery = MissingQuery(title: nil, artist: credit.isEmpty ? trackArtist : credit, album: record, duration: nil)
        let hasAlbum = !record.isEmpty && !albumQuery.artist.isEmpty
        let hasTrack = !name.isEmpty && !trackArtist.isEmpty
        guard hasAlbum || hasTrack || release != nil else { return .unmatched }

        var primary: [(Endpoint, MissingQuery)] = []
        if hasTrack || hasAlbum {
            primary = [(.appleCache, original), (.appleWeb, original), (.qq, original)]
            // SACAD only echoes query fields, so it cannot establish release identity here.
            if hasAlbum && !trackArtist.isEmpty { primary.append((.netEase, original)) }
        }
        var fallback: [(Endpoint, MissingQuery)] = []
        if hasAlbum && (original.title != nil || trackArtist != albumQuery.artist) {
            fallback.append((.qq, albumQuery))
            if albumQuery.artist != trackArtist { fallback.append((.netEase, albumQuery)) }
        }
        if hasTrack && !record.isEmpty {
            let recording = MissingQuery(title: name, artist: trackArtist, album: "", duration: original.duration)
            fallback += [(.qq, recording), (.appleWeb, recording)]
        }
        if hasAlbum || hasTrack { fallback.append((.deezer, hasAlbum ? albumQuery : original)) }
        if release == nil && hasAlbum { fallback.append((.archive, albumQuery)) }

        // A missing front image permits a verified album search. An outage or
        // conflicting release must not silently select another edition.
        var rounds = [primary, fallback]
        if release != nil { rounds.insert([(.archive, albumQuery)], at: 0) }
        var failed = false, ambiguous = false
        for (index, round) in rounds.enumerated() {
            let directRelease = release != nil && index == 0
            let lastRound = index == rounds.count - 1
            try Task.checkCancellation()
            let candidates = try await withThrowingTaskGroup(of: MissingCoverLookupOutcome.self) { group in
                // One task per endpoint keeps QQ variants serial even when other sources race.
                for (endpoint, requests) in Dictionary(grouping: round, by: { $0.0 }) {
                    group.addTask {
                        var outcome = MissingCoverLookupOutcome.unmatched
                        for (_, query) in requests {
                            try Task.checkCancellation()
                            let remaining = ContinuousClock.now.duration(to: deadline).components
                            let seconds = Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
                            guard seconds > 0 else {
                                if case .ambiguous = outcome { return outcome }
                                return .lookupFailed
                            }
                            do {
                                let images = try await withCoverLookupTimeout(min(seconds, endpoint.timeout)) { try await lookup(endpoint, query) }
                                try Task.checkCancellation()
                                let decision = qualify(images, original: original, album: albumQuery, release: release)
                                switch decision {
                                case .matched: return decision
                                case .ambiguous: outcome = decision
                                case .lookupFailed: if case .unmatched = outcome { outcome = decision }
                                case .unmatched: break
                                }
                            } catch is CancellationError { throw CancellationError() }
                            catch URLError.cancelled { throw CancellationError() }
                            catch CoverDownloadError.cancelled { throw CancellationError() }
                            catch DeezerCoverService.Failure.ambiguous { outcome = .ambiguous }
                            catch CoverArtArchiveService.ArchiveError.ambiguous { outcome = .ambiguous }
                            catch {
                                try Task.checkCancellation()
                                if case .unmatched = outcome { outcome = .lookupFailed }
                            }
                        }
                        return outcome
                    }
                }
                var matches = [CoverCandidate]()
                for try await outcome in group {
                    try Task.checkCancellation()
                    switch outcome {
                    case .matched(let candidate):
                        matches.append(candidate)
                        if candidate.source == .coverArtArchive && release != nil {
                            group.cancelAll()
                            return [candidate]
                        }
                        if (candidate.meetsAutomaticTarget || lastRound) && !record.isEmpty && !directRelease {
                            group.cancelAll()
                            return matches
                        }
                    case .ambiguous: ambiguous = true
                    case .lookupFailed: failed = true
                    case .unmatched: break
                    }
                }
                return matches
            }
            try Task.checkCancellation()
            if let best = CoverCandidateSorter.bestAutomaticCandidate(from: candidates) {
                if record.isEmpty && candidates.contains(where: { $0.id != best.id && ($0.imageData != best.imageData || !CoverEdition.matches(best.matchedAlbum, $0.matchedAlbum)) }) {
                    return .ambiguous
                }
                return .matched(best)
            }
            if directRelease && (failed || ambiguous || !hasAlbum) { break }
        }
        return ambiguous ? .ambiguous : failed ? .lookupFailed : .unmatched
    }

    private static func qualify(_ images: [CoverCandidate], original: MissingQuery, album: MissingQuery,
                                release: UUID?) -> MissingCoverLookupOutcome {
        let usable = images.filter { image in
            guard ArtworkDataNormalizer.originalData(from: image.imageData) != nil,
                  !QQMusicCoverService.isPlaceholderArtistArtwork(image.imageData),
                  let source = CGImageSourceCreateWithData(image.imageData as CFData, nil),
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return false }
            return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
        }
        guard !usable.isEmpty else { return images.isEmpty ? .unmatched : .lookupFailed }
        let qualified = usable.filter { image in
            guard image.source != .sacad, image.confidence >= CoverLookupConfiguration.automaticCoverConfidenceThreshold else { return false }
            if image.source == .coverArtArchive, let release { return image.sourceItemId.flatMap(UUID.init(uuidString:)) == release }
            let recording = image.matchedTitle?.isEmpty == false
            if recording {
                guard CoverEdition.matches(original.title, image.matchedTitle),
                      ManualMusicSearch.exact(original.artist, image.matchedArtist) else { return false }
            }
            if original.album.isEmpty {
                // Recording adapters check provider duration before assigning an acceptable score.
                return recording && original.duration != nil && image.sourceItemId?.isEmpty == false
                    && !LibraryNormalization.searchSeedAlbum(image.matchedAlbum ?? "").isEmpty
            }
            return CoverEdition.matches(album.album, image.matchedAlbum)
                && ManualMusicSearch.exact(album.artist, image.matchedArtist)
        }
        guard let best = CoverCandidateSorter.bestAutomaticCandidate(from: qualified) else { return .ambiguous }
        if original.album.isEmpty && qualified.contains(where: { $0.id != best.id && $0.imageData != best.imageData }) { return .ambiguous }
        return .matched(best)
    }
}
