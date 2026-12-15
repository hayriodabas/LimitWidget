import Darwin
import Foundation
import OSLog
import SQLite3

/// Claude Code, Antigravity, Codex ve OpenCode aboneliklerinin canlı kota ve yerel kullanım verilerini okur.
struct LocalUsageCollector: Sendable {
    let homeDirectoryURL: URL
    let allowLiveProbes: Bool

    init(
        homeDirectoryURL: URL = LocalUsageCollector.realHomeDirectoryURL(),
        allowLiveProbes: Bool? = nil
    ) {
        self.homeDirectoryURL = homeDirectoryURL
        if let allowLiveProbes {
            self.allowLiveProbes = allowLiveProbes
        } else {
            self.allowLiveProbes =
                homeDirectoryURL.standardizedFileURL.path == Self.realHomeDirectoryURL().standardizedFileURL.path
        }
    }

    static func realHomeDirectoryURL() -> URL {
        if let pw = getpwuid(getuid()), let dirPtr = pw.pointee.pw_dir {
            let path = String(cString: dirPtr)
            if !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// Tüm yerel otomatik abonelikleri günceller; manuel ve API kayıtlarına dokunmaz.
    /// `force` false ise (otomatik tur) ağır CLI sorguları sağlayıcı başına en kısa aralıkla sınırlanır.
    func refresh(_ subscriptions: [AISubscription], now: Date = Date(), force: Bool = true) -> [AISubscription] {
        let localAutoCount = subscriptions.reduce(0) { $0 + ($1.dataSource == .localAuto ? 1 : 0) }
        guard allowLiveProbes, localAutoCount > 1 else {
            return subscriptions.map { subscription in
                guard subscription.dataSource == .localAuto else {
                    return subscription
                }
                return collectUsage(for: subscription, now: now, force: force)
            }
        }

        let box = LockedSubscriptionBox(items: subscriptions)
        DispatchQueue.concurrentPerform(iterations: subscriptions.count) { index in
            let item = subscriptions[index]
            guard item.dataSource == .localAuto else { return }
            let updated = collectUsage(for: item, now: now, force: force)
            box.set(updated, at: index)
        }
        return box.snapshot()
    }

    /// Tek bir abonelik için uygun kota/kullanım okuyucusunu çalıştırır.
    func collectUsage(for subscription: AISubscription, now: Date = Date(), force: Bool = true) -> AISubscription {
        let effectiveKey = subscription.providerKey == LocalProviderKey.custom.rawValue
            ? AISubscription.inferProviderKey(from: subscription.providerName)
            : subscription.providerKey

        switch effectiveKey {
        case LocalProviderKey.claudeCode.rawValue:
            return collectClaudeUsage(subscription, now: now, force: force)
        case LocalProviderKey.antigravity.rawValue:
            return collectAntigravityUsage(subscription, now: now, force: force)
        case LocalProviderKey.codex.rawValue:
            return collectCodexUsage(subscription, now: now, force: force)
        case LocalProviderKey.opencode.rawValue:
            return collectOpenCodeUsage(subscription, now: now, force: force)
        default:
            return subscription
        }
    }

    // MARK: - Live probe core

    /// Tek bir canlı sorgu denemesinin sonucu; başarısızlık nedeni gizli veri içermez.
    struct ProbeAttempt: Sendable {
        let data: Data?
        let failure: String?

        static func success(_ data: Data) -> ProbeAttempt { ProbeAttempt(data: data, failure: nil) }
        static func failed(_ reason: String) -> ProbeAttempt { ProbeAttempt(data: nil, failure: reason) }
    }

    /// Yerel yedek kaynaktan üretilmiş, ölçüm zamanı bilinen aday değer.
    struct FallbackCandidate: Sendable {
        let snapshot: LiveQuotaSnapshot
        let sampledAt: Date?
    }

    /// Otomatik turlarda aynı sağlayıcının canlı sorgusu en az bu kadar aralıkla yapılır.
    /// Elle yenileme (`force`) bu sınırı aşar.
    static func minimumLiveProbeInterval(for providerKey: String) -> TimeInterval {
        switch providerKey {
        case LocalProviderKey.claudeCode.rawValue:
            // Her sorgu ~200 MB'lık `claude` sürecini açar; kota yüzdesi dakikalar içinde az değişir.
            return 110
        default:
            return 0
        }
    }

    /// Yedek örnek, pencere sıfırlaması bilinmiyorsa en fazla bu kadar eski olabilir.
    static let unverifiedFallbackMaxAge: TimeInterval = 30 * 60

    /// Canlı sorguyu (gerekirse bir kez yeniden deneyerek) çalıştırır; başarısızsa son iyi değeri korur,
    /// yalnız son canlı okumadan daha yeni ve geçerli bir yerel yedeği kabul eder.
    func collectWithLiveSnapshot(
        _ subscription: AISubscription,
        providerKey: String,
        now: Date,
        force: Bool,
        probe: () -> ProbeAttempt,
        parse: (Data, Date) -> LiveQuotaSnapshot?,
        fallback: (AISubscription, Date) -> FallbackCandidate?,
        legacyFallback: ((AISubscription, Date) -> AISubscription)? = nil
    ) -> AISubscription {
        if allowLiveProbes {
            if !force,
               subscription.readStatus == .live,
               let lastLive = subscription.lastLiveReadAt,
               let snapshot = subscription.liveSnapshot,
               now.timeIntervalSince(lastLive) >= 0,
               now.timeIntervalSince(lastLive) < Self.minimumLiveProbeInterval(for: providerKey) {
                return Self.render(snapshot, onto: subscription, now: now, status: .live, measuredAt: lastLive)
            }

            var reasons: [String] = []
            for attemptIndex in 0..<2 {
                if attemptIndex > 0 {
                    Thread.sleep(forTimeInterval: 1.5)
                }
                let started = Date()
                let attempt = probeHook(providerKey) ?? probe()
                let elapsed = Date().timeIntervalSince(started)
                if let data = attempt.data {
                    if let snapshot = parse(data, now) {
                        ProbeLog.success(providerKey, attempt: attemptIndex + 1, seconds: elapsed)
                        var updated = Self.render(snapshot, onto: subscription, now: now, status: .live, measuredAt: now)
                        updated.lastLiveReadAt = now
                        updated.liveSnapshot = snapshot
                        return updated
                    }
                    reasons.append("yanıt ayrıştırılamadı")
                } else {
                    reasons.append(attempt.failure ?? "bilinmeyen hata")
                }
                ProbeLog.failure(providerKey, attempt: attemptIndex + 1, seconds: elapsed, reason: reasons.last ?? "")
            }
        }

        if let candidate = fallback(subscription, now),
           Self.isFallbackAcceptable(candidate, for: subscription, now: now) {
            ProbeLog.fallback(providerKey, kind: "yerel yedek kabul edildi")
            return Self.render(
                candidate.snapshot,
                onto: subscription,
                now: now,
                status: .cached,
                measuredAt: candidate.sampledAt ?? now
            )
        }

        if let snapshot = subscription.liveSnapshot, let lastLive = subscription.lastLiveReadAt {
            ProbeLog.fallback(providerKey, kind: "son canlı değer korundu")
            return Self.render(snapshot, onto: subscription, now: now, status: .stale, measuredAt: lastLive)
        }

        if subscription.unitLabel != "%", let legacyFallback {
            return legacyFallback(subscription, now)
        }

        ProbeLog.fallback(providerKey, kind: "okunamadı")
        var unavailable = subscription
        unavailable.usedAmount = 0
        unavailable.totalLimit = 100
        unavailable.unitLabel = "%"
        unavailable.resetsAt = nil
        unavailable.resetDescription = "Okunamadı"
        unavailable.readStatus = .unavailable
        unavailable.valueMeasuredAt = nil
        unavailable.displayedReadings = nil
        unavailable.lastUpdated = now
        return unavailable
    }

    /// Yedek yalnız son canlı okumadan daha yeniyse ve bilinen pencere sıfırlamasından sonra alındıysa kabul edilir.
    static func isFallbackAcceptable(_ candidate: FallbackCandidate, for subscription: AISubscription, now: Date) -> Bool {
        let lastLive = subscription.lastLiveReadAt
        guard let sampledAt = candidate.sampledAt else {
            // Zamanı bilinmeyen örnek, canlı okuma hiç yoksa ve okumalar kendi sıfırlanma zamanını taşıyorsa kabul edilir.
            return lastLive == nil && candidate.snapshot.readings.contains { $0.resetsAt != nil }
        }
        guard sampledAt <= now.addingTimeInterval(60) else { return false }
        if let lastLive, sampledAt <= lastLive {
            return false
        }

        let selfDescribing = candidate.snapshot.readings.contains { $0.resetsAt != nil }
        if selfDescribing {
            return true
        }

        // Okumalar sıfırlanma zamanı taşımıyorsa (Claude plan geçmişi) pencere başlangıcı son canlı okumadan çıkarılır.
        guard let liveSnapshot = subscription.liveSnapshot else {
            return now.timeIntervalSince(sampledAt) <= unverifiedFallbackMaxAge
        }
        let windowed = candidate.snapshot.readings.filter { $0.window != nil }
        let relevant = windowed.filter { $0.window == subscription.windowType }
        for reading in (relevant.isEmpty ? windowed : relevant) {
            guard let window = reading.window else { continue }
            guard let liveReading = liveSnapshot.readings.first(where: { $0.window == window }),
                  let knownReset = liveReading.resetsAt else {
                if now.timeIntervalSince(sampledAt) > unverifiedFallbackMaxAge { return false }
                continue
            }
            let windowStart: Date
            if knownReset <= now {
                // Bilinen pencere bitti; yeni pencere en erken o sıfırlamada başladı.
                windowStart = knownReset
            } else {
                windowStart = knownReset.addingTimeInterval(-window.windowSeconds)
            }
            if sampledAt < windowStart {
                return false
            }
        }
        return true
    }

    /// Anlık görüntüyü aboneliğin seçili dönemine göre ana değer, alt başlık ve sıfırlanmaya çevirir.
    /// Sıfırlanma zamanı geçmiş pencerelerin yüzdesi 0 kabul edilir (o pencere yenilendi).
    static func render(
        _ snapshot: LiveQuotaSnapshot,
        onto subscription: AISubscription,
        now: Date,
        status: UsageReadStatus,
        measuredAt: Date
    ) -> AISubscription {
        let effective = snapshot.readings.map { reading -> QuotaReading in
            var copy = reading
            if let reset = reading.resetsAt, reset <= now {
                copy.usedPercent = 0
                copy.resetsAt = nil
            }
            return copy
        }

        let primaryIndex: Int?
        switch snapshot.primaryRule {
        case .matchWindow:
            primaryIndex = effective.firstIndex { $0.window == subscription.windowType }
                ?? effective.firstIndex { $0.window == .weekly }
                ?? (effective.isEmpty ? nil : 0)
        case .maximum:
            primaryIndex = effective.indices.reduce(nil as Int?) { best, index in
                guard let best else { return index }
                return effective[index].usedPercent > effective[best].usedPercent ? index : best
            }
        }
        let primary = primaryIndex.map { effective[$0] }

        var updated = subscription
        updated.usedAmount = roundTwo(primary?.usedPercent ?? 0)
        updated.displayWindow = primary?.window
        // Dönem başına değer ve yenilenme: "en dolu dönem" hesabı alt başlığı değil bunu kullanır.
        updated.displayedReadings = effective.enumerated().map { index, reading in
            var copy = reading
            copy.isPrimary = index == primaryIndex
            return copy
        }
        updated.totalLimit = 100
        updated.unitLabel = "%"
        // Eski dolar cinsinden OpenCode kayıtlarında birimi ve dönem başına limiti koru.
        if subscription.effectiveProviderKey == LocalProviderKey.opencode.rawValue,
           subscription.unitLabel == "$", let primary {
            let limit: Double = switch primary.window {
            case .fiveHour: 12
            case .weekly: 30
            default: 60
            }
            updated.unitLabel = "$"
            updated.totalLimit = limit
            updated.usedAmount = roundTwo(primary.usedPercent * limit / 100)
        }
        updated.resetsAt = primary?.resetsAt
        if updated.resetsAt == nil {
            let window = snapshot.primaryRule == .matchWindow ? (primary?.window ?? subscription.windowType) : subscription.windowType
            updated.resetDescription = snapshot.primaryRule == .maximum ? "Antigravity kotası" : idleWindowText(window)
        } else {
            updated.resetDescription = nil
        }

        let parts = effective.map { "\($0.label): %\(Int($0.usedPercent.rounded()))" }
        let noteSuffix = snapshot.note.map { " (\($0))" } ?? ""
        updated.subtitle = parts.joined(separator: " • ") + noteSuffix
        updated.readStatus = status
        updated.valueMeasuredAt = measuredAt
        updated.lastUpdated = now
        return updated
    }

    /// Alt ölçüm etiketindeki kısa pencere adı.
    static func readingWindowSuffix(_ window: SubscriptionWindowType) -> String {
        switch window {
        case .fiveHour: return "5 saat"
        case .daily: return "günlük"
        case .weekly: return "haftalık"
        case .monthly: return "aylık"
        case .creditBalance: return "kredi"
        }
    }

    private static func idleWindowText(_ window: SubscriptionWindowType) -> String {
        switch window {
        case .fiveHour: return "5 saatlik pencere"
        case .weekly: return "Haftalık pencere"
        case .daily: return "Günlük pencere"
        case .monthly: return "Aylık pencere"
        case .creditBalance: return "Kredi bakiyesi"
        }
    }

    private static func roundTwo(_ value: Double) -> Double {
        (value * 100.0).rounded() / 100.0
    }

    /// Test ve tanılama kancası: `LimitWidgetDebugFailLiveProbes` varsayılanı sağlayıcı anahtarlarını
    /// (virgülle, ör. "claude_code,codex") içeriyorsa o sağlayıcının canlı sorgusu başarısız sayılır.
    private func probeHook(_ providerKey: String) -> ProbeAttempt? {
        guard let raw = UserDefaults.standard.string(forKey: "LimitWidgetDebugFailLiveProbes"),
              raw.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }).contains(providerKey) else {
            return nil
        }
        return .failed("test kancası")
    }

