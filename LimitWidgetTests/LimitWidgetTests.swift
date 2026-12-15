import Foundation
import SQLite3
import XCTest

final class LimitWidgetTests: XCTestCase {
    func testUsageRatioAndPercentageClamping() {
        let normal = AISubscription(providerName: "Claude", usedAmount: 45, totalLimit: 100)
        XCTAssertEqual(normal.usageRatio, 0.45, accuracy: 0.0001)
        XCTAssertEqual(normal.usagePercentage, 45)
        XCTAssertEqual(normal.remainingAmount, 55, accuracy: 0.0001)

        let overLimit = AISubscription(providerName: "Codex", usedAmount: 125, totalLimit: 100)
        XCTAssertEqual(overLimit.usageRatio, 1.0, accuracy: 0.0001)
        XCTAssertEqual(overLimit.rawRatio, 1.25, accuracy: 0.0001)
        XCTAssertEqual(overLimit.usagePercentage, 100)
        XCTAssertEqual(overLimit.remainingAmount, 0, accuracy: 0.0001)

        let zeroLimit = AISubscription(providerName: "Zero", usedAmount: 5, totalLimit: 0)
        XCTAssertEqual(zeroLimit.usageRatio, 1.0, accuracy: 0.0001)

        let zeroAll = AISubscription(providerName: "Empty", usedAmount: 0, totalLimit: 0)
        XCTAssertEqual(zeroAll.usageRatio, 0.0, accuracy: 0.0001)
    }

    func testSeverityThresholds() {
        let normal = AISubscription(providerName: "A", usedAmount: 69, totalLimit: 100)
        XCTAssertEqual(normal.severity, .normal)

        let warningLower = AISubscription(providerName: "B", usedAmount: 70, totalLimit: 100)
        XCTAssertEqual(warningLower.severity, .warning)

        let warningUpper = AISubscription(providerName: "C", usedAmount: 89.9, totalLimit: 100)
        XCTAssertEqual(warningUpper.severity, .warning)

        let critical = AISubscription(providerName: "D", usedAmount: 90, totalLimit: 100)
        XCTAssertEqual(critical.severity, .critical)
    }

    func testFormattedUsageSummaryAndResetCountdown() {
        let dollar = AISubscription(providerName: "OpenCode", usedAmount: 14.5, totalLimit: 20, unitLabel: "$")
        XCTAssertEqual(dollar.formattedUsageSummary, "$14.50 / $20")

        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let twoHours = AISubscription(
            providerName: "Claude Code",
            usedAmount: 50,
            totalLimit: 100,
            resetsAt: now.addingTimeInterval(2 * 3600 + 15 * 60)
        )
        XCTAssertEqual(twoHours.formattedResetCountdown(relativeTo: now), "2sa 15dk")

        let fallbackDesc = AISubscription(
            providerName: "Codex",
            usedAmount: 100,
            totalLimit: 300,
            unitLabel: "istek",
            resetsAt: nil,
            resetDescription: "Ayın 1'i"
        )
        XCTAssertEqual(fallbackDesc.formattedResetCountdown(relativeTo: now), "Ayın 1'i")
        XCTAssertEqual(fallbackDesc.formattedUsageSummary, "100 / 300 istek")
    }

    func testRepositorySaveLoadRoundtripAndLegacyMigration() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("subscriptions.json")
        let repo = SubscriptionRepository(fileURL: fileURL)

        XCTAssertNil(try repo.load())

        let seeded = try repo.loadOrSeed()
        XCTAssertEqual(seeded.count, 4)
        XCTAssertEqual(seeded.map(\.providerName), ["Claude Code", "Antigravity", "Codex", "OpenCode"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

        // Eski 6'lı Adım 1 şablonu otomatik 4'lü gerçek abonelik listesine yükseltilmeli
        let legacySix = (1...6).map { index in
            AISubscription(
                id: UUID(uuidString: String(format: "11111111-1111-1111-1111-1111111111%02d", index))!,
                providerName: "Legacy \(index)",
                usedAmount: 10,
                totalLimit: 100,
                sortOrder: index - 1
            )
        }
        try repo.save(legacySix)
        let migrated = try repo.loadOrSeed()
        XCTAssertEqual(migrated.count, 4)
        XCTAssertEqual(migrated.map(\.providerKey), ["claude_code", "antigravity", "codex", "opencode"])
        XCTAssertEqual(migrated.map(\.unitLabel), ["%", "%", "%", "%"])

        // Eski sezgisel birimlerden (yanıt / $20) yüzde kotasına yükseltme
        let heuristicFour = [
            AISubscription(
                id: UUID(uuidString: "11111111-1111-1111-1111-111111111101")!,
                providerKey: LocalProviderKey.claudeCode.rawValue,
                providerName: "Claude Code",
                windowType: .fiveHour,
                usedAmount: 1456,
                totalLimit: 3000,
                unitLabel: "yanıt",
                dataSource: .localAuto,
                sortOrder: 0
            ),
            AISubscription(
                id: UUID(uuidString: "11111111-1111-1111-1111-111111111104")!,
                providerKey: LocalProviderKey.opencode.rawValue,
                providerName: "OpenCode",
                windowType: .monthly,
                usedAmount: 3,
                totalLimit: 20,
                unitLabel: "$",
                dataSource: .localAuto,
                sortOrder: 3
            )
        ]
        try repo.save(heuristicFour)
        let upgraded = try repo.loadOrSeed()
        XCTAssertEqual(upgraded[0].windowType, .weekly)
        XCTAssertEqual(upgraded[0].unitLabel, "%")
        XCTAssertEqual(upgraded[0].totalLimit, 100)
        XCTAssertEqual(upgraded[1].unitLabel, "%")
        XCTAssertEqual(upgraded[1].totalLimit, 100)

        let custom = [
            AISubscription(
                providerName: "Test AI",
                subtitle: "Pro",
                iconName: "cpu",
                windowType: .daily,
                usedAmount: 35,
                totalLimit: 50,
                unitLabel: "istek",
                dataSource: .manual,
                isEnabled: true,
                sortOrder: 0
            )
        ]
        try repo.save(custom)

        let reloaded = try repo.loadOrSeed()
        XCTAssertEqual(reloaded.count, 1)
        XCTAssertEqual(reloaded.first?.providerName, "Test AI")
        XCTAssertEqual(reloaded.first?.usagePercentage, 70)
    }

    func testClaudeCodeLocalUsageCollection() throws {
        let home = makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }

        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let projectDir = home.appendingPathComponent(".claude/projects/sample", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)

        let inWindowOld = iso.string(from: now.addingTimeInterval(-3600))
        let inWindowNew = iso.string(from: now.addingTimeInterval(-600))
        let outOfWindow = iso.string(from: now.addingTimeInterval(-6 * 3600))

        let lines = [
            "{\"timestamp\":\"\(outOfWindow)\",\"message\":{\"id\":\"msg_old\",\"usage\":{\"input_tokens\":500,\"output_tokens\":500}}}",
            "{\"timestamp\":\"\(inWindowOld)\",\"message\":{\"id\":\"msg_1\",\"usage\":{\"input_tokens\":1000,\"output_tokens\":500,\"cache_read_input_tokens\":500}}}",
            "{\"timestamp\":\"\(inWindowOld)\",\"message\":{\"id\":\"msg_1\",\"usage\":{\"input_tokens\":1000,\"output_tokens\":500,\"cache_read_input_tokens\":500}}}",
            "{\"timestamp\":\"\(inWindowNew)\",\"message\":{\"id\":\"msg_2\",\"usage\":{\"input_tokens\":200,\"output_tokens\":300}}}"
        ].joined(separator: "\n")
        try lines.write(to: projectDir.appendingPathComponent("chat.jsonl"), atomically: true, encoding: .utf8)

        let collector = LocalUsageCollector(homeDirectoryURL: home)
        let base = AISubscription(
            providerKey: LocalProviderKey.claudeCode.rawValue,
            providerName: "Claude Code",
            windowType: .fiveHour,
            usedAmount: 0,
            totalLimit: 3000,
            unitLabel: "yanıt",
            dataSource: .localAuto
        )

        let collected = collector.collectUsage(for: base, now: now)
        XCTAssertEqual(collected.usedAmount, 2, accuracy: 0.001)
        XCTAssertTrue(collected.subtitle.contains("2 yanıt"))
        XCTAssertTrue(collected.subtitle.contains("2.5K tok"))
        XCTAssertEqual(collected.resetsAt?.timeIntervalSince1970 ?? 0, now.addingTimeInterval(4 * 3600).timeIntervalSince1970, accuracy: 1.0)
    }

