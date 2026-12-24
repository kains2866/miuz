import Foundation
import ImageIO

actor DeezerCoverService {
    enum Failure: Error { case rateLimited, invalidResponse, ambiguous }
    typealias Download = @Sendable (URL, Int) async throws -> Data
    private static let shared = DeezerCoverService(download: fetch)
    private let download: Download
    private struct Pending {
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<[CoverCandidate], Error>]
    }
    private var pending: [Query.Key: Pending] = [:]
    private struct Throttle: Error { let seconds: TimeInterval }
    private struct CachedAlbum {
        let image: CoverCandidate
        let expires: ContinuousClock.Instant
    }
    private var recentAlbums: [Query.Key: CachedAlbum] = [:]
    private var nextRequest = ContinuousClock.now
    private var cooldown = ContinuousClock.now

    init(download: @escaping Download) {
        self.download = download
    }

    nonisolated static func search(
        artist: String, album: String, title: String?, duration: Double?
    ) async throws -> [CoverCandidate] {
        try await shared.lookup(artist: artist, album: album, title: title, duration: duration)
    }

    func lookup(artist: String, album: String, title: String?, duration: Double?) async throws -> [CoverCandidate] {
        try Task.checkCancellation()
        guard let query = Query(artist: artist, album: album, title: title, duration: duration) else { return [] }
        let token = UUID()
        let key = query.key
        if let cached = recentAlbums[key], cached.expires > .now { return [cached.image] }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if pending[key] != nil {
                    pending[key]?.waiters[token] = continuation
                    return
                }
                let task = Task {
                    let result: Result<[CoverCandidate], Error>
                    do {
                        result = .success(try await withCoverLookupTimeout(8) { try await self.resolve(query) })
                    } catch { result = .failure(error) }
                    guard !Task.isCancelled, let entry = pending.removeValue(forKey: key) else { return }
                    if query.trackDuration == nil, case .success(let images) = result, let image = images.first {
                        remember(image, for: key)
                    }
                    for waiter in entry.waiters.values { waiter.resume(with: result) }
                }
                pending[key] = Pending(task: task, waiters: [token: continuation])
            }
        } onCancel: { Task { await self.cancel(key, token: token) } }
    }

    private func cancel(_ key: Query.Key, token: UUID) {
        pending[key]?.waiters.removeValue(forKey: token)?.resume(throwing: CancellationError())
        if pending[key]?.waiters.isEmpty == true { pending.removeValue(forKey: key)?.task.cancel() }
    }

    // Preserve punctuation and version qualifiers. Tracks on a known album share one request.
    nonisolated struct Query: Sendable {
        struct Key: Hashable {
            let artist: String
            let name: String
            let duration: Double?
        }

        let artist: String
        let name: String
        let trackDuration: Double?
        var key: Key { Key(artist: artist.lowercased(), name: name.lowercased(), duration: trackDuration) }

        init?(artist: String, album: String, title: String?, duration: Double?) {
            self.artist = LibraryTextNormalization.collapsedWhitespace(LibraryNormalization.searchSeedArtist(artist))
            guard !self.artist.isEmpty else { return nil }
            let album = LibraryNormalization.searchSeedAlbum(album)
            if !album.isEmpty {
                name = LibraryTextNormalization.collapsedWhitespace(album)
                trackDuration = nil
            } else {
                name = LibraryTextNormalization.collapsedWhitespace(title)
                guard !name.isEmpty, name != LibraryNormalization.unknownTitle,
                      let duration, duration.isFinite, duration > 0 else { return nil }
                trackDuration = duration
            }
        }

        var url: URL {
            let path = trackDuration == nil ? "album" : "track"
            return URL(string: "https://api.deezer.com/search/\(path)")!.appending(queryItems: [
                URLQueryItem(name: "q", value: "\(artist) \(name)"), URLQueryItem(name: "limit", value: "25")
            ])
        }

        func matches(_ row: Row) -> Bool {
            let title = row.qualifiedTitle
            guard LibraryTextNormalization.collapsedWhitespace(row.artist?.name).lowercased() == key.artist,
                  CoverEdition.matches(title, key.name) else { return false }
            guard let trackDuration else { return row.album == nil }
            guard let seconds = row.duration, seconds > 0, let album = row.album,
                  !LibraryNormalization.isUnknownAlbum(album.title) else { return false }
            return abs(trackDuration - seconds) <= 2
        }
    }

    nonisolated struct Row: Decodable {
        struct Artist: Decodable { let name: String }
        let artist: Artist?
        let title: String?
        let title_version: String?
        let duration: Double?
        let album: Album?
        let id: Int?
        let cover_xl: String?
        let cover_big: String?

        var qualifiedTitle: String {
            let name = LibraryTextNormalization.collapsedWhitespace(title)
            let version = LibraryTextNormalization.collapsedWhitespace(title_version)
            guard !version.isEmpty, !name.lowercased().hasSuffix(version.lowercased()) else { return name }
            return "\(name) \(version)"
        }

        var release: Album {
            album ?? Album(id: id, title: title, cover_xl: cover_xl, cover_big: cover_big)
        }
    }

    nonisolated struct Album: Decodable {
        let id: Int?
        let title: String?
        let cover_xl: String?
        let cover_big: String?

        var artwork: URL? {
            guard let raw = cover_xl ?? cover_big, let url = URL(string: raw),
                  url.scheme == "https", url.host == "cdn-images.dzcdn.net",
                  url.port == nil, url.user == nil, url.password == nil,
                  url.standardized.path.hasPrefix("/images/cover/"), url.pathExtension == "jpg"
            else { return nil }
            return url
        }
    }

    private nonisolated struct Response: Decodable {
        struct APIError: Decodable { let code: Int }
        let error: APIError?
        let data: [Row]?
    }

    private func remember(_ image: CoverCandidate, for key: Query.Key) {
        recentAlbums = recentAlbums.filter { $0.value.expires > .now }
        var size = recentAlbums.values.reduce(image.imageData.count) { $0 + $1.image.imageData.count }
        while recentAlbums.count >= 24 || size > 12_000_000 {
            guard let oldest = recentAlbums.min(by: { $0.value.expires < $1.value.expires }) else { return }
            size -= oldest.value.image.imageData.count
            recentAlbums[oldest.key] = nil
        }
        recentAlbums[key] = CachedAlbum(image: image, expires: .now + .seconds(60))
    }

    private func resolve(_ query: Query) async throws -> [CoverCandidate] {
        for attempt in 0...1 {
            try Task.checkCancellation()
            let earliest = max(nextRequest, cooldown)
            guard earliest <= .now + .seconds(5) else { throw Failure.rateLimited }
            while ContinuousClock.now < max(nextRequest, cooldown) {
                guard cooldown <= .now + .seconds(5) else { throw Failure.rateLimited }
                try await Task.sleep(until: max(nextRequest, cooldown), clock: .continuous)
            }
            try Task.checkCancellation()
            nextRequest = .now + .milliseconds(250)
            do { return try await searchOnce(query) }
            catch let limit as Throttle {
                let delay = max(limit.seconds, attempt == 0 ? 1 : 10)
                cooldown = max(cooldown, .now + .seconds(min(delay, 86_400)))
            }
        }
        throw Failure.rateLimited
    }

    private func searchOnce(_ query: Query) async throws -> [CoverCandidate] {
        let data = try await download(query.url, 512_000)
        let response = try JSONDecoder().decode(Response.self, from: data)
        if response.error?.code == 4 { throw Throttle(seconds: 1.5) }
        guard response.error == nil, let rows = response.data else { throw Failure.invalidResponse }
        let matches = rows.filter(query.matches)
        guard let row = matches.first, let id = row.release.id, id > 0 else { return [] }
        guard matches.allSatisfy({ $0.release.id == id }) else { throw Failure.ambiguous }
        guard let url = row.release.artwork else { return [] }
        try Task.checkCancellation()
        let image = try await download(url, 5_000_000)
        let candidate = CoverCandidate(imageData: image, source: .deezer, sourceItemId: String(id),
            matchedTitle: query.trackDuration == nil ? nil : row.qualifiedTitle, matchedArtist: row.artist?.name,
            matchedAlbum: row.release.title, imageURL: url.absoluteString)
        guard candidate.squarePixelSize > 0, candidate.resolution <= 4096,
              let source = CGImageSourceCreateWithData(image as CFData, nil),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { throw CoverDownloadError.invalidImageData }
        return [candidate]
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 6
        return URLSession(configuration: config)
    }()

    nonisolated static func validate(_ http: HTTPURLResponse) throws {
        if http.statusCode == 429 {
            throw Throttle(seconds: CoverArtArchiveService.retryDelay(http.value(forHTTPHeaderField: "Retry-After")))
        }
        guard http.statusCode == 200 else { throw Failure.invalidResponse }
    }

    private nonisolated static func fetch(_ url: URL, limit: Int) async throws -> Data {
        let request = URLRequest(url: url, timeoutInterval: 5)
        let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects())
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        try validate(http)
        guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }

    private nonisolated final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
