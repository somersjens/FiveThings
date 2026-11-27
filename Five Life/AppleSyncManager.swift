//NEW DOC  AppleSyncManager.swift
import AuthenticationServices
import Combine
import Foundation
import SwiftData

struct DayEntrySnapshot: Codable, Equatable {
    var id: UUID
    var dayIdentifier: String?
    var day: Date
    var itemCount: Int
    var items: [String]
    var isLocked: Bool
    var wasCompleted: Bool
    var score: Int?
    var createdAt: Date
    var updatedAt: Date
    var acknowledgedDayDeletion: UUID?
    var acknowledgedErasure: UUID?

    init(id: UUID,
         dayIdentifier: String? = nil,
         day: Date,
         itemCount: Int,
         items: [String],
         isLocked: Bool,
         wasCompleted: Bool,
         score: Int?,
         createdAt: Date,
         updatedAt: Date,
         acknowledgedDayDeletion: UUID? = nil,
         acknowledgedErasure: UUID? = nil) {
        self.id = id
        self.dayIdentifier = dayIdentifier ?? DayIdentity.identifier(for: day)
        self.day = DayIdentity.canonicalDate(for: self.dayIdentifier ?? DayIdentity.identifier(for: day))
        self.itemCount = itemCount
        self.items = items
        self.isLocked = isLocked
        self.wasCompleted = wasCompleted
        self.score = score
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.acknowledgedDayDeletion = acknowledgedDayDeletion
        self.acknowledgedErasure = acknowledgedErasure
    }

    init(from entry: DayEntry) {
        id = entry.id
        dayIdentifier = entry.normalizedDayIdentifier
        day = DayIdentity.canonicalDate(for: entry.normalizedDayIdentifier)
        let clampedCount = max(1, min(10, entry.itemCount))
        itemCount = clampedCount
        // Optional rows remain journal data when the daily target is reduced.
        items = entry.items
        if items.count < clampedCount {
            items += Array(repeating: "", count: clampedCount - items.count)
        }
        isLocked = entry.isLocked
        wasCompleted = entry.wasCompleted
        score = entry.score
        createdAt = entry.createdAt
        updatedAt = entry.updatedAt
        acknowledgedDayDeletion = entry.acknowledgedDayDeletion
        acknowledgedErasure = entry.acknowledgedErasure
    }
}

extension DayEntrySnapshot {
    var normalizedDayIdentifier: String {
        dayIdentifier.flatMap { DayIdentity.dateComponents(for: $0) == nil ? nil : $0 }
            ?? DayIdentity.identifier(for: day)
    }
}

struct DeletionLedger: Codable, Equatable {
    var days: [String: Date] = [:]
    var erasedAt: Date?
    var dayTokens: [String: UUID]?
    var eraseToken: UUID?

    func excludes(_ entry: DayEntrySnapshot) -> Bool {
        let day = entry.normalizedDayIdentifier
        // Tokens make deletion independent of an offline device's clock. A later
        // intentional local recreation must acknowledge the exact deletion.
        if let token = dayTokens?[day], entry.acknowledgedDayDeletion != token { return true }
        if let token = eraseToken, entry.acknowledgedErasure != token { return true }
        let legacyCutoff = [dayTokens?[day] == nil ? days[day] : nil,
                            eraseToken == nil ? erasedAt : nil].compactMap { $0 }.max()
        return legacyCutoff.map { entry.updatedAt <= $0 } ?? false
    }

    mutating func merge(_ other: DeletionLedger) {
        for (day, date) in other.days {
            if date > (days[day] ?? .distantPast)
                || (date == days[day] && (other.dayTokens?[day]?.uuidString ?? "") > (dayTokens?[day]?.uuidString ?? "")) {
                days[day] = date
                if let token = other.dayTokens?[day] {
                    if dayTokens == nil { dayTokens = [:] }
                    dayTokens?[day] = token
                } else { dayTokens?[day] = nil }
            }
        }
        if let date = other.erasedAt,
           date > (erasedAt ?? .distantPast)
            || (date == erasedAt && (other.eraseToken?.uuidString ?? "") > (eraseToken?.uuidString ?? "")) {
            erasedAt = date
            eraseToken = other.eraseToken
        }
    }
}