    func testAntigravityLocalUsageCollection() throws {
        let home = makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }

        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let logsDir = home.appendingPathComponent(".gemini/antigravity/brain/conv-1/.system_generated/logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)

        let t1 = iso.string(from: now.addingTimeInterval(-1800))
        let t2 = iso.string(from: now.addingTimeInterval(-300))
        let old = iso.string(from: now.addingTimeInterval(-10 * 3600))

        let lines = [
            "{\"type\":\"USER_INPUT\",\"created_at\":\"\(t1)\"}",
            "{\"type\":\"PLANNER_RESPONSE\",\"created_at\":\"\(old)\"}",
            "{\"type\":\"PLANNER_RESPONSE\",\"created_at\":\"\(t1)\"}",
            "{\"type\":\"PLANNER_RESPONSE\",\"created_at\":\"\(t2)\"}"
        ].joined(separator: "\n")
        try lines.write(to: logsDir.appendingPathComponent("transcript.jsonl"), atomically: true, encoding: .utf8)

        let collector = LocalUsageCollector(homeDirectoryURL: home)
        let base = AISubscription(
            providerKey: LocalProviderKey.antigravity.rawValue,
            providerName: "Antigravity",
            windowType: .fiveHour,
            usedAmount: 0,
            totalLimit: 200,
            unitLabel: "yanıt",
            dataSource: .localAuto
        )

        let collected = collector.collectUsage(for: base, now: now)
        XCTAssertEqual(collected.usedAmount, 2, accuracy: 0.001)
        XCTAssertTrue(collected.subtitle.contains("2 adım"))
        XCTAssertEqual(collected.resetsAt?.timeIntervalSince1970 ?? 0, now.addingTimeInterval(4.5 * 3600).timeIntervalSince1970, accuracy: 1.0)
    }

    func testCodexLocalUsageCollection() throws {
        let home = makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }

        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let expiredPrimaryReset = Int(now.addingTimeInterval(-600).timeIntervalSince1970)
        let activeSecondaryReset = Int(now.addingTimeInterval(86400 * 3).timeIntervalSince1970)

        let sessionsDir = home.appendingPathComponent(".codex/sessions/2026/11/13", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)
        let rolloutURL = sessionsDir.appendingPathComponent("rollout-test.jsonl")

        let eventLine = """
        {"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":48.0,"window_minutes":300,"resets_at":\(expiredPrimaryReset)},"secondary":{"used_percent":59.0,"window_minutes":10080,"resets_at":\(activeSecondaryReset)}}}}
        """
        try eventLine.write(to: rolloutURL, atomically: true, encoding: .utf8)

        let collector = LocalUsageCollector(homeDirectoryURL: home)

        let weeklyCard = AISubscription(
            providerKey: LocalProviderKey.codex.rawValue,
            providerName: "Codex",
            windowType: .weekly,
            usedAmount: 0,
            totalLimit: 100,
            unitLabel: "%",
            dataSource: .localAuto
        )
        let weeklyCollected = collector.collectUsage(for: weeklyCard, now: now)
        XCTAssertEqual(weeklyCollected.usedAmount, 59.0, accuracy: 0.001)
        XCTAssertEqual(weeklyCollected.resetsAt?.timeIntervalSince1970 ?? 0, Double(activeSecondaryReset), accuracy: 1.0)
        XCTAssertTrue(weeklyCollected.subtitle.contains("5sa: %0"))
        XCTAssertTrue(weeklyCollected.subtitle.contains("Haftalık: %59"))

