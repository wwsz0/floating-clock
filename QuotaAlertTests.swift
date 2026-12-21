import AppKit

func runClaudeAgentQuotaTests() {
    let payload = """
    {"updated_at":"2030-04-01T01:00:00Z","accounts":[{"label":"独享账号","status":"ok","windows":[
      {"label":"5H","remaining_percent":78.5,"window_seconds":18000,"reset_at":"2030-04-01T02:45:00Z"},
      {"label":"7D","remaining_percent":60,"window_seconds":604800,"reset_at":"2030-04-05T11:00:00Z"},
      {"label":"Fable","remaining_percent":null,"window_seconds":604800,"reset_at":null}
    ]}]}
    """
    let response = try! JSONDecoder().decode(QuotaResponse.self, from: Data(payload.utf8))
    let source = QuotaSource(path: "claude-agent", title: "Claude Agent", updateVerb: "读取")
    source.response = response
    let lines = source.lines
    precondition(lines.first?.detail.hasPrefix("读取 ") == true)
    precondition(lines.first { $0.title == "5H" }?.remaining == 78.5)
    precondition(lines.first { $0.title == "7D" }?.detail == "重置 " + shortTime("2030-04-05T11:00:00Z", date: true))
    precondition(lines.contains { $0.title == "Fable" && $0.remaining == nil && $0.detail == "暂未上报" })
    let full = payload.replacingOccurrences(of: "\"remaining_percent\":null", with: "\"remaining_percent\":100")
    source.response = try! JSONDecoder().decode(QuotaResponse.self, from: Data(full.utf8))
    precondition(source.lines.contains { $0.title == "Fable" && $0.remaining == 100 && $0.detail == "未提供重置时间" })
    let exhausted = payload.replacingOccurrences(of: "\"remaining_percent\":null", with: "\"remaining_percent\":0")
    source.response = try! JSONDecoder().decode(QuotaResponse.self, from: Data(exhausted.utf8))
    precondition(source.lines.contains { $0.title == "Fable" && $0.remaining == 0 && $0.detail == "未提供重置时间" })
    source.failed = true
    source.statusMessage = "请重新连接"
    precondition(source.lines.contains { $0.title == "请重新连接" && $0.warning })
    precondition(source.lines.contains { $0.title.hasPrefix("以下为上次数据 · 读取 ") })
    print("PASS: Claude Agent quota rows, full, unknown and exhausted Fable, reset times and cached status")
}

func runQuotaFreshnessTests() {
    let initial = Date(timeIntervalSince1970: 1_800_000_000)
    let timestamp = ISO8601DateFormatter().string(from: initial)
    let window = QuotaWindow(group: nil, label: "已用 20 GB", remaining_percent: 98, reset_at: nil)
    var account = QuotaAccount(label: "Traffic proxy", status: "ok", message: nil, windows: [window], provider: "decodo", last_success_at: timestamp, refresh_interval_seconds: 900, stale: false)
    precondition(!account.isDataStale(at: initial.addingTimeInterval(899)))
    precondition(account.isDataStale(at: initial.addingTimeInterval(900)))
    precondition(account.isDataStale(at: initial.addingTimeInterval(-1)))
    precondition(account.freshnessLine(at: initial)?.detail == "上次成功 " + shortTime(timestamp, date: true))
    precondition(account.freshnessLine(at: initial)?.title == "每 15 分钟抓取")
    account.refresh_interval_seconds = 300
    precondition(account.freshnessLine(at: initial)?.title == "每 5 分钟抓取")
    account.refresh_interval_seconds = 900
    account.stale = true
    precondition(account.freshnessLine(at: initial)?.warning == true)
    account.refreshing = true
    precondition(account.freshnessLine(at: initial)?.title == "数据已过期 · 抓取中")
    account = QuotaAccount(label: "Traffic proxy", status: "stale", message: nil, windows: [window], provider: "decodo", last_success_at: timestamp, refresh_interval_seconds: 900, stale: true)
    let source = QuotaSource(path: "test", title: "测试")
    source.response = QuotaResponse(updated_at: ISO8601DateFormatter().string(from: Date()), accounts: [account])
    precondition(source.lines.filter { $0.remaining != nil }.count == 1)
    precondition(source.lines.contains { $0.title == "数据已过期" && $0.warning })
    precondition(source.lines.contains { $0.detail == "上次成功 " + shortTime(timestamp, date: true) })
    account.last_success_at = nil
    precondition(account.freshnessLine(at: initial)?.detail == "上次成功 暂无")
    let legacy = QuotaAccount(label: "Other account", status: "ok", message: nil, windows: [window])
    precondition(legacy.freshnessLine(at: initial) == nil)
    let payload = """
    {"updated_at":"2030-01-01T00:00:00Z","accounts":[{"label":"Traffic proxy","provider":"decodo","status":"stale","last_success_at":"2029-12-31T23:50:00.000Z","refresh_interval_seconds":900,"stale":true,"refreshing":false,"windows":[]}]}
    """
    let decoded = try! JSONDecoder().decode(QuotaResponse.self, from: Data(payload.utf8))
    precondition(decoded.accounts[0].last_success_at == "2029-12-31T23:50:00.000Z")
    precondition(decoded.accounts[0].stale == true)
    print("PASS: Decodo success timestamps, fifteen-minute expiry, stale cached rows and backwards-compatible decoding")
}

