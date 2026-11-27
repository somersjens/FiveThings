import SwiftUI
import UIKit

struct ShareSheetItem: Identifiable {
    let id = UUID()
    let items: [Any]
    let cleanupURLs: [URL]

    init(items: [Any], cleanupURLs: [URL] = []) {
        self.items = items
        self.cleanupURLs = cleanupURLs
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    let cleanupURLs: [URL]

    final class Coordinator {
        let urls: [URL]
        init(urls: [URL]) { self.urls = urls }
        func cleanup() { urls.forEach { ExportService.removeExport(at: $0) } }
    }

    func makeCoordinator() -> Coordinator { Coordinator(urls: cleanupURLs) }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { [coordinator = context.coordinator] _, _, _, _ in
            coordinator.cleanup()
        }
        return controller
    }

    static func dismantleUIViewController(_ uiViewController: UIActivityViewController, coordinator: Coordinator) {
        coordinator.cleanup()
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
