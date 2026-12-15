import Foundation

/// Bir çizim turunda tüm değerler aynı ana göre hesaplanır.
struct ProviderUsage: Identifiable {
    let subscription: AISubscription
    let periods: [QuotaPeriod]
    let primary: QuotaPeriod?
    let peak: QuotaPeriod?
    let nextReset: QuotaPeriod?
    let freshness: String?

    var id: UUID { subscription.id }
    var percentText: String { primary.map { AISubscription.percentText($0.percentage) } ?? "—" }
    var showsRemaining: Bool {
        subscription.dataSource == .localAuto &&
        subscription.effectiveProviderKey == LocalProviderKey.antigravity.rawValue &&
        primary?.name != nil
    }
    var summaryText: String { showsRemaining ? "\(percentText) kullanıldı" : percentText }

    struct ModelQuota: Identifiable {
        let name: String
        let weekly: QuotaPeriod?
        let fiveHour: QuotaPeriod?
        var id: String { name }

        var detail: String {
            let values = [weekly, fiveHour].compactMap { period -> String? in
                guard let period, let window = period.window else { return nil }
                return "\(QuotaPeriod.noun(window)) \(period.remainingText) kaldı"
            }
            return ([name] + values).joined(separator: " · ")
        }
    }

    // CLI sıralaması değişebilir. Eksik dönem boş kalır.
    var modelQuotas: [ModelQuota] {
        guard showsRemaining else { return [] }
        var seen = Set<String>()
        return periods.compactMap { period in
            guard let name = period.name, seen.insert(name).inserted else { return nil }
            return ModelQuota(name: name,
                              weekly: periods.first { $0.name == name && $0.window == .weekly },
                              fiveHour: periods.first { $0.name == name && $0.window == .fiveHour })
        }
    }

    init(_ item: AISubscription, now: Date) {
        subscription = item
        periods = item.quotaPeriods(now: now)
        peak = QuotaPeriod.peak(in: periods)
        primary = item.liveSnapshot?.primaryRule == .maximum ? peak : periods.first(where: \.isPrimary) ?? peak
        nextReset = periods.filter { ($0.resetsAt ?? .distantPast) > now }
            .min { ($0.resetsAt ?? .distantFuture) < ($1.resetsAt ?? .distantFuture) }
        freshness = item.freshnessNote(relativeTo: now)
    }

    /// Dar satırda ana değerin yanında kaybolmaması gereken bir alt kota.
    var secondaryWarning: QuotaPeriod? {
        guard let peak, let primary, peak.percentage > primary.percentage,
              peak.severity != .normal else { return nil }
        return peak
    }

    var compactDetail: String {
        if let freshness { return freshness }
        if showsRemaining, let primary {
            return "\(primary.compactLabel) · \(primary.remainingText) kaldı"
        }
        guard let primary, periods.count > 1 else {
            return subscription.baseSecondaryLine
        }
        let others = periods.filter { $0 != primary && $0 != secondaryWarning }
            .sorted { $0.ratio > $1.ratio }
        return ([primary.compactLabel] + others.map { "\($0.compactLabel) %\($0.percentage)" })
            .joined(separator: " · ")
    }

    enum Order: String, CaseIterable {
        case custom = "Kendi sıram"
        case usage = "En yüksek kullanım"
        case reset = "En yakın yenilenme"
    }

    enum Filter: String, CaseIterable {
        case all = "Tümü"
        case high = "Sınıra yakın"
        case offline = "Güncel değil"
    }

    static func list(_ rows: [Self], filter: Filter, order: Order) -> [Self] {
        let filtered = rows.filter { row in
            switch filter {
            case .all: true
            case .high: (row.peak?.severity ?? .normal) != .normal
            case .offline: row.freshness != nil
            }
        }
        switch order {
        case .custom: return filtered
        case .usage: return filtered.sorted { ($0.peak?.ratio ?? -1) > ($1.peak?.ratio ?? -1) }
        case .reset:
            return filtered.sorted {
                ($0.nextReset?.resetsAt ?? .distantFuture) < ($1.nextReset?.resetsAt ?? .distantFuture)
            }
        }
    }
}

struct QuotaSummary {
    let peak: ProviderUsage?
    let next: ProviderUsage?
    let average: Int?
    let trackedCount: Int
    let outdatedCount: Int

    init(_ rows: [ProviderUsage]) {
        let active = rows.filter(\.subscription.isEnabled)
        trackedCount = active.count
        outdatedCount = rows.count { $0.freshness != nil }
        peak = active.filter { $0.peak != nil }.max { ($0.peak?.ratio ?? 0) < ($1.peak?.ratio ?? 0) }
        next = active.filter { $0.nextReset != nil }.min {
            ($0.nextReset?.resetsAt ?? .distantFuture) < ($1.nextReset?.resetsAt ?? .distantFuture)
        }
        let ratios = active.compactMap(\.primary?.ratio)
        average = ratios.isEmpty ? nil : Int((ratios.reduce(0, +) * 100 / Double(ratios.count)).rounded())
    }
}

extension LocalProviderKey {
    var selectableWindows: [SubscriptionWindowType] {
        switch self {
        case .claudeCode, .codex: [.fiveHour, .weekly]
        case .opencode: [.fiveHour, .weekly, .monthly]
        case .antigravity, .custom: []
        }
    }
}

extension AISubscription {
    func selectingWindow(_ window: SubscriptionWindowType, now: Date = Date()) -> Self {
        guard window != windowType else { return self }
        var updated = self
        updated.windowType = window
        guard dataSource == .localAuto else { return updated }
        if let readings = displayedReadings, !readings.isEmpty, let status = readStatus {
            let measured = valueMeasuredAt ?? lastUpdated
            let snapshot = LiveQuotaSnapshot(
                readAt: measured, readings: readings, note: detailNote,
                primaryRule: liveSnapshot?.primaryRule ?? .matchWindow
            )
            return LocalUsageCollector.render(snapshot, onto: updated, now: now, status: status, measuredAt: measured)
        }
        // Eski kayıtta yalnız önceki dönemin değeri varsa onu yeni dönem adıyla gösterme.
        updated.displayWindow = effectiveWindow
        return updated
    }
}

extension QuotaPeriod {
    var remainingText: String { AISubscription.percentText(100 - percentage) }

    var compactLabel: String {
        guard let name, let window else { return shortLabel }
        return "\(name) \(window.shortLabel.lowercased())"
    }
}
