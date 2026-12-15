import Foundation
import Observation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Abonelik verilerini Application Support JSON dosyasına okuyup yazar.
struct SubscriptionRepository: Sendable {
    static let appGroupIdentifier = "group.com.hayriodabas.LimitWidget"
    static let fileName = "subscriptions.json"

    let fileURL: URL

    init(fileURL: URL = SubscriptionRepository.defaultFileURL()) {
        self.fileURL = fileURL
    }

    static func defaultFileURL() -> URL {
        let realHome = LocalUsageCollector.realHomeDirectoryURL()
        return realHome
            .appendingPathComponent("Library/Application Support/LimitWidget", isDirectory: true)
            .appendingPathComponent(fileName)
    }

    static func widgetContainerFileURL(named name: String = fileName) -> URL {
        let realHome = LocalUsageCollector.realHomeDirectoryURL()
        return realHome
            .appendingPathComponent(
                "Library/Containers/com.hayriodabas.LimitWidget.Widget/Data/Library/Application Support/LimitWidget",
                isDirectory: true
            )
            .appendingPathComponent(name)
    }

    /// Diskten abonelik listesini okur; dosya yoksa nil döner.
    func load() throws -> [AISubscription]? {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let items = try decoder.decode([AISubscription].self, from: data)
        guard Set(items.map(\.id)).count == items.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return items.map(LocalUsageCollector.migrateAntigravityCache)
    }

    /// Yalnızca eksik dosya veya tanınan eski şablon ilk kurulumu tetikler.
    func loadOrSeed(now: Date = Date()) throws -> [AISubscription] {
        if let existing = try load(), !Self.isLegacyStep1Sample(existing) {
            let upgraded = Self.upgradeHeuristicDefaultsIfNeeded(existing, now: now)
            if upgraded.didUpgrade { try save(upgraded.items) }
            return upgraded.items.sorted { $0.sortOrder < $1.sortOrder }
        }
        let defaults = AISubscription.makeDefaultSubscriptions(now: now)
        try save(defaults)
        return defaults
    }

    /// Abonelik listesini atomik olarak JSON dosyasına kaydeder.
    func save(_ subscriptions: [AISubscription]) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(subscriptions)
        try data.write(to: fileURL, options: .atomic)