func runQuotaBubbleUpdateTests() {
    let suite = "local.floatingclock.bubble-update-test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let tracker = QuotaAlertTracker(defaults: defaults)
    var visible: [String: QuotaAlert] = [:]
    var sequence = 0
    var lastSnapshot: QuotaResponse?
    func sample(_ remaining: Double, account: String = "Live quota", group: String? = nil, seconds: Double = 604800, provider: String? = nil, status: String = "ok", notify: Bool = true, reset: String? = "2031-01-01T00:00:00Z") -> [QuotaAlert] {
        sequence += 1
        let date = Date(timeIntervalSince1970: 1_900_000_000 + Double(sequence))
        let label = seconds == 18000 ? "5h" : provider == "decodo" ? "已用 \(100 - remaining) GB" : "周额度"
        let window = QuotaWindow(group: group, label: label, remaining_percent: remaining, reset_at: reset, window_seconds: seconds)
        let quota = QuotaAccount(label: account, status: status, message: nil, windows: [window], provider: provider)
        let snapshot = QuotaResponse(updated_at: ISO8601DateFormatter().string(from: date), accounts: [quota])
        lastSnapshot = snapshot
        let alerts = tracker.consume(snapshot, source: "local", title: "本机", notify: notify, visibleAlerts: visible)
        for alert in alerts { visible[alert.key] = alert }
        return alerts
    }
    precondition(sample(80).isEmpty)
    let first = sample(76)
    precondition(first.count == 1 && first[0].usedPoints == 4)
    precondition(first[0].resetAt == "2031-01-01T00:00:00Z")
    precondition(first[0].resetText == "重置 " + shortTime("2031-01-01T00:00:00Z", date: true))
    var missingReset = first[0]
    missingReset.resetAt = nil
    precondition(missingReset.resetText == "重置时间未知")
    missingReset.resetAt = "invalid"
    precondition(missingReset.resetText == "重置时间未知")
    missingReset.resetAt = "2031-01-01T00:00:00.123Z"
    precondition(missingReset.resetText == "重置 " + shortTime(missingReset.resetAt!, date: true))
    precondition(sample(75.6).isEmpty)
    let onePoint = sample(75)
    precondition(onePoint.count == 1 && onePoint[0].key == first[0].key && onePoint[0].usedPoints == 5)
    precondition(sample(74).first?.remainingPercent == 74)
    precondition(sample(72.4).count == 1)
    precondition(sample(72).isEmpty)
    precondition(sample(71.4).count == 1)
    precondition(sample(70.4, status: "stale").isEmpty)
    precondition(sample(70.4).count == 1)
    precondition(tracker.consume(lastSnapshot!, source: "local", title: "本机", notify: true, visibleAlerts: visible).isEmpty)
    visible.removeAll()
    precondition(sample(69.4).isEmpty)
    precondition(sample(68).count == 1)
    visible.removeAll()
    precondition(sample(67, notify: false).isEmpty)
    precondition(sample(66).isEmpty)
    precondition(sample(64).count == 1)
    precondition(sample(100, account: "Twenty-point", group: "Claude and GPT models").isEmpty)
    precondition(sample(81, account: "Twenty-point", group: "Claude and GPT models").isEmpty)
    let twenty = sample(80, account: "Twenty-point", group: "Claude and GPT models")
    precondition(twenty.count == 1)
    let twentyUpdate = sample(79, account: "Twenty-point", group: "Claude and GPT models")
    precondition(twentyUpdate.count == 1 && twentyUpdate[0].usedPoints == 21)
    precondition(sample(78.5, account: "Twenty-point", group: "Claude and GPT models").isEmpty)
    precondition(sample(78, account: "Twenty-point", group: "Claude and GPT models").count == 1)
    visible.removeValue(forKey: twenty[0].key)
    precondition(sample(77, account: "Twenty-point", group: "Claude and GPT models").isEmpty)
    precondition(sample(80.3, account: "Decimal quota").isEmpty)
    precondition(sample(76.3, account: "Decimal quota").count == 1)
    precondition(sample(75.4, account: "Decimal quota").isEmpty)
    precondition(sample(75.3, account: "Decimal quota").count == 1)
    precondition(sample(80, account: "Traffic proxy", seconds: 2592000, provider: "decodo").isEmpty)
    let traffic = sample(76, account: "Traffic proxy", seconds: 2592000, provider: "decodo")
    let trafficUpdate = sample(75, account: "Traffic proxy", seconds: 2592000, provider: "decodo")
    precondition(trafficUpdate.count == 1 && trafficUpdate[0].key == traffic[0].key)
    precondition(trafficUpdate[0].usedPoints == 5 && trafficUpdate[0].title.contains("25.0 GB"))
    precondition(sample(0, account: "Recovery quota", seconds: 18000).first?.exhausted == true)
    precondition(sample(100, account: "Recovery quota", seconds: 18000).first?.recovered == true)
    precondition(sample(99.4, account: "Recovery quota", seconds: 18000).isEmpty)
    let recoveryUpdate = sample(99, account: "Recovery quota", seconds: 18000)
    precondition(recoveryUpdate.count == 1 && recoveryUpdate[0].recovered && recoveryUpdate[0].usedPoints == 1)
    let shiftedReset = sample(98, account: "Recovery quota", seconds: 18000, reset: "2032-01-01T00:00:00Z")
    precondition(shiftedReset.count == 1 && shiftedReset[0].recovered && shiftedReset[0].remainingPercent == 98)
    precondition(shiftedReset[0].resetAt == "2032-01-01T00:00:00Z")
    precondition(sample(0, account: "Recovery quota", seconds: 18000).first?.exhausted == true)
    precondition(sample(80, account: "Reset-only quota").isEmpty)
    precondition(sample(76, account: "Reset-only quota").count == 1)
    let resetOnly = sample(75.6, account: "Reset-only quota", reset: "2032-01-01T00:00:00Z")
    precondition(resetOnly.count == 1 && resetOnly[0].remainingPercent == 76 && resetOnly[0].usedPoints == 4)
    precondition(resetOnly[0].resetAt == "2032-01-01T00:00:00Z")
    precondition(sample(75.3, account: "Reset-only quota", reset: "2032-01-01T00:00:00Z").isEmpty)
    precondition(sample(75, account: "Reset-only quota", reset: "2032-01-01T00:00:00Z").first?.remainingPercent == 75)
    let removedReset = sample(74.8, account: "Reset-only quota", reset: nil)
    precondition(removedReset.count == 1 && removedReset[0].remainingPercent == 75 && removedReset[0].resetText == "重置时间未知")
    precondition(sample(0, account: "Exhausted reset", seconds: 18000).first?.exhausted == true)
    let exhaustedReset = sample(0, account: "Exhausted reset", seconds: 18000, reset: "2032-01-01T00:00:00Z")
    precondition(exhaustedReset.count == 1 && exhaustedReset[0].exhausted && exhaustedReset[0].remainingPercent == 0)
    precondition(exhaustedReset[0].resetAt == "2032-01-01T00:00:00Z")
    print("PASS: first-bubble gates, one-point updates, reset timestamps, metadata-only replacement and recovery styling")
}

