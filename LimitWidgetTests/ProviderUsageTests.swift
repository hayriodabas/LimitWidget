import Foundation
import Testing

struct ProviderUsageTests {
    private let now = Date(timeIntervalSince1970: 1_794_600_000)
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var collector: LocalUsageCollector { LocalUsageCollector(homeDirectoryURL: home, allowLiveProbes: false) }
    private var repository: SubscriptionRepository { SubscriptionRepository(fileURL: home.appendingPathComponent("subscriptions.json")) }

    private func openCode() throws -> AISubscription {
        let item = AISubscription(providerKey: "opencode", providerName: "OpenCode", usedAmount: 0,
                                  totalLimit: 100, dataSource: .localAuto)
        let payload = """
        {"usage":{
          "rolling":{"status":"rate-limited","resetsAt":"2026-11-13T20:30:00Z"},
          "weekly":{"percent":81,"resetsAt":"2026-11-15T20:00:00Z"},
          "monthly":{"percent":32,"resetsAt":"2026-11-25T20:00:00Z"}
        }}
        """
        return try #require(collector.applyOpenCodeQuotaData(Data(payload.utf8), to: item, now: now))
    }

    @Test func antigravityDistinguishesRemainingFromPeakUsage() throws {
        let data = """
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
          {"name":"Gemini Models","buckets":[
            {"window":"weekly","remaining_fraction":0.6856},{"window":"5h","remaining_fraction":0.9437}]},
          {"name":"Claude and GPT models","buckets":[
            {"window":"5h","remaining_fraction":1},{"window":"weekly","remaining_fraction":0.50}]}
        ]}}}
        """
        let item = AISubscription(providerKey: "antigravity", providerName: "Antigravity",
                                  usedAmount: 0, totalLimit: 100, dataSource: .localAuto)
        let live = try #require(collector.applyAntigravityQuotaData(Data(data.utf8), to: item, now: now))
        let row = ProviderUsage(live, now: now)
        #expect(row.periods.map(\.percentage) == [31, 6])
        #expect(row.peak?.percentage == 31)
        #expect(row.compactDetail == "Gemini hft · %69 kaldı")
        #expect(live.tooltipLine(now: now) == """
            Antigravity: %31 kullanıldı
            Gemini · haftalık %69 kaldı · 5 saat %94 kaldı
            """)
        #expect(UsageAlertPlanner.plan([live], threshold: 90, notified: [], isEnabled: true, now: now).alerts.isEmpty)
    }

    @Test func oldAntigravityCacheCannotRaiseGeminiUsageOrTriggerAlerts() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        var old = AISubscription(providerKey: "antigravity", providerName: "Antigravity",
                                 usedAmount: 99, totalLimit: 100, dataSource: .localAuto)
        let gemini = QuotaReading(label: "Gemini · 5 saat", usedPercent: 17, resetsAt: now + 3600, window: .fiveHour)
        let other = QuotaReading(label: "Claude/GPT · haftalık", usedPercent: 99, resetsAt: now + 30, window: .weekly)
        let snapshot = LiveQuotaSnapshot(readAt: now, readings: [other, gemini], note: nil, primaryRule: .maximum)
        old = LocalUsageCollector.render(snapshot, onto: old, now: now, status: .live, measuredAt: now)
        old.liveSnapshot = snapshot
        old.lastLiveReadAt = now
        try repository.save([old])
        let loaded = try #require(repository.load()?.first)
        #expect(loaded.usagePercentage == 17)
        #expect(loaded.liveSnapshot?.readings == [gemini])
        #expect(loaded.tooltipLine(now: now) == "Antigravity: %17 kullanıldı\nGemini · 5 saat %83 kaldı")
        #expect(UsageOverview.nextReset(in: [loaded], now: now) == now + 3600)
        #expect(QuotaSummary([ProviderUsage(loaded, now: now)]).average == 17)
        #expect(UsageAlertPlanner.plan([loaded], threshold: 90, notified: [], isEnabled: true, now: now).alerts.isEmpty)
        let stale = collector.collectUsage(for: loaded, now: now + 1)
        #expect(stale.readStatus == .stale)
        #expect(stale.quotaPeriods(now: now + 1).map(\.percentage) == [17])

        old.liveSnapshot?.readings = [other]
        old.displayedReadings = [other]
        try repository.save([old])
        let missing = try #require(repository.load()?.first)
        #expect(missing.readStatus == .unavailable)
        #expect(missing.liveSnapshot == nil)
        #expect(missing.quotaPeriods(now: now).isEmpty)
    }

    @Test func antigravityDistinguishesExhaustedAndMissingPeriods() throws {
        let data = """
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
          {"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":0}]}
        ]}}}
        """
        let item = AISubscription(providerKey: "antigravity", providerName: "Antigravity",
                                  usedAmount: 0, totalLimit: 100, dataSource: .localAuto)
        let live = try #require(collector.applyAntigravityQuotaData(Data(data.utf8), to: item, now: now))
        #expect(live.tooltipLine(now: now) == "Antigravity: %100 kullanıldı\nGemini · 5 saat %0 kaldı")
        #expect(ProviderUsage(live, now: now).compactDetail == "Gemini 5sa · %0 kaldı")
        let manual = AISubscription(providerName: "Antigravity", usedAmount: 18, totalLimit: 100)
        #expect(manual.tooltipLine(now: now) == "Antigravity: %18")
    }

    @Test func openCodeTracksEachResetAndKeepsLastReading() throws {
        let live = try openCode()
        #expect(live.readStatus == .live)
        #expect(live.usagePercentage == 32)
        let row = ProviderUsage(live, now: now)
        #expect(row.secondaryWarning?.percentage == 100)
        #expect(row.compactDetail == "Aylık · Haftalık %81")
        #expect(live.peakPeriod(now: now)?.percentage == 100)
        #expect(UsageOverview.nextReset(in: [live], now: now) == now + 1800)

        let later = now + 1801
        let failed = collector.collectUsage(for: live, now: later)
        #expect(failed.readStatus == .stale)
        #expect(failed.lastLiveReadAt == now)
        #expect(failed.valueMeasuredAt == now)
        #expect(failed.peakPeriod(now: later)?.window == .weekly)
        #expect(failed.quotaPeriods(now: later).map(\.percentage) == [0, 81, 32])
        #expect(UsageOverview.nextReset(in: [failed], now: later) == now + 2 * 86400)
        #expect(UsageAlertPlanner.plan([failed], threshold: 90, notified: [], isEnabled: true, now: later).alerts.isEmpty)
    }

    @Test func missingPeriodsAreNotZeroes() throws {
        let base = try openCode()
        let data = Data(#"{"usage":{"weekly":{"percent":48}}}"#.utf8)
        let item = try #require(collector.applyOpenCodeQuotaData(data, to: base, now: now))
        #expect(item.effectiveWindow == .weekly)
        #expect(item.usagePercentage == 48)
        #expect(item.quotaPeriods(now: now).count == 1)
        let snapshot = LocalUsageCollector.codexSnapshot(
            windows: [.init(orderIndex: 0, usedPercent: 22, minutes: 300, resetsAt: nil)],
            note: nil, readAt: now
        )
        #expect(snapshot.readings.map(\.window) == [.fiveHour])
    }

    @Test func everyClaudeModelParticipatesInPeak() throws {
        let payload = """
        {"type":"control_response","response":{"subtype":"success","response":{"rate_limits":{
           "seven_day":{"utilization":21},"five_hour":null,
           "model_scoped":[{"display_name":"First","utilization":8},{"display_name":"Second","utilization":96}]
        }}}}
        """
        let snapshot = try #require(collector.parseClaudeControlResponse(Data(payload.split(separator: "\n").joined().utf8), readAt: now))
        let item = LocalUsageCollector.render(snapshot, onto: AISubscription.makeDefaultSubscriptions()[0],
                                              now: now, status: .live, measuredAt: now)
        #expect(item.quotaPeriods(now: now).count == 4)
        #expect(item.peakPeriod(now: now)?.name == "Second")
    }

    @Test func pinningChangesPrimaryWithoutLosingLiveSnapshot() throws {
        let live = try openCode()
        let changed = live.selectingWindow(.weekly, now: now + 60)
        #expect(changed.usagePercentage == 81)
        #expect(changed.displayWindow == .weekly)
        #expect(changed.valueMeasuredAt == live.valueMeasuredAt)
        #expect(changed.liveSnapshot == live.liveSnapshot)
        #expect(changed.peakPeriod(now: now)?.percentage == 100)
        let expired = ProviderUsage(live.selectingWindow(.fiveHour, now: now), now: now + 1801)
        #expect(expired.percentText == "%0")
        #expect(expired.peak?.percentage == 81)
    }

    @Test func summarySkipsUnreadableAndHiddenSubscriptions() throws {
        let unreadable = AISubscription.makeDefaultSubscriptions(now: now)[0]
        var hidden = AISubscription(providerName: "Hidden", usedAmount: 99, totalLimit: 100)
        hidden.isEnabled = false
        let rows = [unreadable, hidden].map { ProviderUsage($0, now: now) }
        #expect(QuotaSummary(rows).peak == nil)
        #expect(QuotaSummary(rows).average == nil)
        let summary = QuotaSummary(rows + [ProviderUsage(try openCode(), now: now)])
        #expect(summary.average == 32)
        #expect(summary.trackedCount == 2)
        #expect(summary.next?.nextReset?.window == .fiveHour)
        #expect(summary.peak?.peak?.percentage == 100)
    }

    @Test func filtersAndOrderingUseAllPeriodsAtTheSameInstant() throws {
        let manual = AISubscription(providerName: "Manual", usedAmount: 85, totalLimit: 100, resetsAt: now + 3600)
        let unreadable = AISubscription.makeDefaultSubscriptions(now: now)[0]
        let live = try openCode()
        let items = [manual, unreadable, live]
        let rows = items.map { ProviderUsage($0, now: now) }
        #expect(ProviderUsage.list(rows, filter: .high, order: .usage).map(\.id) == [live.id, manual.id])
        #expect(ProviderUsage.list(rows, filter: .offline, order: .custom).map(\.id) == [unreadable.id])
        #expect(ProviderUsage.list(rows, filter: .all, order: .reset).first?.id == live.id)
        let later = items.map { ProviderUsage($0, now: now + 1801) }
        #expect(ProviderUsage.list(later, filter: .all, order: .reset).map(\.id) == [manual.id, live.id, unreadable.id])
        #expect(ProviderUsage.list(later, filter: .high, order: .usage).first?.id == manual.id)
    }

    @Test @MainActor func deletingLastEntrySurvivesRelaunch() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let store = SubscriptionStore(repository: repository, collector: collector, onDidPersist: {})
        for item in store.subscriptions { store.delete(id: item.id) }
        #expect(try repository.loadOrSeed().isEmpty)
        #expect(try repository.load() == [])
    }

    @Test @MainActor func damagedFileSurvivesRefreshAndCanBeRetried() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let bytes = Data("[{".utf8)
        try bytes.write(to: repository.fileURL)
        let store = SubscriptionStore(repository: repository, collector: collector, onDidPersist: {})
        #expect(store.loadFailed)
        await store.syncLocalUsageAsync()
        #expect(try Data(contentsOf: repository.fileURL) == bytes)
        try repository.save([])
        await store.syncLocalUsageAsync()
        #expect(!store.loadFailed)
        #expect(store.lastErrorMessage == nil)
        #expect(store.subscriptions.isEmpty)
    }

    @Test func duplicateIDsFailBeforeMerge() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let item = try openCode()
        try repository.save([item, item])
        #expect(throws: CocoaError.self) { try repository.loadOrSeed() }
    }

    @Test func manualPlanTextDoesNotCreateExtraQuotas() {
        let item = AISubscription(providerName: "Plan", subtitle: "A: %80 • B: %95",
                                  usedAmount: 19, totalLimit: 100)
        #expect(item.quotaPeriods(now: now).count == 1)
        #expect(item.peakPeriod(now: now)?.percentage == 19)
    }

    @Test @MainActor func editPreservesReadingsAndOrderEvenWithAnOlderDraft() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        var current = try openCode()
        current.sortOrder = 2
        try repository.save([current])
        let store = SubscriptionStore(repository: repository, collector: collector, onDidPersist: {})
        var older = current
        older.liveSnapshot = nil
        older.displayedReadings = nil
        older.sortOrder = 0
        older.isEnabled = false
        store.update(older)
        let saved = try #require(repository.load()?.first)
        #expect(saved.liveSnapshot == current.liveSnapshot)
        #expect(saved.displayedReadings == current.displayedReadings)
        #expect(saved.sortOrder == 2)
        #expect(!saved.isEnabled)
    }
}