        // Süresi dolmuş 5 saatlik pencere 0 göstermeli
        let fiveHourCard = AISubscription(
            providerKey: LocalProviderKey.codex.rawValue,
            providerName: "Codex 5sa",
            windowType: .fiveHour,
            usedAmount: 48,
            totalLimit: 100,
            unitLabel: "%",
            dataSource: .localAuto
        )
        let fiveHourCollected = collector.collectUsage(for: fiveHourCard, now: now)
        XCTAssertEqual(fiveHourCollected.usedAmount, 0, accuracy: 0.001)
        XCTAssertNil(fiveHourCollected.resetsAt)
    }

    func testOpenCodeLocalUsageCollection() throws {
        let home = makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }

        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let openCodeDir = home.appendingPathComponent(".local/share/opencode", isDirectory: true)
        try FileManager.default.createDirectory(at: openCodeDir, withIntermediateDirectories: true)
        let dbURL = openCodeDir.appendingPathComponent("opencode.db")

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }

        let recentMs = Int64(now.addingTimeInterval(-3600).timeIntervalSince1970 * 1000)
        let oldMs = Int64(now.addingTimeInterval(-40 * 86400).timeIntervalSince1970 * 1000)

        let sql = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE session (id TEXT PRIMARY KEY, time_updated INTEGER NOT NULL, cost REAL NOT NULL, tokens_input INTEGER NOT NULL, tokens_output INTEGER NOT NULL);
        INSERT INTO session VALUES ('s1', \(recentMs), 1.25, 100000, 50000);
        INSERT INTO session VALUES ('s2', \(recentMs), 2.50, 200000, 50000);
        INSERT INTO session VALUES ('s_old', \(oldMs), 9.99, 500000, 500000);
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)

        let collector = LocalUsageCollector(homeDirectoryURL: home)
        let base = AISubscription(
            providerKey: LocalProviderKey.opencode.rawValue,
            providerName: "OpenCode",
            windowType: .monthly,
            usedAmount: 0,
            totalLimit: 20,
            unitLabel: "$",
            dataSource: .localAuto
        )

        let collected = collector.collectUsage(for: base, now: now)
        XCTAssertEqual(collected.usedAmount, 3.75, accuracy: 0.001)
        XCTAssertTrue(collected.subtitle.contains("2 oturum"))
        XCTAssertTrue(collected.subtitle.contains("400.0K tok"))
    }

    func testClaudeLiveControlResponseParsing() {
        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let collector = LocalUsageCollector(homeDirectoryURL: makeTempDir(), allowLiveProbes: false)

        let payload = """
        {"type":"system","subtype":"init"}
        {"type":"control_response","response":{"subtype":"success","request_id":"usage-1","response":{"subscription_type":"max","rate_limits_available":true,"rate_limits":{"five_hour":null,"seven_day":{"utilization":96,"resets_at":"2026-11-16T21:00:00.160297+00:00"},"limits":[{"kind":"weekly_all","percent":96,"resets_at":"2026-11-16T21:00:00.160297+00:00"}],"model_scoped":[{"display_name":"Fable","utilization":100,"resets_at":"2026-11-16T21:00:00.160461+00:00"}]}}}}
        """
        let data = Data(payload.utf8)

        let weeklyCard = AISubscription(
            providerKey: LocalProviderKey.claudeCode.rawValue,
            providerName: "Claude Code",
            windowType: .weekly,
            usedAmount: 0,
            totalLimit: 100,
            unitLabel: "%",
            dataSource: .localAuto
        )
        let weeklyUpdated = collector.applyClaudeControlResponseData(data, to: weeklyCard, now: now)
        XCTAssertNotNil(weeklyUpdated)
        XCTAssertEqual(weeklyUpdated?.usedAmount ?? -1, 96.0, accuracy: 0.001)
        XCTAssertEqual(weeklyUpdated?.totalLimit ?? -1, 100.0, accuracy: 0.001)
        XCTAssertEqual(weeklyUpdated?.unitLabel, "%")
        XCTAssertNotNil(weeklyUpdated?.resetsAt)
        XCTAssertEqual(weeklyUpdated?.subtitle, "5sa: %0 • Haftalık: %96 • Fable: %100")

        let fiveHourCard = AISubscription(
            providerKey: LocalProviderKey.claudeCode.rawValue,
            providerName: "Claude Code 5sa",
            windowType: .fiveHour,
            usedAmount: 50,
            totalLimit: 100,
            unitLabel: "%",
            dataSource: .localAuto
        )
        let fiveHourUpdated = collector.applyClaudeControlResponseData(data, to: fiveHourCard, now: now)
        XCTAssertEqual(fiveHourUpdated?.usedAmount ?? -1, 0.0, accuracy: 0.001)
        XCTAssertNil(fiveHourUpdated?.resetsAt)
    }

    func testClaudePlanUsageHistoryFallback() throws {
        let home = makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }

        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let claudeDesktopDir = home.appendingPathComponent("Library/Application Support/Claude", isDirectory: true)
        try FileManager.default.createDirectory(at: claudeDesktopDir, withIntermediateDirectories: true)

        let recentMs = Int64((now.timeIntervalSince1970 - 300) * 1000.0)
        let historyJSON = "{\"version\":2,\"samples\":[{\"t\":\(recentMs),\"org\":\"org-1\",\"u\":{\"sd\":94,\"fh\":12}}]}"
        try historyJSON.write(to: claudeDesktopDir.appendingPathComponent("plan-usage-history.json"), atomically: true, encoding: .utf8)

        let collector = LocalUsageCollector(homeDirectoryURL: home, allowLiveProbes: false)
        let card = AISubscription(
            providerKey: LocalProviderKey.claudeCode.rawValue,
            providerName: "Claude Code",
            windowType: .weekly,
            usedAmount: 0,
            totalLimit: 100,
            unitLabel: "%",
            dataSource: .localAuto
        )

        let collected = collector.collectUsage(for: card, now: now)
        XCTAssertEqual(collected.usedAmount, 94.0, accuracy: 0.001)
        XCTAssertEqual(collected.subtitle, "5sa: %12 • Haftalık: %94 (Önbellek)")
    }

    func testCodexAppServerResponseParsing() {
        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let primaryReset = Int(now.addingTimeInterval(3 * 3600).timeIntervalSince1970)
        let secondaryReset = Int(now.addingTimeInterval(4 * 86400).timeIntervalSince1970)
        let collector = LocalUsageCollector(homeDirectoryURL: makeTempDir(), allowLiveProbes: false)

        let payload = """
        {"id":1,"result":{"userAgent":"LimitWidget"}}
        {"method":"account/updated","params":{"planType":"plus"}}
        {"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":8,"windowDurationMins":300,"resetsAt":\(primaryReset)},"secondary":{"usedPercent":66,"windowDurationMins":10080,"resetsAt":\(secondaryReset)},"planType":"plus"}}}
        """
        let data = Data(payload.utf8)

        let weeklyCard = AISubscription(
            providerKey: LocalProviderKey.codex.rawValue,
            providerName: "Codex",
            windowType: .weekly,
            usedAmount: 0,
            totalLimit: 100,
            unitLabel: "%",
            dataSource: .localAuto
        )
        let weeklyUpdated = collector.applyCodexAppServerData(data, to: weeklyCard, now: now)
        XCTAssertEqual(weeklyUpdated?.usedAmount ?? -1, 66.0, accuracy: 0.001)
        XCTAssertEqual(weeklyUpdated?.subtitle, "5sa: %8 • Haftalık: %66 (Plus)")
        XCTAssertEqual(weeklyUpdated?.resetsAt?.timeIntervalSince1970 ?? 0, Double(secondaryReset), accuracy: 1.0)

        let fiveHourCard = AISubscription(
            providerKey: LocalProviderKey.codex.rawValue,
            providerName: "Codex 5sa",
            windowType: .fiveHour,
            usedAmount: 0,
            totalLimit: 100,
            unitLabel: "%",
            dataSource: .localAuto
        )
        let fiveHourUpdated = collector.applyCodexAppServerData(data, to: fiveHourCard, now: now)
        XCTAssertEqual(fiveHourUpdated?.usedAmount ?? -1, 8.0, accuracy: 0.001)
        XCTAssertEqual(fiveHourUpdated?.resetsAt?.timeIntervalSince1970 ?? 0, Double(primaryReset), accuracy: 1.0)
    }

    func testOpenCodeLiveQuotaParsing() {
        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let collector = LocalUsageCollector(homeDirectoryURL: makeTempDir(), allowLiveProbes: false)

        let payload = """
        {"usage":{"rolling":{"status":"ok","percent":0,"resetsAt":"2026-11-14T01:24:10.587Z"},"weekly":{"status":"ok","percent":6,"resetsAt":"2026-11-16T00:00:00.000Z"},"monthly":{"status":"ok","percent":19,"resetsAt":"2026-11-27T05:10:19.000Z"}}}
        """
        let data = Data(payload.utf8)

        let monthlyCard = AISubscription(
            providerKey: LocalProviderKey.opencode.rawValue,
            providerName: "OpenCode",
            windowType: .monthly,
            usedAmount: 0,
            totalLimit: 100,
            unitLabel: "%",
            dataSource: .localAuto
        )
        let updated = collector.applyOpenCodeQuotaData(data, to: monthlyCard, now: now)
        XCTAssertEqual(updated?.usedAmount ?? -1, 19.0, accuracy: 0.001)
        XCTAssertEqual(updated?.totalLimit ?? -1, 100.0, accuracy: 0.001)
        XCTAssertEqual(updated?.subtitle, "5sa: %0 • Hft: %6 • Ay: %19 ($11.40/$60)")
        XCTAssertNotNil(updated?.resetsAt)

        let dollarCard = AISubscription(
            providerKey: LocalProviderKey.opencode.rawValue,
            providerName: "OpenCode ($)",
            windowType: .monthly,
            usedAmount: 0,
            totalLimit: 60,
            unitLabel: "$",
            dataSource: .localAuto
        )
        let dollarUpdated = collector.applyOpenCodeQuotaData(data, to: dollarCard, now: now)
        XCTAssertEqual(dollarUpdated?.usedAmount ?? -1, 11.40, accuracy: 0.001)
        XCTAssertEqual(dollarUpdated?.totalLimit ?? -1, 60.0, accuracy: 0.001)
    }

    func testAntigravityLiveQuotaParsing() {
        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let collector = LocalUsageCollector(homeDirectoryURL: makeTempDir(), allowLiveProbes: false)

        let payload = """
        {"status":"SUCCESS","usage":{},"command":{"name":"usage","data":{"groups":[
          {"name":"Gemini Models","buckets":[
            {"id":"gemini-weekly","window":"weekly","remaining_fraction":0.94,"reset_time":"2026-11-20T20:30:44Z"},
            {"id":"gemini-5h","window":"5h","remaining_fraction":0.89514667,"reset_time":"2026-11-14T00:46:17Z"}]},
          {"name":"Claude and GPT models","buckets":[
            {"id":"3p-weekly","window":"weekly","remaining_fraction":1,"reset_time":"2026-11-20T20:30:44Z"},
            {"id":"3p-5h","window":"5h","remaining_fraction":1}]}
        ]}}}
        """
        let data = Data(payload.utf8)

        let card = AISubscription(
            providerKey: LocalProviderKey.antigravity.rawValue,
            providerName: "Antigravity",
            windowType: .fiveHour,
            usedAmount: 0,
            totalLimit: 100,
            unitLabel: "%",
            dataSource: .localAuto
        )
        let updated = collector.applyAntigravityQuotaData(data, to: card, now: now)
        XCTAssertNotNil(updated)
        XCTAssertEqual(updated?.usedAmount ?? -1, 10.49, accuracy: 0.01)
        XCTAssertEqual(updated?.totalLimit ?? -1, 100.0, accuracy: 0.001)
        let periods = updated?.quotaPeriods(now: now) ?? []
        XCTAssertEqual(periods.map(\.shortLabel), ["Gemini haftalık", "Gemini 5 saat", "Claude/GPT haftalık", "Claude/GPT 5 saat"])
        XCTAssertEqual(periods.map(\.percentage), [6, 10, 0, 0])
        XCTAssertEqual(Set(periods.map(\.keyComponent)).count, 4)
        XCTAssertNil(periods.last?.resetsAt)
        XCTAssertEqual(updated.map { ProviderUsage($0, now: now).compactDetail }, "Gemini 5sa · Claude/GPT hft %0")
        XCTAssertNotNil(updated?.resetsAt)
    }

    @MainActor
    func testStoreAddUpdateDeleteAndSyncPreservesManualEntries() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("subscriptions.json")
        let repo = SubscriptionRepository(fileURL: fileURL)
        let emptyHome = tempDir.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyHome, withIntermediateDirectories: true)

        let store = SubscriptionStore(
            repository: repo,
            collector: LocalUsageCollector(homeDirectoryURL: emptyHome),
            onDidPersist: {}
        )

        XCTAssertEqual(store.subscriptions.count, 4)

        var manualItem = AISubscription(providerName: "Manuel Servis", usedAmount: 95, totalLimit: 100, dataSource: .manual)
        store.add(manualItem)
        XCTAssertEqual(store.subscriptions.count, 5)
        XCTAssertEqual(store.highestUsagePercentage, 95)

        store.syncLocalUsage()
        XCTAssertEqual(store.subscriptions.first(where: { $0.id == manualItem.id })?.usedAmount, 95)

        manualItem.usedAmount = 20
        store.update(manualItem)
        XCTAssertEqual(store.subscriptions.first(where: { $0.id == manualItem.id })?.usedAmount, 20)

        store.delete(id: manualItem.id)
        XCTAssertEqual(store.subscriptions.count, 4)
    }

    func testSubQuotaMetricsAndCompactSummaryParsing() {
        let claude = AISubscription(
            providerName: "Claude Code",
            subtitle: "5sa: %0 • Haftalık: %96 • Fable: %100",
            usedAmount: 96,
            totalLimit: 100,
            unitLabel: "%"
        )
        XCTAssertEqual(claude.compactSummaryText, "5sa: %0 • Haftalık: %96 • Fable: %100")
        XCTAssertEqual(
            claude.subQuotaMetrics,
            [
                SubQuotaMetric(label: "5sa", percentage: 0),
                SubQuotaMetric(label: "Haftalık", percentage: 96),
                SubQuotaMetric(label: "Fable", percentage: 100)
            ]
        )
        XCTAssertEqual(claude.subQuotaMetrics[0].severity, .normal)
        XCTAssertEqual(claude.subQuotaMetrics[1].severity, .critical)

        let opencode = AISubscription(
            providerName: "OpenCode",
            subtitle: "5sa: %0 • Hft: %6 • Ay: %19 ($11.40/$60)",
            usedAmount: 19,
            totalLimit: 100,
            unitLabel: "%"
        )
        XCTAssertEqual(
            opencode.subQuotaMetrics,
            [
                SubQuotaMetric(label: "5sa", percentage: 0),
                SubQuotaMetric(label: "Hft", percentage: 6),
                SubQuotaMetric(label: "Ay", percentage: 19)
            ]
        )

        let customDollar = AISubscription(
            providerName: "Özel API",
            subtitle: "Pro",
            usedAmount: 14,
            totalLimit: 20,
            unitLabel: "$"
        )
        XCTAssertEqual(customDollar.compactSummaryText, "$14 / $20 • Pro")
        XCTAssertTrue(customDollar.subQuotaMetrics.isEmpty)
    }

    @MainActor
    func testThemeModePersistenceAndCycling() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("subscriptions.json")
        let repo = SubscriptionRepository(fileURL: fileURL)
        let emptyHome = tempDir.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyHome, withIntermediateDirectories: true)

        XCTAssertEqual(repo.loadThemeMode(), .system)

        let store = SubscriptionStore(
            repository: repo,
            collector: LocalUsageCollector(homeDirectoryURL: emptyHome),
            onDidPersist: {}
        )
        XCTAssertEqual(store.themeMode, .system)

        store.cycleThemeMode()
        XCTAssertEqual(store.themeMode, .dark)
        XCTAssertEqual(repo.loadThemeMode(), .dark)

        store.cycleThemeMode()
        XCTAssertEqual(store.themeMode, .light)
        XCTAssertEqual(repo.loadThemeMode(), .light)

        store.cycleThemeMode()
        XCTAssertEqual(store.themeMode, .system)
        XCTAssertEqual(repo.loadThemeMode(), .system)
    }

    func testPresentationHelpers() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let codex = AISubscription(
            providerKey: LocalProviderKey.codex.rawValue,
            providerName: "Codex",
            subtitle: "5sa: %41 • Haftalık: %86 (Plus)",
            windowType: .weekly,
            usedAmount: 86,
            totalLimit: 100,
            resetsAt: now.addingTimeInterval(26 * 3600 + 5 * 60)
        )
        XCTAssertEqual(codex.percentText, "%86")
        XCTAssertEqual(codex.detailNote, "Plus")
        XCTAssertEqual(codex.secondaryLine, "Haftalık kota · Plus")
        XCTAssertEqual(codex.metricsSummary, "5 saat %41 · Haftalık %86")
        XCTAssertEqual(codex.displayMetrics.map(\.isPrimary), [false, true])
        XCTAssertEqual(codex.resetPhrase(relativeTo: now), "1 g 2 sa")
        XCTAssertEqual(codex.resetSentence(relativeTo: now), "1 g 2 sa sonra yenilenir")

        let fiveHour = AISubscription(providerName: "Antigravity", windowType: .fiveHour, usedAmount: 0, totalLimit: 100)
        XCTAssertEqual(fiveHour.quotaKindLabel, "5 saatlik kota")
        XCTAssertNil(fiveHour.resetSentence(relativeTo: now))

        let cached = AISubscription(providerName: "Claude Code", subtitle: "5sa: %0 • Haftalık: %53 (Önbellek)", usedAmount: 53, totalLimit: 100)
        XCTAssertEqual(cached.detailNote, "Önbellekten")

        let manual = AISubscription(providerName: "Cursor", subtitle: "Pro Plan • 500 istek", usedAmount: 10, totalLimit: 100)
        XCTAssertEqual(manual.secondaryLine, "Pro Plan · 500 istek")
        XCTAssertNil(manual.metricsSummary)
    }

    @MainActor
    func testStoreReorderAndVisibility() throws {
        let tempDir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let repo = SubscriptionRepository(fileURL: tempDir.appendingPathComponent("subscriptions.json"))
        let emptyHome = tempDir.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyHome, withIntermediateDirectories: true)
        let store = SubscriptionStore(
            repository: repo,
            collector: LocalUsageCollector(homeDirectoryURL: emptyHome),
            onDidPersist: {}
        )

        let first = store.orderedSubscriptions[0]
        XCTAssertFalse(store.canMove(id: first.id, by: -1))
        XCTAssertTrue(store.canMove(id: first.id, by: 1))

        store.move(id: first.id, by: 1)
        XCTAssertEqual(store.orderedSubscriptions[1].id, first.id)
        XCTAssertEqual(try repo.load()?.sorted { $0.sortOrder < $1.sortOrder }[1].id, first.id)

        store.setEnabled(false, id: first.id)
        XCTAssertFalse(store.activeSubscriptions.contains { $0.id == first.id })
        XCTAssertEqual(store.subscriptions.count, 4)
    }

    // MARK: - Okuma durumu ve tazelik

    // MARK: - En dolu dönem

    private func codexCard(now: Date, fiveHour: Int, weekly: Int, fiveHourReset: Date, weeklyReset: Date, window: SubscriptionWindowType = .weekly) throws -> AISubscription {
        let collector = LocalUsageCollector(homeDirectoryURL: makeTempDir(), allowLiveProbes: false)
        let payload = """
        {"id":2,"result":{"rateLimits":{"primary":{"usedPercent":\(fiveHour),"windowDurationMins":300,"resetsAt":\(Int(fiveHourReset.timeIntervalSince1970))},"secondary":{"usedPercent":\(weekly),"windowDurationMins":10080,"resetsAt":\(Int(weeklyReset.timeIntervalSince1970))},"planType":"plus"}}}
        """
        return try XCTUnwrap(collector.applyCodexAppServerData(Data(payload.utf8), to: percentCard(key: .codex, name: "Codex", window: window), now: now))
    }

    func testPeakPeriodPicksFullerSubPeriod() throws {
        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let fiveHourReset = now.addingTimeInterval(16 * 60 + 30)
        let codex = try codexCard(now: now, fiveHour: 90, weekly: 54, fiveHourReset: fiveHourReset, weeklyReset: now.addingTimeInterval(4 * 86400))

        // Büyük rakam seçili ana dönem (haftalık) olarak kalır.
        XCTAssertEqual(codex.usagePercentage, 54)
        let peak = try XCTUnwrap(codex.peakPeriod(now: now))
        XCTAssertEqual(peak.window, .fiveHour)
        XCTAssertEqual(peak.percentage, 90)
        XCTAssertFalse(peak.isPrimary)
        XCTAssertEqual(try XCTUnwrap(peak.resetsAt).timeIntervalSince1970, fiveHourReset.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(codex.peakSeverity(now: now), .critical)
        XCTAssertEqual(codex.tooltipLine(now: now), "Codex: %54 · 5 saat %90")

        let opencode = AISubscription(providerKey: LocalProviderKey.opencode.rawValue, providerName: "OpenCode", subtitle: "5sa: %0 • Hft: %31 • Ay: %77 ($46.20/$60)", windowType: .monthly, usedAmount: 77, totalLimit: 100, dataSource: .localAuto)
        let active = [opencode, codex]
        let overviewPeak = try XCTUnwrap(UsageOverview.peak(in: active, now: now))
        XCTAssertEqual(overviewPeak.subscription.providerName, "Codex")
        XCTAssertEqual(UsageOverview.headline(for: active, now: now), "Codex kotası dolmak üzere")
        XCTAssertEqual(UsageOverview.detail(peak: overviewPeak, now: now), "En yüksek kullanım Codex 5 saatlik kotasında. 16 dk sonra yenilenir.")
        XCTAssertEqual(try XCTUnwrap(UsageOverview.nextReset(in: active, now: now)).timeIntervalSince1970, fiveHourReset.timeIntervalSince1970, accuracy: 1)
        // Ana dönemi değiştirmeden (aylık) tooltip ek bilgi taşımaz.
        XCTAssertEqual(opencode.tooltipLine(now: now), "OpenCode: %77")
    }

    func testOverviewTextsForSeverityModelAndAntigravityGroup() throws {
        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let soon = now.addingTimeInterval(2 * 3600)
        let week = now.addingTimeInterval(4 * 86400)

        let warning = try codexCard(now: now, fiveHour: 75, weekly: 20, fiveHourReset: soon, weeklyReset: week)
        XCTAssertEqual(UsageOverview.headline(for: [warning], now: now), "Codex sınırına yaklaşıyor")
        let relaxed = try codexCard(now: now, fiveHour: 30, weekly: 20, fiveHourReset: soon, weeklyReset: week)
        XCTAssertEqual(UsageOverview.headline(for: [relaxed], now: now), "Tüm kotalar rahat")
        var secondCritical = try codexCard(now: now, fiveHour: 20, weekly: 95, fiveHourReset: soon, weeklyReset: week)
        secondCritical.id = UUID()
        let critical = try codexCard(now: now, fiveHour: 91, weekly: 10, fiveHourReset: soon, weeklyReset: week)
        XCTAssertEqual(UsageOverview.headline(for: [critical, secondCritical], now: now), "2 sağlayıcının kotası dolmak üzere")
        XCTAssertEqual(UsageOverview.headline(for: [], now: now), "Takip edilen sağlayıcı yok")

        // Model bazlı kota (Claude Fable).
        let collector = LocalUsageCollector(homeDirectoryURL: makeTempDir(), allowLiveProbes: false)
        let claudePayload = """
        {"type":"control_response","response":{"subtype":"success","response":{"rate_limits_available":true,"rate_limits":{"five_hour":null,"seven_day":{"utilization":40,"resets_at":"\(isoString(week))"},"model_scoped":[{"display_name":"Fable","utilization":95,"resets_at":"\(isoString(soon))"}]}}}}
        """
        let claude = try XCTUnwrap(collector.applyClaudeControlResponseData(Data(claudePayload.utf8), to: percentCard(key: .claudeCode, name: "Claude Code", window: .weekly), now: now))
        XCTAssertEqual(claude.usagePercentage, 40)
        let claudePeak = try XCTUnwrap(UsageOverview.peak(in: [claude], now: now))
        XCTAssertEqual(claudePeak.period.name, "Fable")
        XCTAssertEqual(UsageOverview.detail(peak: claudePeak, now: now), "En yüksek kullanım Claude Code Fable kotasında. 2 sa sonra yenilenir.")
        XCTAssertEqual(UsageOverview.headline(for: [claude], now: now), "Claude Code kotası dolmak üzere")

        // Antigravity grubu (haftalık Claude/GPT).
        let claudeReset = now.addingTimeInterval(5 * 86400)
        let agyPayload = """
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
          {"name":"Claude and GPT models","buckets":[{"window":"weekly","remaining_fraction":0.4224696,"reset_time":"\(isoString(claudeReset))"}]},
          {"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":1,"reset_time":"\(isoString(now.addingTimeInterval(5 * 3600)))"}]}
        ]}}}
        """
        let agy = try XCTUnwrap(collector.applyAntigravityQuotaData(Data(agyPayload.utf8), to: percentCard(key: .antigravity, name: "Antigravity", window: .fiveHour), now: now))
        let agyPeak = try XCTUnwrap(UsageOverview.peak(in: [agy], now: now))
        XCTAssertEqual(UsageOverview.detail(peak: agyPeak, now: now), "En yüksek kullanım Antigravity Claude/GPT haftalık kotasında. 5 g sonra yenilenir.")
        XCTAssertEqual(UsageOverview.headline(for: [agy], now: now), "Tüm kotalar rahat")
        // Dar satırda en dolu ölçüm önce ve kısa etiketle.
        XCTAssertEqual(agy.compactMetricsSummary, "Claude/GPT hft %58 · Gemini 5sa %0")

        // Yenilenme bilinmiyorsa cümle eklenmez.
        let manual = AISubscription(providerName: "Özel", windowType: .monthly, usedAmount: 50, totalLimit: 100)
        XCTAssertEqual(UsageOverview.detail(peak: UsageOverview.peak(in: [manual], now: now), now: now), "En yüksek kullanım Özel aylık kotasında.")
    }

    func testUnreadableAndExpiredPeriodsAreNotCounted() throws {
        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let readAt = now.addingTimeInterval(-20 * 60)
        let codex = try codexCard(now: readAt, fiveHour: 90, weekly: 54, fiveHourReset: readAt.addingTimeInterval(10 * 60), weeklyReset: now.addingTimeInterval(86400))
        // 5 saatlik pencere 10 dk önce yenilendi: %0 sayılır, en dolu dönem haftalık.
        let peak = try XCTUnwrap(codex.peakPeriod(now: now))
        XCTAssertEqual(peak.window, .weekly)
        XCTAssertEqual(peak.percentage, 54)
        XCTAssertEqual(codex.quotaPeriods(now: now).first { $0.window == .fiveHour }?.percentage, 0)

        let collector = LocalUsageCollector(homeDirectoryURL: makeTempDir(), allowLiveProbes: false)
        let unavailable = collector.collectUsage(for: percentCard(key: .claudeCode, name: "Claude Code", window: .weekly), now: now)
        XCTAssertEqual(unavailable.readStatus, .unavailable)
        XCTAssertTrue(unavailable.quotaPeriods(now: now).isEmpty)
        XCTAssertNil(unavailable.peakPeriod(now: now))
        XCTAssertEqual(UsageOverview.peak(in: [unavailable, codex], now: now)?.subscription.providerName, "Codex")
        XCTAssertEqual(UsageOverview.headline(for: [unavailable], now: now), "Kotalar okunamadı")
    }

    func testAlertPlannerKeysPerPeriodAndDoesNotRepeat() throws {
        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let codex = try codexCard(now: now, fiveHour: 90, weekly: 85, fiveHourReset: now.addingTimeInterval(3600), weeklyReset: now.addingTimeInterval(3 * 86400))

        let first = UsageAlertPlanner.plan([codex], threshold: 80, notified: [], isEnabled: true, now: now)
        XCTAssertEqual(first.alerts.count, 2)
        XCTAssertEqual(Set(first.alerts.map(\.title)), ["Codex 5 saatlik kotası %90 dolu", "Codex haftalık kotası %85 dolu"])
        XCTAssertEqual(Set(first.alerts.map(\.key)).count, 2)
        XCTAssertTrue(first.alerts.allSatisfy { $0.key.hasPrefix(codex.id.uuidString) })
        XCTAssertTrue(first.alerts.contains { $0.key.contains("|five_hour|") })
        XCTAssertEqual(first.keep, Set(first.alerts.map(\.key)))

        // Aynı dönem için ikinci kez bildirim yok.
        let second = UsageAlertPlanner.plan([codex], threshold: 80, notified: first.keep, isEnabled: true, now: now)
        XCTAssertTrue(second.alerts.isEmpty)
        XCTAssertEqual(second.keep, first.keep)

        // Yenilenme bilinmeyen dönem (alt başlıktan): tekrarlamaz; eşiğin altına düşünce unutulur ve yeniden bildirilebilir.
        var legacy = AISubscription(providerKey: LocalProviderKey.opencode.rawValue, providerName: "OpenCode", subtitle: "5sa: %0 • Hft: %92 • Ay: %40", windowType: .monthly, usedAmount: 40, totalLimit: 100, dataSource: .localAuto)
        let l1 = UsageAlertPlanner.plan([legacy], threshold: 80, notified: [], isEnabled: true, now: now)
        XCTAssertEqual(l1.alerts.map(\.title), ["OpenCode haftalık kotası %92 dolu"])
        XCTAssertTrue(try XCTUnwrap(l1.alerts.first).key.hasSuffix("|na"))
        XCTAssertTrue(UsageAlertPlanner.plan([legacy], threshold: 80, notified: l1.keep, isEnabled: true, now: now).alerts.isEmpty)
        legacy.subtitle = "5sa: %0 • Hft: %5 • Ay: %40"
        let dropped = UsageAlertPlanner.plan([legacy], threshold: 80, notified: l1.keep, isEnabled: true, now: now)
        XCTAssertTrue(dropped.keep.isEmpty)
        legacy.subtitle = "5sa: %0 • Hft: %92 • Ay: %40"
        XCTAssertEqual(UsageAlertPlanner.plan([legacy], threshold: 80, notified: dropped.keep, isEnabled: true, now: now).alerts.count, 1)

        // Bildirim kapalıyken gönderilmez ve anahtar işaretlenmez.
        let disabled = UsageAlertPlanner.plan([codex], threshold: 80, notified: [], isEnabled: false, now: now)
        XCTAssertTrue(disabled.alerts.isEmpty)
        XCTAssertTrue(disabled.keep.isEmpty)
    }

    func testLegacyJSONPeriodsFromSubtitle() throws {
        let json = """
        [{"id":"11111111-1111-1111-1111-111111111103","providerKey":"codex","providerName":"Codex","subtitle":"5sa: %90 • Haftalık: %54 (Plus)","iconName":"terminal","windowType":"weekly","usedAmount":54,"totalLimit":100,"unitLabel":"%","dataSource":"local_auto","isEnabled":true,"sortOrder":2,"lastUpdated":"2026-11-26T17:00:00Z"},
         {"id":"11111111-1111-1111-1111-111111111104","providerKey":"opencode","providerName":"OpenCode","subtitle":"5sa: %0 • Hft: %31 • Ay: %77 ($46.20/$60)","iconName":"x","windowType":"five_hour","usedAmount":0,"totalLimit":100,"unitLabel":"%","dataSource":"local_auto","isEnabled":true,"sortOrder":3,"lastUpdated":"2026-11-26T17:00:00Z"}]
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let items = try decoder.decode([AISubscription].self, from: Data(json.utf8))
        XCTAssertNil(items[0].displayedReadings)
        let codexPeak = try XCTUnwrap(items[0].peakPeriod())
        XCTAssertEqual(codexPeak.window, .fiveHour)
        XCTAssertEqual(codexPeak.percentage, 90)
        XCTAssertFalse(codexPeak.isPrimary)

        // OpenCode ana dönemi 5 saatlik olsa da aylık %77 en dolu sayılır.
        let openPeak = try XCTUnwrap(items[1].peakPeriod())
        XCTAssertEqual(openPeak.window, .monthly)
        XCTAssertEqual(openPeak.percentage, 77)
        XCTAssertEqual(UsageOverview.detail(peak: UsageOverview.peak(in: [items[1]])), "En yüksek kullanım OpenCode aylık kotasında.")
        XCTAssertEqual(items[1].tooltipLine(), "OpenCode: %0 · Aylık %77")
    }

    private func isoString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private func percentCard(
        key: LocalProviderKey,
        name: String,
        window: SubscriptionWindowType
    ) -> AISubscription {
        AISubscription(
            providerKey: key.rawValue,
            providerName: name,
            windowType: window,
            usedAmount: 0,
            totalLimit: 100,
            unitLabel: "%",
            dataSource: .localAuto
        )
    }

    private func claudeControlPayload(weeklyUtilization: Int, resetsAt: Date) -> Data {
        let reset = isoString(resetsAt)
        let payload = """
        {"type":"control_response","response":{"subtype":"success","request_id":"usage-1","response":{"rate_limits_available":true,"rate_limits":{"five_hour":null,"seven_day":{"utilization":\(weeklyUtilization),"resets_at":"\(reset)"}}}}}
        """
        return Data(payload.utf8)
    }

    private func writeClaudePlanHistory(home: URL, sampleAt: Date, weekly: Int) throws {
        let dir = home.appendingPathComponent("Library/Application Support/Claude", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ms = Int64((sampleAt.timeIntervalSince1970 * 1000.0).rounded())
        let json = "{\"version\":2,\"samples\":[{\"t\":\(ms),\"org\":\"o\",\"u\":{\"sd\":\(weekly)}}]}"
        try json.write(to: dir.appendingPathComponent("plan-usage-history.json"), atomically: true, encoding: .utf8)
    }

    func testFailedLiveKeepsLastGoodValueAndRejectsPreResetHistory() throws {
        let home = makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let collector = LocalUsageCollector(homeDirectoryURL: home, allowLiveProbes: false)

        let liveAt = now.addingTimeInterval(-600)
        let data = claudeControlPayload(weeklyUtilization: 42, resetsAt: now.addingTimeInterval(4 * 86400))
        let card = percentCard(key: .claudeCode, name: "Claude Code", window: .weekly)
        let live = try XCTUnwrap(collector.applyClaudeControlResponseData(data, to: card, now: liveAt))
        XCTAssertEqual(live.readStatus, .live)
        XCTAssertEqual(live.lastLiveReadAt, liveAt)

        // Örnek haftalık pencere başlangıcından (resets_at - 7 gün) önce.
        try writeClaudePlanHistory(home: home, sampleAt: now.addingTimeInterval(-3 * 86400), weekly: 91)

        let collected = collector.collectUsage(for: live, now: now)
        XCTAssertEqual(collected.usedAmount, 42.0, accuracy: 0.001)
        XCTAssertEqual(collected.readStatus, .stale)
        XCTAssertEqual(collected.valueMeasuredAt, liveAt)
        let note = try XCTUnwrap(collected.freshnessNote(relativeTo: now))
        XCTAssertTrue(note.contains("Güncellenemedi"), note)
        XCTAssertTrue(note.contains("10 dk önce"), note)
    }

    func testPlanHistoryAcceptedOnlyAfterWindowResetAndNewerThanLive() throws {
        let home = makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let collector = LocalUsageCollector(homeDirectoryURL: home, allowLiveProbes: false)

        let liveAt = now.addingTimeInterval(-2 * 86400)
        let data = claudeControlPayload(weeklyUtilization: 80, resetsAt: now.addingTimeInterval(-86400))
        let card = percentCard(key: .claudeCode, name: "Claude Code", window: .weekly)
        let live = try XCTUnwrap(collector.applyClaudeControlResponseData(data, to: card, now: liveAt))

        // (a) Canlı okumadan yeni ama pencere sıfırlanmasından önce: reddedilir, sıfırlanan pencere %0 görünür.
        try writeClaudePlanHistory(home: home, sampleAt: now.addingTimeInterval(-1.5 * 86400), weekly: 77)
        let rejected = collector.collectUsage(for: live, now: now)
        XCTAssertEqual(rejected.readStatus, .stale)
        XCTAssertEqual(rejected.usedAmount, 0.0, accuracy: 0.001)

        // (b) Sıfırlanmadan sonra ve canlı okumadan yeni: kabul edilir.
        let sampleAt = now.addingTimeInterval(-3600)
        try writeClaudePlanHistory(home: home, sampleAt: sampleAt, weekly: 7)
        let accepted = collector.collectUsage(for: live, now: now)
        XCTAssertEqual(accepted.readStatus, .cached)
        XCTAssertEqual(accepted.usedAmount, 7.0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(accepted.valueMeasuredAt).timeIntervalSince1970, sampleAt.timeIntervalSince1970, accuracy: 0.001)
    }

    func testNoReadableSourceShowsUnavailable() {
        let home = makeTempDir()
        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let collector = LocalUsageCollector(homeDirectoryURL: home, allowLiveProbes: false)
        let card = percentCard(key: .claudeCode, name: "Claude Code", window: .weekly)

        let collected = collector.collectUsage(for: card, now: now)
        XCTAssertEqual(collected.readStatus, .unavailable)
        XCTAssertEqual(collected.percentText, "—")
        XCTAssertEqual(collected.freshnessNote(relativeTo: now), "Okunamadı")
    }

    func testCodexWindowsMappedByDurationNotOrder() {
        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let weeklyReset = Int(now.addingTimeInterval(4 * 86400).timeIntervalSince1970)
        let shortReset = Int(now.addingTimeInterval(3 * 3600).timeIntervalSince1970)
        let collector = LocalUsageCollector(homeDirectoryURL: makeTempDir(), allowLiveProbes: false)

        // Birincil pencere haftalık, ikincil 5 saatlik (ters sıra).
        let payload = """
        {"id":1,"result":{"userAgent":"LimitWidget"}}
        {"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":70,"windowDurationMins":10080,"resetsAt":\(weeklyReset)},"secondary":{"usedPercent":20,"windowDurationMins":300,"resetsAt":\(shortReset)},"planType":"plus"}}}
        """
        let data = Data(payload.utf8)

        let weekly = collector.applyCodexAppServerData(
            data, to: percentCard(key: .codex, name: "Codex", window: .weekly), now: now)
        XCTAssertEqual(weekly?.usedAmount ?? -1, 70.0, accuracy: 0.001)
        XCTAssertEqual(weekly?.subtitle, "5sa: %20 • Haftalık: %70 (Plus)")

        let fiveHour = collector.applyCodexAppServerData(
            data, to: percentCard(key: .codex, name: "Codex 5sa", window: .fiveHour), now: now)
        XCTAssertEqual(fiveHour?.usedAmount ?? -1, 20.0, accuracy: 0.001)
        XCTAssertEqual(fiveHour?.subtitle, "5sa: %20 • Haftalık: %70 (Plus)")
    }

    func testCodexRolloutOlderThanLiveIsRejected() throws {
        let home = makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let collector = LocalUsageCollector(homeDirectoryURL: home, allowLiveProbes: false)

        let shortReset = Int(now.addingTimeInterval(3 * 3600).timeIntervalSince1970)
        let weeklyReset = Int(now.addingTimeInterval(4 * 86400).timeIntervalSince1970)
        let liveAt = now.addingTimeInterval(-120)
        let payload = """
        {"id":2,"result":{"rateLimits":{"limitId":"codex","primary":{"usedPercent":50,"windowDurationMins":300,"resetsAt":\(shortReset)},"secondary":{"usedPercent":60,"windowDurationMins":10080,"resetsAt":\(weeklyReset)},"planType":"plus"}}}
        """
        let card = percentCard(key: .codex, name: "Codex", window: .weekly)
        let live = try XCTUnwrap(collector.applyCodexAppServerData(Data(payload.utf8), to: card, now: liveAt))
        XCTAssertEqual(live.usedAmount, 60.0, accuracy: 0.001)

        let sessionDir = home.appendingPathComponent(".codex/sessions/2026/11/26", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        let rollout = sessionDir.appendingPathComponent("rollout-x.jsonl")
        func writeRollout(timestamp: Date) throws {
            let line = "{\"timestamp\":\"\(isoString(timestamp))\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"rate_limits\":{\"primary\":{\"used_percent\":13.0,\"window_minutes\":300,\"resets_at\":\(shortReset)},\"secondary\":{\"used_percent\":42.0,\"window_minutes\":10080,\"resets_at\":\(weeklyReset)}}}}\n"
            try line.write(to: rollout, atomically: true, encoding: .utf8)
        }

        // Canlı okumadan eski rollout satırı reddedilir; son canlı değer korunur.
        try writeRollout(timestamp: now.addingTimeInterval(-300))
        let rejected = collector.collectUsage(for: live, now: now)
        XCTAssertEqual(rejected.usedAmount, 60.0, accuracy: 0.001)
        XCTAssertEqual(rejected.readStatus, .stale)

        // Canlı okumadan yeni satır kabul edilir.
        try writeRollout(timestamp: now.addingTimeInterval(-30))
        let accepted = collector.collectUsage(for: live, now: now)
        XCTAssertEqual(accepted.usedAmount, 42.0, accuracy: 0.001)
        XCTAssertEqual(accepted.readStatus, .cached)
    }

    func testCodexFallbackShowsLivePlanNotModelName() throws {
        let home = makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let collector = LocalUsageCollector(homeDirectoryURL: home, allowLiveProbes: false)

        let shortReset = Int(now.addingTimeInterval(3 * 3600).timeIntervalSince1970)
        let weeklyReset = Int(now.addingTimeInterval(4 * 86400).timeIntervalSince1970)
        let codexDir = home.appendingPathComponent(".codex", isDirectory: true)
        let sessionDir = codexDir.appendingPathComponent("sessions/2026/11/26", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
        let rollout = sessionDir.appendingPathComponent("rollout-y.jsonl")
        let line = "{\"timestamp\":\"\(isoString(now.addingTimeInterval(-30)))\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"rate_limits\":{\"primary\":{\"used_percent\":13.0,\"window_minutes\":300,\"resets_at\":\(shortReset)},\"secondary\":{\"used_percent\":42.0,\"window_minutes\":10080,\"resets_at\":\(weeklyReset)}}}}\n"
        try line.write(to: rollout, atomically: true, encoding: .utf8)

        // Codex durum veritabanı rollout'u bir model adıyla eşler; bu ad gösterilmemeli.
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(codexDir.appendingPathComponent("state_5.sqlite").path, &db), SQLITE_OK)
        let sql = "CREATE TABLE threads (rollout_path TEXT, model TEXT, updated_at INTEGER); INSERT INTO threads VALUES ('\(rollout.path)', 'gpt-6.2-sol', 1);"
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        // Canlı okuma hiç yoksa plan bilinmez: etiket yok.
        let card = percentCard(key: .codex, name: "Codex", window: .weekly)
        let noPlan = collector.collectUsage(for: card, now: now)
        XCTAssertEqual(noPlan.readStatus, .cached)
        XCTAssertEqual(noPlan.subtitle, "5sa: %13 • Haftalık: %42")
        XCTAssertNil(noPlan.detailNote)
        XCTAssertFalse(noPlan.secondaryLine.contains("gpt-6.2-sol"))

        // Son canlı okumada plan "plus" idiyse yedek de "Plus" gösterir.
        let payload = """
        {"id":2,"result":{"rateLimits":{"primary":{"usedPercent":10,"windowDurationMins":300,"resetsAt":\(shortReset)},"secondary":{"usedPercent":40,"windowDurationMins":10080,"resetsAt":\(weeklyReset)},"planType":"plus"}}}
        """
        let live = try XCTUnwrap(collector.applyCodexAppServerData(Data(payload.utf8), to: card, now: now.addingTimeInterval(-120)))
        let withPlan = collector.collectUsage(for: live, now: now)
        XCTAssertEqual(withPlan.readStatus, .cached)
        XCTAssertEqual(withPlan.usedAmount, 42.0, accuracy: 0.001)
        XCTAssertEqual(withPlan.subtitle, "5sa: %13 • Haftalık: %42 (Plus)")
        XCTAssertEqual(withPlan.detailNote, "Plus")
        XCTAssertFalse(withPlan.secondaryLine.contains("gpt-6.2-sol"))
    }

    func testAntigravityUsesReportedWindowEvenWhenWeeklyResetIsNear() throws {
        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let claudeReset = now.addingTimeInterval(45 * 60)
        let geminiReset = now.addingTimeInterval(5 * 3600)
        let collector = LocalUsageCollector(homeDirectoryURL: makeTempDir(), allowLiveProbes: false)

        let payload = """
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
          {"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":1,"reset_time":"\(isoString(geminiReset))"}]},
          {"name":"Claude and GPT models","buckets":[{"window":"weekly","remaining_fraction":0.4224696,"reset_time":"\(isoString(claudeReset))"}]}
        ]}}}
        """
        let card = percentCard(key: .antigravity, name: "Antigravity 5sa", window: .fiveHour)
        let updated = try XCTUnwrap(collector.applyAntigravityQuotaData(Data(payload.utf8), to: card, now: now))
        XCTAssertEqual(updated.usedAmount, 57.75, accuracy: 0.01)
        XCTAssertEqual(updated.subtitle, "Gemini · 5 saat: %0 • Claude/GPT · haftalık: %58")
        XCTAssertEqual(try XCTUnwrap(updated.resetsAt).timeIntervalSince1970, claudeReset.timeIntervalSince1970, accuracy: 1.0)

        // Ana değer haftalık Claude/GPT kotasından geliyor: etiket kayıtlı 5 saatlik döneme değil okunan pencereye dayanır.
        XCTAssertEqual(updated.windowType, .fiveHour)
        XCTAssertEqual(updated.displayWindow, .weekly)
        XCTAssertEqual(updated.quotaKindLabel, "Haftalık kota")
        XCTAssertTrue(updated.secondaryLine.hasPrefix("Haftalık kota"), updated.secondaryLine)
        XCTAssertEqual(updated.subQuotaMetrics.map(\.label), ["Gemini · 5 saat", "Claude/GPT · haftalık"])
        XCTAssertEqual(updated.subQuotaMetrics.map(\.percentage), [0, 58])
        XCTAssertEqual(updated.metricsSummary, "Gemini · 5 saat %0 · Claude/GPT · haftalık %58")

        // JSON'a yazılıp okununca pencere korunur.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(AISubscription.self, from: encoder.encode(updated))
        XCTAssertEqual(decoded.displayWindow, .weekly)

        // Gemini daha doluysa ana değer 5 saatlik pencereden gelir.
        let geminiHeavy = payload.replacingOccurrences(
            of: "\"remaining_fraction\":1", with: "\"remaining_fraction\":0.1"
        )
        let gemini = try XCTUnwrap(collector.applyAntigravityQuotaData(Data(geminiHeavy.utf8), to: card, now: now))
        XCTAssertEqual(gemini.usedAmount, 90.0, accuracy: 0.01)
        XCTAssertEqual(gemini.displayWindow, .fiveHour)
        XCTAssertEqual(gemini.quotaKindLabel, "5 saatlik kota")
        XCTAssertEqual(try XCTUnwrap(gemini.resetsAt).timeIntervalSince1970, geminiReset.timeIntervalSince1970, accuracy: 1.0)
    }

    func testAntigravityRunsUsageSubcommandAndWaitsForExit() async throws {
        let home = makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let bin = home.appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let executable = bin.appendingPathComponent("agy")
        let script = """
        #!/bin/sh
        [ "$#" = 2 ] && [ "$1" = usage ] && [ "$2" = --json ] || exit 1
        echo '{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[{"name":"Gemini","buckets":[{"window":"5h","remaining_fraction":0.25}]}]}}}'
        exec 1>&-
        /bin/sleep 0.05
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let collector = LocalUsageCollector(homeDirectoryURL: home, allowLiveProbes: true)
        let item = percentCard(key: .antigravity, name: "Antigravity", window: .weekly)
        let result = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: collector.collectUsage(for: item))
            }
        }
        XCTAssertEqual(result.readStatus, .live)
        XCTAssertEqual(result.usagePercentage, 75)
        XCTAssertEqual(result.effectiveWindow, .fiveHour)
    }

    func testAntigravityInvalidUsageCannotReplaceLastReading() {
        let collector = LocalUsageCollector(homeDirectoryURL: makeTempDir(), allowLiveProbes: false)
        let payload = """
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
          {"name":"Gemini Models","buckets":[{"window":"5h","remaining_fraction":0.4}]}
        ]}}}
        """
        for invalid in [
            payload.replacingOccurrences(of: "SUCCESS", with: "ERROR"),
            payload.replacingOccurrences(of: "usage", with: "models"),
            payload.replacingOccurrences(of: "5h", with: "unknown"),
            payload.replacingOccurrences(of: "0.4", with: "-0.4"),
            payload.replacingOccurrences(of: "0.4", with: "1.2"),
            payload.replacingOccurrences(of: "0.4", with: "null"),
            "{}"
        ] {
            XCTAssertNil(collector.parseAntigravityQuota(Data(invalid.utf8), readAt: Date()))
        }
    }

    func testAntigravityCLIFailureKeepsUnexpiredReadings() throws {
        let now = Date(timeIntervalSince1970: 1_794_600_000)
        let collector = LocalUsageCollector(homeDirectoryURL: makeTempDir(), allowLiveProbes: false)
        let payload = """
        {"status":"SUCCESS","command":{"name":"usage","data":{"groups":[
          {"name":"Gemini Models","buckets":[
            {"window":"5h","remaining_fraction":0.1,"reset_time":"\(isoString(now + 60))"},
            {"window":"weekly","remaining_fraction":0.6,"reset_time":"\(isoString(now + 86400))"}]}
        ]}}}
        """
        let item = percentCard(key: .antigravity, name: "Antigravity", window: .fiveHour)
        let live = try XCTUnwrap(collector.applyAntigravityQuotaData(Data(payload.utf8), to: item, now: now))
        XCTAssertEqual(live.usagePercentage, 90)
        let stale = collector.collectUsage(for: live, now: now + 90)
        XCTAssertEqual(stale.readStatus, .stale)
        XCTAssertEqual(stale.valueMeasuredAt, now)
        XCTAssertEqual(stale.usagePercentage, 40)
        XCTAssertEqual(stale.effectiveWindow, .weekly)
    }

    func testReadStatusFieldsRoundTripAndLegacyDecode() throws {
        let now = Date(timeIntervalSince1970: 1_794_600_000)
        var subscription = AISubscription(
            providerKey: LocalProviderKey.claudeCode.rawValue,
            providerName: "Claude Code",
            windowType: .weekly,
            usedAmount: 42,
            totalLimit: 100,
            unitLabel: "%",
            dataSource: .localAuto,
            lastUpdated: now
        )
        subscription.readStatus = .stale
        subscription.lastLiveReadAt = now.addingTimeInterval(-600)
        subscription.valueMeasuredAt = now.addingTimeInterval(-600)
        subscription.liveSnapshot = LiveQuotaSnapshot(
            readAt: now.addingTimeInterval(-600),
            readings: [
                QuotaReading(label: "5sa", usedPercent: 0, resetsAt: nil, window: .fiveHour),
                QuotaReading(label: "Haftalık", usedPercent: 42, resetsAt: now.addingTimeInterval(86400), window: .weekly)
            ],
            note: "Not",
            primaryRule: .matchWindow
        )

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let decoded = try decoder.decode(AISubscription.self, from: encoder.encode(subscription))
        XCTAssertEqual(decoded, subscription)
        XCTAssertEqual(decoded.readStatus, .stale)
        XCTAssertEqual(decoded.lastLiveReadAt, subscription.lastLiveReadAt)
        XCTAssertEqual(decoded.valueMeasuredAt, subscription.valueMeasuredAt)
        XCTAssertEqual(decoded.liveSnapshot, subscription.liveSnapshot)

        let legacy = """
        {"id":"\(UUID().uuidString)","providerName":"Eski Kart","usedAmount":10,"totalLimit":100}
        """
        let old = try decoder.decode(AISubscription.self, from: Data(legacy.utf8))
        XCTAssertNil(old.readStatus)
        XCTAssertNil(old.lastLiveReadAt)
        XCTAssertNil(old.valueMeasuredAt)
        XCTAssertNil(old.liveSnapshot)
        XCTAssertNil(old.freshnessNote(relativeTo: now))
    }

    private func makeTempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("LimitWidgetTests-\(UUID().uuidString)", isDirectory: true)
    }
}