func runQuotaAlertTests() {
    let suite = "local.floatingclock.alert-test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let tracker = QuotaAlertTracker(defaults: defaults)
    let initial = Date(timeIntervalSince1970: 1_800_000_000)
    var sequence = 0
    func snapshot(_ remaining: Double, reset: String? = "2030-01-01T00:00:00Z", status: String = "ok", account: String = "Test", group: String? = nil) -> QuotaResponse {
        sequence += 1
        return QuotaResponse(updated_at: ISO8601DateFormatter().string(from: initial.addingTimeInterval(Double(sequence))), accounts: [QuotaAccount(label: account, status: status, message: nil, windows: [QuotaWindow(group: group, label: "周额度", remaining_percent: remaining, reset_at: reset)])])
    }
    func consume(_ response: QuotaResponse, notify: Bool = true, source: String = "local", using custom: QuotaAlertTracker? = nil) -> [QuotaAlert] {
        (custom ?? tracker).consume(response, source: source, title: source, notify: notify)
    }
    precondition(QuotaAlertPolicy.refreshInterval == 120)
    precondition(consume(snapshot(99)).isEmpty)
    precondition(consume(snapshot(96)).count == 1)
    precondition(consume(snapshot(95)).isEmpty)
    precondition(consume(snapshot(92)).count == 1)
    precondition(consume(snapshot(99)).isEmpty)
    precondition(consume(snapshot(92)).isEmpty)
    precondition(consume(snapshot(48)).count == 1)
    let exhausted = consume(snapshot(0))
    precondition(exhausted.count == 1 && exhausted[0].exhausted)
    precondition(exhausted[0].usedPoints == 99 && exhausted[0].remainingPercent == 0)
    precondition(consume(snapshot(0)).isEmpty)
    precondition(consume(snapshot(100, reset: "2030-01-08T00:00:00Z")).isEmpty)
    precondition(consume(snapshot(96, reset: "2030-01-08T00:00:00Z")).count == 1)
    precondition(consume(snapshot(92, reset: "2030-01-08T00:00:00Z"), notify: false).isEmpty)
    precondition(consume(snapshot(91, reset: "2030-01-08T00:00:00Z")).isEmpty)
    precondition(consume(snapshot(88, reset: "2030-01-08T00:00:00Z")).count == 1)
    let cached = snapshot(84, reset: "2030-01-08T00:00:00Z")
    precondition(consume(cached).count == 1)
    precondition(consume(cached).isEmpty)
    precondition(consume(QuotaResponse(updated_at: "2020-01-01T00:00:00Z", accounts: cached.accounts)).isEmpty)
    precondition(consume(QuotaResponse(updated_at: "invalid", accounts: cached.accounts)).isEmpty)
    let restored = QuotaAlertTracker(defaults: defaults)
    precondition(consume(cached, using: restored).isEmpty)
    precondition(consume(snapshot(83, reset: "2030-01-08T00:00:00Z"), using: restored).isEmpty)
    precondition(consume(snapshot(80, reset: "2030-01-08T00:00:00Z"), using: restored).count == 1)
    precondition(consume(snapshot(0, status: "unavailable"), using: restored).isEmpty)
    precondition(consume(snapshot(79, reset: "2030-01-08T00:00:00Z"), using: restored).isEmpty)
    precondition(consume(snapshot(0, account: "New account")).isEmpty)
    precondition(consume(snapshot(80), source: "remote").isEmpty)
    precondition(consume(snapshot(76), source: "remote").count == 1)
    precondition(consume(snapshot(80, group: "Other model")).isEmpty)
    precondition(consume(snapshot(76, group: "Other model")).count == 1)
    precondition(consume(snapshot(80, reset: nil, account: "No reset")).isEmpty)
    precondition(consume(snapshot(76, reset: nil, account: "No reset")).count == 1)
    precondition(consume(snapshot(100, reset: nil, account: "No reset")).isEmpty)
    precondition(consume(snapshot(96, reset: nil, account: "No reset")).count == 1)
    for group in ["Claude and GPT models", "Gemini 4 Argon"] {
        precondition(consume(snapshot(100, group: group)).isEmpty)
        precondition(consume(snapshot(96, group: group)).isEmpty)
        precondition(consume(snapshot(81, group: group)).isEmpty)
        precondition(consume(snapshot(80, group: group)).count == 1)
        precondition(consume(snapshot(61, group: group)).isEmpty)
        precondition(consume(snapshot(60, group: group)).count == 1)
        precondition(consume(snapshot(0, group: group)).first?.exhausted == true)
    }
    for label in ["5 小时", "5 小时额度", "5h", "5-hour quota", "短期窗口"] {
        func shortSnapshot(_ remaining: Double, reset: String? = "2030-01-01T00:00:00Z") -> QuotaResponse {
            let model = snapshot(remaining, account: label)
            let window = QuotaWindow(group: nil, label: label, remaining_percent: remaining, reset_at: reset, window_seconds: 18000)
            let account = QuotaAccount(label: label, status: "ok", message: nil, windows: [window])
            precondition(QuotaAlertPolicy.step(account: account, window: window) == nil)
            return QuotaResponse(updated_at: model.updated_at, accounts: [account])
        }
        for remaining in [100.0, 80, 4] { precondition(consume(shortSnapshot(remaining)).isEmpty) }
        let depleted = consume(shortSnapshot(0))
        precondition(depleted.count == 1 && depleted[0].exhausted)
        precondition(consume(shortSnapshot(0)).isEmpty)
        precondition(consume(shortSnapshot(0), using: QuotaAlertTracker(defaults: defaults)).isEmpty)
        let recovery = consume(shortSnapshot(100, reset: "2030-01-02T00:00:00Z"))
        precondition(recovery.count == 1 && recovery[0].recovered && !recovery[0].exhausted)
        precondition(consume(shortSnapshot(100, reset: "2030-01-02T00:00:00Z")).isEmpty)
        precondition(consume(shortSnapshot(99, reset: "2030-01-02T00:00:00Z"), using: QuotaAlertTracker(defaults: defaults)).isEmpty)
        precondition(consume(shortSnapshot(0, reset: "2030-01-02T00:00:00Z")).first?.exhausted == true)
        precondition(consume(shortSnapshot(100, reset: "2030-01-03T00:00:00Z"), notify: false).isEmpty)
        precondition(consume(shortSnapshot(99, reset: "2030-01-03T00:00:00Z")).isEmpty)
        precondition(consume(shortSnapshot(0, reset: "2030-01-03T00:00:00Z"), notify: false).isEmpty)
        precondition(consume(shortSnapshot(0, reset: "2030-01-03T00:00:00Z")).isEmpty)
        precondition(consume(shortSnapshot(100, reset: "2030-01-04T00:00:00Z")).first?.recovered == true)
        precondition(consume(shortSnapshot(0, reset: "2030-01-05T00:00:00Z")).first?.exhausted == true)
        precondition(consume(shortSnapshot(0, reset: "2030-01-06T00:00:00Z")).isEmpty)
        precondition(consume(shortSnapshot(20, reset: nil)).first?.recovered == true)
        precondition(consume(shortSnapshot(0, reset: nil)).first?.exhausted == true)
        precondition(consume(shortSnapshot(0, reset: nil)).isEmpty)
        precondition(consume(shortSnapshot(50, reset: "2030-01-03T00:00:00Z")).first?.recovered == true)
        precondition(consume(shortSnapshot(49, reset: "2030-01-03T00:00:00Z")).isEmpty)
        precondition(consume(shortSnapshot(0, reset: "2030-01-03T00:00:00Z")).first?.exhausted == true)
        precondition(consume(shortSnapshot(0, reset: "2030-01-03T00:00:00Z")).isEmpty)
    }
    func traffic(_ remaining: Double, used: String) -> QuotaResponse {
        let model = snapshot(remaining)
        let window = QuotaWindow(group: nil, label: "已用 \(used) GB", remaining_percent: remaining, reset_at: "2030-01-01T00:00:00Z", window_seconds: 2592000)
        let account = QuotaAccount(label: "Traffic proxy", status: "ok", message: nil, windows: [window], provider: "decodo")
        return QuotaResponse(updated_at: model.updated_at, accounts: [account])
    }
    let firstTraffic = traffic(80, used: "20.0")
    precondition(consume(firstTraffic).isEmpty)
    precondition(consume(traffic(77, used: "23.0")).isEmpty)
    precondition(consume(traffic(76, used: "24.0")).count == 1)
    precondition(consume(traffic(75, used: "25.0")).isEmpty)
    precondition(consume(traffic(72, used: "28.0")).count == 1)
    precondition(consume(traffic(0, used: "100.0")).first?.exhausted == true)
    precondition(consume(traffic(0, used: "100.1")).isEmpty)
    let legacySuite = suite + ".legacy"
    let legacyDefaults = UserDefaults(suiteName: legacySuite)!
    defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }
    let legacyKey = String(decoding: try! JSONEncoder().encode(["local", "Legacy account", "", "5 小时额度"]), as: UTF8.self) + ":0"
    let legacyState: [String: Any] = ["lowestRemaining": 0.0, "remaining": 0.0, "resetAt": "2030-01-01T00:00:00Z", "updatedAt": initial.timeIntervalSinceReferenceDate]
    legacyDefaults.set(try! JSONSerialization.data(withJSONObject: [legacyKey: legacyState]), forKey: "quotaAlertStates")
    let legacyResponse = QuotaResponse(updated_at: ISO8601DateFormatter().string(from: initial), accounts: [QuotaAccount(label: "Legacy account", status: "ok", message: nil, windows: [QuotaWindow(group: nil, label: "5 小时额度", remaining_percent: 0, reset_at: "2030-01-01T00:00:00Z", window_seconds: 18000)])])
    let legacyTracker = QuotaAlertTracker(defaults: legacyDefaults)
    precondition(legacyTracker.consume(legacyResponse, source: "local", title: "本机", notify: true).first?.exhausted == true)
    precondition(legacyTracker.consume(legacyResponse, source: "local", title: "本机", notify: true).isEmpty)
    precondition(QuotaAlertTracker(defaults: legacyDefaults).consume(legacyResponse, source: "local", title: "本机", notify: true).isEmpty)
    let firstZeroTracker = QuotaAlertTracker(defaults: UserDefaults(suiteName: suite + ".initial-zero")!)
    defer { UserDefaults(suiteName: suite + ".initial-zero")!.removePersistentDomain(forName: suite + ".initial-zero") }
    precondition(firstZeroTracker.consume(legacyResponse, source: "local", title: "本机", notify: true).first?.exhausted == true)
    precondition(firstZeroTracker.consume(legacyResponse, source: "local", title: "本机", notify: true).isEmpty)
    let baselineSource = QuotaSource(path: "local", title: "本机")
    let closeSnapshot = snapshot(80, account: "Baseline account")
    precondition(consume(closeSnapshot, notify: false).isEmpty)
    baselineSource.response = closeSnapshot
    tracker.startUsageSession([baselineSource])
    let firstDrop = consume(snapshot(76, account: "Baseline account"))
    precondition(firstDrop.count == 1 && firstDrop[0].usedPoints == 4)
    let secondDrop = consume(snapshot(72, account: "Baseline account"))
    precondition(secondDrop.count == 1 && secondDrop[0].usedPoints == 8)
    let expandedSnapshot = snapshot(68, account: "Baseline account")
    precondition(consume(expandedSnapshot, notify: false).isEmpty)
    baselineSource.response = expandedSnapshot
    tracker.startUsageSession([baselineSource])
    precondition(consume(snapshot(64, account: "Baseline account")).first?.usedPoints == 4)
    precondition(consume(snapshot(60, account: "Baseline account"), using: QuotaAlertTracker(defaults: defaults)).first?.usedPoints == 8)
    let jitterAccount = "Codex reset jitter"
    let initialReset = "2030-01-01T23:59:59.000Z"
    let shiftedReset = "2030-01-02T00:00:00.000Z"
    let jitterBaseline = snapshot(64, reset: initialReset, account: jitterAccount)
    precondition(consume(jitterBaseline, notify: false).isEmpty)
    baselineSource.response = jitterBaseline
    tracker.startUsageSession([baselineSource])
    let jitterAlert = consume(snapshot(60, reset: shiftedReset, account: jitterAccount))
    precondition(jitterAlert.count == 1 && jitterAlert[0].usedPoints == 4 && jitterAlert[0].remainingPercent == 60)
    precondition(jitterAlert[0].resetAt == shiftedReset)
    precondition(consume(snapshot(60, reset: initialReset, account: jitterAccount)).isEmpty)
    precondition(consume(snapshot(56, reset: "2030-01-01T23:59:54.000Z", account: jitterAccount)).first?.remainingPercent == 56)
    let nextCycle = "2030-01-09T00:00:00.000Z"
    precondition(consume(snapshot(52, reset: nextCycle, account: jitterAccount)).isEmpty)
    precondition(consume(snapshot(48, reset: nextCycle, account: jitterAccount)).first?.remainingPercent == 48)
    print("PASS: 64% to 60% crossing with one-second reset jitter, no duplicate alert, five-second tolerance, and new-cycle baseline")
    let visible = NSRect(x: -1200, y: 20, width: 1200, height: 780)
    let nearTopRight = QuotaBubbleLayout(anchor: NSRect(x: -330, y: 620, width: 320, height: 170), visible: visible, left: false, count: 1)
    precondition(nearTopRight.tailSide == .right && nearTopRight.frame.maxX <= -330)
    for anchor in [NSRect(x: -900, y: 250, width: 320, height: 170), NSRect(x: -1190, y: 620, width: 320, height: 170), NSRect(x: -330, y: 620, width: 320, height: 170)] {
        for left in [false, true] {
            for count in [1, 3, 26] {
                let layout = QuotaBubbleLayout(anchor: anchor, visible: visible, left: left, count: count)
                precondition(visible.contains(layout.frame))
                precondition(layout.contentHeight >= layout.frame.height)
                precondition(layout.tailOffset >= 28)
            }
        }
    }
    runQuotaBubbleUpdateTests()
    runQuotaUsageSessionTests()
    print("PASS: 5h exhaustion/repair, per-quota deduplication, session baseline persistence and weekly policies")
}

