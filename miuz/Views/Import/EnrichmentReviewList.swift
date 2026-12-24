import PopupKit
import SwiftUI

extension ImportEnrichmentPart {
    var reviewLabel: String {
        self == .cover ? String(localized: "review.cover", defaultValue: "歌曲封面") : label
    }
}

private extension EnrichmentFindingReason {
    var reviewLabel: String {
        switch self {
        case .unmatched: String(localized: "review.unmatched", defaultValue: "未匹配")
        case .ambiguous: String(localized: "review.ambiguous", defaultValue: "匹配不确定")
        case .lookupFailed: String(localized: "review.lookup_failed", defaultValue: "查询失败")
        case .saveFailed: String(localized: "review.save_failed", defaultValue: "保存失败")
        case .unknown: String(localized: "review.unknown", defaultValue: "原因未知")
        }
    }
}

struct EnrichmentReviewList: View {
    let rows: [EnrichmentReviewRow]
    @Binding var selection: Set<UUID>
    @EnvironmentObject private var theme: ThemeStore

    var body: some View {
        if rows.isEmpty {
            Text("review.empty")
                .foregroundStyle(theme.appForegroundPalette.secondaryColor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: AppPopupStyle().rowSpacing) {
                    ForEach(rows) { row in
                        let checked = selection.contains(row.id)
                        Button {
                            if checked { selection.remove(row.id) } else { selection.insert(row.id) }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(checked ? theme.accentColor : theme.appForegroundPalette.secondaryColor)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(row.title.isEmpty ? String(localized: "review.untitled") : row.title)
                                        .font(.callout.weight(.medium))
                                    Text(row.artist)
                                        .foregroundStyle(theme.appForegroundPalette.secondaryColor)
                                }
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                VStack(alignment: .trailing, spacing: 4) {
                                    ForEach(ImportEnrichmentPart.allCases, id: \.self) { part in
                                        if let reason = row.findings[part] {
                                            HStack {
                                                Text(part.reviewLabel)
                                                Text(reason.reviewLabel)
                                                    .foregroundStyle(theme.appForegroundPalette.secondaryColor)
                                            }
                                        }
                                    }
                                }
                                .fixedSize()
                            }
                            .font(.caption)
                            .foregroundStyle(theme.appForegroundPalette.primaryColor)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(checked ? .isSelected : [])
                        .padding(12)
                        .appPopupContentBackground(cornerRadius: 12, tint: checked ? theme.accentColor : nil)
                    }
                }
            }
        }
    }

}
