import SwiftUI

struct SearchAndSortBar: View {
    @ObservedObject var settings: SettingsStore
    @Binding var text: String
    @Binding var newestFirst: Bool
    @Binding var finishedLimit: ContentViewModel.FinishedCardsLimit
    let highlightSearchPlaceholder: Bool
    let highlightSortArrow: Bool
    let highlightFilterLimit: Bool
    @Environment(\.responsiveTypeScale) private var responsiveTypeScale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .footnote) private var filterFontSize: CGFloat = 12
    @ScaledMetric(relativeTo: .headline) private var sortIconSize: CGFloat = 17
    @ScaledMetric(relativeTo: .body) private var controlSize: CGFloat = 40
    @ScaledMetric(relativeTo: .body) private var bodyFontSize: CGFloat = 17

    private var dimension: CGFloat { max(44, min(76, controlSize * responsiveTypeScale)) }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .trailing, spacing: 10) {
                    searchField
                    controls
                }
            } else {
                HStack(spacing: 10) {
                    searchField
                    controls
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: bodyFontSize * responsiveTypeScale))
                .foregroundStyle(Color.brandAccent)
            TextField("", text: $text,
                prompt: Text(L10n.string("search.placeholder", language: settings.language))
                    .foregroundStyle(Color.brandAccent))
                .textFieldStyle(.plain)
                .font(.system(size: bodyFontSize * responsiveTypeScale))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(Color.brandAccent)
                .tint(Color.brandAccent)
                .accessibilityLabel(L10n.string("search.placeholder", language: settings.language))
                .privacySensitive()
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: bodyFontSize * responsiveTypeScale))
                        .foregroundStyle(Color.brandAccent)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("search.clear", language: settings.language))
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: dimension)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(highlightSearchPlaceholder ? Color.orange.opacity(0.26) : .secondary.opacity(0.10)))
        .animation(.easeInOut(duration: 0.25), value: highlightSearchPlaceholder)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            if highlightFilterLimit { highlightArrow }
            Button { finishedLimit = finishedLimit.next() } label: {
                Text(finishedLimit.displayText(language: settings.language))
                    .font(.system(size: filterFontSize * responsiveTypeScale, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(Color.brandAccent)
                    .frame(width: dimension, height: dimension)
                    .background(highlightFilterLimit ? Color.orange.opacity(0.26) : .secondary.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.string("filters.show.last", language: settings.language,
                                           finishedLimit.displayText(language: settings.language)))
            if highlightSortArrow { highlightArrow }
            Button { newestFirst.toggle() } label: {
                Image(systemName: newestFirst ? "arrow.down" : "arrow.up")
                    .font(.system(size: sortIconSize * responsiveTypeScale, weight: .bold))
                    .foregroundStyle(Color.brandAccent)
                    .frame(width: dimension, height: dimension)
                    .background(highlightSortArrow ? Color.orange.opacity(0.26) : .secondary.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.string(newestFirst ? "filters.sort.newest.first" : "filters.sort.oldest.first",
                                           language: settings.language))
        }
    }

    private var highlightArrow: some View {
        Image(systemName: "arrow.right")
            .font(.system(size: 17, weight: .bold))
            .foregroundStyle(Color.brandAccent)
            .transition(.opacity)
    }
}
