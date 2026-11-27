import Foundation
import UIKit

enum ExportFormat {
    case pdf
    case csv

    var fileExtension: String {
        switch self {
        case .pdf:
            return "pdf"
        case .csv:
            return "csv"
        }
    }
}

enum ExportError: Error {
    case encodingFailed
}

enum ExportService {
    private static let csvDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "dd-MM-yyyy"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()
    private static let pdfHeaderDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "dd-MM-yyyy"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    struct ExportFilterContext {
        let finishedLimit: ContentViewModel.FinishedCardsLimit
        let newestFirst: Bool
    }

    static func export(entries: [DayEntry],
                       language: AppLanguage,
                       format: ExportFormat,
                       filterContext: ExportFilterContext) throws -> URL {
        let destination = try makeTemporaryURL(withExtension: format.fileExtension, language: language)
        do {
        switch format {
        case .csv:
            let csvString = csvContent(entries: entries, language: language)
            guard let data = csvString.data(using: .utf8) else {
                throw ExportError.encodingFailed
            }
            try data.write(to: destination, options: [.atomic, .completeFileProtection])
        case .pdf:
            let pdfData = try pdfContent(entries: entries,
                                     language: language,
                                     filterContext: filterContext)
            try pdfData.write(to: destination, options: [.atomic, .completeFileProtection])
        }
        return destination
        } catch {
            removeExport(at: destination)
            throw error
        }
    }

    static func csvContent(entries: [DayEntry], language: AppLanguage) -> String {
        let exportEntries = entries.filter { !sanitizedItems(from: $0).isEmpty || $0.score != nil }
        let hasScore = exportEntries.contains { $0.score != nil }
        var lines: [String] = ["Date,entry,\(JournalCSV.safeDescriptionHeader),score"]

        for entry in exportEntries {
            let dateString = csvDateFormatter.string(from: entry.day)
            let contentItems = sanitizedItems(from: entry)
            let items = contentItems.isEmpty ? [""] : contentItems
            let scoreString = hasScore ? (entry.score.map(String.init) ?? "") : ""

            for (index, item) in items.enumerated() {
                let entryNumber = String(index + 1)
                let fields = [dateString, entryNumber, item, scoreString]
                lines.append(fields.map { csvEscape($0) }.joined(separator: ","))
            }
        }

        return lines.joined(separator: "\n")
    }