        if fileURL == Self.defaultFileURL() {
            let widgetURL = Self.widgetContainerFileURL()
            try? FileManager.default.createDirectory(
                at: widgetURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: widgetURL, options: .atomic)
        }
    }

    var themeFileURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("theme.json")
    }

    /// Kayıtlı görünüm temasını (Sistem / Koyu / Açık) okur; yoksa .system döner.
    func loadThemeMode() -> AppThemeMode {
        if FileManager.default.fileExists(atPath: themeFileURL.path),
           let data = try? Data(contentsOf: themeFileURL),
           let mode = try? JSONDecoder().decode(AppThemeMode.self, from: data) {
            return mode
        }
        if fileURL == Self.defaultFileURL() {
            let fallbackThemeURL = Self.widgetContainerFileURL(named: "theme.json")
            if FileManager.default.fileExists(atPath: fallbackThemeURL.path),
               let data = try? Data(contentsOf: fallbackThemeURL),
               let mode = try? JSONDecoder().decode(AppThemeMode.self, from: data) {
                return mode
            }
        }
        return .system
    }

    /// Seçilen görünüm temasını (Sistem / Koyu / Açık) kaydeder.
    func saveThemeMode(_ mode: AppThemeMode) throws {
        let directory = themeFileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(mode)
        try data.write(to: themeFileURL, options: .atomic)

        if fileURL == Self.defaultFileURL() {
            let widgetThemeURL = Self.widgetContainerFileURL(named: "theme.json")
            try? FileManager.default.createDirectory(
                at: widgetThemeURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: widgetThemeURL, options: .atomic)
        }
    }

    private static func isLegacyStep1Sample(_ items: [AISubscription]) -> Bool {
        let legacyIDs: Set<UUID> = [
            UUID(uuidString: "11111111-1111-1111-1111-111111111105")!,
            UUID(uuidString: "11111111-1111-1111-1111-111111111106")!
        ]
        let ids = Set(items.map(\.id))
        return items.count == 6 && legacyIDs.isSubset(of: ids)
    }

    private static func needsHeuristicUpgrade(_ item: AISubscription) -> Bool {
        let claudeID = UUID(uuidString: "11111111-1111-1111-1111-111111111101")!
        let antigravityID = UUID(uuidString: "11111111-1111-1111-1111-111111111102")!
        let opencodeID = UUID(uuidString: "11111111-1111-1111-1111-111111111104")!

        if (item.id == claudeID || item.id == antigravityID) && item.unitLabel == "yanıt" {
            return true
        }
        if item.id == opencodeID
            && item.providerKey == LocalProviderKey.opencode.rawValue
            && item.totalLimit == 20
            && item.unitLabel == "$" {
            return true
        }
        return false
    }

    private static func upgradeHeuristicDefaultsIfNeeded(
        _ items: [AISubscription],
        now: Date
    ) -> (items: [AISubscription], didUpgrade: Bool) {
        let defaultsByID = Dictionary(
            uniqueKeysWithValues: AISubscription.makeDefaultSubscriptions(now: now).map { ($0.id, $0) }
        )
        var didUpgrade = false
        let updated = items.map { item -> AISubscription in
            guard needsHeuristicUpgrade(item), var replacement = defaultsByID[item.id] else {
                return item
            }
            didUpgrade = true
            replacement.isEnabled = item.isEnabled
            replacement.sortOrder = item.sortOrder
            replacement.dataSource = item.dataSource
            return replacement
        }
        return (updated, didUpgrade)
    }
}

/// Ana uygulama ve menü çubuğu arayüzleri için reaktif abonelik deposu.
@MainActor
@Observable
final class SubscriptionStore {
    private(set) var subscriptions: [AISubscription] = []
    var themeMode: AppThemeMode
    private(set) var loadFailed = false
    private(set) var isSyncing = false
    private(set) var lastErrorMessage: String?

    private let repository: SubscriptionRepository
    private let collector: LocalUsageCollector
    private let onDidPersist: @Sendable () -> Void
    private var autoSyncTask: Task<Void, Never>?
    private var needsResync = false

    init(
        repository: SubscriptionRepository = SubscriptionRepository(),
        collector: LocalUsageCollector = LocalUsageCollector(),
        onDidPersist: @escaping @Sendable () -> Void = { SubscriptionStore.reloadWidgets() }
    ) {
        self.repository = repository
        self.collector = collector
        self.onDidPersist = onDidPersist
        self.themeMode = repository.loadThemeMode()
        loadSubscriptions()
    }

    private func loadSubscriptions() {
        do {
            subscriptions = try repository.loadOrSeed()
            loadFailed = false
            lastErrorMessage = nil
        } catch {
            loadFailed = true
            lastErrorMessage = "Sağlayıcı listesi okunamadı. Kayıt dosyası korunuyor."
        }
    }

