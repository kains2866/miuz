import Foundation

struct EnrichmentReviewFilter {
    var query = ""
    var part: ImportEnrichmentPart?

    func visible(_ rows: [EnrichmentReviewRow]) -> [EnrichmentReviewRow] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.filter { row in
            if let part, row.findings[part] == nil { return false }
            return term.isEmpty || row.title.localizedStandardContains(term) || row.artist.localizedStandardContains(term)
        }
    }

    func retryIDs(in rows: [EnrichmentReviewRow], selection: Set<UUID>) -> Set<UUID> {
        Set(visible(rows).compactMap { selection.contains($0.id) && $0.findings[.cover] != nil ? $0.id : nil })
    }
}
