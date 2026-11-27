//NEW DOC  ContentView.swift
import SwiftUI
import SwiftData

struct ContentView: View {
    private struct SettingsSectionHeightKey: PreferenceKey {
        static var defaultValue: CGFloat = 0

        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
            value = nextValue()
        }
    }
    private struct DayCardBoundsKey: PreferenceKey {
        static var defaultValue: [DayEntry.ID: Anchor<CGRect>] = [:]

        static func reduce(value: inout [DayEntry.ID: Anchor<CGRect>],
                           nextValue: () -> [DayEntry.ID: Anchor<CGRect>]) {
            value.merge(nextValue(), uniquingKeysWith: { _, new in new })
        }
    }
    @Environment(\.modelContext) private var modelContext
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var completionPhases: [DayEntry.ID: DayCardCompletionPhase] = [:]
    @State private var pendingCompletionMoves: Set<DayEntry.ID> = []
    @State private var completionTasks: [DayEntry.ID: Task<Void, Never>] = [:]
    @State private var completionStatistics: JournalStatistics.Snapshot?
    @State private var firstCreatedEntryID: DayEntry.ID?
    @State private var emptyUnfinishedEntryIDs: Set<DayEntry.ID> = []

    @StateObject private var settings = SettingsStore()
    @StateObject private var vm = ContentViewModel()
    @StateObject private var issues = AppIssueCenter.shared
    @State private var isExporting = false
    @StateObject private var notifier = NotificationManager.shared

    @Query(sort: \DayEntry.day, order: .reverse) private var entries: [DayEntry]

    @State private var showSettings: Bool = false
    @State private var showSecretMenu: Bool = false
    @State private var hasAppeared: Bool = false
    @State private var midnightTask: Task<Void, Never>?
    @State private var showExportOptions: Bool = false
    @State private var exportingFormat: ExportFormat? = nil
    @State private var shareSheetItem: ShareSheetItem?
    @State private var settingsScrollTask: Task<Void, Never>?
    @State private var infoCardScrollTask: Task<Void, Never>?
    @State private var scrollToTopTrigger = 0
    @State private var scrollToFooterTrigger = 0
    @State private var suppressSettingsAutoScroll = false
    @State private var pendingSettingsInfoRequest: SettingsView.SettingsInfo?
    @State private var settingsInfoTask: Task<Void, Never>?
    @State private var pendingInfoCardScroll = false
    @State private var settingsToggleLocked = false
    @State private var dismissedEmptyLimitNotice = false
    @State private var showsReturnToMainMenuOnly = false
    @State private var highlightLockIcons = false
    @State private var highlightSearchPlaceholder = false
    @State private var highlightSortArrow = false
    @State private var highlightFilterLimit = false
    @State private var highlightScrollToTop = false
    @State private var highlightFooterLinks = false
    @State private var highlightAllInfoCardLinks = false
    @State private var requestedSettingsInfo: SettingsView.SettingsInfo?
    @State private var settingsSectionHeight: CGFloat = 0
    @AppStorage("hasSeenAccessScreen") private var hasSeenAccessScreen: Bool = false
    @AppStorage("hasDismissedInfoCard") private var hasDismissedInfoCard: Bool = false
    @AppStorage("seeYouTomorrowIndexEnglish") private var seeYouTomorrowIndexEnglish: Int = 0
    @AppStorage("seeYouTomorrowIndexDutch") private var seeYouTomorrowIndexDutch: Int = 0
    @State private var seeYouTomorrowMessageKey: String = "cards.see.you.tomorrow.1"
    @State private var lastUnfinishedCount: Int = -1

    @Environment(\.scenePhase) private var scenePhase

    @ScaledMetric(relativeTo: .headline) private var settingsGearSize: CGFloat = 18
    @ScaledMetric(relativeTo: .headline) private var headlineFontSize: CGFloat = 17
    @ScaledMetric(relativeTo: .footnote) private var footnoteFontSize: CGFloat = 13
    @ScaledMetric(relativeTo: .title3) private var title3FontSize: CGFloat = 20

    private static let numericDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "dd-MM-yyyy"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    private var mainBackground: Color {
        colorScheme == .dark ? Color.brandSecondarySurface : Color.brandBackground
    }

    private var settingsCardOuterBackground: Color {
        colorScheme == .dark ? Color.brandBackground : Color(.systemGray6)
    }

    private var settingsCardInnerBackground: Color {
        colorScheme == .dark ? Color.brandSurface : Color(.systemBackground)
    }

    private var smoothCardTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.985, anchor: .top)),
            removal: .opacity
        )
    }

    private var newCardTransition: AnyTransition {
        if reduceMotion { return .identity }
        return .asymmetric(
            insertion: DayCardAnimation.insertion,
            removal: .opacity
        )
    }

    private func requiredCount(for entry: DayEntry) -> Int {
        if entry.isLocked { return entry.itemCount }
        if entry.normalizedDayIdentifier == DayIdentity.todayIdentifier() { return settings.dailyItemCount }
        return min(entry.itemCount, settings.dailyItemCount)
    }

    private func isFinishedEntry(_ entry: DayEntry) -> Bool {
        // Save immediately, but keep the card in place for its brief confirmation.
        !pendingCompletionMoves.contains(entry.id) && (entry.isLocked || entry.wasCompleted)
    }

    private func isEntryEmptyForLimit(_ entry: DayEntry) -> Bool {
        guard !entry.isLocked, !entry.wasCompleted, entry.score == nil else { return false }
        return entry.items.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var unfinished: [DayEntry] {
        entries.filter { !isFinishedEntry($0) }
    }

    private var finished: [DayEntry] {
        let base = entries.filter { isFinishedEntry($0) }
        // @Query already returns newest first. Re-sorting the whole history
        // here added thousands of model-property reads during view updates.
        let limited = vm.finishedLimit == .all ? base : Array(base.prefix(vm.finishedLimit.rawValue))
        let sorted = vm.newestFirst ? limited : Array(limited.reversed())
        let normalizedQuery = vm.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedQuery.isEmpty else { return sorted }
        return sorted.filter { entry in
            entryMatchesSearch(entry, normalizedQuery: normalizedQuery)
        }
    }

    private var exportEntries: [DayEntry] {
        let sorted = entries.sorted { lhs, rhs in
            vm.newestFirst ? (lhs.day > rhs.day) : (lhs.day < rhs.day)
        }

        switch vm.finishedLimit {
        case .all:
            return sorted
        default:
            return Array(sorted.prefix(vm.finishedLimit.rawValue))
        }
    }

    private func entryMatchesSearch(_ entry: DayEntry, normalizedQuery: String) -> Bool {
        guard !normalizedQuery.isEmpty else { return true }

        let searchSnapshot = vm.searchSnapshot(for: entry) ?? DayEntrySnapshot(from: entry)
        if searchSnapshot.items.joined(separator: " ")
            .range(of: normalizedQuery, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
            return true
        }

        let dayString = DateFormatting.formattedDayString(searchSnapshot.day, language: settings.language)
        if dayString.range(of: normalizedQuery, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
            return true
        }

        let numericDate = ContentView.numericDateFormatter.string(from: searchSnapshot.day)
        if numericDate.range(of: normalizedQuery, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
            return true
        }

        if settings.moonEnabled {
            let phase = MoonPhase.phase(on: searchSnapshot.day, timeZone: settings.timeZone)
            let phaseName = phase.localizedName(language: settings.language)
            if phaseName.range(of: normalizedQuery, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
                return true
            }
        }

        if settings.holidaysEnabled {
            let holidayNames = HolidayProvider.holidayNames(on: searchSnapshot.day, language: settings.language)
            if holidayNames.contains(where: { name in
                name.range(of: normalizedQuery, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            }) {
                return true
            }
        }

        if settings.scoreEnabled,
           let score = searchSnapshot.score,
           let queryScore = Int(normalizedQuery.trimmingCharacters(in: .whitespacesAndNewlines)),
           (1...10).contains(queryScore),
           score == queryScore {
            return true
        }

        return false
    }

    private var shouldShowInfoCard: Bool {
        !hasDismissedInfoCard
    }

    private var infoCardEntries: [String] {
        let localizedCount = localizedCountText(settings.dailyItemCount)
        let displayOrder = [7] + Array(1...6) + Array(8...10)

        return displayOrder
            .map { index in
                let key = "info.card.entry.\(index)"
                if index == 1 {
                    return L10n.string(key, language: settings.language, localizedCount)
                }
                if index == 4 {
                    return infoCardEntryFour
                }
                return L10n.string(key, language: settings.language)
            }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var infoCardEntryFour: String {
        let entryKey: String
        switch (vm.newestFirst, vm.finishedLimit) {
        case (true, .all):
            entryKey = "info.card.entry.4a"
        case (false, .all):
            entryKey = "info.card.entry.4b"
        case (true, _):
            entryKey = "info.card.entry.4c"
        case (false, _):
            entryKey = "info.card.entry.4d"
        }

        switch vm.finishedLimit {
        case .all:
            return L10n.string(entryKey, language: settings.language)
        default:
            let localizedDays = localizedCountText(vm.finishedLimit.rawValue)
            return L10n.string(entryKey,
                               language: settings.language,
                               localizedDays)
        }
    }

    private var dailyTitle: String {
        let count = settings.dailyItemCount
        return L10n.string("title.daily", language: settings.language, count)
    }

    private var lifeTitle: String {
        let word = numberWord(for: settings.dailyItemCount)
        return L10n.string("title.happy", language: settings.language, word)
    }

    private let settingsTopID = "settingsTop"
    private let footerLinksID = "footerLinks"
    private let infoCardID = "infoCard"
    private let infoCardDismissAnimation = Animation.spring(response: 0.35, dampingFraction: 1.0, blendDuration: 0.1)
    private let settingsScrollDuration: Double = 0.48
    private let scrollToTopDuration: Double = 0.2
    private let scrollToFooterDuration: Double = 0.6
    private let settingsOpenAnimationDuration: Double = 0.45
    private let highlightPulseDuration: Double = 0.5
    private let seeYouTomorrowMessageCount = 20

    private var reviewURL: URL {
        URL(string: "https://apps.apple.com/app/id6757990326?action=write-review")!
    }

    private var shareURL: URL {
        URL(string: "https://apps.apple.com/app/id6757990326")!
    }

    private var feedbackURL: URL {
        URL(string: "mailto:info@hakketjak.com")!
    }

    private func seeYouTomorrowIndex(for language: AppLanguage) -> Int {
        switch language {
        case .english:
            return seeYouTomorrowIndexEnglish
        case .dutch:
            return seeYouTomorrowIndexDutch
        default:
            return seeYouTomorrowIndexEnglish
        }
    }

    private func setSeeYouTomorrowIndex(_ index: Int, for language: AppLanguage) {
        switch language {
        case .english:
            seeYouTomorrowIndexEnglish = index
        case .dutch:
            seeYouTomorrowIndexDutch = index
        default:
            seeYouTomorrowIndexEnglish = index
        }
    }

    private func showNextSeeYouTomorrowMessage() {
        let language = settings.language
        var index = seeYouTomorrowIndex(for: language)
        if index < 0 || index >= seeYouTomorrowMessageCount {
            index = 0
        }

        let messageNumber = index + 1
        seeYouTomorrowMessageKey = "cards.see.you.tomorrow.\(messageNumber)"

        let nextIndex = (index + 1) % seeYouTomorrowMessageCount
        setSeeYouTomorrowIndex(nextIndex, for: language)
    }

    private var footerLinks: some View {
        VStack(spacing: 16) {
            HStack(spacing: 4) {
                Link(destination: reviewURL) {
                    Text(L10n.string("footer.review", language: settings.language))
                        .padding(.vertical, 10)
                }
                .buttonStyle(.plain)

                Text(" | ")

                Link(destination: shareURL) {
                    Text(L10n.string("footer.share", language: settings.language))
                        .padding(.vertical, 10)
                }
                .buttonStyle(.plain)

                Text(" | ")

                Link(destination: feedbackURL) {
                    Text(L10n.string("footer.feedback", language: settings.language))
                        .padding(.vertical, 10)
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
            .multilineTextAlignment(.center)
        }
        .font(.system(size: footnoteFontSize, weight: .semibold))
        .foregroundStyle(highlightFooterLinks ? .orange : Color.brandAccent)
        .animation(.easeInOut(duration: 0.25), value: highlightFooterLinks)
        .id(footerLinksID)
    }

    private func emptyLimitNotice(scale: CGFloat) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                dismissedEmptyLimitNotice = true
            }
        } label: {
            Text(L10n.string("cards.empty.limit.notice", language: settings.language))
                .font(.system(size: footnoteFontSize * scale, weight: .semibold))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(.secondary.opacity(0.10))
                )
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
        .transition(.opacity.combined(with: .move(edge: .top)))
        .accessibilityLabel(L10n.string("cards.empty.limit.notice", language: settings.language))
    }

    private func filterActiveNotice(scale: CGFloat, limit: ContentViewModel.FinishedCardsLimit) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                vm.finishedLimit = .all
            }
        } label: {
            Text(L10n.string("filters.active.notice", language: settings.language, limit.rawValue))
                .font(.system(size: footnoteFontSize * scale, weight: .semibold))
                .foregroundStyle(Color.brandAccent)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(.secondary.opacity(0.10))
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.string("filters.active.notice", language: settings.language, limit.rawValue))
    }

    private func exportFilterNoticeText() -> String {
        let orderKey = vm.newestFirst
            ? "export.filter.notice.order.newest"
            : "export.filter.notice.order.oldest"
        let orderText = L10n.string(orderKey, language: settings.language)
        let limitText: String
        if vm.finishedLimit == .all {
            limitText = L10n.string("export.filter.notice.limit.all", language: settings.language)
        } else {
            limitText = L10n.string("export.filter.notice.limit.maximum",
                                    language: settings.language,
                                    vm.finishedLimit.rawValue)
        }
        return L10n.string("export.filter.notice", language: settings.language, orderText, limitText)
    }

    private func handleExportFilterNoticeTap() {
        withAnimation(.easeInOut(duration: 0.2)) {
            if vm.finishedLimit != .all {
                vm.finishedLimit = .all
            } else {
                vm.newestFirst.toggle()
            }
        }
    }

    private func numberWord(for count: Int) -> String {
        switch count {
        case 1: return L10n.string("number.one", language: settings.language)
        case 2: return L10n.string("number.two", language: settings.language)
        case 3: return L10n.string("number.three", language: settings.language)
        case 4: return L10n.string("number.four", language: settings.language)
        case 5: return L10n.string("number.five", language: settings.language)
        case 6: return L10n.string("number.six", language: settings.language)
        case 7: return L10n.string("number.seven", language: settings.language)
        case 8: return L10n.string("number.eight", language: settings.language)
        case 9: return L10n.string("number.nine", language: settings.language)
        case 10: return L10n.string("number.ten", language: settings.language)
        default: return "\(count)"
        }
    }

    private func localizedCountText(_ count: Int) -> String {
        let formatter = NumberFormatter()
        let localeIdentifier = settings.language.localeIdentifier
        formatter.locale = Locale(identifier: localeIdentifier)
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter.string(from: NSNumber(value: count)) ?? "\(count)"
    }

    private func headerView(
        scale: CGFloat,
        isTabletLayout: Bool,
        horizontalContentPadding: CGFloat
    ) -> some View {
        let actionSize: CGFloat = isTabletLayout ? 64 : 44
        let actionIconSize: CGFloat = isTabletLayout ? 28 : 19
        // Match the optical centers of the visible glyphs. The numbered text is
        // leading-aligned inside a wider frame, while the open-lock glyph carries
        // slightly more visual weight on its trailing side.
        let cardContentPadding = ResponsiveTypeScale.cardContentPadding(for: scale)
        let numberedColumnCenterInset = cardContentPadding + (15 * scale)
        let lockControlCenterInset = cardContentPadding + (14.25 * scale)
        let leadingActionPadding = horizontalContentPadding
            + numberedColumnCenterInset
            - (actionSize / 2)
        let trailingActionPadding = horizontalContentPadding
            + lockControlCenterInset
            - (actionSize / 2)

        return ZStack {
            HStack {
                Button {
                    handleSettingsToggle()
                } label: {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: actionIconSize, weight: .semibold))
                        .foregroundStyle(Color.brandAccent)
                        .frame(width: actionSize, height: actionSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("settings.show", language: settings.language))
                .accessibilityIdentifier("showSettings")
                .padding(.leading, leadingActionPadding)

                Spacer()

                if highlightScrollToTop {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 17 * scale, weight: .bold))
                        .foregroundStyle(.orange)
                        .transition(.opacity)
                }

                Button {
                    scrollToTopTrigger += 1
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: actionIconSize, weight: .bold))
                        .foregroundStyle(highlightScrollToTop ? .orange : Color.brandAccent)
                        .frame(width: actionSize, height: actionSize)
                        .contentShape(Rectangle())
                        .scaleEffect(highlightScrollToTop ? 1.15 : 1)
                        .animation(.easeInOut(duration: 0.25), value: highlightScrollToTop)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("scroll.to.top", language: settings.language))
                .padding(.trailing, trailingActionPadding)
            }
            .zIndex(2)

            Button {
                handleSettingsToggle()
            } label: {
                HStack(spacing: 6) {
                    Text(lifeTitle)
                        .font(.system(size: 28 * scale, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .allowsTightening(true)

                    Image("NoBackground")
                        .resizable()
                        .scaledToFit()
                        .frame(height: 24 * scale)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: actionSize)
            .contentShape(Rectangle())
            .padding(.horizontal, actionSize + 12)
            .buttonStyle(.plain)
            .zIndex(1)
            .accessibilityLabel(L10n.string("settings.show", language: settings.language))
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, isTabletLayout ? 10 : 6)
        .background(mainBackground)
    }

    var body: some View {
        GeometryReader { proxy in
            let scale = ResponsiveTypeScale.scale(for: proxy.size.width,
                horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass)
            let isTabletLayout = ResponsiveTypeScale.isTabletLayout(width: proxy.size.width,
                horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass)
            let horizontalContentPadding = ResponsiveTypeScale.horizontalContentPadding(for: proxy.size.width,
                horizontalSizeClass: horizontalSizeClass, verticalSizeClass: verticalSizeClass)
            let contentWidth = max(0, proxy.size.width - 2 * horizontalContentPadding)
            let unfinishedEntries = unfinished
            let finishedEntries = finished
            let emptyUnfinishedEntries = unfinishedEntries.filter { emptyUnfinishedEntryIDs.contains($0.id) }
            let thirdEmptyEntryID = emptyUnfinishedEntries.count >= 3 ? emptyUnfinishedEntries[2].id : nil
            let pinnedCardCount = 3
            let pinnedUnfinishedEntries = Array(unfinishedEntries.prefix(pinnedCardCount))
            let remainingUnfinishedEntries = Array(unfinishedEntries.dropFirst(pinnedCardCount))
            // Keep finished cards in the same stack when a new unfinished card arrives.
            let pinnedFinishedEntries = Array(finishedEntries.prefix(pinnedCardCount))
            let remainingFinishedEntries = Array(finishedEntries.dropFirst(pinnedFinishedEntries.count))
            NavigationStack {
                rootContent(
                    scale: scale,
                    isTabletLayout: isTabletLayout,
                    horizontalContentPadding: horizontalContentPadding,
                    contentWidth: contentWidth,
                    unfinishedEntries: unfinishedEntries,
                    finishedEntries: finishedEntries,
                    thirdEmptyEntryID: thirdEmptyEntryID,
                    pinnedUnfinishedEntries: pinnedUnfinishedEntries,
                    remainingUnfinishedEntries: remainingUnfinishedEntries,
                    pinnedFinishedEntries: pinnedFinishedEntries,
                    remainingFinishedEntries: remainingFinishedEntries
                )
            }
            .environment(\.responsiveTypeScale, scale)
        }
        .environment(\.layoutDirection, settings.language.isRightToLeft ? .rightToLeft : .leftToRight)
    }

    private func rootContent(
        scale: CGFloat,
        isTabletLayout: Bool,
        horizontalContentPadding: CGFloat,
        contentWidth: CGFloat,
        unfinishedEntries: [DayEntry],
        finishedEntries: [DayEntry],
        thirdEmptyEntryID: DayEntry.ID?,
        pinnedUnfinishedEntries: [DayEntry],
        remainingUnfinishedEntries: [DayEntry],
        pinnedFinishedEntries: [DayEntry],
        remainingFinishedEntries: [DayEntry]
    ) -> some View {
        let header = AnyView(
            headerView(
                scale: scale,
                isTabletLayout: isTabletLayout,
                horizontalContentPadding: horizontalContentPadding
            )
        )
        return ZStack {
            scrollContent(
                scale: scale,
                horizontalContentPadding: horizontalContentPadding,
                contentWidth: contentWidth,
                unfinishedEntries: unfinishedEntries,
                finishedEntries: finishedEntries,
                thirdEmptyEntryID: thirdEmptyEntryID,
                pinnedUnfinishedEntries: pinnedUnfinishedEntries,
                remainingUnfinishedEntries: remainingUnfinishedEntries,
                pinnedFinishedEntries: pinnedFinishedEntries,
                remainingFinishedEntries: remainingFinishedEntries
            )

            if !hasSeenAccessScreen {
                AccessScreenView(settings: settings,
                                 hasSeenAccessScreen: $hasSeenAccessScreen,
                                 showsReturnToMainMenuOnly: $showsReturnToMainMenuOnly)
                    .transition(.opacity)
            }
        }
        .modifier(RootContentBaseModifier(
            mainBackground: mainBackground,
            hasSeenAccessScreen: hasSeenAccessScreen,
            headerView: header,
            shareSheetItem: $shareSheetItem
        ))
        .modifier(RootContentTaskModifier(
            settings: settings,
            vm: vm,
            notifier: notifier,
            modelContext: modelContext,
            entries: entries,
            refreshEntryLists: refreshEntryLists,
            scheduleMidnightRefresh: scheduleMidnightRefresh
        ))
        .modifier(RootContentEntriesChangeModifier(
            settings: settings,
            vm: vm,
            notifier: notifier,
            entries: entries,
            refreshEntryLists: refreshEntryLists
        ))
        .modifier(RootContentSettingsChangeModifier(
            settings: settings,
            vm: vm,
            notifier: notifier,
            modelContext: modelContext,
            entries: entries,
            unfinishedEntries: unfinishedEntries,
            refreshEntryLists: refreshEntryLists,
            showNextSeeYouTomorrowMessage: showNextSeeYouTomorrowMessage
        ))
        .modifier(RootContentUnfinishedChangeModifier(
            lastUnfinishedCount: $lastUnfinishedCount,
            unfinishedEntries: unfinishedEntries,
            showNextSeeYouTomorrowMessage: showNextSeeYouTomorrowMessage
        ))
        .modifier(RootContentLifecycleModifier(
            hasAppeared: $hasAppeared,
            lastUnfinishedCount: $lastUnfinishedCount,
            unfinishedEntries: unfinishedEntries,
            showNextSeeYouTomorrowMessage: showNextSeeYouTomorrowMessage
        ))
        .modifier(RootContentScenePhaseModifier(
            midnightTask: $midnightTask,
            settings: settings,
            vm: vm,
            modelContext: modelContext,
            scenePhase: scenePhase,
            refreshEntryLists: refreshEntryLists,
            scheduleMidnightRefresh: scheduleMidnightRefresh
        ))
        .alert(L10n.string("error.title", language: settings.language), isPresented: Binding(
            get: { issues.messageKey != nil }, set: { if !$0 { issues.messageKey = nil } }
        )) {
            Button(L10n.string("common.ok", language: settings.language), role: .cancel) { issues.messageKey = nil }
        } message: {
            Text(L10n.string(issues.messageKey ?? "error.storage", language: settings.language))
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            vm.ensureTodayEntry(modelContext: modelContext, settings: settings)
            scheduleMidnightRefresh()
            Task {
                await AppleSyncManager.shared.validateConnection(modelContext: modelContext, settings: settings)
                await rescheduleReminders()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                cancelTransientTasks()
            } else {
                Task { await rescheduleReminders() }
            }
        }
        .onDisappear {
            cancelTransientTasks()
        }
    }

    private func scrollContent(
        scale: CGFloat,
        horizontalContentPadding: CGFloat,
        contentWidth: CGFloat,
        unfinishedEntries: [DayEntry],
        finishedEntries: [DayEntry],
        thirdEmptyEntryID: DayEntry.ID?,
        pinnedUnfinishedEntries: [DayEntry],
        remainingUnfinishedEntries: [DayEntry],
        pinnedFinishedEntries: [DayEntry],
        remainingFinishedEntries: [DayEntry]
    ) -> some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                Color.clear
                    .frame(height: 1)
                    .id(settingsTopID)

                VStack(alignment: .leading, spacing: 14 * scale) {
                    VStack(spacing: 0) {
                        ZStack(alignment: .top) {
                            Color.clear
                                .frame(height: showSettings ? settingsSectionHeight : 0)
                                .animation(.easeInOut(duration: settingsOpenAnimationDuration), value: showSettings)

                            if showSettings {
                                settingsSection(scale: scale)
                                    .transition(.move(edge: .top).combined(with: .opacity))
                            }
                        }
                    }

                    unfinishedSection(
                        scale: scale,
                        unfinishedEntries: unfinishedEntries,
                        thirdEmptyEntryID: thirdEmptyEntryID,
                        pinnedUnfinishedEntries: pinnedUnfinishedEntries,
                        remainingUnfinishedEntries: remainingUnfinishedEntries
                    )
                    .zIndex(2)

                    postSettingsSection(scale: scale)

                    finishedSection(
                        finishedEntries: finishedEntries,
                        pinnedFinishedEntries: pinnedFinishedEntries,
                        remainingFinishedEntries: remainingFinishedEntries
                    )
                    .zIndex(1)

                    if vm.finishedLimit != .all {
                        filterActiveNotice(scale: scale, limit: vm.finishedLimit)
                            .padding(.top, 6)
                    }

                    VStack(spacing: 10) {
                        Divider().opacity(0.6)
                        footerLinks
                    }
                    .padding(.top, 10)
                }
                // Resolve width from the viewport before animating new rows.
                // A partially revealed card must never determine the list width.
                .frame(width: contentWidth, alignment: .leading)
                .padding(.horizontal, horizontalContentPadding)
                .padding(.vertical, 16 * scale)
                // SwiftData can deliver the query update after the insertion's
                // transaction. Animate the rendered IDs so every section moves together.
                .animation(DayCardAnimation.layout(reduceMotion: reduceMotion), value: entries.map(\.id))
                .overlayPreferenceValue(DayCardBoundsKey.self) { anchors in
                    completionOverlay(anchors: anchors)
                }
            }
            .onTapGesture {
                if showExportOptions {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                        showExportOptions = false
                    }
                }
            }
            .onChange(of: showSettings) { _, expanded in
                if expanded {
                    if suppressSettingsAutoScroll {
                        suppressSettingsAutoScroll = false
                    } else {
                        scrollSettingsIntoView(using: proxy)
                    }
                    if let pendingInfo = pendingSettingsInfoRequest {
                        let delay = scrollToTopDuration + settingsOpenAnimationDuration + 0.05
                        scheduleSettingsInfoPopover(pendingInfo, delay: delay)
                    }
                } else {
                    showSecretMenu = false
                    pendingSettingsInfoRequest = nil
                    settingsInfoTask?.cancel()
                    if showExportOptions {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                            showExportOptions = false
                        }
                    }
                    if pendingInfoCardScroll {
                        pendingInfoCardScroll = false
                        scheduleInfoCardScroll(using: proxy,
                                               delay: settingsOpenAnimationDuration + 0.05)
                    }
                    // Apply notification changes after closing settings
                    Task {
                        let dailyReminderDate = vm.dailyReminderDate(allEntries: entries,
                                                                     reminderTime: settings.dailyReminderTime)
                        await notifier.scheduleDailyReminder(time: settings.dailyReminderTime,
                                                             reminderDate: dailyReminderDate,
                                                             language: settings.language,
                                                             dailyCount: settings.dailyItemCount)
                        let nextReminderDate = vm.nextDayReminderDate(allEntries: entries,
                                                                      reminderTime: settings.nextDayReminderTime)
                        await notifier.scheduleNextDayIfNeeded(time: settings.nextDayReminderTime,
                                                              reminderDate: nextReminderDate,
                                                              language: settings.language,
                                                              dailyCount: settings.dailyItemCount)
                    }
                }
            }
            .onChange(of: showSecretMenu) { _, _ in
                if showSettings {
                    scrollSettingsIntoView(using: proxy)
                }
            }
            .onChange(of: showExportOptions) { _, _ in
                if showSettings {
                    scrollSettingsIntoView(using: proxy)
                }
            }
            .onChange(of: scrollToTopTrigger) { _, _ in
                scrollToTop(using: proxy)
            }
            .onChange(of: scrollToFooterTrigger) { _, _ in
                scrollToFooter(using: proxy)
            }
        }
    }

    private func settingsSection(scale: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.string("settings.title", language: settings.language))
                    .font(.system(size: title3FontSize * scale, weight: .semibold))
                    .accessibilityIdentifier("settingsTitle")
                    .onTapGesture(count: 5) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showSecretMenu = true
                        }
                    }
                Spacer()
                HStack(spacing: 12 * 1.2) {
                    Button {
                        hasDismissedInfoCard = false
                        if vm.newestFirst {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                vm.newestFirst = false
                            }
                        } else {
                            vm.newestFirst = false
                        }
                        requestSettingsVisibility(false, scrollToInfoCardAfterClose: true)
                    } label: {
                        Image(systemName: "info")
                            .font(.system(size: settingsGearSize * scale,
                                          weight: .semibold))
                            .foregroundStyle(Color.brandAccent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.string("info.card.button", language: settings.language))

                    Button {
                        showsReturnToMainMenuOnly = true
                        hasSeenAccessScreen = false
                        requestSettingsVisibility(false)
                    } label: {
                        Image("Access_5")
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: settingsGearSize * scale * 1.2,
                                   height: settingsGearSize * scale * 1.2)
                            .foregroundStyle(Color.brandAccent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.string("access.back.main.menu", language: settings.language))

                    Button {
                        requestSettingsVisibility(false)
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: settingsGearSize * scale,
                                          weight: .semibold))
                            .foregroundStyle(Color.brandAccent)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(height: 44)
            .padding(.horizontal, 28)
            .padding(.top, 4)

            VStack(spacing: 16) {
                SettingsView(settings: settings,
                             showSecretMenu: $showSecretMenu,
                             requestedInfo: $requestedSettingsInfo,
                             showsNavigation: false,
                             isSettingsCardExpanded: showSettings)

                if shouldShowNightModeNotificationNotice {
                    Text(L10n.string("settings.notifications.night.mode.notice", language: settings.language))
                        .font(.system(size: footnoteFontSize * scale, weight: .semibold))
                        .foregroundStyle(Color.brandAccent)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .frame(maxWidth: 260, alignment: .center)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, -8)
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        showExportOptions.toggle()
                    }
                } label: {
                    Text(L10n.string("export.title", language: settings.language))
                        .font(.system(size: headlineFontSize * scale, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Color.brandAccent)
                        )
                }
                .buttonStyle(.plain)
                .frame(maxWidth: scale >= 1.30 ? 360 : 260)
                .padding(.bottom, 0)

                if showExportOptions {
                    VStack(spacing: 10) {
                        HStack(spacing: 12) {
                            Button {
                                triggerExportHighlight(for: .pdf)
                                Task {
                                    await handleExport(format: .pdf)
                                }
                            } label: {
                                Text(L10n.string("export.pdf", language: settings.language))
                                    .font(.system(size: headlineFontSize * scale, weight: .semibold))
                                    .foregroundStyle(exportingFormat == .pdf ? .white : .primary)
                                    .frame(width: scale >= 1.30 ? 112 : 80,
                                           height: scale >= 1.30 ? 48 : 36)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(Color.brandAccent.opacity(exportingFormat == .pdf ? 1.0 : 0.2))
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(exportingFormat != nil)

                            Button {
                                triggerExportHighlight(for: .csv)
                                Task {
                                    await handleExport(format: .csv)
                                }
                            } label: {
                                Text(L10n.string("export.csv", language: settings.language))
                                    .font(.system(size: headlineFontSize * scale, weight: .semibold))
                                    .foregroundStyle(exportingFormat == .csv ? .white : .primary)
                                    .frame(width: scale >= 1.30 ? 112 : 80,
                                           height: scale >= 1.30 ? 48 : 36)
                                    .background(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .fill(Color.brandAccent.opacity(exportingFormat == .csv ? 1.0 : 0.2))
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(exportingFormat != nil)
                        }
                        .animation(.easeInOut(duration: 0.5), value: exportingFormat)
                            .frame(maxWidth: .infinity, alignment: .center)

                        Button {
                            handleExportFilterNoticeTap()
                        } label: {
                            Text(exportFilterNoticeText())
                                .font(.system(size: footnoteFontSize * scale, weight: .semibold))
                                .foregroundStyle(Color.brandAccent)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 260, alignment: .center)
                                .frame(maxWidth: .infinity, alignment: .center)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(exportFilterNoticeText())
                    }
                    .padding(.top, 10)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, scale >= 1.30 ? 20 : 14)
            .padding(.top, 8)
            .padding(.bottom, scale >= 1.30 ? 20 : 14)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(settingsCardInnerBackground)
            )
            .padding(.horizontal, scale >= 1.30 ? 20 : 14)
            .padding(.bottom, scale >= 1.30 ? 20 : 14)
        }
        .padding(.top, scale >= 1.30 ? 16 : 12)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(settingsCardOuterBackground)
                .shadow(radius: 6, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.gray.opacity(0.3), lineWidth: 2)
        )
        .background(
            GeometryReader { proxy in
                Color.clear
                    .preference(key: SettingsSectionHeightKey.self, value: proxy.size.height)
            }
        )
        .onPreferenceChange(SettingsSectionHeightKey.self) { height in
            settingsSectionHeight = height
        }
    }

    private var shouldShowNightModeNotificationNotice: Bool {
        let notificationsEnabled = settings.dailyReminderTime != nil || settings.nextDayReminderTime != nil
        let hasPermission = notifier.authorizationStatus == .authorized
            || notifier.authorizationStatus == .provisional
            || notifier.authorizationStatus == .ephemeral
        return notificationsEnabled && hasPermission
    }

    private func postSettingsSection(scale: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Rectangle()
                .fill(Color.brandAccent)
                .frame(height: 5)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .padding(.top, 8)

            if settings.statisticsEnabled {
                JournalStatisticsRow(entries: entries.filter { $0.isLocked || $0.wasCompleted },
                                     language: settings.language, scale: scale,
                                     frozenSnapshot: completionStatistics,
                                     todayIdentifier: DayIdentity.todayIdentifier())
                    .equatable()
            }

            SearchAndSortBar(settings: settings,
                             text: $vm.searchText,
                             newestFirst: $vm.newestFirst,
                             finishedLimit: $vm.finishedLimit,
                             highlightSearchPlaceholder: highlightSearchPlaceholder,
                             highlightSortArrow: highlightSortArrow,
                             highlightFilterLimit: highlightFilterLimit)
        }
        .animation(.easeInOut(duration: settingsOpenAnimationDuration), value: showSettings)
    }

    private func unfinishedSection(
        scale: CGFloat,
        unfinishedEntries: [DayEntry],
        thirdEmptyEntryID: DayEntry.ID?,
        pinnedUnfinishedEntries: [DayEntry],
        remainingUnfinishedEntries: [DayEntry]
    ) -> some View {
        // Keep the stack alive while empty, so the first card receives its own
        // insertion transition instead of appearing with a replacement container.
        VStack(alignment: .leading, spacing: 10) {
            if unfinishedEntries.isEmpty {
                Text(L10n.string(seeYouTomorrowMessageKey, language: settings.language))
                    .font(.system(size: title3FontSize * scale, weight: .semibold))
                    .foregroundStyle(Color.brandAccent)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .multilineTextAlignment(.center)
                    .padding(.vertical, 8)
                    .transition(.opacity)
            }

            ForEach(pinnedUnfinishedEntries) { entry in
                dayCard(entry, searchHighlightsEnabled: false)

                if !dismissedEmptyLimitNotice,
                   let thirdEmptyEntryID,
                   entry.id == thirdEmptyEntryID {
                    emptyLimitNotice(scale: scale)
                }
            }

            if !remainingUnfinishedEntries.isEmpty {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(remainingUnfinishedEntries) { entry in
                        dayCard(entry, searchHighlightsEnabled: false)

                        if !dismissedEmptyLimitNotice,
                           let thirdEmptyEntryID,
                           entry.id == thirdEmptyEntryID {
                            emptyLimitNotice(scale: scale)
                        }
                    }
                }
            }
        }
        .animation(.easeInOut(duration: settingsOpenAnimationDuration), value: showSettings)
    }

    private func finishedSection(
        finishedEntries: [DayEntry],
        pinnedFinishedEntries: [DayEntry],
        remainingFinishedEntries: [DayEntry]
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if shouldShowInfoCard, !vm.newestFirst {
                InfoCardView(title: L10n.string("info.card.title", language: settings.language),
                             items: infoCardEntries,
                             infoAction: {
                                 withAnimation(infoCardDismissAnimation) {
                                     hasDismissedInfoCard = true
                                 }
                             },
                             infoAccessibilityLabel: L10n.string("info.card.button", language: settings.language),
                             linkAction: handleInfoCardLink,
                             numberText: { "\(localizedCountText($0))." },
                             linkHighlightDuration: highlightPulseDuration,
                             linkHighlightCycles: 3,
                             highlightAllLinks: highlightAllInfoCardLinks)
                    .id(infoCardID)
                    .transition(.opacity)
            }

            ForEach(pinnedFinishedEntries) { entry in
                dayCard(entry, searchHighlightsEnabled: true)
            }

            if !remainingFinishedEntries.isEmpty {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(remainingFinishedEntries) { entry in
                        dayCard(entry, searchHighlightsEnabled: true)
                    }
                }
            }

            if shouldShowInfoCard, vm.newestFirst {
                InfoCardView(title: L10n.string("info.card.title", language: settings.language),
                             items: infoCardEntries,
                             infoAction: {
                                 withAnimation(infoCardDismissAnimation) {
                                     hasDismissedInfoCard = true
                                 }
                             },
                             infoAccessibilityLabel: L10n.string("info.card.button", language: settings.language),
                             linkAction: handleInfoCardLink,
                             numberText: { "\(localizedCountText($0))." },
                             linkHighlightDuration: highlightPulseDuration,
                             linkHighlightCycles: 3,
                             highlightAllLinks: highlightAllInfoCardLinks)
                    .id(infoCardID)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: vm.searchText)
        .animation(.easeInOut(duration: 0.25), value: vm.newestFirst)
        .animation(.easeInOut(duration: 0.25), value: vm.finishedLimit)
        .animation(infoCardDismissAnimation, value: shouldShowInfoCard)
    }

    private func dayCard(_ entry: DayEntry, searchHighlightsEnabled: Bool) -> some View {
        let phase = completionPhases[entry.id] ?? .idle
        let isInFlight = completionPhases[entry.id] != nil && !reduceMotion
        return dayCardContent(entry, searchHighlightsEnabled: searchHighlightsEnabled, phase: phase)
            // The live cards reserve layout space. Only the overlay is drawn
            // during a move, so no crossfade can expose another card underneath.
            .opacity(isInFlight ? 0 : 1)
            .animation(nil, value: isInFlight)
            .allowsHitTesting(!isInFlight)
            .accessibilityHidden(isInFlight)
            .anchorPreference(key: DayCardBoundsKey.self, value: .bounds) { [entry.id: $0] }
            .transition(phase == .idle || reduceMotion
                        ? (searchHighlightsEnabled ? smoothCardTransition : newCardTransition)
                        : .identity)
    }

    private func dayCardContent(_ entry: DayEntry,
                                searchHighlightsEnabled: Bool,
                                phase: DayCardCompletionPhase) -> some View {
        DayCardView(settings: settings,
                           vm: vm,
                           searchHighlightsEnabled: searchHighlightsEnabled,
                           highlightLockIcon: highlightLockIcons,
                           showsFirstEntryPrompts: entry.id == firstCreatedEntryID,
                           completionPhase: phase,
                           onComplete: { requiredCount in
                               completeEntry(entry, requiredCount: requiredCount)
                           },
                           entry: entry)
    }

    private func completionOverlay(anchors: [DayEntry.ID: Anchor<CGRect>]) -> some View {
        GeometryReader { proxy in
            ForEach(entries.filter { completionPhases[$0.id] != nil && !reduceMotion }) { entry in
                if let anchor = anchors[entry.id] {
                    let bounds = proxy[anchor]
                    dayCardContent(entry, searchHighlightsEnabled: false,
                                   phase: completionPhases[entry.id] ?? .idle)
                        .frame(width: bounds.width)
                        .fixedSize(horizontal: false, vertical: true)
                        // Isolate the moving geometry from the header, rows and
                        // shadow so all parts travel together at full opacity.
                        .geometryGroup()
                        .position(x: bounds.midX, y: bounds.midY)
                        .transition(.identity)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func completeEntry(_ entry: DayEntry, requiredCount: Int) {
        guard completionTasks[entry.id] == nil, !entry.isLocked else { return }
        // Persist without animating the text-field replacement, header reflow or
        // statistics. The presentation gets its own animation transaction.
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if completionStatistics == nil {
                completionStatistics = JournalStatistics.snapshot(from: entries)
            }
            if !isFinishedEntry(entry), !reduceMotion {
                pendingCompletionMoves.insert(entry.id)
            }
            completionPhases[entry.id] = .confirming
            if !vm.lock(entry, requiredCount: requiredCount, settings: settings, modelContext: modelContext) {
                cancelTransientTasks()
            }
        }
        guard completionPhases[entry.id] != nil else { return }
        completionTasks[entry.id] = Task { @MainActor in
            do {
                if !reduceMotion {
                    // Let the single overlay appear before animating its lift.
                    try await Task.sleep(for: .milliseconds(16))
                    withAnimation(.easeOut(duration: 0.16)) {
                        completionPhases[entry.id] = .lifting
                    }
                    try await Task.sleep(for: .milliseconds(180))
                    withAnimation(DayCardAnimation.movement) {
                        pendingCompletionMoves.remove(entry.id)
                        completionPhases[entry.id] = .settling
                    }
                    // Keep the overlay through the spring's settling tail. A
                    // bounded handoff also works when lazy rows leave the tree.
                    try await Task.sleep(for: .milliseconds(680))
                    finishCompletion(entry.id)
                } else {
                    try await Task.sleep(for: .milliseconds(180))
                    finishCompletion(entry.id)
                }
            } catch {
                // Lifecycle cleanup removes the temporary presentation state.
            }
        }
    }

    private func finishCompletion(_ id: DayEntry.ID) {
        guard completionPhases[id] != nil else { return }
        completionTasks[id] = Task { @MainActor in
            do {
                withAnimation(.easeOut(duration: 0.2)) {
                    completionPhases[id] = .idle
                }
                try await Task.sleep(for: .milliseconds(220))
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    completionPhases[id] = nil
                    completionTasks[id] = nil
                    if completionTasks.isEmpty {
                        completionStatistics = nil
                    }
                }
            } catch {
                // Backgrounding cancels the handoff, not the saved completion.
            }
        }
    }

    private func scheduleMidnightRefresh() {
        midnightTask?.cancel()
        midnightTask = Task {
            while !Task.isCancelled {
                let interval = secondsUntilNextDay()
                let sleepTime = UInt64(interval * 1_000_000_000)
                try? await Task.sleep(nanoseconds: sleepTime)
                if Task.isCancelled {
                    return
                }
                await MainActor.run {
                    vm.ensureTodayEntry(modelContext: modelContext, settings: settings)
                    AppleSyncManager.shared.captureMidnightSnapshotIfNeeded(
                        modelContext: modelContext,
                        settings: settings,
                        isConnected: settings.appleIdConnected
                    )
                }
                await rescheduleReminders()
                let nextReminderDate = await MainActor.run {
                    vm.nextDayReminderDate(allEntries: entries, reminderTime: settings.nextDayReminderTime)
                }
                await notifier.scheduleNextDayIfNeeded(time: settings.nextDayReminderTime,
                                                      reminderDate: nextReminderDate,
                                                      language: settings.language,
                                                      dailyCount: settings.dailyItemCount)
            }
        }
    }

    @MainActor
    private func triggerExportHighlight(for format: ExportFormat) {
        guard exportingFormat == nil else { return }
        let highlightDuration: TimeInterval = 0.5
        withAnimation(.easeInOut(duration: highlightDuration)) {
            exportingFormat = format
        }
    }

    @MainActor
    private func handleExport(format: ExportFormat) async {
        guard !isExporting else { return }
        isExporting = true
        defer { isExporting = false; exportingFormat = nil }

        let highlightDuration: TimeInterval = 0.5
        let highlightStart = Date()

        let language = settings.language
        let finishedLimit = vm.finishedLimit
        let newestFirst = vm.newestFirst

        let delayNanoseconds = UInt64(0.12 * 1_000_000_000)
        do { try await Task.sleep(nanoseconds: delayNanoseconds) }
        catch { return }
        guard scenePhase == .active, !Task.isCancelled else { return }
        let entries = exportEntries.filter { !$0.isDeleted }
        vm.flushPendingSaves(modelContext: modelContext)
        do {
            let url = try ExportService.export(entries: entries,
                                               language: language,
                                               format: format,
                                               filterContext: ExportService.ExportFilterContext(
                                                finishedLimit: finishedLimit,
                                                newestFirst: newestFirst
                                               ))

            shareSheetItem = ShareSheetItem(items: [url], cleanupURLs: [url])
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                showExportOptions = false
            }
            await resetExportingFormat(after: highlightStart, minimumDuration: highlightDuration)
            withAnimation(.easeInOut(duration: 0.2)) {
                exportingFormat = nil
            }
        } catch {
            issues.report("error.export")
            await resetExportingFormat(after: highlightStart, minimumDuration: highlightDuration)
            withAnimation(.easeInOut(duration: 0.2)) {
                exportingFormat = nil
            }
        }
    }

    @MainActor
    private func resetExportingFormat(after startDate: Date, minimumDuration: TimeInterval) async {
        let elapsed = Date().timeIntervalSince(startDate)
        let remaining = minimumDuration - elapsed
        guard remaining > 0 else { return }
        let nanoseconds = UInt64(remaining * 1_000_000_000)
        try? await Task.sleep(nanoseconds: nanoseconds)
    }

    @MainActor
    private func rescheduleReminders() async {
        await notifier.scheduleDailyReminder(time: settings.dailyReminderTime,
            reminderDate: vm.dailyReminderDate(allEntries: entries, reminderTime: settings.dailyReminderTime),
            language: settings.language, dailyCount: settings.dailyItemCount)
        await notifier.scheduleNextDayIfNeeded(time: settings.nextDayReminderTime,
            reminderDate: vm.nextDayReminderDate(allEntries: entries, reminderTime: settings.nextDayReminderTime),
            language: settings.language, dailyCount: settings.dailyItemCount)
    }

    private func secondsUntilNextDay() -> TimeInterval {
        let calendar = Calendar.current
        let now = Date()
        let todayStart = calendar.startOfDay(for: now)
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86_400)
        let interval = tomorrowStart.timeIntervalSince(now)
        return max(interval, 1)
    }

    private func handleSettingsToggle() {
        guard !settingsToggleLocked else { return }
        settingsToggleLocked = true
        requestSettingsVisibility(!showSettings)

        Task { @MainActor in
            let lockDuration = max(settingsOpenAnimationDuration, scrollToTopDuration) + 0.08
            try? await Task.sleep(nanoseconds: UInt64(lockDuration * 1_000_000_000))
            settingsToggleLocked = false
        }
    }

    private func requestSettingsVisibility(_ shouldShow: Bool,
                                           scrollToInfoCardAfterClose: Bool = false) {
        if scrollToInfoCardAfterClose {
            pendingInfoCardScroll = true
        }
        if shouldShow {
            pendingInfoCardScroll = false
            suppressSettingsAutoScroll = true
            withAnimation(.easeInOut(duration: settingsOpenAnimationDuration)) {
                showSettings = true
            }
            scrollToTopTrigger += 1
            return
        }

        if showExportOptions {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                showExportOptions = false
            }
        }
        withAnimation(.easeInOut(duration: settingsOpenAnimationDuration)) {
            showSettings = false
        }
    }

    private func refreshEntryLists() {
        // This identity changes when the collection changes, not with each letter.
        firstCreatedEntryID = entries.min { lhs, rhs in
            if lhs.createdAt == rhs.createdAt { return lhs.day < rhs.day }
            return lhs.createdAt < rhs.createdAt
        }?.id
        // Read text only when the empty/nonempty state changes. Reading items
        // in body would subscribe the whole screen to every typed character.
        emptyUnfinishedEntryIDs = Set(unfinished.filter { isEntryEmptyForLimit($0) }.map(\.id))
        if emptyUnfinishedEntryIDs.count < 3, dismissedEmptyLimitNotice {
            dismissedEmptyLimitNotice = false
        }
    }

    private func scrollSettingsIntoView(using proxy: ScrollViewProxy) {
        settingsScrollTask?.cancel()
        settingsScrollTask = Task { @MainActor in
            let animation = Animation.easeInOut(duration: settingsScrollDuration)
            await Task.yield()
            guard !Task.isCancelled, scenePhase == .active else { return }
            withAnimation(animation) {
                proxy.scrollTo(settingsTopID, anchor: .top)
            }
        }
    }

    private func scrollToTop(using proxy: ScrollViewProxy) {
        settingsScrollTask?.cancel()
        settingsScrollTask = Task { @MainActor in
            let animation = Animation.easeOut(duration: scrollToTopDuration)
            await Task.yield()
            guard !Task.isCancelled, scenePhase == .active else { return }
            withAnimation(animation) {
                proxy.scrollTo(settingsTopID, anchor: .top)
            }
        }
    }

    private func scrollToFooter(using proxy: ScrollViewProxy) {
        settingsScrollTask?.cancel()
        settingsScrollTask = Task { @MainActor in
            let animation = Animation.easeInOut(duration: scrollToFooterDuration)
            await Task.yield()
            guard !Task.isCancelled, scenePhase == .active else { return }
            withAnimation(animation) {
                proxy.scrollTo(footerLinksID, anchor: .bottom)
            }
        }
    }

    private func scheduleInfoCardScroll(using proxy: ScrollViewProxy, delay: Double) {
        infoCardScrollTask?.cancel()
        infoCardScrollTask = Task { @MainActor in
            let sleepTime = UInt64(delay * 1_000_000_000)
            try? await Task.sleep(nanoseconds: sleepTime)
            await Task.yield()
            guard !Task.isCancelled, scenePhase == .active else { return }
            let animation = Animation.easeInOut(duration: scrollToFooterDuration)
            withAnimation(animation) {
                proxy.scrollTo(infoCardID, anchor: .top)
            }
        }
    }

    private func handleInfoCardLink(_ action: String) {
        switch action {
        case "lock":
            scrollToTopTrigger += 1
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64((scrollToTopDuration + 0.1) * 1_000_000_000))
                pulseHighlight($highlightLockIcons)
            }
        case "settings":
            pendingSettingsInfoRequest = .entriesPerDay
            if showSettings {
                scheduleSettingsInfoPopover(.entriesPerDay, delay: 0.05)
            } else {
                requestSettingsVisibility(true)
            }
        case "search":
            pulseHighlight($highlightSearchPlaceholder)
        case "sort":
            pulseHighlight($highlightSortArrow)
        case "filter":
            pulseHighlight($highlightFilterLimit)
        case "top":
            pulseHighlight($highlightScrollToTop)
        case "footer":
            scrollToFooterTrigger += 1
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64((scrollToFooterDuration + 0.1) * 1_000_000_000))
                pulseHighlight($highlightFooterLinks)
            }
        case "highlight":
            pulseHighlight($highlightAllInfoCardLinks)
        default:
            break
        }
    }

    private func scheduleSettingsInfoPopover(_ info: SettingsView.SettingsInfo, delay: Double) {
        settingsInfoTask?.cancel()
        settingsInfoTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, scenePhase == .active else { return }
            requestedSettingsInfo = info
            pendingSettingsInfoRequest = nil
        }
    }

    private func pulseHighlight(_ binding: Binding<Bool>, cycles: Int = 3) {
        Task { @MainActor in
            for _ in 0..<cycles {
                guard scenePhase == .active else { return }
                withAnimation(.easeInOut(duration: highlightPulseDuration)) {
                    binding.wrappedValue = true
                }
                try? await Task.sleep(nanoseconds: UInt64(highlightPulseDuration * 1_000_000_000))
                guard scenePhase == .active else { return }
                withAnimation(.easeInOut(duration: highlightPulseDuration)) {
                    binding.wrappedValue = false
                }
                try? await Task.sleep(nanoseconds: UInt64(highlightPulseDuration * 1_000_000_000))
            }
        }
    }

    private func cancelTransientTasks() {
        completionTasks.values.forEach { $0.cancel() }
        completionTasks.removeAll()
        pendingCompletionMoves.removeAll()
        completionPhases.removeAll()
        completionStatistics = nil
        settingsScrollTask?.cancel()
        settingsScrollTask = nil
        infoCardScrollTask?.cancel()
        infoCardScrollTask = nil
        settingsInfoTask?.cancel()
        settingsInfoTask = nil
        pendingInfoCardScroll = false
        pendingSettingsInfoRequest = nil
        settingsToggleLocked = false
    }
}