    // MARK: - Claude Code

    private func collectClaudeUsage(_ subscription: AISubscription, now: Date, force: Bool) -> AISubscription {
        collectWithLiveSnapshot(
            subscription,
            providerKey: LocalProviderKey.claudeCode.rawValue,
            now: now,
            force: force,
            probe: fetchClaudeLiveControlResponse,
            parse: { data, _ in parseClaudeControlResponse(data) },
            fallback: { _, _ in claudePlanHistoryCandidate() },
            legacyFallback: collectClaudeLocalTranscriptFallback
        )
    }

    /// `claude` CLI `get_usage` yanıtını anlık görüntüye çevirir (yalnız canlı okumada kullanılır).
    func applyClaudeControlResponseData(
        _ data: Data,
        to subscription: AISubscription,
        now: Date
    ) -> AISubscription? {
        guard let snapshot = parseClaudeControlResponse(data, readAt: now) else { return nil }
        var updated = Self.render(snapshot, onto: subscription, now: now, status: .live, measuredAt: now)
        updated.lastLiveReadAt = now
        updated.liveSnapshot = snapshot
        return updated
    }

    func parseClaudeControlResponse(_ data: Data, readAt: Date = Date()) -> LiveQuotaSnapshot? {
        guard let controlObj = firstMatchingJSONLine(in: data, matchingType: "control_response"),
              let outerResponse = controlObj["response"] as? [String: Any],
              (outerResponse["subtype"] as? String) == "success",
              let payload = outerResponse["response"] as? [String: Any],
              let rateLimits = payload["rate_limits"] as? [String: Any] else {
            return nil
        }

        if let available = payload["rate_limits_available"] as? Bool, !available {
            return nil
        }

        let isoWithFractional = makeISOFormatter(fractionalSeconds: true)
        let isoBasic = makeISOFormatter(fractionalSeconds: false)
        func date(_ raw: Any?) -> Date? {
            (raw as? String).flatMap { parseISODate($0, fractional: isoWithFractional, basic: isoBasic) }
        }

        let sevenDayDict = rateLimits["seven_day"] as? [String: Any]
        let fiveHourDict = rateLimits["five_hour"] as? [String: Any]

        var weeklyUtil = doubleValueIfPresent(sevenDayDict?["utilization"])
        var weeklyReset = date(sevenDayDict?["resets_at"])
        var fiveHourUtil = doubleValueIfPresent(fiveHourDict?["utilization"])
        var fiveHourReset = date(fiveHourDict?["resets_at"])
        var scoped: [QuotaReading] = []

        if let limits = rateLimits["limits"] as? [[String: Any]] {
            for item in limits {
                let kind = (item["kind"] as? String)?.lowercased()
                let percent = doubleValueIfPresent(item["percent"]) ?? doubleValueIfPresent(item["utilization"])
                switch kind {
                case "weekly_all":
                    if weeklyUtil == nil { weeklyUtil = percent }
                    if weeklyReset == nil { weeklyReset = date(item["resets_at"]) }
                case "session", "five_hour":
                    if fiveHourUtil == nil { fiveHourUtil = percent }
                    if fiveHourReset == nil { fiveHourReset = date(item["resets_at"]) }
                case "weekly_scoped":
                    let name = ["display_name", "model_display_name", "scope_display_name", "label", "name", "model"]
                        .lazy
                        .compactMap { item[$0] as? String }
                        .first { !$0.isEmpty }
                    if let name, let percent {
                        scoped.append(QuotaReading(label: name, usedPercent: percent, resetsAt: date(item["resets_at"]), window: nil))
                    }
                default:
                    break
                }
            }
        }

        guard weeklyUtil != nil || fiveHourUtil != nil else {
            return nil
        }

        if let scopedModels = rateLimits["model_scoped"] as? [[String: Any]] {
            for model in scopedModels {
                guard let name = model["display_name"] as? String,
                      let percent = doubleValueIfPresent(model["utilization"]) ?? doubleValueIfPresent(model["percent"]) else {
                    continue
                }
                let reading = QuotaReading(label: name, usedPercent: percent, resetsAt: date(model["resets_at"]), window: nil)
                if let index = scoped.firstIndex(where: { $0.label == name }) {
                    scoped[index] = reading
                } else {
                    scoped.append(reading)
                }
            }
        }

        // `five_hour` null: bu hesapta açık 5 saatlik oturum yok; Claude Code /usage ile aynı anlamda %0.
        var readings = [
            QuotaReading(label: "5sa", usedPercent: fiveHourUtil ?? 0, resetsAt: fiveHourReset, window: .fiveHour),
            QuotaReading(label: "Haftalık", usedPercent: weeklyUtil ?? 0, resetsAt: weeklyReset, window: .weekly)
        ]
        // Bir modelin yüksek kullanımı, yanıt sırasına bağlı olarak kaybolmamalı.
        readings.append(contentsOf: scoped)
        return LiveQuotaSnapshot(readAt: readAt, readings: readings, note: nil, primaryRule: .matchWindow)
    }

