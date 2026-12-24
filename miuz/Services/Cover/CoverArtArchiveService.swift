//
//  CoverArtArchiveService.swift
//  miuz
//
//  Free, keyless Cover Art Archive lookup backed by MusicBrainz release IDs.
//

import Foundation

nonisolated enum CoverArtArchiveService {
    private static let userAgent = "miuz/1.0 (https://github.com/kains2866/miuz)"
    private static let maxImageBytes = 12_000_000

    static func frontCoverURL(releaseMBID: String, size: Int = 500) -> URL? {
        let trimmed = releaseMBID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard UUID(uuidString: trimmed) != nil else { return nil }
        let suffix = size > 0 ? "front-\(size)" : "front"
        return URL(string: "https://coverartarchive.org/release/\(trimmed.lowercased())/\(suffix)")
    }

    static func releaseSearchURL(artist: String, album: String) -> URL? {
        let cleanAlbum = album.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanAlbum.isEmpty else { return nil }
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)

        func quoted(_ value: String) -> String {
            "\"\(value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\""
        }

        var terms = ["release:\(quoted(cleanAlbum))"]
        if !cleanArtist.isEmpty, !LibraryNormalization.isUnknownArtist(cleanArtist) {
            terms.append("artist:\(quoted(cleanArtist))")
        }
        var components = URLComponents(string: "https://musicbrainz.org/ws/2/release/")
        components?.queryItems = [
            URLQueryItem(name: "query", value: terms.joined(separator: " AND ")),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "5"),
        ]
        return components?.url
    }

    struct ReleaseSearchMatch: Sendable, Equatable {
        let releaseMBID: String
        let title: String
        let artist: String?
        let score: Int
        let isCompilation: Bool
        var edition: String = ""
        var qualifiedTitle: String { edition.isEmpty ? title : "\(title) (\(edition))" }
    }

    static func parseBestRelease(from data: Data) -> ReleaseSearchMatch? {
        try? releases(from: data).first
    }

    enum ArchiveError: Error { case ambiguous, unavailable }

    private static func releases(from data: Data) throws -> [ReleaseSearchMatch] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let releases = root["releases"] as? [[String: Any]] else {
            throw ArchiveError.unavailable
        }

        let matches: [ReleaseSearchMatch] = releases.compactMap { item in
            guard let id = item["id"] as? String, UUID(uuidString: id) != nil,
                  let title = item["title"] as? String, !title.isEmpty else {
                return nil
            }
            let score = (item["score"] as? Int) ?? Int((item["score"] as? String) ?? "0") ?? 0
            guard score >= 80 else { return nil }
            let releaseGroup = item["release-group"] as? [String: Any]
            let secondary = (releaseGroup?["secondary-types"] as? [String] ?? []).map { $0.lowercased() }
            let isCompilation = secondary.contains("compilation") || secondary.contains("soundtrack")
            let credits = item["artist-credit"] as? [[String: Any]] ?? []
            let artistName = credits.compactMap { $0["name"] as? String }.joined(separator: ", ")
            return ReleaseSearchMatch(
                releaseMBID: id.lowercased(),
                title: title,
                artist: artistName.isEmpty ? nil : artistName,
                score: score,
                isCompilation: isCompilation,
                edition: (item["disambiguation"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        return matches.sorted { lhs, rhs in
            if lhs.isCompilation != rhs.isCompilation { return !lhs.isCompilation }
            return lhs.score > rhs.score
        }
    }

    static func verifiedCovers(artist: String, album: String, releaseMBID: String?, scope: ObjectIdentifier? = nil,
                               fetch: (@Sendable (URL) async throws -> Data?)? = nil) async throws -> [CoverCandidate] {
        try Task.checkCancellation()
        let load = fetch ?? { url in try await requests.data(url, scope: scope, session: .shared) }
        let matches: [ReleaseSearchMatch]
        if let id = releaseMBID.flatMap(UUID.init(uuidString:)) {
            matches = [.init(releaseMBID: id.uuidString.lowercased(), title: album, artist: artist, score: 100, isCompilation: false)]
        } else {
            guard !LibraryNormalization.searchSeedArtist(artist).isEmpty, !LibraryNormalization.searchSeedAlbum(album).isEmpty,
                  let url = releaseSearchURL(artist: artist, album: album), let data = try await load(url) else { return [] }
            let results = try releases(from: data)
            matches = results.filter {
                ManualMusicSearch.exact(album, $0.qualifiedTitle) && ManualMusicSearch.exact(artist, $0.artist)
            }
            if matches.isEmpty && !results.isEmpty { throw ArchiveError.ambiguous }
        }
        var best: CoverCandidate?
        var seen = Set<String>()
        for match in matches where seen.insert(match.releaseMBID).inserted {
            try Task.checkCancellation()
            guard let url = frontCoverURL(releaseMBID: match.releaseMBID), let data = try await load(url) else { continue }
            guard ArtworkDataNormalizer.originalData(from: data) != nil else { throw ArchiveError.unavailable }
            if let best {
                guard best.imageData == data else { throw ArchiveError.ambiguous }
            } else {
                best = CoverCandidate(imageData: data, source: .coverArtArchive, sourceItemId: match.releaseMBID,
                    confidence: min(0.92, Double(match.score) / 100), matchedArtist: match.artist,
                    matchedAlbum: match.qualifiedTitle, imageURL: url.absoluteString)
            }
        }
        try Task.checkCancellation()
        return best.map { [$0] } ?? []
    }

    static func searchCoverCandidate(
        artist: String,
        album: String,
        session: URLSession = .shared
    ) async throws -> CoverCandidate? {
        guard let searchURL = releaseSearchURL(artist: artist, album: album) else { return nil }
        guard let searchData = try await requests.data(searchURL, scope: nil, session: session),
              let match = parseBestRelease(from: searchData),
              let coverURL = frontCoverURL(releaseMBID: match.releaseMBID, size: 500),
              let imageData = try await requests.data(coverURL, scope: nil, session: session) else {
            return nil
        }

        let candidate = CoverCandidate(
            imageData: imageData,
            source: .coverArtArchive,
            sourceItemId: match.releaseMBID,
            confidence: min(0.92, Double(match.score) / 100.0),
            matchedArtist: match.artist,
            matchedAlbum: match.title,
            imageURL: coverURL.absoluteString
        )
        return candidate.resolution > 0 ? candidate : nil
    }

    private static let requests = Requests()

    private actor Requests {
        struct Key: Hashable, Sendable {
            let url: URL
            let scope: ObjectIdentifier
        }
        struct Pending {
            let task: Task<Void, Never>
            var waiters: [UUID: CheckedContinuation<Data?, Error>]
        }
        private var pending: [Key: Pending] = [:]

        func data(_ url: URL, scope: ObjectIdentifier?, session: URLSession) async throws -> Data? {
            try Task.checkCancellation()
            let key = Key(url: url, scope: scope ?? ObjectIdentifier(session))
            let id = UUID()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    if pending[key] != nil {
                        pending[key]?.waiters[id] = continuation
                    } else if pending.count >= 12 {
                        continuation.resume(throwing: ArchiveError.unavailable)
                    } else {
                        let task = Task {
                            let result: Result<Data?, Error>
                            do { result = .success(try await download(url, session: session)) }
                            catch { result = .failure(error) }
                            guard !Task.isCancelled, let entry = pending.removeValue(forKey: key) else { return }
                            for waiter in entry.waiters.values { waiter.resume(with: result) }
                        }
                        pending[key] = Pending(task: task, waiters: [id: continuation])
                    }
                }
            } onCancel: { Task { await self.cancel(key, id: id) } }
        }

        private func cancel(_ key: Key, id: UUID) {
            pending[key]?.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
            if pending[key]?.waiters.isEmpty == true { pending.removeValue(forKey: key)?.task.cancel() }
        }
    }

    private static func download(_ url: URL, session: URLSession) async throws -> Data? {
        let isSearch = url.host == "musicbrainz.org"
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if isSearch { request.setValue("application/json", forHTTPHeaderField: "Accept") }
        let deadline = ContinuousClock.now + .seconds(12)
        for attempt in 0...1 {
            if isSearch { try await waitForMusicBrainz() }
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw ArchiveError.unavailable }
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ArchiveError.unavailable }
            if http.statusCode == 404 && !isSearch { return nil }
            if attempt == 0 && [429, 503].contains(http.statusCode) {
                let delay = retryDelay(http.value(forHTTPHeaderField: "Retry-After"))
                guard delay <= 12, ContinuousClock.now + .seconds(delay) < deadline else { throw ArchiveError.unavailable }
                try await Task.sleep(for: .seconds(delay))
                continue
            }
            guard (200..<300).contains(http.statusCode), !data.isEmpty, data.count <= maxImageBytes else { throw ArchiveError.unavailable }
            return data
        }
        throw ArchiveError.unavailable
    }

    static func retryDelay(_ header: String?) -> TimeInterval {
        guard let header else { return 1.5 }
        if let seconds = Double(header), seconds.isFinite { return max(1, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return max(1, formatter.date(from: header)?.timeIntervalSinceNow ?? 1.5)
    }

    // Share the bundled Python helper's flock and monotonic timestamp. Never
    // hold the lock across suspension or block a cooperative thread on flock.
    private static func waitForMusicBrainz() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("miuz-musicbrainz-\(getuid()).rate").path
        let fd = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ArchiveError.unavailable }
        defer { close(fd) }
        while true {
            try Task.checkCancellation()
            let delay = try claimSlot(fd)
            if delay == 0 { return }
            try await Task.sleep(for: .seconds(delay))
        }
    }

    private static func claimSlot(_ fd: Int32) throws -> Double {
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            guard errno == EWOULDBLOCK else { throw ArchiveError.unavailable }
            return 0.1
        }
        defer { flock(fd, LOCK_UN) }
        var bytes = [UInt8](repeating: 0, count: 64)
        let count = pread(fd, &bytes, bytes.count, 0)
        guard count >= 0 else { throw ArchiveError.unavailable }
        let previous = Double(String(decoding: bytes.prefix(count), as: UTF8.self)) ?? 0
        // CPython time.monotonic() uses mach_absolute_time() on macOS.
        let now = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9
        if previous <= now && now - previous < 1 { return 1 - (now - previous) }
        let stamp = String(now)
        guard ftruncate(fd, 0) == 0, pwrite(fd, stamp, stamp.utf8.count, 0) == stamp.utf8.count else { throw ArchiveError.unavailable }
        return 0
    }
}
