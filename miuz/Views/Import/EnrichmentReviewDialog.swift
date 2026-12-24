import PopupKit
import SwiftUI

struct EnrichmentReviewDialog: View {
    let service: ImportEnrichmentService
    let reportID: UUID
    let onEdit: ([Track]) -> Void
    let onClose: () -> Void

    @EnvironmentObject private var theme: ThemeStore
    @State private var filter = EnrichmentReviewFilter()
    @State private var selection: Set<UUID> = []
    @State private var editIDs: Set<UUID>?
    @State private var retryID: UUID?
    @State private var errorMessage: String?

    private var rows: [EnrichmentReviewRow] { service.reviewRows(reportID: reportID) }

    var body: some View {
        let source = rows
        let visible = filter.visible(source)
        let visibleIDs = Set(visible.map(\.id))
        let selected = selection.intersection(visibleIDs)
        let busy = service.selectedCompletion?.isRunning == true || editIDs != nil
        SettingsTaskDialog(
            title: String(localized: "review.title", defaultValue: "复核剩余歌曲"),
            subtitle: String(localized: "review.count", defaultValue: "共 \(visible.count) 首，已选 \(selected.count) 首"),
            systemImage: "checklist", iconColor: theme.accentColor, rendersSurface: false, onClose: onClose
        ) {
            VStack(spacing: 12) {
                HStack {
                    TextField("review.search", text: $filter.query)
                    Picker("review.part", selection: $filter.part) {
                        Text("review.all").tag(nil as ImportEnrichmentPart?)
                        ForEach(ImportEnrichmentPart.allCases, id: \.self) { part in
                            Text(part.reviewLabel).tag(Optional(part))
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button(selected == visibleIDs ? String(localized: "review.deselect") : String(localized: "review.select")) {
                        selection = selected == visibleIDs ? [] : visibleIDs
                    }
                    .buttonStyle(.borderless)
                    .disabled(visible.isEmpty)
                }
                .disabled(editIDs != nil)
                if let errorMessage { Text(errorMessage).font(.callout) }
                if let retryID, let retry = service.selectedCompletion, retry.id == retryID, retry.isCancelled {
                    Text("review.cancelled").font(.callout)
                }
                if source.isEmpty {
                    Text("review.resolved").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    EnrichmentReviewList(rows: visible, selection: $selection)
                        .disabled(editIDs != nil)
                }
            }
        } footer: {
            SettingsTaskDialogButton(String(localized: "review.close"), kind: .secondary, action: onClose)
            if let retryID, let retry = service.selectedCompletion, retry.id == retryID, retry.isRunning {
                ProgressView(value: Double(retry.completedCount), total: Double(max(1, retry.totalCount)))
                    .frame(width: 100)
                SettingsTaskDialogButton(String(localized: "review.stop"), kind: .secondary) {
                    service.cancelSelectedCompletion(id: retryID)
                }
            } else {
                SettingsTaskDialogButton(String(localized: "review.edit"), kind: .secondary, disabled: busy || selected.isEmpty) {
                    errorMessage = nil
                    editIDs = selected
                }
                SettingsTaskDialogButton(
                    String(localized: "review.retry"), kind: .primary,
                    disabled: busy || !visible.contains { selected.contains($0.id) && $0.findings[.cover] != nil }
                ) {
                    let ids = filter.retryIDs(in: rows, selection: selected)
                    guard !ids.isEmpty, service.selectedCompletion?.isRunning != true else { return }
                    retryID = service.retryMissingCovers(reportID: reportID, trackIDs: ids)
                    errorMessage = retryID == nil ? String(localized: "review.retry_failed") : nil
                }
            }
        }
        .onChange(of: visibleIDs) { _, ids in selection.formIntersection(ids) }
        .task(id: reportID) { await service.refreshReviewCovers(reportID: reportID) }
        .task(id: editIDs) {
            guard let editIDs else { return }
            let ids = editIDs.intersection(rows.map(\.id))
            let tracks = await service.tracksForSelectedCompletionReview(trackIDs: ids)
            guard !Task.isCancelled else { return }
            self.editIDs = nil
            let current = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let remaining = rows.compactMap { current[$0.id] }
            if remaining.isEmpty {
                errorMessage = String(localized: "review.unavailable")
            } else {
                onEdit(remaining)
            }
        }
        .onDisappear {
            if let retryID { service.cancelSelectedCompletion(id: retryID) }
        }
    }
}