private func runQuotaUsageSessionTests() {
    let suite = "local.floatingclock.usage-session-test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    var tracker = QuotaAlertTracker(defaults: defaults)
    var visible: [String: QuotaAlert] = [:]
    let source = QuotaSource(path: "local", title: "本机")
    let firstReset = "2030-01-02T00:00:00Z"
    let secondReset = "2030-01-09T00:00:00Z"
    let thirdReset = "2030-01-16T00:00:00Z"
    func deliver(_ remaining: Double, at date: String, reset: String?, status: String = "ok", notify: Bool = true, account: String = "Multi-cycle test") -> QuotaAlert? {
        let window = QuotaWindow(group: nil, label: "7D", remaining_percent: remaining, reset_at: reset, window_seconds: 604800)
        let entry = QuotaAccount(label: account, status: status, message: nil, windows: [window])
        let response = QuotaResponse(updated_at: date, accounts: [entry])
        source.response = response
        let alert = tracker.consume(response, source: source.path, title: source.title, notify: notify, visibleAlerts: visible).first
        if let alert = alert { visible[alert.key] = alert }
        return alert
    }

    let openedAt = quotaTimestamp("2030-01-01T12:00:00Z")!
    precondition(deliver(80, at: "2030-01-01T11:59:59Z", reset: firstReset) == nil)
    tracker.startUsageSession([source], at: openedAt)
    precondition(tracker.sessionStartedAt == openedAt)
    precondition(deliver(76, at: "2030-01-01T12:01:00Z", reset: firstReset, notify: false) == nil)
    let beforeReset = deliver(20, at: "2030-01-01T23:59:00Z", reset: firstReset)
    precondition(beforeReset?.usedPoints == 60)
    let afterReset = deliver(95, at: "2030-01-02T00:01:00Z", reset: secondReset)
    precondition(afterReset?.key == beforeReset?.key && afterReset?.remainingPercent == 95 && afterReset?.usedPoints == 65)
    precondition(deliver(95, at: "2030-01-02T00:01:00Z", reset: secondReset) == nil)
    precondition(deliver(0, at: "2030-01-02T00:02:00Z", reset: secondReset, status: "stale") == nil)
    precondition(deliver(94.4, at: "2030-01-02T00:03:00Z", reset: secondReset) == nil)
    precondition(deliver(94, at: "2030-01-02T00:04:00Z", reset: secondReset)?.usedPoints == 66)
    precondition(deliver(96, at: "2030-01-02T00:05:00Z", reset: secondReset) == nil)
    precondition(deliver(94, at: "2030-01-02T00:06:00Z", reset: secondReset) == nil)
    visible.removeAll()
    tracker = QuotaAlertTracker(defaults: defaults)
    precondition(tracker.sessionStartedAt == openedAt)
    let overOneCycle = deliver(40, at: "2030-01-03T00:00:00Z", reset: secondReset)
    precondition(overOneCycle?.usedPoints == 120 && overOneCycle?.remainingPercent == 40)
    let secondRefill = deliver(100, at: "2030-01-09T00:01:00Z", reset: thirdReset)
    precondition(secondRefill?.usedPoints == 120 && secondRefill?.remainingPercent == 100)
    let openedAgain = quotaTimestamp("2030-01-09T00:02:00Z")!
    tracker.startUsageSession([source], at: openedAgain)
    visible.removeAll()
    precondition(tracker.sessionStartedAt == openedAgain)
    precondition(deliver(96, at: "2030-01-09T00:03:00Z", reset: thirdReset)?.usedPoints == 4)

    let timingUnknown = "Unknown reset"
    precondition(deliver(84, at: "2030-01-09T00:03:00Z", reset: nil, account: timingUnknown) == nil)
    precondition(deliver(20, at: "2030-01-09T00:04:00Z", reset: nil, account: timingUnknown)?.usedPoints == 64)
    precondition(deliver(90, at: "2030-01-09T00:05:00Z", reset: nil, account: timingUnknown)?.usedPoints == 64)
    precondition(deliver(50, at: "2030-01-09T00:06:00Z", reset: nil, account: timingUnknown)?.usedPoints == 104)
    precondition(quotaElapsedText(-1) == "00:00:00" && quotaElapsedText(3723) == "01:02:03")
    precondition(quotaElapsedText(90060) == "1天 01:01")
    print("PASS: shared elapsed origin, sampled use across refill and reset above 100 points, stale/duplicate filtering and restart persistence")
}