struct AppleSnapshot: Codable {
    var entries: [DayEntrySnapshot]
    var savedAt: Date
    var ownerIdentifier: String?
    var deletions: DeletionLedger?
}

enum SnapshotIssue: Error {
    case invalid, conflict, accountMismatch, legacy, quota, unavailable, waiting

    var messageKey: String {
        switch self {
        case .invalid: return "error.cloud.invalid"
        case .conflict: return "error.cloud.conflict"
        case .accountMismatch: return "error.cloud.account"
        case .legacy: return "error.cloud.legacy"
        case .quota: return "error.cloud.quota"
        case .unavailable: return "error.cloud.unavailable"
        case .waiting: return "error.cloud.waiting"
        }
    }
}

enum SnapshotPolicy {
    // Leave room for the key and property-list overhead within iCloud's 1 MiB quota.
    static let maximumBytes = 1_000_000

    static func validate(_ snapshot: AppleSnapshot) throws {
        guard snapshot.entries.count <= 40_000 else { throw SnapshotIssue.invalid }
        var daysByID: [UUID: String] = [:]
        guard snapshot.ownerIdentifier != "",
              snapshot.deletions?.days.keys.allSatisfy({ DayIdentity.dateComponents(for: $0) != nil }) ?? true else {
            throw SnapshotIssue.invalid
        }
        for entry in snapshot.entries {
            if let day = daysByID[entry.id], day != entry.normalizedDayIdentifier { throw SnapshotIssue.invalid }
            daysByID[entry.id] = entry.normalizedDayIdentifier
            guard let day = entry.dayIdentifier,
                  DayIdentity.dateComponents(for: day) != nil,
                  (1...10).contains(entry.itemCount), (entry.itemCount...10).contains(entry.items.count),
                  entry.score.map({ (1...10).contains($0) }) ?? true,
                  entry.createdAt.timeIntervalSince1970.isFinite,
                  entry.updatedAt.timeIntervalSince1970.isFinite else { throw SnapshotIssue.invalid }
        }
    }

    static func merge(_ snapshots: [DayEntrySnapshot], deletions: DeletionLedger) throws -> [DayEntrySnapshot] {
        var byDay: [String: DayEntrySnapshot] = [:]
        for snapshot in snapshots where !deletions.excludes(snapshot) {
            let day = snapshot.normalizedDayIdentifier
            guard let existing = byDay[day] else { byDay[day] = snapshot; continue }
            byDay[day] = try merge(existing, snapshot)
        }
        return byDay.values.sorted { $0.normalizedDayIdentifier < $1.normalizedDayIdentifier }
    }

    static func merge(_ lhs: DayEntrySnapshot, _ rhs: DayEntrySnapshot) throws -> DayEntrySnapshot {
        var newer = lhs.updatedAt >= rhs.updatedAt ? lhs : rhs
        let older = lhs.updatedAt >= rhs.updatedAt ? rhs : lhs
        // Revisions of one entry respect deliberate edits and cleared fields.
        guard lhs.id != rhs.id else { return newer }
        let olderItems = older.items.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        for item in olderItems where !newer.items.contains(item) {
            if let empty = newer.items.firstIndex(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                newer.items[empty] = item
            } else {
                guard newer.items.count < 10 else { throw SnapshotIssue.conflict }
                newer.items.append(item)
            }
        }
        newer.itemCount = max(lhs.itemCount, rhs.itemCount)
        if newer.items.count < newer.itemCount {
            newer.items += Array(repeating: "", count: newer.itemCount - newer.items.count)
        }
        newer.createdAt = min(lhs.createdAt, rhs.createdAt)
        newer.wasCompleted = lhs.wasCompleted || rhs.wasCompleted
        // A fresh blank card must not unlock a previously completed card.
        if newer.items == older.items && older.isLocked { newer.isLocked = true }
        return newer
    }
}

@MainActor
protocol SnapshotStore {
    func data(forKey key: String) -> Data?
    func set(_ data: Data, forKey key: String)
    func removeObject(forKey key: String)
    func synchronize() -> Bool
}

@MainActor
private struct UbiquitousSnapshotStore: SnapshotStore {
    func data(forKey key: String) -> Data? { NSUbiquitousKeyValueStore.default.data(forKey: key) }
    func set(_ data: Data, forKey key: String) { NSUbiquitousKeyValueStore.default.set(data, forKey: key) }
    func removeObject(forKey key: String) { NSUbiquitousKeyValueStore.default.removeObject(forKey: key) }
    func synchronize() -> Bool { NSUbiquitousKeyValueStore.default.synchronize() }
}