    private static func pdfContent(entries: [DayEntry],
                                   language: AppLanguage,
                                   filterContext: ExportFilterContext) throws -> Data {
        let pageRect = CGRect(x: 0, y: 0, width: 595.2, height: 841.8)
        let margin: CGFloat = 36
        let spacing: CGFloat = 24
        let columnWidth = (pageRect.width - 2 * margin - spacing) / 2
        let headerWidth = pageRect.width - 2 * margin
        let generationDate = Date()
        let headerAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: UIColor.darkGray
        ]
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = 4
        paragraph.baseWritingDirection = language.isRightToLeft ? .rightToLeft : .natural
        let bodyAttributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 12), .foregroundColor: UIColor.black,
            .paragraphStyle: paragraph
        ]
        var titleAttributes = bodyAttributes
        titleAttributes[.font] = UIFont.systemFont(ofSize: 12, weight: .semibold)
        let text = NSMutableAttributedString(string: "")
        for entry in entries {
            let items = sanitizedItems(from: entry)
            guard !items.isEmpty else { continue }
            let date = DateFormatting.formattedDayString(entry.day, language: language)
            let title = entry.score.map {
                L10n.string("export.pdf.entry.with.score", language: language, date, $0)
            } ?? date
            text.append(NSAttributedString(string: title + "\n", attributes: titleAttributes))
            for item in items {
                text.append(NSAttributedString(string: "• " + item + "\n", attributes: bodyAttributes))
            }
            text.append(NSAttributedString(string: "\n", attributes: bodyAttributes))
        }
        func header(_ page: Int, _ count: Int) -> String {
            pdfHeaderText(language: language, generationDate: generationDate,
                          filterContext: filterContext, page: page, totalPages: count)
        }
        func height(_ value: String) -> CGFloat {
            ceil((value as NSString).boundingRect(with: CGSize(width: headerWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: headerAttributes, context: nil).height)
        }
        // One TextKit layout powers both page counting and drawing. Containers
        // continue even a single very long journal item across column/page boundaries.
        func paginate(headerHeight: CGFloat) throws -> (storage: NSTextStorage, manager: NSLayoutManager, containers: [NSTextContainer]) {
            let storage = NSTextStorage(attributedString: text)
            let layout = NSLayoutManager()
            storage.addLayoutManager(layout)
            var containers: [NSTextContainer] = []
            var end = 0
            while end < layout.numberOfGlyphs {
                let container = NSTextContainer(size: CGSize(width: columnWidth,
                    height: pageRect.height - 2 * margin - headerHeight - 12))
                container.lineFragmentPadding = 0
                layout.addTextContainer(container)
                containers.append(container)
                let range = layout.glyphRange(for: container)
                guard range.length > 0 else { throw ExportError.encodingFailed }
                end = NSMaxRange(range)
            }
            return (storage, layout, containers)
        }
        var headerHeight = height(header(1, 1))
        var pagination = try paginate(headerHeight: headerHeight)
        for _ in 0..<8 {
            let count = max(1, (pagination.containers.count + 1) / 2)
            let required = height(header(count, count))
            guard required > headerHeight else { break }
            headerHeight = required
            pagination = try paginate(headerHeight: headerHeight)
        }
        let totalPages = max(1, (pagination.containers.count + 1) / 2)
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect)
        return renderer.pdfData { context in
            for page in 0..<totalPages {
                context.beginPage()
                (header(page + 1, totalPages) as NSString).draw(
                    in: CGRect(x: margin, y: margin, width: headerWidth, height: headerHeight),
                    withAttributes: headerAttributes)
                for column in 0..<2 {
                    let index = page * 2 + column
                    guard index < pagination.containers.count else { continue }
                    let range = pagination.manager.glyphRange(for: pagination.containers[index])
                    let point = CGPoint(x: margin + CGFloat(column) * (columnWidth + spacing),
                                        y: margin + headerHeight + 12)
                    pagination.manager.drawBackground(forGlyphRange: range, at: point)
                    pagination.manager.drawGlyphs(forGlyphRange: range, at: point)
                }
            }
        }
    }

    private static func pdfHeaderText(language: AppLanguage,
                                      generationDate: Date,
                                      filterContext: ExportFilterContext,
                                      page: Int,
                                      totalPages: Int) -> String {
        let dateString = pdfHeaderDateFormatter.string(from: generationDate)
        let orderKey = filterContext.newestFirst ? "export.order.descending" : "export.order.ascending"
        let orderText = L10n.string(orderKey, language: language)
        let limitText: String
        if filterContext.finishedLimit == .all {
            limitText = L10n.string("export.limit.all", language: language)
        } else {
            limitText = L10n.string("export.limit.last.entries",
                                    language: language,
                                    filterContext.finishedLimit.rawValue)
        }
        return L10n.string("export.pdf.header",
                           language: language,
                           dateString,
                           limitText,
                           orderText,
                           page,
                           totalPages)
    }

    private static func sanitizedItems(from entry: DayEntry) -> [String] {
        entry.items.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private static func ordinalEntry(for index: Int, language: AppLanguage) -> String {
        let suffix: String
        let tens = index % 100
        if tens >= 11 && tens <= 13 {
            suffix = "th"
        } else {
            switch index % 10 {
            case 1: suffix = "st"
            case 2: suffix = "nd"
            case 3: suffix = "rd"
            default: suffix = "th"
            }
        }
        if language == .english {
            return L10n.string("export.entry.ordinal.en", language: language, index, suffix)
        }
        return L10n.string("export.entry.ordinal", language: language, index)
    }

    static func csvEscape(_ value: String) -> String {
        // Quoting CSV syntax alone does not stop spreadsheets executing formulas.
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let isFormula = trimmed.first.map { "=+-@".contains($0) } ?? false
        let safeValue = isFormula || value.first == "\t" || value.first == "\r" || value.first == "'" ? "'" + value : value
        return "\"" + safeValue.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func capitalizedFirstLetter(_ value: String) -> String {
        guard let first = value.first else { return value }
        let firstString = String(first)
        let rest = value.dropFirst()
        if firstString.uppercased() == firstString {
            return value
        }
        return firstString.uppercased() + rest
    }

    private static func makeTemporaryURL(withExtension fileExtension: String,
                                         language: AppLanguage) throws -> URL {
        let directory = exportDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var excluded = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try excluded.setResourceValues(values)
        let dateStamp = exportTimestamp(for: Date())
        let baseName = exportBaseName(language: language)
        let filename = "\(baseName)_\(dateStamp).\(fileExtension)"
        return directory.appendingPathComponent(filename)
    }

    static var exportDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("FiveLifeExports", isDirectory: true)
    }

    static func removeExport(at url: URL) {
        let parent = url.deletingLastPathComponent()
        guard parent.deletingLastPathComponent().standardizedFileURL == exportDirectory.standardizedFileURL,
              UUID(uuidString: parent.lastPathComponent) != nil else { return }
        try? FileManager.default.removeItem(at: parent)
    }

    static func removeAbandonedExports() {
        try? FileManager.default.removeItem(at: exportDirectory)
        // Also migrate away files created in the old, flat temporary directory.
        let prefixes = AppLanguage.allCases.map { exportBaseName(language: $0) + "_" }
        let oldFiles = (try? FileManager.default.contentsOfDirectory(at: FileManager.default.temporaryDirectory,
            includingPropertiesForKeys: nil)) ?? []
        for url in oldFiles where ["pdf", "csv"].contains(url.pathExtension.lowercased())
            && prefixes.contains(where: { url.lastPathComponent.hasPrefix($0) }) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func exportBaseName(language: AppLanguage) -> String {
        let happyTitleFormat = L10n.string("title.happy", language: language)
        let happyTitle: String
        if happyTitleFormat.contains("%@") {
            let numberFive = L10n.string("number.five", language: language)
            happyTitle = L10n.string("title.happy", language: language, numberFive)
        } else {
            happyTitle = happyTitleFormat
        }
        let rawName = "\(happyTitle) Export"
        return rawName
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: "_")
    }

    private static func exportTimestamp(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "dd_MM_yyyy_HH-mm-ss"
        return formatter.string(from: date)
    }
}