func runQuotaAlertUITests(_ controller: ClockController) {
    controller.defaults.set(true, forKey: "hideQuota")
    controller.applySettings()
    controller.testAlert()
    precondition(controller.alertPresenter.isVisible)
    if let screen = controller.panel.screen, let frame = controller.alertPresenter.displayedFrame {
        precondition(screen.visibleFrame.contains(frame))
    }
    controller.testAlert()
    precondition(controller.alertPresenter.alertCount == 1)
    let newer = QuotaAlert(key: "test", title: "同一额度", detail: "", exhausted: false, usedPoints: 4, remainingPercent: 76, resetAt: "2031-01-01T00:00:00Z")
    for side in [QuotaTailSide.bottom, .top, .left, .right, .none] {
        let bubble = QuotaSpeechBubbleView(frame: NSRect(x: 0, y: 0, width: 244, height: QuotaBubbleLayout.bubbleHeight), alert: newer, side: side, tailOffset: 40)
        let fields = bubble.subviews.compactMap { $0 as? NSTextField }
        precondition(fields.count == 4 && QuotaBubbleLayout.bubbleHeight == 80)
        precondition(fields.contains { $0.stringValue == newer.resetText })
        for (index, field) in fields.enumerated() {
            precondition(bubble.bounds.contains(field.frame))
            for other in fields.dropFirst(index + 1) { precondition(!field.frame.intersects(other.frame)) }
        }
        let reset = fields.first { $0.stringValue == newer.resetText }!
        precondition((newer.resetText as NSString).size(withAttributes: [.font: reset.font!]).width <= reset.frame.width)
    }
    controller.alertPresenter.show([newer], anchor: controller.panel.frame, screen: controller.panel.screen, left: controller.alertsOnLeft)
    precondition(controller.alertPresenter.alertCount == 1 && controller.alertPresenter.firstBubble!.alert.remainingPercent == 76)
    let otherQuota = QuotaAlert(key: "independent-quota", title: "另一额度", detail: "", exhausted: false, usedPoints: 120, remainingPercent: 56, resetAt: "2031-01-02T00:00:00Z")
    controller.alertPresenter.show([otherQuota], anchor: controller.panel.frame, screen: controller.panel.screen, left: controller.alertsOnLeft)
    precondition(controller.alertPresenter.alertCount == 2)
    RunLoop.main.run(until: Date().addingTimeInterval(8.2))
    precondition(controller.alertPresenter.isVisible && controller.alertPresenter.alertCount == 2)
    controller.alertPresenter.dismiss(at: 0)
    precondition(controller.alertPresenter.isVisible && controller.alertPresenter.alertCount == 1)
    let frameBeforeAppearanceChange = controller.alertPresenter.displayedFrame
    controller.appearanceSettings.slider.doubleValue = 75
    controller.appearanceSettings.changeTransparency()
    precondition(abs(controller.alertPresenter.firstBubble!.backgroundOpacity - 0.25) < 0.0001)
    controller.appearanceSettings.slider.doubleValue = 85
    controller.appearanceSettings.changeTransparency()
    precondition(abs(controller.alertPresenter.firstBubble!.backgroundOpacity - 0.15) < 0.0001)
    precondition(controller.alertPresenter.displayedFrame == frameBeforeAppearanceChange)
    if let bubble = controller.alertPresenter.firstBubble, let representation = bubble.bitmapImageRepForCachingDisplay(in: bubble.bounds) {
        let delta = bubble.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "↓ 120.0 个百分点" }!
        precondition(delta.attributedStringValue.size().width + 4 <= delta.frame.width)
        bubble.cacheDisplay(in: bubble.bounds, to: representation)
        try! representation.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "/private/tmp/floating-clock-speech-preview.png"))
    }
    let leftCorner = NSMenuItem()
    leftCorner.tag = 1
    controller.setAlertCorner(leftCorner)
    precondition(controller.alertPresenter.isVisible && controller.alertPresenter.alertCount == 1)
    let previousFrame = controller.alertPresenter.displayedFrame!
    let originalClockFrame = controller.panel.frame
    let shift: CGFloat = controller.panel.frame.minX > (controller.panel.screen?.visibleFrame.minX ?? 0) + 80 ? -60 : 60
    controller.panel.setFrameOrigin(NSPoint(x: originalClockFrame.minX + shift, y: originalClockFrame.minY))
    controller.alertPresenter.reposition(anchor: controller.panel.frame, screen: controller.panel.screen, left: controller.alertsOnLeft)
    precondition(controller.alertPresenter.displayedFrame != previousFrame)
    controller.panel.setFrame(originalClockFrame, display: true)
    controller.disclosureButton.performClick(nil)
    precondition(controller.showQuota && !controller.alertPresenter.isVisible)
    controller.testAlert()
    precondition(!controller.alertPresenter.isVisible)
    controller.disclosureButton.performClick(nil)
    let source = controller.quota.sources[0]
    func deliver(_ remaining: Double, sequence: Int) {
        let snapshot = QuotaResponse(updated_at: "2030-01-01T00:00:0\(sequence)Z", accounts: [QuotaAccount(label: "UI test", status: "ok", message: nil, windows: [QuotaWindow(group: nil, label: "周额度", remaining_percent: remaining, reset_at: "2030-01-08T00:00:00Z")])])
        controller.quota.onSnapshot?(source, snapshot)
    }
    deliver(95, sequence: 1)
    precondition(!controller.alertPresenter.isVisible)
    deliver(90, sequence: 2)
    precondition(controller.alertPresenter.isVisible)
    controller.disclosureButton.performClick(nil)
    deliver(80, sequence: 3)
    precondition(!controller.alertPresenter.isVisible)
    controller.disclosureButton.performClick(nil)
    deliver(79, sequence: 4)
    precondition(!controller.alertPresenter.isVisible)
    controller.toggleLock()
    deliver(70, sequence: 5)
    precondition(controller.panel.ignoresMouseEvents && controller.alertPresenter.isVisible && controller.alertPresenter.canClose)
    for index in 0..<25 {
        let alert = QuotaAlert(key: "overflow-\(index)", title: "独立额度 \(index)", detail: "", exhausted: false, remainingPercent: 80)
        controller.alertPresenter.show([alert], anchor: controller.panel.frame, screen: controller.panel.screen, left: controller.alertsOnLeft)
    }
    precondition(controller.alertPresenter.alertCount == 26)
    controller.alertPresenter.dismiss(at: 25)
    precondition(controller.alertPresenter.alertCount == 25)
    controller.alertPresenter.dismiss()
    precondition(!controller.alertPresenter.isVisible)
    let recovered = QuotaAlert(key: "recovery-test", title: "测试账户 · 5 小时额度", detail: "", exhausted: false, usedPoints: 105, remainingPercent: 100, recovered: true, resetAt: "2031-01-01T00:00:00Z")
    controller.alertPresenter.show([recovered], anchor: controller.panel.frame, screen: controller.panel.screen, left: controller.alertsOnLeft)
    let recoveryFields = controller.alertPresenter.firstBubble!.subviews.compactMap { $0 as? NSTextField }
    precondition(recoveryFields.contains { $0.stringValue.hasPrefix("已恢复 · ") })
    precondition(recoveryFields.contains { $0.stringValue == "↓ 105.0 个百分点" })
    precondition(recoveryFields.contains { $0.stringValue.contains("100%") })
    precondition(recoveryFields.contains { $0.stringValue == recovered.resetText })
    let exhaustedAgain = QuotaAlert(key: "recovery-test", title: "测试账户 · 5 小时额度", detail: "", exhausted: true, usedPoints: 5, remainingPercent: 0, resetAt: "2031-01-02T00:00:00Z")
    controller.alertPresenter.show([exhaustedAgain], anchor: controller.panel.frame, screen: controller.panel.screen, left: controller.alertsOnLeft)
    precondition(controller.alertPresenter.alertCount == 1 && controller.alertPresenter.firstBubble!.alert.exhausted)
    let exhaustedFields = controller.alertPresenter.firstBubble!.subviews.compactMap { $0 as? NSTextField }
    precondition(exhaustedFields.contains { $0.stringValue == "已用完" })
    precondition(exhaustedFields.contains { $0.stringValue == exhaustedAgain.resetText })
    controller.alertPresenter.dismiss()
    var cumulativeSequence = 0
    func deliverCumulative(_ remaining: Double, reset: String? = "2031-01-01T00:00:00Z") {
        cumulativeSequence += 1
        let date = Date(timeIntervalSince1970: 1_900_000_000 + Double(cumulativeSequence))
        let snapshot = QuotaResponse(updated_at: ISO8601DateFormatter().string(from: date), accounts: [QuotaAccount(label: "累计测试", status: "ok", message: nil, windows: [QuotaWindow(group: nil, label: "周额度", remaining_percent: remaining, reset_at: reset)])])
        source.response = snapshot
        controller.quota.onSnapshot?(source, snapshot)
    }
    controller.disclosureButton.performClick(nil)
    let cumulativeStartedAt = controller.alertTracker.sessionStartedAt
    precondition(controller.quotaElapsedLabel.stringValue == "00:00:00")
    deliverCumulative(80)
    controller.disclosureButton.performClick(nil)
    precondition(controller.alertTracker.sessionStartedAt == cumulativeStartedAt)
    controller.updateQuotaElapsed(now: cumulativeStartedAt.addingTimeInterval(3723))
    precondition(controller.quotaElapsedLabel.stringValue == "01:02:03")
    deliverCumulative(76)
    precondition(controller.alertPresenter.alertCount == 1 && controller.alertPresenter.firstBubble!.alert.usedPoints == 4)
    deliverCumulative(75.6)
    precondition(controller.alertPresenter.firstBubble!.alert.remainingPercent == 76)
    deliverCumulative(75.6, reset: "2031-01-02T00:00:00Z")
    let changedReset = controller.alertPresenter.firstBubble!
    precondition(changedReset.alert.remainingPercent == 76 && changedReset.alert.resetAt == "2031-01-02T00:00:00Z")
    precondition(changedReset.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == changedReset.alert.resetText })
    deliverCumulative(75)
    precondition(controller.alertPresenter.alertCount == 1 && controller.alertPresenter.firstBubble!.alert.usedPoints == 5 && controller.alertPresenter.firstBubble!.alert.remainingPercent == 75)
    deliverCumulative(74)
    precondition(controller.alertPresenter.alertCount == 1 && controller.alertPresenter.firstBubble!.alert.remainingPercent == 74)
    deliverCumulative(72)
    precondition(controller.alertPresenter.alertCount == 1 && controller.alertPresenter.firstBubble!.alert.usedPoints == 8)
    let cumulativeFields = controller.alertPresenter.firstBubble!.subviews.compactMap { $0 as? NSTextField }
    precondition(cumulativeFields.contains { $0.stringValue == "↓ 8.0 个百分点" })
    controller.disclosureButton.performClick(nil)
    precondition(!controller.alertPresenter.isVisible && controller.alertTracker.sessionStartedAt > cumulativeStartedAt)
    deliverCumulative(68)
    controller.disclosureButton.performClick(nil)
    deliverCumulative(64)
    precondition(controller.alertPresenter.alertCount == 1 && controller.alertPresenter.firstBubble!.alert.usedPoints == 8)
    deliverCumulative(63)
    precondition(controller.alertPresenter.alertCount == 1 && controller.alertPresenter.firstBubble!.alert.usedPoints == 9 && controller.alertPresenter.firstBubble!.alert.remainingPercent == 63)
    controller.alertPresenter.dismiss(at: 0)
    deliverCumulative(62)
    precondition(!controller.alertPresenter.isVisible && controller.alertPresenter.visibleAlerts.isEmpty)
    deliverCumulative(60)
    precondition(controller.alertPresenter.alertCount == 1 && controller.alertPresenter.firstBubble!.alert.remainingPercent == 60)
    controller.disclosureButton.performClick(nil)
    precondition(!controller.alertPresenter.isVisible)
    print("PASS: compact reset-time layout, live reset updates, one-point replacement, cumulative decrease and 5h status rendering")

    let claudeAgent = controller.quota.claudeAgent
    let weeklyReset = "2031-02-07T00:00:00Z"
    var claudeSequence = 0
    func deliverClaudeAgent(fiveHour: Double, weekly: Double, fable: Double, fableReset: String? = nil, status: String = "ok") {
        claudeSequence += 1
        let date = Date(timeIntervalSince1970: 1_920_000_000 + Double(claudeSequence))
        let windows = [
            QuotaWindow(group: nil, label: "5H", remaining_percent: fiveHour, reset_at: "2031-02-01T05:00:00Z", window_seconds: 18000),
            QuotaWindow(group: nil, label: "7D", remaining_percent: weekly, reset_at: weeklyReset, window_seconds: 604800),
            QuotaWindow(group: nil, label: "Fable", remaining_percent: fable, reset_at: fableReset, window_seconds: 604800)
        ]
        let account = QuotaAccount(label: "独享账号", status: status, message: nil, windows: windows)
        claudeAgent.acceptSnapshot(QuotaResponse(updated_at: ISO8601DateFormatter().string(from: date), accounts: [account]))
    }
    func claudeAlert(_ label: String) -> QuotaAlert? {
        controller.alertPresenter.visibleAlerts.values.first { $0.title == "Claude Agent · 独享账号 · \(label)" }
    }
    precondition(controller.showQuota)
    deliverClaudeAgent(fiveHour: 75, weekly: 100, fable: 100)
    deliverClaudeAgent(fiveHour: 27, weekly: 84, fable: 100)
    precondition(!controller.alertPresenter.isVisible)
    controller.disclosureButton.performClick(nil)
    deliverClaudeAgent(fiveHour: 0, weekly: 0, fable: 0, status: "stale")
    deliverClaudeAgent(fiveHour: 3, weekly: 83, fable: 97)
    precondition(!controller.alertPresenter.isVisible)
    deliverClaudeAgent(fiveHour: 3, weekly: 80, fable: 96, fableReset: weeklyReset)
    precondition(controller.alertPresenter.alertCount == 2)
    precondition(claudeAlert("7D")?.usedPoints == 20 && claudeAlert("7D")?.remainingPercent == 80)
    precondition(claudeAlert("Fable")?.usedPoints == 4 && claudeAlert("Fable")?.remainingPercent == 96)
    precondition(claudeAlert("Fable")?.resetAt == weeklyReset)
    deliverClaudeAgent(fiveHour: 0, weekly: 79, fable: 95, fableReset: weeklyReset)
    precondition(controller.alertPresenter.alertCount == 3 && claudeAlert("5H")?.exhausted == true)
    precondition(claudeAlert("7D")?.usedPoints == 21 && claudeAlert("7D")?.remainingPercent == 79)
    precondition(claudeAlert("Fable")?.usedPoints == 5 && claudeAlert("Fable")?.remainingPercent == 95)
    deliverClaudeAgent(fiveHour: 100, weekly: 79, fable: 95, fableReset: weeklyReset)
    precondition(controller.alertPresenter.alertCount == 3 && claudeAlert("5H")?.recovered == true)
    precondition(claudeAlert("5H")?.usedPoints == 75)
    controller.disclosureButton.performClick(nil)
    precondition(!controller.alertPresenter.isVisible)
    print("PASS: Claude Agent snapshot delivery, 4-point weekly thresholds, first Fable reset, 1-point replacement, 5H recovery and collapsed-only alerts")
    runPinnedQuotaUITests(controller)
}