@MainActor
final class AppleSyncManager: ObservableObject {
    enum SignInContext { case initialConnect, deferredConnect }
    static let shared = AppleSyncManager()
    static let snapshotKey = "appleSnapshotEncryptedData.v1"
    static let legacySnapshotKey = "appleSnapshotData"

    @Published private(set) var legacyRestoreAvailable = false
    private let store: any SnapshotStore
    private let cipher: SnapshotCipher
    private var authorizedUser: String?
    private var generation = UUID()
    private var isReconciling = false
    private var validationGeneration = UUID()
    private var didReceiveInitialSync = false
    private var observers: [NSObjectProtocol] = []

    init(store: (any SnapshotStore)? = nil, observeAccountChanges: Bool = true,
         initialSyncReady: Bool = false, cipher: SnapshotCipher? = nil) {
        self.store = store ?? UbiquitousSnapshotStore()
        self.cipher = cipher ?? SnapshotCipher()
        self.didReceiveInitialSync = initialSyncReady
        guard observeAccountChanges else { return }
        observers.append(NotificationCenter.default.addObserver(
            forName: ASAuthorizationAppleIDProvider.credentialRevokedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.disconnect(settings: SettingsStore()) }
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            MainActor.assumeIsolated {
                if reason == NSUbiquitousKeyValueStoreInitialSyncChange {
                    self?.didReceiveInitialSync = true
                } else if reason == NSUbiquitousKeyValueStoreAccountChange {
                    self?.didReceiveInitialSync = false
                    self?.disconnect(settings: SettingsStore())
                    AppIssueCenter.shared.report("error.cloud.account.changed")
                } else if reason == NSUbiquitousKeyValueStoreQuotaViolationChange {
                    AppIssueCenter.shared.report("error.cloud.quota")
                }
            }
        })
    }

    func disconnect(settings: SettingsStore) {
        generation = UUID()
        validationGeneration = UUID()
        authorizedUser = nil
        settings.appleIdConnected = false
        // Keep the prior owner so another sign-in cannot silently upload their journal.
        legacyRestoreAvailable = false
    }

    func validateConnection(modelContext: ModelContext, settings: SettingsStore) async {
        guard settings.appleIdConnected, !settings.appleUserIdentifier.isEmpty, !isReconciling else { return }
        let validation = UUID()
        validationGeneration = validation
        authorizedUser = nil
        let user = settings.appleUserIdentifier
        let token = generation
        do {
            let state = try await ASAuthorizationAppleIDProvider().credentialState(forUserID: user)
            guard token == generation, validation == validationGeneration,
                  settings.appleIdConnected, settings.appleUserIdentifier == user else { return }
            guard state == .authorized else {
                disconnect(settings: settings)
                AppIssueCenter.shared.report("error.cloud.authorization")
                return
            }
            authorizedUser = user
            catchUpSnapshotIfNeeded(modelContext: modelContext, settings: settings, isConnected: true)
        } catch {
            // Local editing continues; no cloud writes until credentials can be checked.
            guard token == generation, validation == validationGeneration else { return }
            authorizedUser = nil
            AppIssueCenter.shared.report("error.cloud.unavailable")
        }
    }

    func reconcileAfterSignIn(modelContext: ModelContext, settings: SettingsStore,
                              context: SignInContext, userIdentifier: String) async {
        guard !isReconciling else { return }
        let previousOwner = settings.appleUserIdentifier
        do {
            let local = try modelContext.fetch(FetchDescriptor<DayEntry>())
            if !previousOwner.isEmpty, previousOwner != userIdentifier,
               (settings.appleSnapshotDeletionPending || local.contains(where: {
                   $0.filledItemCount > 0 || $0.score != nil || $0.isLocked || $0.wasCompleted
               })) {
                throw SnapshotIssue.accountMismatch
            }
            generation = UUID()
            let token = generation
            isReconciling = true
            defer { isReconciling = false }
            settings.appleIdConnected = false
            authorizedUser = userIdentifier
            // Fetch again after every suspension: edits/deletions made while connecting count.
            guard store.synchronize() else { throw SnapshotIssue.unavailable }
            if store.data(forKey: Self.snapshotKey) == nil && store.data(forKey: Self.legacySnapshotKey) == nil {
                try await Task.sleep(for: .milliseconds(750))
                guard store.synchronize() else { throw SnapshotIssue.unavailable }
            }
            guard !Task.isCancelled, token == generation, authorizedUser == userIdentifier else { return }
            let snapshot = try loadSnapshot(owner: userIdentifier, allowLegacy: false)
            settings.appleUserIdentifier = userIdentifier
            if previousOwner != userIdentifier { settings.appleDeletionLedgerData = Data() }
            try reconcile(snapshot, modelContext: modelContext, settings: settings)
            settings.appleIdConnected = true
            settings.appleIdEverConnected = true
            captureSnapshotNow(modelContext: modelContext, settings: settings, isConnected: true)
        } catch SnapshotIssue.legacy {
            settings.appleUserIdentifier = userIdentifier
            settings.appleIdConnected = true
            settings.appleIdEverConnected = true
            report(SnapshotIssue.legacy)
        } catch {
            settings.appleIdConnected = false
            report(error)
        }
    }

    /// Only called after the person explicitly confirms that the unowned legacy copy is theirs.
    func restoreLegacySnapshot(modelContext: ModelContext, settings: SettingsStore) {
        guard canSync(settings), legacyRestoreAvailable else { return }
        do {
            let snapshot = try loadSnapshot(owner: settings.appleUserIdentifier, allowLegacy: true)
            try reconcile(snapshot, modelContext: modelContext, settings: settings)
            try writeSnapshot(modelContext: modelContext, settings: settings, allowingLegacyReplacement: true)
            legacyRestoreAvailable = false
        } catch { report(error) }
    }

    func recordDeletion(dayIdentifiers: [String], all: Bool = false, settings: SettingsStore,
                        modelContext: ModelContext) {
        // Invalidates an in-flight restore before it can reinsert deleted content.
        generation = UUID()
        var ledger = deletionLedger(settings)
        let latestKnownDeletion = (Array(ledger.days.values) + [ledger.erasedAt].compactMap { $0 }).max() ?? .distantPast
        let now = max(Date(), latestKnownDeletion.addingTimeInterval(0.001))
        if all {
            ledger.erasedAt = now
            ledger.eraseToken = UUID()
        } else {
            if ledger.dayTokens == nil { ledger.dayTokens = [:] }
            for day in dayIdentifiers {
                ledger.days[day] = now
                ledger.dayTokens?[day] = UUID()
            }
        }
        persist(ledger, settings: settings)
        settings.appleSnapshotDeletionPending = true
        if canSync(settings) {
            do { try writeSnapshot(modelContext: modelContext, settings: settings) }
            catch { report(error) }
        }
    }

    func captureSnapshotNow(modelContext: ModelContext, settings: SettingsStore, isConnected: Bool) {
        guard isConnected, canSync(settings) else { return }
        do { try writeSnapshot(modelContext: modelContext, settings: settings) }
        catch { report(error) }
    }

    func captureSnapshotOnLockIfNeeded(entry: DayEntry, modelContext: ModelContext,
                                       settings: SettingsStore, isConnected: Bool) {
        guard entry.isLocked else { return }
        captureSnapshotNow(modelContext: modelContext, settings: settings, isConnected: isConnected)
    }

    func captureMidnightSnapshotIfNeeded(modelContext: ModelContext, settings: SettingsStore, isConnected: Bool) {
        handleNextDayTransition(modelContext: modelContext, settings: settings, isConnected: isConnected)
    }

    func handleNextDayTransition(modelContext: ModelContext, settings: SettingsStore, isConnected: Bool) {
        performMidnightMaintenance(modelContext: modelContext, settings: settings,
                                   isConnected: isConnected, shouldSaveSnapshot: true)
    }

    func performMidnightMaintenance(modelContext: ModelContext, settings: SettingsStore,
                                    isConnected: Bool, shouldSaveSnapshot: Bool) {
        do {
            let entries = try modelContext.fetch(FetchDescriptor<DayEntry>())
            let today = DayIdentity.todayIdentifier()
            for entry in entries where entry.normalizedDayIdentifier < today && !entry.isLocked && entry.isComplete {
                entry.isLocked = true
                entry.wasCompleted = true
                entry.updatedAt = Date()
            }
            let emptyEntries = entries.filter {
                !$0.isLocked && !$0.wasCompleted && $0.score == nil && $0.filledItemCount == 0
            }.sorted { $0.normalizedDayIdentifier > $1.normalizedDayIdentifier }
            for entry in emptyEntries.dropFirst(3) { modelContext.delete(entry) }
            try modelContext.save()
            if shouldSaveSnapshot { captureSnapshotNow(modelContext: modelContext, settings: settings, isConnected: isConnected) }
        } catch { AppIssueCenter.shared.report("error.storage") }
    }

    func catchUpSnapshotIfNeeded(modelContext: ModelContext, settings: SettingsStore, isConnected: Bool) {
        guard isConnected, canSync(settings), !isReconciling else { return }
        do {
            let remote = try loadSnapshot(owner: settings.appleUserIdentifier)
            try reconcile(remote, modelContext: modelContext, settings: settings)
            performMidnightMaintenance(modelContext: modelContext, settings: settings,
                                       isConnected: true, shouldSaveSnapshot: true)
        } catch { report(error) }
    }

    private func canSync(_ settings: SettingsStore) -> Bool {
        settings.appleIdConnected && !settings.appleUserIdentifier.isEmpty
            && authorizedUser == settings.appleUserIdentifier
    }

    private func deletionLedger(_ settings: SettingsStore) -> DeletionLedger {
        settings.deletionLedger
    }

    private func persist(_ ledger: DeletionLedger, settings: SettingsStore) {
        settings.deletionLedger = ledger
    }

    private func loadSnapshot(owner: String, allowLegacy: Bool = false) throws -> AppleSnapshot? {
        // A Documents/Drive identity token is not a KVS availability check.
        // KVS may queue encrypted values locally; synchronize never proves delivery.
        guard store.synchronize() else { throw SnapshotIssue.unavailable }
        guard let data = store.data(forKey: Self.snapshotKey) ?? store.data(forKey: Self.legacySnapshotKey),
              !data.isEmpty else { return nil }
        guard data.count <= SnapshotPolicy.maximumBytes else { throw SnapshotIssue.quota }
        let plaintext: Data
        let isEncrypted: Bool
        if let decrypted = try cipher.decrypt(data, owner: owner) {
            plaintext = decrypted
            isEncrypted = true
        } else {
            isEncrypted = false
            legacyRestoreAvailable = true
            guard allowLegacy else { throw SnapshotIssue.legacy }
            plaintext = data
        }
        let snapshot: AppleSnapshot
        do { snapshot = try Self.decoder().decode(AppleSnapshot.self, from: plaintext) }
        catch { throw SnapshotIssue.invalid }
        if let snapshotOwner = snapshot.ownerIdentifier {
            guard snapshotOwner == owner else { throw SnapshotIssue.accountMismatch }
        } else if !allowLegacy { throw SnapshotIssue.legacy }
        // Old versions omitted the civil-day key. Normalize just that known format.
        var normalized = snapshot
        normalized.entries = snapshot.entries.map { entry in
            var entry = entry
            if entry.dayIdentifier == nil { entry.dayIdentifier = DayIdentity.identifier(for: entry.day) }
            return entry
        }
        try SnapshotPolicy.validate(normalized)
        if isEncrypted { legacyRestoreAvailable = false }
        return normalized
    }

    private func reconcile(_ snapshot: AppleSnapshot?, modelContext: ModelContext, settings: SettingsStore) throws {
        guard let snapshot else { return }
        var ledger = deletionLedger(settings)
        ledger.merge(snapshot.deletions ?? DeletionLedger())
        let local = try modelContext.fetch(FetchDescriptor<DayEntry>())
        let merged = try SnapshotPolicy.merge(snapshot.entries + local.map(DayEntrySnapshot.init(from:)), deletions: ledger)
        // Validate the complete merge before mutating any local models.
        guard AppIssueCenter.shared.save(modelContext) else { throw SnapshotIssue.unavailable }
        for entry in local where ledger.excludes(DayEntrySnapshot(from: entry)) { modelContext.delete(entry) }
        for value in merged {
            let matches = local.filter { $0.normalizedDayIdentifier == value.normalizedDayIdentifier && !$0.isDeleted }
            let entry = matches.first(where: { $0.id == value.id }) ?? matches.first
                ?? DayEntry(dayIdentifier: value.normalizedDayIdentifier, itemCount: value.itemCount)
            if entry.modelContext == nil { modelContext.insert(entry) }
            entry.id = value.id
            entry.dayIdentifier = value.normalizedDayIdentifier
            entry.day = DayIdentity.canonicalDate(for: value.normalizedDayIdentifier)
            entry.itemCount = value.itemCount
            entry.items = value.items
            entry.isLocked = value.isLocked
            entry.wasCompleted = value.wasCompleted
            entry.score = value.score
            entry.createdAt = value.createdAt
            entry.updatedAt = value.updatedAt
            entry.acknowledgedDayDeletion = value.acknowledgedDayDeletion
            entry.acknowledgedErasure = value.acknowledgedErasure
            for duplicate in matches where duplicate !== entry { modelContext.delete(duplicate) }
        }
        do { try modelContext.save() }
        catch { modelContext.rollback(); throw error }
        persist(ledger, settings: settings)
    }

    private func writeSnapshot(modelContext: ModelContext, settings: SettingsStore,
                               allowingLegacyReplacement: Bool = false) throws {
        guard AppIssueCenter.shared.save(modelContext) else { return }
        let existing = try loadSnapshot(owner: settings.appleUserIdentifier, allowLegacy: allowingLegacyReplacement)
        guard existing != nil || didReceiveInitialSync else { throw SnapshotIssue.waiting }
        var ledger = deletionLedger(settings)
        ledger.merge(existing?.deletions ?? DeletionLedger())
        let local = try modelContext.fetch(FetchDescriptor<DayEntry>()).map(DayEntrySnapshot.init(from:))
        let entries = try SnapshotPolicy.merge((existing?.entries ?? []) + local, deletions: ledger)
        let snapshot = AppleSnapshot(entries: entries, savedAt: Date(),
                                     ownerIdentifier: settings.appleUserIdentifier, deletions: ledger)
        try SnapshotPolicy.validate(snapshot)
        let plaintext = try Self.encoder().encode(snapshot)
        let data = try cipher.encrypt(plaintext, owner: settings.appleUserIdentifier)
        let legacyBytes = allowingLegacyReplacement ? 0 : (store.data(forKey: Self.legacySnapshotKey)?.count ?? 0)
        guard data.count + legacyBytes <= SnapshotPolicy.maximumBytes else { throw SnapshotIssue.quota }
        // A separate key prevents an old app binary from overwriting the encrypted
        // generation. Remove plaintext only after explicit migration, full encoding
        // and quota validation, with the merged journal already saved locally.
        if allowingLegacyReplacement { store.removeObject(forKey: Self.legacySnapshotKey) }
        store.set(data, forKey: Self.snapshotKey)
        guard store.synchronize() else { throw SnapshotIssue.unavailable }
        persist(ledger, settings: settings)
        // This records a local enqueue, never a server acknowledgement.
        settings.appleLastSnapshotAt = snapshot.savedAt
        settings.appleSnapshotDeletionPending = false
    }

    private func report(_ error: Error) {
        if let issue = error as? SnapshotIssue, case .legacy = issue {
            // This describes a storage format, not a newer journal or lost progress.
            // Startup, foreground and snapshot checks may all discover the same copy.
            // Keep manual restoration in the developer menu without opening an alert.
            legacyRestoreAvailable = true
            return
        }
        let key: String
        if let crypto = error as? SnapshotCryptoError {
            switch crypto {
            case .keyUnavailable, .keychain: key = "error.cloud.key"
            case .authenticationFailed, .unsupportedVersion: key = "error.cloud.invalid"
            }
        } else { key = (error as? SnapshotIssue)?.messageKey ?? "error.storage" }
        AppIssueCenter.shared.report(key)
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        // Numeric Foundation dates preserve subsecond ordering against deletion tombstones.
        encoder.dateEncodingStrategy = .deferredToDate
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let string = try? container.decode(String.self) {
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let date = formatter.date(from: string) { return date }
                formatter.formatOptions = [.withInternetDateTime]
                if let date = formatter.date(from: string) { return date }
            }
            if let timestamp = try? container.decode(Double.self), timestamp.isFinite {
                return Date(timeIntervalSinceReferenceDate: timestamp)
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date value")
        }
        return decoder
    }
}