    /// Claude masaüstü uygulamasının `plan-usage-history.json` son örneği; sıfırlanma bilgisi taşımaz.
    func applyClaudePlanHistoryData(
        _ data: Data,
        to subscription: AISubscription,
        now: Date
    ) -> AISubscription? {
        guard let candidate = parseClaudePlanHistory(data),
              Self.isFallbackAcceptable(candidate, for: subscription, now: now) else {
            return nil
        }
        return Self.render(candidate.snapshot, onto: subscription, now: now, status: .cached, measuredAt: candidate.sampledAt ?? now)
    }

    func parseClaudePlanHistory(_ data: Data) -> FallbackCandidate? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let samples = root["samples"] as? [[String: Any]],
              let latest = samples.last,
              let usageMap = latest["u"] as? [String: Any] else {
            return nil
        }

        let weekly = doubleValueIfPresent(usageMap["sd"])
        let fiveHour = doubleValueIfPresent(usageMap["fh"])
        guard weekly != nil || fiveHour != nil else {
            return nil
        }

        let sampledAt = doubleValueIfPresent(latest["t"]).map { Date(timeIntervalSince1970: $0 / 1000.0) }
        let snapshot = LiveQuotaSnapshot(
            readAt: sampledAt ?? .distantPast,
            readings: [
                QuotaReading(label: "5sa", usedPercent: fiveHour ?? 0, resetsAt: nil, window: .fiveHour),
                QuotaReading(label: "Haftalık", usedPercent: weekly ?? 0, resetsAt: nil, window: .weekly)
            ],
            note: "Önbellek",
            primaryRule: .matchWindow
        )
        // Zamanı olmayan örnek doğrulanamaz; reddedilmesi için çok eski say.
        return FallbackCandidate(snapshot: snapshot, sampledAt: sampledAt ?? .distantPast)
    }

    private func claudePlanHistoryCandidate() -> FallbackCandidate? {
        let planHistoryURL = homeDirectoryURL
            .appendingPathComponent("Library/Application Support/Claude/plan-usage-history.json")
        guard let historyData = try? Data(contentsOf: planHistoryURL) else { return nil }
        return parseClaudePlanHistory(historyData)
    }

    private func fetchClaudeLiveControlResponse() -> ProbeAttempt {
        let candidates = [
            homeDirectoryURL.appendingPathComponent(".local/bin/claude").path,
            "/usr/local/bin/claude",
            "/opt/homebrew/bin/claude",
            homeDirectoryURL.appendingPathComponent("homebrew/bin/claude").path
        ]
        guard let claudeURL = resolveExecutable(candidates: candidates) else {
            return .failed("claude bulunamadı")
        }

        let req = "{\"type\":\"control_request\",\"request_id\":\"usage-1\",\"request\":{\"subtype\":\"get_usage\",\"skip_behaviors\":true}}\n"
        let result = runOneShotProcess(
            executable: claudeURL,
            arguments: [
                "--print",
                "--input-format", "stream-json",
                "--output-format", "stream-json",
                "--verbose",
                "--no-session-persistence",
                "--strict-mcp-config",
                "--mcp-config", "{\"mcpServers\":{}}",
                "--setting-sources", "",
                "--settings", "{\"disableAllHooks\":true}"
            ],
            stdinString: req,
            timeout: 15.0,
            completionMarker: "\"control_response\""
        )
        guard let data = result.data else {
            return .failed(result.failure ?? "çıktı yok")
        }
        if let controlObj = firstMatchingJSONLine(in: data, matchingType: "control_response") {
            let outer = controlObj["response"] as? [String: Any]
            if (outer?["subtype"] as? String) != "success" {
                let message = (outer?["error"] as? String).map { String($0.prefix(120)) } ?? "hata yanıtı"
                return .failed("get_usage: \(message)")
            }
            if let payload = outer?["response"] as? [String: Any],
               let available = payload["rate_limits_available"] as? Bool, !available {
                return .failed("rate_limits_available=false")
            }
            return .success(data)
        }
        return .failed("control_response yok (\(result.failure ?? "çıkış \(result.exitCode.map(String.init) ?? "?")"))")
    }

    private func collectClaudeLocalTranscriptFallback(_ subscription: AISubscription, now: Date) -> AISubscription {
        let projectsDir = homeDirectoryURL
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("projects", isDirectory: true)

        guard FileManager.default.fileExists(atPath: projectsDir.path) else {
            return subscription
        }

        let windowSeconds = subscription.windowType.windowSeconds
        let cutoff = now.addingTimeInterval(-windowSeconds)
        let files = recentFiles(in: projectsDir, suffix: ".jsonl", modifiedAfter: cutoff)

        let isoWithFractional = makeISOFormatter(fractionalSeconds: true)
        let isoBasic = makeISOFormatter(fractionalSeconds: false)

        var uniqueResponses: [String: (date: Date, tokens: Int)] = [:]
        var fallbackIndex = 0

        for file in files {
            enumerateMatchingLines(in: file, containing: "\"usage\"") { line in
                guard let obj = parseJSONDictionary(line),
                      let tsString = obj["timestamp"] as? String,
                      let date = parseISODate(tsString, fractional: isoWithFractional, basic: isoBasic),
                      date >= cutoff,
                      date <= now.addingTimeInterval(60),
                      let message = obj["message"] as? [String: Any],
                      let usage = message["usage"] as? [String: Any] else {
                    return
                }

                let responseKey: String
                if let msgID = message["id"] as? String, !msgID.isEmpty {
                    responseKey = msgID
                } else if let reqID = obj["requestId"] as? String, !reqID.isEmpty {
                    responseKey = reqID
                } else {
                    fallbackIndex += 1
                    responseKey = "row_\(fallbackIndex)"
                }

                let tokens = intValue(usage["input_tokens"])
                    + intValue(usage["output_tokens"])
                    + intValue(usage["cache_creation_input_tokens"])
                    + intValue(usage["cache_read_input_tokens"])

                if let existing = uniqueResponses[responseKey] {
                    uniqueResponses[responseKey] = (min(existing.date, date), max(existing.tokens, tokens))
                } else {
                    uniqueResponses[responseKey] = (date, tokens)
                }
            }
        }

        let turns = uniqueResponses.count
        let totalTokens = uniqueResponses.values.reduce(0) { $0 + $1.tokens }
        let earliestInWindow = uniqueResponses.values.map(\.date).min()

        var updated = subscription
        if subscription.unitLabel == "M token" {
            updated.usedAmount = roundTwoDecimals(Double(totalTokens) / 1_000_000.0)
        } else if subscription.unitLabel == "%" {
            let estimatedCap = subscription.windowType == .fiveHour ? 3000.0 : 15000.0
            updated.usedAmount = roundTwoDecimals(min(Double(turns) / estimatedCap * 100.0, 100.0))
        } else {
            updated.usedAmount = Double(turns)
        }
        updated.subtitle = "Yerel kayıt (\(subscription.windowType.shortLabel)): \(turns) yanıt • \(Self.formatTokenCount(totalTokens))"
        updated.resetsAt = earliestInWindow?.addingTimeInterval(windowSeconds)
        updated.resetDescription = turns == 0 ? "Pencerede kullanım yok" : nil
        updated.lastUpdated = now
        return updated
    }

    // MARK: - Antigravity

    private func collectAntigravityUsage(_ subscription: AISubscription, now: Date, force: Bool) -> AISubscription {
        collectWithLiveSnapshot(
            subscription,
            providerKey: LocalProviderKey.antigravity.rawValue,
            now: now,
            force: force,
            probe: fetchAntigravityLiveQuotaData,
            parse: { data, readAt in parseAntigravityQuota(data, readAt: readAt) },
            fallback: { _, _ in nil },
            legacyFallback: collectAntigravityLocalFallback
        )
    }

    func applyAntigravityQuotaData(
        _ data: Data,
        to subscription: AISubscription,
        now: Date
    ) -> AISubscription? {
        guard let snapshot = parseAntigravityQuota(data, readAt: now) else { return nil }
        var updated = Self.render(snapshot, onto: subscription, now: now, status: .live, measuredAt: now)
        updated.lastLiveReadAt = now
        updated.liveSnapshot = snapshot
        return updated
    }

    /// Cloud Code `retrieveUserQuota` model kovalarını Gemini ve Claude/GPT gruplarına ayırır.
    /// Model başına `remainingFraction`, Antigravity uygulamasının model listesinde gösterdiği değerle aynıdır;
    /// `retrieveUserQuotaSummary` grupları yalnız model kovası yoksa kullanılır (gözlemde bu özet %100 kalan
    /// gösterirken model kovaları %42 kalan gösteriyordu).
    func parseAntigravityQuota(_ data: Data, readAt: Date) -> LiveQuotaSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let isoWithFractional = makeISOFormatter(fractionalSeconds: true)
        let isoBasic = makeISOFormatter(fractionalSeconds: false)
        func date(_ raw: Any?) -> Date? {
            (raw as? String).flatMap { parseISODate($0, fractional: isoWithFractional, basic: isoBasic) }
        }

        struct Group {
            var used: Double?
            var reset: Date?

            mutating func offer(used candidate: Double, reset candidateReset: Date?) {
                if let current = used, candidate <= current {
                    if candidate == current, reset == nil { reset = candidateReset }
                    return
                }
                used = candidate
                reset = candidateReset
            }
        }

        var gemini = Group()
        var claudeGpt = Group()

        if let quota = root["quota"] as? [String: Any],
           let buckets = quota["buckets"] as? [[String: Any]] {
            for bucket in buckets {
                guard let modelID = (bucket["modelId"] as? String)?.lowercased(),
                      !modelID.hasPrefix("chat_"), !modelID.hasPrefix("tab_"),
                      let remaining = doubleValueIfPresent(bucket["remainingFraction"]) else {
                    continue
                }
                let usedPct = max(0.0, min(100.0, (1.0 - remaining) * 100.0))
                if modelID.contains("gemini") {
                    gemini.offer(used: usedPct, reset: date(bucket["resetTime"]))
                } else if modelID.contains("claude") || modelID.contains("gpt") {
                    claudeGpt.offer(used: usedPct, reset: date(bucket["resetTime"]))
                }
            }
        }

        if claudeGpt.used == nil,
           let summary = root["summary"] as? [String: Any],
           let groups = summary["groups"] as? [[String: Any]] {
            for group in groups {
                let name = ((group["displayName"] as? String) ?? "").lowercased()
                guard name.contains("claude") || name.contains("gpt") else { continue }
                for bucket in group["buckets"] as? [[String: Any]] ?? [] {
                    guard let remaining = doubleValueIfPresent(bucket["remainingFraction"]) else { continue }
                    let usedPct = max(0.0, min(100.0, (1.0 - remaining) * 100.0))
                    claudeGpt.offer(used: usedPct, reset: date(bucket["resetTime"]))
                }
            }
        }

        guard gemini.used != nil || claudeGpt.used != nil else {
            return nil
        }

        // Pencere, yenilenmeye kalan süreden çıkarılır: ≤ 6 saat → 5 saatlik, > 1 gün → haftalık.
        // (Gözlem: Gemini modelleri 5 saatte, Claude/GPT modelleri haftada bir yenileniyor.)
        func window(for reset: Date?) -> SubscriptionWindowType? {
            guard let reset else { return nil }
            let remaining = reset.timeIntervalSince(readAt)
            if remaining <= 6 * 3600 { return .fiveHour }
            if remaining > 24 * 3600 { return .weekly }
            return nil
        }

        let geminiWindow = window(for: gemini.reset)
        let claudeGptWindow = window(for: claudeGpt.reset)
        // Gruplar farklı pencerelerdeyse etikete pencere eklenir ("Gemini · 5 saat"); aynıysa satır başlığı yeterlidir.
        let windowsDiffer = geminiWindow != nil && claudeGptWindow != nil && geminiWindow != claudeGptWindow
        func label(_ name: String, _ window: SubscriptionWindowType?) -> String {
            guard windowsDiffer, let window else { return name }
            return "\(name) · \(Self.readingWindowSuffix(window))"
        }

        var readings: [QuotaReading] = []
        if let used = gemini.used {
            readings.append(QuotaReading(label: label("Gemini", geminiWindow), usedPercent: used,
                                         resetsAt: gemini.reset, window: geminiWindow))
        }
        if let used = claudeGpt.used {
            readings.append(QuotaReading(label: label("Claude/GPT", claudeGptWindow), usedPercent: used,
                                         resetsAt: claudeGpt.reset, window: claudeGptWindow))
        }
        return LiveQuotaSnapshot(readAt: readAt, readings: readings, note: nil, primaryRule: .maximum)
    }

    private func fetchAntigravityLiveQuotaData() -> ProbeAttempt {
        let omniRouteDir = homeDirectoryURL.appendingPathComponent(".omniroute", isDirectory: true)
        let dbURL = omniRouteDir.appendingPathComponent("storage.sqlite")
        let envURL = omniRouteDir.appendingPathComponent(".env")
        let serverJSCandidates = [
            homeDirectoryURL.appendingPathComponent(".npm-global/lib/node_modules/omniroute/dist/open-sse/mcp-server/server.js").path,
            "/opt/homebrew/lib/node_modules/omniroute/dist/open-sse/mcp-server/server.js",
            "/usr/local/lib/node_modules/omniroute/dist/open-sse/mcp-server/server.js"
        ]
        guard let serverJSPath = serverJSCandidates.first(where: { FileManager.default.fileExists(atPath: $0) }),
              FileManager.default.fileExists(atPath: dbURL.path),
              FileManager.default.fileExists(atPath: envURL.path) else {
            return .failed("OmniRoute kurulu değil")
        }

        let nodeCandidates = [
            "/usr/local/bin/node",
            homeDirectoryURL.appendingPathComponent(".local/bin/node").path,
            homeDirectoryURL.appendingPathComponent(".hermes/node/bin/node").path,
            homeDirectoryURL.appendingPathComponent("homebrew/bin/node").path,
            "/opt/homebrew/bin/node"
        ]
        guard let nodeURL = resolveExecutable(candidates: nodeCandidates) else {
            return .failed("node bulunamadı")
        }

        let jsScript = """
        import fs from "fs";
        import path from "path";
        import crypto from "crypto";
        import { DatabaseSync } from "node:sqlite";

        const home = process.env.LIMITWIDGET_HOME || process.env.HOME;
        const serverPath = process.env.OMNIROUTE_SERVER_JS;
        const srv = fs.readFileSync(serverPath, "utf8");
        const edIdx = srv.indexOf("EMBEDDED_DEFAULTS = {");
        if (edIdx === -1) process.exit(2);
        const edSlice = srv.slice(edIdx, edIdx + 8000);
        const mask = "omniroute-public-v1";
        function extractArr(name) {
          const m = edSlice.match(new RegExp(name + ":\\\\s*\\\\[([0-9,\\\\s]+)\\\\]"));
          if (!m) return null;
          const bytes = m[1].split(",").map(s => parseInt(s.trim(), 10)).filter(n => !Number.isNaN(n));
          return Buffer.from(bytes.map((b, i) => b ^ mask.charCodeAt(i % mask.length))).toString("utf8");
        }
        const cid = extractArr("antigravity_id");
        const csec = extractArr("antigravity_alt");
        if (!cid || !csec) process.exit(2);

        let secret = null;
        for (const line of fs.readFileSync(path.join(home, ".omniroute", ".env"), "utf8").split("\\n")) {
          if (line.trim().startsWith("STORAGE_ENCRYPTION_KEY=")) {
            secret = line.trim().split("=", 2)[1].replace(/^["'](.*)["']$/, "$1");
          }
        }
        if (!secret) process.exit(3);
        const key = crypto.scryptSync(secret, "omniroute-field-encryption-v1", 32);
        function dec(v) {
          if (!v || !v.startsWith("enc:v1:")) return v;
          const [ivHex, encHex, tagHex] = v.slice(7).split(":");
          const d = crypto.createDecipheriv("aes-256-gcm", key, Buffer.from(ivHex, "hex"));
          d.setAuthTag(Buffer.from(tagHex, "hex"));
          return d.update(encHex, "hex", "utf8") + d.final("utf8");
        }

        const db = new DatabaseSync(path.join(home, ".omniroute", "storage.sqlite"), { readOnly: true });
        const row = db.prepare(
          "SELECT provider, refresh_token, project_id FROM provider_connections WHERE provider IN ('antigravity', 'agy') AND is_active = 1 AND refresh_token IS NOT NULL ORDER BY CASE WHEN provider = 'antigravity' THEN 0 ELSE 1 END LIMIT 1"
        ).get();
        if (!row) process.exit(4);
        const rt = dec(row.refresh_token);
        if (!rt) process.exit(4);

        const tokRes = await fetch("https://oauth2.googleapis.com/token", {
          method: "POST",
          headers: { "Content-Type": "application/x-www-form-urlencoded" },
          body: new URLSearchParams({
            client_id: cid,
            client_secret: csec,
            refresh_token: rt,
            grant_type: "refresh_token"
          }),
          signal: AbortSignal.timeout(9000)
        });
        if (!tokRes.ok) process.exit(5);
        const tokData = await tokRes.json();
        const accessToken = tokData.access_token;
        if (!accessToken) process.exit(5);

        async function postQuota(endpoint) {
          const res = await fetch(`https://daily-cloudcode-pa.googleapis.com/v1internal:${endpoint}`, {
            method: "POST",
            headers: {
              "Authorization": `Bearer ${accessToken}`,
              "Content-Type": "application/json",
              "User-Agent": "antigravity/1.104.0 (darwin; arm64)"
            },
            body: JSON.stringify(row.project_id ? { project: row.project_id } : {}),
            signal: AbortSignal.timeout(9000)
          });
          return res.ok ? await res.json() : null;
        }

        const [summary, quota] = await Promise.all([
          postQuota("retrieveUserQuotaSummary"),
          postQuota("retrieveUserQuota")
        ]);
        if (!summary && !quota) process.exit(6);
        process.stdout.write(JSON.stringify({ summary, quota }) + "\\n");
        """

        let result = runOneShotProcess(
            executable: nodeURL,
            arguments: ["--no-warnings", "--input-type=module", "-e", jsScript],
            stdinString: nil,
            extraEnv: [
                "LIMITWIDGET_HOME": homeDirectoryURL.path,
                "OMNIROUTE_SERVER_JS": serverJSPath
            ],
            timeout: 20.0
        )
        if let data = result.data, result.exitCode == 0 {
            return .success(data)
        }
        switch result.exitCode {
        case 2: return .failed("OmniRoute istemci bilgisi okunamadı")
        case 3: return .failed("OmniRoute anahtarı yok")
        case 4: return .failed("OmniRoute'ta etkin Antigravity hesabı yok")
        case 5: return .failed("Google oturumu yenilenemedi")
        case 6: return .failed("kota uç noktaları yanıt vermedi")
        default: return .failed(result.failure ?? "node çıkış \(result.exitCode.map(String.init) ?? "?")")
        }
    }

    private func collectAntigravityLocalFallback(_ subscription: AISubscription, now: Date) -> AISubscription {
        let brainDir = homeDirectoryURL
            .appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent("antigravity", isDirectory: true)
            .appendingPathComponent("brain", isDirectory: true)

        guard FileManager.default.fileExists(atPath: brainDir.path) else {
            return subscription
        }

        let windowSeconds = subscription.windowType.windowSeconds
        let cutoff = now.addingTimeInterval(-windowSeconds)
        let files = antigravityTranscriptFiles(in: brainDir, modifiedAfter: cutoff)

        let isoWithFractional = makeISOFormatter(fractionalSeconds: true)
        let isoBasic = makeISOFormatter(fractionalSeconds: false)

        var turns = 0
        var earliestInWindow: Date?

        for file in files {
            enumerateMatchingLines(in: file, containing: "PLANNER_RESPONSE") { line in
                guard let obj = parseJSONDictionary(line),
                      (obj["type"] as? String) == "PLANNER_RESPONSE",
                      let createdString = obj["created_at"] as? String,
                      let date = parseISODate(createdString, fractional: isoWithFractional, basic: isoBasic),
                      date >= cutoff,
                      date <= now.addingTimeInterval(60) else {
                    return
                }

                turns += 1
                if let currentEarliest = earliestInWindow {
                    if date < currentEarliest { earliestInWindow = date }
                } else {
                    earliestInWindow = date
                }
            }
        }

        var updated = subscription
        if subscription.unitLabel == "%" {
            updated.usedAmount = roundTwoDecimals(min(Double(turns) / 200.0 * 100.0, 100.0))
        } else {
            updated.usedAmount = Double(turns)
        }
        updated.subtitle = "Yerel ajan kaydı • \(turns) adım (\(subscription.windowType.shortLabel))"
        updated.resetsAt = earliestInWindow?.addingTimeInterval(windowSeconds)
        updated.resetDescription = turns == 0 ? "Pencerede kullanım yok" : nil
        updated.lastUpdated = now
        return updated
    }

    // MARK: - Codex

    private func collectCodexUsage(_ subscription: AISubscription, now: Date, force: Bool) -> AISubscription {
        collectWithLiveSnapshot(
            subscription,
            providerKey: LocalProviderKey.codex.rawValue,
            now: now,
            force: force,
            probe: fetchCodexLiveRateLimits,
            parse: { data, readAt in parseCodexAppServerData(data, readAt: readAt) },
            fallback: { _, _ in
                let codexDir = homeDirectoryURL.appendingPathComponent(".codex", isDirectory: true)
                guard FileManager.default.fileExists(atPath: codexDir.path) else { return nil }
                // Yedekte model adı değil, son canlı okumanın plan etiketi ("Plus") gösterilir; bilinmiyorsa etiket yok.
                return latestCodexSnapshot(in: codexDir, planNote: subscription.liveSnapshot?.note)
            }
        )
    }

    func applyCodexAppServerData(
        _ data: Data,
        to subscription: AISubscription,
        now: Date
    ) -> AISubscription? {
        guard let snapshot = parseCodexAppServerData(data, readAt: now) else { return nil }
        var updated = Self.render(snapshot, onto: subscription, now: now, status: .live, measuredAt: now)
        updated.lastLiveReadAt = now
        updated.liveSnapshot = snapshot
        return updated
    }

    func parseCodexAppServerData(_ data: Data, readAt: Date) -> LiveQuotaSnapshot? {
        guard let linesText = String(data: data, encoding: .utf8) else {
            return nil
        }

        var targetResult: [String: Any]?
        for rawLine in linesText.split(whereSeparator: \.isNewline) {
            guard let obj = parseJSONDictionary(String(rawLine)),
                  let idNum = obj["id"] as? NSNumber,
                  idNum.intValue == 2,
                  let result = obj["result"] as? [String: Any] else {
                continue
            }
            targetResult = result
            break
        }

        guard let result = targetResult else {
            return nil
        }

        let byLimitID = result["rateLimitsByLimitId"] as? [String: Any]
        let topLevel = result["rateLimits"] as? [String: Any]
        guard let rateLimits = topLevel ?? (byLimitID?["codex"] as? [String: Any]) else {
            return nil
        }

        let planType = ((rateLimits["planType"] as? String) ?? (topLevel?["planType"] as? String))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let formattedPlan = planType.flatMap { $0.isEmpty ? nil : $0.capitalized }

        let windows = [rateLimits["primary"], rateLimits["secondary"]].enumerated().compactMap { index, raw -> CodexWindow? in
            guard let dict = raw as? [String: Any],
                  let used = doubleValueIfPresent(dict["usedPercent"]) else { return nil }
            return CodexWindow(
                orderIndex: index,
                usedPercent: used,
                minutes: doubleValueIfPresent(dict["windowDurationMins"]),
                resetsAt: epochDate(dict["resetsAt"])
            )
        }
        guard !windows.isEmpty else { return nil }
        return Self.codexSnapshot(windows: windows, note: formattedPlan, readAt: readAt)
    }

    struct CodexWindow: Sendable {
        let orderIndex: Int
        let usedPercent: Double
        let minutes: Double?
        let resetsAt: Date?
    }

    /// Codex pencerelerini sıraya değil süreye göre eşler: 300 dk → 5 saat, 10080 dk → haftalık.
    /// Süre yoksa eski sıra varsayımı kullanılır (birincil 5 saat, ikincil haftalık).
    static func codexSnapshot(windows: [CodexWindow], note: String?, readAt: Date) -> LiveQuotaSnapshot {
        func classify(_ window: CodexWindow) -> SubscriptionWindowType {
            guard let minutes = window.minutes, minutes > 0 else {
                return window.orderIndex == 0 ? .fiveHour : .weekly
            }
            if minutes <= 6 * 60 { return .fiveHour }
            if minutes <= 2 * 24 * 60 { return .daily }
            if minutes <= 8 * 24 * 60 { return .weekly }
            return .monthly
        }

        var byWindow: [SubscriptionWindowType: CodexWindow] = [:]
        for window in windows {
            let kind = classify(window)
            if byWindow[kind] == nil { byWindow[kind] = window }
        }

        let order: [(SubscriptionWindowType, String)] = [
            (.fiveHour, "5sa"), (.daily, "Gün"), (.weekly, "Haftalık"), (.monthly, "Ay")
        ]
        var readings: [QuotaReading] = []
        for (kind, label) in order {
            if let window = byWindow[kind] {
                readings.append(QuotaReading(label: label, usedPercent: window.usedPercent, resetsAt: window.resetsAt, window: kind))
            }
        }
        return LiveQuotaSnapshot(readAt: readAt, readings: readings, note: note, primaryRule: .matchWindow)
    }

    private func fetchCodexLiveRateLimits() -> ProbeAttempt {
        let candidates = [
            homeDirectoryURL.appendingPathComponent(".npm-global/bin/codex").path,
            "/Applications/Codex.app/Contents/Resources/codex",
            homeDirectoryURL.appendingPathComponent(".local/bin/codex").path,
            "/usr/local/bin/codex",
            "/opt/homebrew/bin/codex",
            homeDirectoryURL.appendingPathComponent("homebrew/bin/codex").path
        ]
        guard let codexURL = resolveExecutable(candidates: candidates) else {
            return .failed("codex bulunamadı")
        }

        let process = Process()
        process.executableURL = codexURL
        process.arguments = ["app-server"]
        process.environment = enrichedEnvironment()

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return .failed("codex başlatılamadı")
        }

        let rpcPayload = [
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"clientInfo\":{\"name\":\"LimitWidget\",\"version\":\"1.0\"}}}",
            "{\"jsonrpc\":\"2.0\",\"method\":\"initialized\",\"params\":{}}",
            "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"account/rateLimits/read\",\"params\":{}}"
        ].joined(separator: "\n") + "\n"

        if let data = rpcPayload.data(using: .utf8) {
            try? stdinPipe.fileHandleForWriting.write(contentsOf: data)
        }

        let state = LockedCodexBuffer()
        let semaphore = DispatchSemaphore(value: 0)
        let stdoutHandle = stdoutPipe.fileHandleForReading

        stdoutHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                semaphore.signal()
                return
            }
            if state.appendAndCheckReady(chunk) {
                semaphore.signal()
            }
        }

        let waitResult = semaphore.wait(timeout: .now() + 12.0)
        stdoutHandle.readabilityHandler = nil
        try? stdinPipe.fileHandleForWriting.close()
        if process.isRunning {
            process.terminate()
        }
        process.waitUntilExit()

        guard let matched = state.matchedData() else {
            return .failed(waitResult == .timedOut ? "zaman aşımı (12 sn)" : "yanıt gelmeden kapandı")
        }
        if let obj = try? JSONSerialization.jsonObject(with: matched) as? [String: Any],
           let error = obj["error"] as? [String: Any] {
            let message = (error["message"] as? String).map { String($0.prefix(120)) } ?? "hata"
            return .failed("rateLimits/read: \(message)")
        }
        return .success(matched)
    }

    private func latestCodexSnapshot(in codexDir: URL, planNote: String?) -> FallbackCandidate? {
        var candidates: [(url: URL, model: String?)] = []
        let dbURL = codexDir.appendingPathComponent("state_5.sqlite")

        if FileManager.default.fileExists(atPath: dbURL.path) {
            withReadOnlySQLite(at: dbURL) { db in
                let sql = "SELECT rollout_path, COALESCE(model, '') FROM threads WHERE rollout_path != '' ORDER BY updated_at DESC LIMIT 10"
                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                    return
                }
                defer { sqlite3_finalize(stmt) }

                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let pathPtr = sqlite3_column_text(stmt, 0) else { continue }
                    let rawPath = String(cString: pathPtr)
                    let fileURL = resolveCodexRolloutURL(rawPath, codexDir: codexDir)
                    let modelText = sqlite3_column_text(stmt, 1).map { String(cString: $0) }
                    let cleanModel = (modelText?.isEmpty == false) ? modelText : nil
                    candidates.append((fileURL, cleanModel))
                }
            }
        }

        if candidates.isEmpty {
            let sessionsDir = codexDir.appendingPathComponent("sessions", isDirectory: true)
            let files = recentFiles(in: sessionsDir, suffix: ".jsonl", modifiedAfter: .distantPast)
                .sorted { fileModificationDate($0) > fileModificationDate($1) }
            candidates = files.prefix(10).map { ($0, nil) }
        }

        let isoWithFractional = makeISOFormatter(fractionalSeconds: true)
        let isoBasic = makeISOFormatter(fractionalSeconds: false)

        // En yeni rollout'tan değil, en yeni zaman damgalı hız sınırı satırından al.
        var best: (date: Date?, rateLimits: [String: Any], model: String?)?
        for candidate in candidates {
            guard FileManager.default.fileExists(atPath: candidate.url.path) else { continue }
            var lastRateLimits: [String: Any]?
            var lastDate: Date?
            enumerateMatchingLines(in: candidate.url, containing: "rate_limits") { line in
                guard let obj = parseJSONDictionary(line),
                      let payload = obj["payload"] as? [String: Any],
                      let rateLimits = payload["rate_limits"] as? [String: Any] else {
                    return
                }
                lastRateLimits = rateLimits
                lastDate = (obj["timestamp"] as? String).flatMap {
                    parseISODate($0, fractional: isoWithFractional, basic: isoBasic)
                }
            }
            guard let rateLimits = lastRateLimits else { continue }
            if let current = best {
                if let lastDate, let currentDate = current.date, lastDate > currentDate {
                    best = (lastDate, rateLimits, candidate.model)
                }
            } else {
                best = (lastDate, rateLimits, candidate.model)
            }
        }

        guard let best else { return nil }
        let windows = [best.rateLimits["primary"], best.rateLimits["secondary"]].enumerated().compactMap { index, raw -> CodexWindow? in
            guard let dict = raw as? [String: Any] else { return nil }
            return CodexWindow(
                orderIndex: index,
                usedPercent: doubleValue(dict["used_percent"]),
                minutes: doubleValueIfPresent(dict["window_minutes"]),
                resetsAt: epochDate(dict["resets_at"])
            )
        }
        guard !windows.isEmpty else { return nil }
        let snapshot = Self.codexSnapshot(windows: windows, note: planNote, readAt: best.date ?? .distantPast)
        return FallbackCandidate(snapshot: snapshot, sampledAt: best.date)
    }

    private func resolveCodexRolloutURL(_ rawPath: String, codexDir: URL) -> URL {
        if FileManager.default.fileExists(atPath: rawPath) {
            return URL(fileURLWithPath: rawPath)
        }
        if let range = rawPath.range(of: "/.codex/") {
            let relative = String(rawPath[range.upperBound...])
            return codexDir.appendingPathComponent(relative)
        }
        return URL(fileURLWithPath: rawPath)
    }

    // MARK: - OpenCode

    private func collectOpenCodeUsage(_ subscription: AISubscription, now: Date, force: Bool) -> AISubscription {
        collectWithLiveSnapshot(
            subscription,
            providerKey: LocalProviderKey.opencode.rawValue,
            now: now,
            force: force,
            probe: {
                guard let data = fetchOpenCodeLiveQuota() else { return .failed("OpenCode kotası alınamadı") }
                return .success(data)
            },
            parse: parseOpenCodeQuota,
            fallback: { _, _ in nil },
            legacyFallback: collectOpenCodeLocalDBFallback
        )
    }

    func applyOpenCodeQuotaData(
        _ data: Data,
        to subscription: AISubscription,
        now: Date
    ) -> AISubscription? {
        guard let snapshot = parseOpenCodeQuota(data, readAt: now) else { return nil }
        var updated = Self.render(snapshot, onto: subscription, now: now, status: .live, measuredAt: now)
        updated.lastLiveReadAt = now
        updated.liveSnapshot = snapshot
        return updated
    }

    private func parseOpenCodeQuota(_ data: Data, readAt: Date) -> LiveQuotaSnapshot? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let usage = root["usage"] as? [String: Any] else {
            return nil
        }

        let isoWithFractional = makeISOFormatter(fractionalSeconds: true)
        let isoBasic = makeISOFormatter(fractionalSeconds: false)

        func parseWindow(_ dict: [String: Any]?) -> (percent: Double, resetAt: Date?)? {
            guard let dict else { return nil }
            let status = (dict["status"] as? String ?? "ok").lowercased()
            let resetAt = (dict["resetsAt"] as? String).flatMap {
                parseISODate($0, fractional: isoWithFractional, basic: isoBasic)
            }
            if status == "rate-limited" {
                return (100.0, resetAt)
            }
            guard let pct = doubleValueIfPresent(dict["percent"]) else {
                return nil
            }
            return (max(0.0, min(100.0, pct)), resetAt)
        }

        let windows: [(String, SubscriptionWindowType)] = [
            ("rolling", .fiveHour), ("weekly", .weekly), ("monthly", .monthly)
        ]
        let readings = windows.compactMap { key, window -> QuotaReading? in
            guard let value = parseWindow(usage[key] as? [String: Any]) else { return nil }
            return QuotaReading(
                label: window.shortLabel, usedPercent: value.percent,
                resetsAt: value.resetAt, window: window
            )
        }
        guard !readings.isEmpty else { return nil }
        let note = readings.first { $0.window == .monthly }.flatMap { monthly -> String? in
            guard monthly.resetsAt.map({ $0 > readAt }) ?? true else { return nil }
            let dollars = roundTwoDecimals(monthly.usedPercent / 100 * 60)
            return "$\(AISubscription.formatNumber(dollars))/$60"
        }
        return LiveQuotaSnapshot(readAt: readAt, readings: readings, note: note, primaryRule: .matchWindow)
    }

    private func fetchOpenCodeLiveQuota() -> Data? {
        let authURL = homeDirectoryURL
            .appendingPathComponent(".local/share/opencode/auth.json")
        guard let authData = try? Data(contentsOf: authURL),
              let authRoot = try? JSONSerialization.jsonObject(with: authData) as? [String: Any] else {
            return nil
        }

        let goEntry = authRoot["opencode-go"] as? [String: Any]
        let defaultEntry = authRoot["opencode"] as? [String: Any]
        guard let apiKey = (goEntry?["key"] as? String) ?? (defaultEntry?["key"] as? String),
              !apiKey.isEmpty,
              let url = URL(string: "https://opencode.ai/zen/go/v1/usage") else {
            return nil
        }

        var request = URLRequest(url: url, timeoutInterval: 8.0)
        request.httpMethod = "GET"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("opencode/latest/1.4.3/cli", forHTTPHeaderField: "User-Agent")
        request.setValue("desktop", forHTTPHeaderField: "x-opencode-client")
        request.setValue("global", forHTTPHeaderField: "x-opencode-project")
        request.setValue("ses_limitwidget", forHTTPHeaderField: "x-opencode-session")

        let box = LockedDataBox()
        let semaphore = DispatchSemaphore(value: 0)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8.0
        config.timeoutIntervalForResource = 8.0
        let session = URLSession(configuration: config)

        let task = session.dataTask(with: request) { data, response, _ in
            defer { semaphore.signal() }
            if let http = response as? HTTPURLResponse,
               (200..<300).contains(http.statusCode),
               let data {
                box.set(data)
            }
        }
        task.resume()
        _ = semaphore.wait(timeout: .now() + 9.0)
        session.finishTasksAndInvalidate()
        return box.get()
    }

    private func collectOpenCodeLocalDBFallback(_ subscription: AISubscription, now: Date) -> AISubscription {
        let dbURL = homeDirectoryURL
            .appendingPathComponent(".local", isDirectory: true)
            .appendingPathComponent("share", isDirectory: true)
            .appendingPathComponent("opencode", isDirectory: true)
            .appendingPathComponent("opencode.db")

        guard FileManager.default.fileExists(atPath: dbURL.path) else {
            return subscription
        }

        let cutoff = now.addingTimeInterval(-subscription.windowType.windowSeconds)
        let cutoffMs = Int64(cutoff.timeIntervalSince1970 * 1000.0)

        var sessionCount = 0
        var totalCost = 0.0
        var totalTokens = 0
        var querySucceeded = false

        withReadOnlySQLite(at: dbURL) { db in
            let sql = """
            SELECT COUNT(*), COALESCE(SUM(cost), 0.0), COALESCE(SUM(tokens_input + tokens_output), 0)
            FROM session
            WHERE time_updated >= ?1
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int64(stmt, 1, cutoffMs)
            if sqlite3_step(stmt) == SQLITE_ROW {
                sessionCount = Int(sqlite3_column_int64(stmt, 0))
                totalCost = sqlite3_column_double(stmt, 1)
                totalTokens = Int(sqlite3_column_int64(stmt, 2))
                querySucceeded = true
            }
        }

        guard querySucceeded else {
            return subscription
        }

        var updated = subscription
        switch subscription.unitLabel {
        case "$":
            updated.usedAmount = roundTwoDecimals(totalCost)
        case "M token":
            updated.usedAmount = roundTwoDecimals(Double(totalTokens) / 1_000_000.0)
        default:
            updated.usedAmount = Double(sessionCount)
        }

        updated.subtitle = "Yerel DB: \(sessionCount) oturum • \(Self.formatTokenCount(totalTokens))"
        updated.resetDescription = "\(subscription.windowType.shortLabel) ($\(AISubscription.formatNumber(roundTwoDecimals(totalCost))))"
        updated.resetsAt = nil
        updated.lastUpdated = now
        return updated
    }

    // MARK: - Process & Environment Helpers

    private func resolveExecutable(candidates: [String]) -> URL? {
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    private func enrichedEnvironment(extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let pathEntries = [
            homeDirectoryURL.appendingPathComponent(".local/bin").path,
            homeDirectoryURL.appendingPathComponent(".npm-global/bin").path,
            homeDirectoryURL.appendingPathComponent(".hermes/node/bin").path,
            homeDirectoryURL.appendingPathComponent("homebrew/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
        let existingPath = env["PATH"] ?? ""
        let merged = (pathEntries + existingPath.split(separator: ":").map(String.init))
            .reduce(into: [String]()) { acc, entry in
                if !entry.isEmpty, !acc.contains(entry) {
                    acc.append(entry)
                }
            }
            .joined(separator: ":")

        env["PATH"] = merged
        env["HOME"] = homeDirectoryURL.path
        env["DISABLE_TELEMETRY"] = "1"
        env["DISABLE_ERROR_REPORTING"] = "1"
        env["DISABLE_AUTOUPDATER"] = "1"
        env["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        for (k, v) in extra {
            env[k] = v
        }
        return env
    }

    struct ProcessOutput: Sendable {
        let data: Data?
        let exitCode: Int32?
        let failure: String?
    }

    /// Süreci çalıştırır ve stdout'u toplar. `completionMarker` verilirse o işareti taşıyan satır tamamlanınca
    /// süreç beklenmeden sonlandırılır (arka planda stdout'u açık tutan alt süreçler EOF'u geciktiremez).
    /// Çıkış kodu sıfır olmasa da toplanan çıktı döner; geçerliliğine ayrıştırıcı karar verir.
    private func runOneShotProcess(
        executable: URL,
        arguments: [String],
        stdinString: String?,
        extraEnv: [String: String] = [:],
        timeout: TimeInterval,
        completionMarker: String? = nil
    ) -> ProcessOutput {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = enrichedEnvironment(extra: extraEnv)

        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        let stdinPipe = Pipe()
        process.standardInput = stdinPipe

        let buffer = LockedProcessBuffer(marker: completionMarker.map { Data($0.utf8) })
        let semaphore = DispatchSemaphore(value: 0)
        let stdoutHandle = stdoutPipe.fileHandleForReading
        stdoutHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                if buffer.markEOF() { semaphore.signal() }
                return
            }
            if buffer.append(chunk) { semaphore.signal() }
        }

        do {
            try process.run()
        } catch {
            stdoutHandle.readabilityHandler = nil
            return ProcessOutput(data: nil, exitCode: nil, failure: "başlatılamadı")
        }

        if let stdinString, let inputData = stdinString.data(using: .utf8) {
            try? stdinPipe.fileHandleForWriting.write(contentsOf: inputData)
        }
        try? stdinPipe.fileHandleForWriting.close()

        let waitResult = semaphore.wait(timeout: .now() + timeout)
        stdoutHandle.readabilityHandler = nil
        if process.isRunning {
            process.terminate()
        }
        process.waitUntilExit()

        let collected = buffer.snapshot()
        let exitCode = process.terminationReason == .exit ? process.terminationStatus : nil
        if waitResult == .timedOut {
            return ProcessOutput(
                data: collected.isEmpty ? nil : collected,
                exitCode: exitCode,
                failure: "zaman aşımı (\(Int(timeout)) sn)"
            )
        }
        if collected.isEmpty {
            return ProcessOutput(data: nil, exitCode: exitCode, failure: "çıktı yok (çıkış \(exitCode.map(String.init) ?? "sinyal"))")
        }
        return ProcessOutput(data: collected, exitCode: exitCode, failure: nil)
    }

    private func firstMatchingJSONLine(in data: Data, matchingType: String) -> [String: Any]? {
        guard let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{"),
                  let obj = parseJSONDictionary(trimmed),
                  (obj["type"] as? String) == matchingType else {
                continue
            }
            return obj
        }
        return nil
    }

    // MARK: - Shared Helpers

    private func recentFiles(in directory: URL, suffix: String, modifiedAfter cutoff: Date) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [URL] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.lastPathComponent.hasSuffix(suffix) else { continue }
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey]),
                  values.isRegularFile == true else {
                continue
            }
            let modified = values.contentModificationDate ?? .distantPast
            if modified >= cutoff {
                results.append(fileURL)
            }
        }
        return results
    }

    private func antigravityTranscriptFiles(in brainDir: URL, modifiedAfter cutoff: Date) -> [URL] {
        guard let convDirs = try? FileManager.default.contentsOfDirectory(
            at: brainDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [URL] = []
        for convDir in convDirs {
            let transcriptURL = convDir
                .appendingPathComponent(".system_generated", isDirectory: true)
                .appendingPathComponent("logs", isDirectory: true)
                .appendingPathComponent("transcript.jsonl")
            guard FileManager.default.fileExists(atPath: transcriptURL.path) else { continue }
            if fileModificationDate(transcriptURL) >= cutoff {
                results.append(transcriptURL)
            }
        }
        return results
    }

    private func fileModificationDate(_ url: URL) -> Date {
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate ?? .distantPast
    }

    private func enumerateMatchingLines(in fileURL: URL, containing needle: String, handler: (String) -> Void) {
        guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else {
            return
        }
        for rawLine in content.split(whereSeparator: \.isNewline) where rawLine.contains(needle) {
            handler(String(rawLine))
        }
    }

    private func parseJSONDictionary(_ line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json
    }

    private func makeISOFormatter(fractionalSeconds: Bool) -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = fractionalSeconds
            ? [.withInternetDateTime, .withFractionalSeconds]
            : [.withInternetDateTime]
        return formatter
    }

    private func parseISODate(
        _ raw: String,
        fractional: ISO8601DateFormatter,
        basic: ISO8601DateFormatter
    ) -> Date? {
        fractional.date(from: raw) ?? basic.date(from: raw)
    }

    private func withReadOnlySQLite(at dbURL: URL, _ body: (OpaquePointer) -> Void) {
        var db: OpaquePointer?
        let rwFlags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX
        if sqlite3_open_v2(dbURL.path, &db, rwFlags, nil) == SQLITE_OK, let openedDB = db {
            sqlite3_busy_timeout(openedDB, 300)
            sqlite3_exec(openedDB, "PRAGMA query_only = ON;", nil, nil, nil)
            defer { sqlite3_close(openedDB) }
            body(openedDB)
            return
        }
        if let partialDB = db {
            sqlite3_close(partialDB)
        }

        // Salt-okunur dosya/dizin durumunda immutable URI ile yeniden dene
        var fallbackDB: OpaquePointer?
        let uriPath = "file:\(dbURL.path)?immutable=1"
        let roFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(uriPath, &fallbackDB, roFlags, nil) == SQLITE_OK, let openedFallback = fallbackDB else {
            if let fallbackDB { sqlite3_close(fallbackDB) }
            return
        }
        defer { sqlite3_close(openedFallback) }
        body(openedFallback)
    }

    private func intValue(_ raw: Any?) -> Int {
        if let number = raw as? NSNumber { return number.intValue }
        return 0
    }

    private func doubleValue(_ raw: Any?) -> Double {
        if let number = raw as? NSNumber { return number.doubleValue }
        return 0
    }

    private func doubleValueIfPresent(_ raw: Any?) -> Double? {
        if let number = raw as? NSNumber { return number.doubleValue }
        return nil
    }

    private func epochDate(_ raw: Any?) -> Date? {
        guard let number = raw as? NSNumber else { return nil }
        let value = number.doubleValue
        guard value > 0 else { return nil }
        return Date(timeIntervalSince1970: value)
    }

    private func roundTwoDecimals(_ value: Double) -> Double {
        (value * 100.0).rounded() / 100.0
    }

    static func formatTokenCount(_ tokens: Int) -> String {
        if tokens >= 1_000_000 {
            return String(format: "%.2fM tok", locale: Locale(identifier: "en_US_POSIX"), Double(tokens) / 1_000_000.0)
        }
        if tokens >= 1_000 {
            return String(format: "%.1fK tok", locale: Locale(identifier: "en_US_POSIX"), Double(tokens) / 1_000.0)
        }
        return "\(tokens) tok"
    }
}

private final class LockedSubscriptionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AISubscription]

    init(items: [AISubscription]) {
        self.items = items
    }

    func set(_ item: AISubscription, at index: Int) {
        lock.lock()
        items[index] = item
        lock.unlock()
    }

    func snapshot() -> [AISubscription] {
        lock.lock()
        let copy = items
        lock.unlock()
        return copy
    }
}

private final class LockedDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Data?

    func set(_ data: Data?) {
        lock.lock()
        value = data
        lock.unlock()
    }

    func get() -> Data? {
        lock.lock()
        let copy = value
        lock.unlock()
        return copy
    }
}

private final class LockedCodexBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var foundLineData: Data?

    func appendAndCheckReady(_ chunk: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(chunk)
        guard let text = String(data: buffer, encoding: .utf8) else {
            return false
        }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("{"),
                  let lineData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  let idNum = obj["id"] as? NSNumber,
                  idNum.intValue == 2 else {
                continue
            }
            foundLineData = lineData
            return true
        }
        return false
    }

    func matchedData() -> Data? {
        lock.lock()
        let copy = foundLineData
        lock.unlock()
        return copy
    }
}

private final class LockedProcessBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private let marker: Data?
    private var signaled = false

    init(marker: Data?) {
        self.marker = marker
    }

    /// İşaret satırı tamamlandığında bir kez true döner.
    func append(_ chunk: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(chunk)
        guard !signaled, let marker,
              let range = buffer.range(of: marker),
              buffer[range.upperBound...].contains(UInt8(ascii: "\n")) else {
            return false
        }
        signaled = true
        return true
    }

    func markEOF() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !signaled else { return false }
        signaled = true
        return true
    }

    func snapshot() -> Data {
        lock.lock()
        let copy = buffer
        lock.unlock()
        return copy
    }
}

/// Canlı sorgu sonuçlarını birleşik günlüğe yazar (gizli veri içermez):
/// `log show --predicate 'subsystem == "com.hayriodabas.LimitWidget"' --info`
enum ProbeLog {
    private static let logger = Logger(subsystem: "com.hayriodabas.LimitWidget", category: "probe")

    static func success(_ provider: String, attempt: Int, seconds: TimeInterval) {
        logger.info("canlı OK \(provider, privacy: .public) deneme=\(attempt) süre=\(String(format: "%.2f", seconds), privacy: .public)s")
    }

    static func failure(_ provider: String, attempt: Int, seconds: TimeInterval, reason: String) {
        logger.error("canlı HATA \(provider, privacy: .public) deneme=\(attempt) süre=\(String(format: "%.2f", seconds), privacy: .public)s neden=\(reason, privacy: .public)")
    }

    static func fallback(_ provider: String, kind: String) {
        logger.notice("yedek \(provider, privacy: .public): \(kind, privacy: .public)")
    }
}