private func runPinnedQuotaUITests(_ controller: ClockController) {
    let local = controller.quota.sources[0]
    let remote = controller.quota.sources[1]
    let localTitle = "本机 · 示例账号 · 周额度"
    let remoteTitle = "远端 · 示例账号 · 周额度"
    let reset = "2032-01-08T00:00:00Z"
    var sequence = 0

    func deliver(_ source: QuotaSource, _ remaining: Double?) {
        sequence += 1
        let updated = String(format: "2032-01-01T00:00:%02dZ", sequence)
        let window = QuotaWindow(group: nil, label: "周额度", remaining_percent: remaining, reset_at: reset)
        let account = QuotaAccount(label: "示例账号", status: "ok", message: nil, windows: [window])
        let snapshot = QuotaResponse(updated_at: updated, accounts: [account])
        source.failed = false
        source.response = snapshot
        controller.quota.onSnapshot?(source, snapshot)
        controller.quota.onChange?()
    }

    func option(_ title: String) -> NSMenuItem {
        controller.makeMenu().item(withTitle: "外显额度气泡")!.submenu!.item(withTitle: title)!
    }

    func choose(_ title: String) {
        let entry = option(title)
        precondition(NSApp.sendAction(entry.action!, to: entry.target, from: entry))
    }

    precondition(controller.showQuota)
    deliver(local, 100)
    deliver(remote, nil)
    let localKey = option(localTitle).representedObject as! String
    let remoteKey = option(remoteTitle).representedObject as! String
    precondition(localKey != remoteKey && option(localTitle).state == .off)
    choose(localTitle)
    precondition(option(localTitle).state == .on && option(remoteTitle).state == .off)
    let presenter = controller.alertPresenter
    precondition(presenter.alertCount == 1 && presenter.visibleAlerts[localKey]?.pinned == true)
    precondition(presenter.visibleAlerts[localKey]?.remainingPercent == 100)
    precondition(presenter.firstBubble!.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "↓ 0.0 个百分点" })
    deliver(local, 99)
    precondition(presenter.visibleAlerts[localKey]?.usedPoints == 1)

    choose(remoteTitle)
    precondition(presenter.alertCount == 2 && presenter.visibleAlerts[remoteKey]?.pinned == true)
    precondition(presenter.visibleAlerts[remoteKey]?.remainingPercent == nil)
    deliver(remote, 72)
    precondition(presenter.visibleAlerts[remoteKey]?.remainingPercent == 72)
    controller.toggleQuota()
    deliver(local, 96)
    precondition(presenter.alertCount == 2 && presenter.visibleAlerts[localKey]?.usedPoints == 4)
    controller.toggleQuota()
    precondition(presenter.alertCount == 2 && presenter.visibleAlerts[localKey]?.usedPoints == 0)
    let zeroBubble = presenter.firstBubble!
    let zeroDelta = zeroBubble.subviews.compactMap { $0 as? NSTextField }.first { $0.stringValue == "↓ 0.0 个百分点" }!
    precondition(zeroDelta.attributedStringValue.size().width + 4 <= zeroDelta.frame.width)
    if let representation = zeroBubble.bitmapImageRepForCachingDisplay(in: zeroBubble.bounds) {
        zeroBubble.cacheDisplay(in: zeroBubble.bounds, to: representation)
        try! representation.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "/private/tmp/floating-clock-pinned-preview.png"))
    }

    local.failed = true
    controller.quota.onChange?()
    let stale = presenter.firstBubble!
    precondition(stale.alert.stale && stale.alert.remainingPercent == 96)
    precondition(stale.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue.hasPrefix("旧数据 · ") })
    deliver(local, 91)
    let pinnedBubble = presenter.firstBubble!
    precondition(!pinnedBubble.alert.stale && pinnedBubble.alert.usedPoints == 5)
    precondition(pinnedBubble.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "↓ 5.0 个百分点" })
    let close = pinnedBubble.closeButton
    precondition(presenter.canClose && NSApp.sendAction(close.action!, to: close.target, from: close))
    precondition(option(localTitle).state == .off && option(remoteTitle).state == .on)
    precondition(presenter.visibleAlerts.keys.sorted() == [remoteKey])

    controller.toggleQuota()
    deliver(local, 90)
    precondition(presenter.visibleAlerts[localKey] == nil)
    deliver(local, 88)
    precondition(presenter.alertCount == 2 && presenter.visibleAlerts[localKey]?.pinned == false)
    choose(localTitle)
    precondition(presenter.alertCount == 2 && presenter.visibleAlerts[localKey]?.pinned == true)
    choose(localTitle)
    precondition(presenter.alertCount == 1 && presenter.visibleAlerts[localKey] == nil)
    controller.toggleAlerts()
    precondition(presenter.visibleAlerts[remoteKey]?.pinned == true)
    presenter.dismiss()
    controller.applySettings()
    precondition(presenter.visibleAlerts[remoteKey]?.pinned == true)
    precondition(controller.defaults.stringArray(forKey: "pinnedQuotaBubbleKeys") == [remoteKey])
    choose("关闭全部外显气泡")
    precondition(!presenter.isVisible && option(remoteTitle).state == .off)
    print("PASS: pinned bubbles show zero and nonzero cumulative use, update without duplicates, survive disclosure and mute, show stale data, and unpin on close")
}