    func setThemeMode(_ mode: AppThemeMode) {
        themeMode = mode
        do {
            try repository.saveThemeMode(mode)
            onDidPersist()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func cycleThemeMode() {
        setThemeMode(themeMode.nextMode)
    }

    /// Etkin abonelikleri sıralı döndürür.
    var activeSubscriptions: [AISubscription] {
        subscriptions
            .filter(\.isEnabled)
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    /// Tüm okunan dönemler içinde en yüksek doluluk yüzdesi (menü çubuğu rozeti için).
    var highestUsagePercentage: Int {
        activeSubscriptions.compactMap { $0.peakPeriod()?.percentage }.max() ?? 0
    }

    func statusText(now: Date) -> String {
        if loadFailed { return "Liste okunamadı" }
        if isSyncing { return "Kotalar okunuyor…" }
        let automatic = activeSubscriptions.filter { $0.dataSource == .localAuto }
        guard !automatic.isEmpty else { return subscriptions.isEmpty ? "Sağlayıcı yok" : "Otomatik takip yok" }
        let outdated = automatic.count { $0.freshnessNote(relativeTo: now) != nil }
        if outdated > 0 { return "\(outdated) sağlayıcı güncel değil" }
        guard let last = automatic.compactMap(\.valueMeasuredAt).max() else { return "İlk okuma bekleniyor" }
        return "Son okuma · \(AISubscription.agePhrase(since: last, now: now))"
    }

    /// Yerel araç loglarından ve veritabanlarından kullanım verilerini senkron okur.
    func syncLocalUsage(now: Date = Date()) {
        guard !loadFailed else { return }
        subscriptions = collector.refresh(subscriptions, now: now)
        persist()
    }

    /// Ana iş parçacığını kilitlemeden arka planda yerel kullanım verilerini yeniler.
    /// `force` false ise (otomatik tur) ağır CLI sorguları sağlayıcı başına en kısa aralıkla sınırlanır;
    /// kullanıcının başlattığı yenilemeler varsayılan olarak her kaynağı yeniden okur.
    func syncLocalUsageAsync(now: Date = Date(), force: Bool = true) async {
        if loadFailed { loadSubscriptions() }
        guard !loadFailed else { return }
        guard subscriptions.contains(where: { $0.dataSource == .localAuto }) else {
            if lastErrorMessage != nil { persist() }
            return
        }
        guard !isSyncing else {
            if force { needsResync = true }
            return
        }
        isSyncing = true
        defer { isSyncing = false }

        var readAt = now
        var forceNext = force
        repeat {
            needsResync = false
            let snapshot = subscriptions
            let collector = self.collector
            let refreshed = await Task.detached(priority: .utility) { [readAt, forceNext] in
                collector.refresh(snapshot, now: readAt, force: forceNext)
            }.value
            merge(refreshed, from: snapshot)
            persist()
            readAt = Date()
            forceNext = true
        } while needsResync
    }

    private func merge(_ refreshed: [AISubscription], from snapshot: [AISubscription]) {
        let refreshedByID = Dictionary(uniqueKeysWithValues: refreshed.map { ($0.id, $0) })
        let snapshotByID = Dictionary(uniqueKeysWithValues: snapshot.map { ($0.id, $0) })
        for index in subscriptions.indices {
            let current = subscriptions[index]
            guard current.dataSource == .localAuto,
                  let measured = refreshedByID[current.id],
                  let before = snapshotByID[current.id] else {
                continue
            }
            // Ölçüm sürerken kullanıcı sağlayıcıyı veya dönemini değiştirdiyse eski ölçümü yazma; yeniden ölç.
            guard before.dataSource == current.dataSource,
                  before.effectiveProviderKey == current.effectiveProviderKey,
                  before.windowType == current.windowType else {
                needsResync = true
                continue
            }
            var merged = measured
            merged.sortOrder = current.sortOrder
            merged.isEnabled = current.isEnabled
            merged.providerName = current.providerName
            merged.iconName = current.iconName
            subscriptions[index] = merged
        }
    }

    /// Menü çubuğu çalışırken belirli aralıklarla yerel verileri otomatik tazeler.
    func startAutoSync(interval: TimeInterval = 60) {
        autoSyncTask?.cancel()
        autoSyncTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.syncLocalUsageAsync(force: true)
            while !Task.isCancelled, self != nil {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { break }
                await self?.syncLocalUsageAsync(force: false)
            }
        }
    }

    func add(_ subscription: AISubscription) {
        guard !loadFailed, !subscriptions.contains(where: { $0.id == subscription.id }) else { return }
        var newItem = subscription
        newItem.sortOrder = (subscriptions.map(\.sortOrder).max() ?? -1) + 1
        newItem.lastUpdated = Date()
        subscriptions.append(newItem)
        persist()
        if newItem.dataSource == .localAuto {
            Task { await syncLocalUsageAsync() }
        }
    }

    func update(_ subscription: AISubscription) {
        guard let index = subscriptions.firstIndex(where: { $0.id == subscription.id }) else {
            return
        }
        let current = subscriptions[index]
        var updated = subscription
        if current.dataSource == .localAuto, updated.dataSource == .localAuto,
           current.effectiveProviderKey == updated.effectiveProviderKey {
            // Form açıkken tamamlanan okumayı, formun eski kopyasıyla ezme.
            updated = current.selectingWindow(subscription.windowType)
            updated.providerName = subscription.providerName
            updated.iconName = subscription.iconName
            updated.isEnabled = subscription.isEnabled
        } else {
            updated.lastUpdated = Date()
        }
        updated.sortOrder = current.sortOrder
        subscriptions[index] = updated
        persist()
        if updated.dataSource == .localAuto,
           current.dataSource != .localAuto || current.effectiveProviderKey != updated.effectiveProviderKey
           || updated.readStatus != .live || updated.displayWindow != updated.windowType {
            Task { await syncLocalUsageAsync() }
        }
    }

    func delete(id: UUID) {
        subscriptions.removeAll { $0.id == id }
        normalizeSortOrder()
        persist()
    }

    func resetToDefaults() {
        guard !loadFailed else { return }
        subscriptions = AISubscription.makeDefaultSubscriptions()
        persist()
        Task { await syncLocalUsageAsync() }
    }

    /// Tüm abonelikler kullanıcı sırasıyla.
    var orderedSubscriptions: [AISubscription] {
        subscriptions.sorted { $0.sortOrder < $1.sortOrder }
    }

    /// Menü çubuğu ve widget'ta gösterimi açar/kapatır (yeniden ölçüm yapmadan).
    func setEnabled(_ isEnabled: Bool, id: UUID) {
        guard let index = subscriptions.firstIndex(where: { $0.id == id }) else { return }
        subscriptions[index].isEnabled = isEnabled
        persist()
    }

    /// Ana kota dönemini değiştirir ve bilinen okumayı hemen gösterir.
    func setWindowType(_ windowType: SubscriptionWindowType, id: UUID) {
        guard let index = subscriptions.firstIndex(where: { $0.id == id }) else { return }
        guard subscriptions[index].windowType != windowType else { return }
        subscriptions[index] = subscriptions[index].selectingWindow(windowType)
        persist()
        let updated = subscriptions[index]
        guard updated.dataSource == .localAuto else { return }
        // Yalnızca gösterim tercihi değiştiyse sağlayıcıları yeniden sorgulama.
        if updated.readStatus == .live, updated.displayWindow == windowType { return }
        Task { await syncLocalUsageAsync() }
    }

    func canMove(id: UUID, by offset: Int) -> Bool {
        let ordered = orderedSubscriptions
        guard let position = ordered.firstIndex(where: { $0.id == id }) else { return false }
        return ordered.indices.contains(position + offset)
    }

    /// Sağlayıcıyı listede yukarı (-1) veya aşağı (+1) taşır.
    func move(id: UUID, by offset: Int) {
        var ordered = orderedSubscriptions
        guard let position = ordered.firstIndex(where: { $0.id == id }),
              ordered.indices.contains(position + offset) else {
            return
        }
        ordered.swapAt(position, position + offset)
        for index in ordered.indices {
            ordered[index].sortOrder = index
        }
        subscriptions = ordered
        persist()
    }

    private func normalizeSortOrder() {
        for index in subscriptions.indices {
            subscriptions[index].sortOrder = index
        }
    }

    private func persist() {
        guard !loadFailed else { return }
        do {
            try repository.save(subscriptions)
            lastErrorMessage = nil
            onDidPersist()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    nonisolated static func reloadWidgets() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}
