import SwiftUI
import SwiftData
import Combine
import UIKit

@main
struct PositiveThingsApp: App {
    init() {
        DataProtectionManager.configureDefaultFileProtection()
        ExportService.removeAbandonedExports()
    }

    var body: some Scene {
        WindowGroup {
            JournalStorageRoot()
                .background(PrivacyShield())
        }
    }
}

/// A protected or unavailable database must never crash startup or be replaced
/// with an empty, ephemeral journal that appears to have lost the person's data.
private struct JournalStorageRoot: View {
    @StateObject private var storage = JournalStorage.shared
    @StateObject private var settings = SettingsStore()

    var body: some View {
        Group {
            if let container = storage.container {
                ContentView().modelContainer(container)
            } else if storage.failed {
                VStack(spacing: 20) {
                    Text(L10n.string("error.storage.open", language: settings.language))
                        .multilineTextAlignment(.center)
                    Button(L10n.string("common.retry", language: settings.language)) { storage.openStore() }
                }
                .padding(24)
            } else {
                ProgressView()
            }
        }
        .task { storage.openStore() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            if storage.container == nil { storage.openStore() }
        }
    }

}

@MainActor
private final class JournalStorage: ObservableObject {
    static let shared = JournalStorage()
    @Published private(set) var container: ModelContainer?
    @Published private(set) var failed = false

    func openStore() {
        guard container == nil else { return }
        do {
            container = try ModelContainer(for: DayEntry.self,
                configurations: ModelConfiguration(cloudKitDatabase: .none))
            failed = false
        } catch { failed = true }
    }
}
