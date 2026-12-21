import AppKit

struct QuotaAlert: Equatable {
    let key: String
    let title: String
    let detail: String
    let exhausted: Bool
    var usedPoints: Double = 0
    var remainingPercent: Double? = nil
    var recovered = false
    var resetAt: String? = nil
    var pinned = false
    var stale = false

    var resetText: String {
        guard let resetAt = resetAt, quotaTimestamp(resetAt) != nil else { return "重置时间未知" }
        return "重置 " + shortTime(resetAt, date: true)
    }
}

private struct IdentifiedQuotaWindow {
    let key: String
    let account: QuotaAccount
    let window: QuotaWindow
    let occurrence: Int

    func title(source: String) -> String {
        let label = [source, account.label, window.group, window.label].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return occurrence == 0 ? label : label + " · \(occurrence + 1)"
    }
}

private struct QuotaAlertState: Codable {
    let lowestRemaining: Double
    let resetAt: String?
    let updatedAt: Date
    let remaining: Double?
    let exhaustionHandled: Bool?
}

private struct QuotaSessionUsage: Codable {
    var lowestRemaining: Double
    var usedPoints: Double = 0

    mutating func record(_ remaining: Double, cycleStart: Double?) {
        if let cycleStart = cycleStart { lowestRemaining = cycleStart }
        if remaining < lowestRemaining {
            usedPoints += lowestRemaining - remaining
            lowestRemaining = remaining
        }
    }
}

private struct QuotaUsageSession: Codable {
    let startedAt: Date
    var windows: [String: QuotaSessionUsage] = [:]
}

func quotaTimestamp(_ value: String) -> Date? {
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = parser.date(from: value) { return date }
    parser.formatOptions = [.withInternetDateTime]
    return parser.date(from: value)
}

enum QuotaAlertPolicy {
    static let refreshInterval: TimeInterval = 120
    private static let resetJitterTolerance: TimeInterval = 5

    static func sameResetCycle(_ previous: String?, _ current: String?) -> Bool {
        if previous == current { return true }
        guard let previous = previous.flatMap(quotaTimestamp), let current = current.flatMap(quotaTimestamp) else { return false }
        return abs(current.timeIntervalSince(previous)) <= resetJitterTolerance
    }

    static func isDecodo(_ account: QuotaAccount) -> Bool {
        let provider = account.provider?.lowercased() ?? ""
        let name = account.label.lowercased()
        return provider == "decodo" || provider == "decode" || name.contains("decodo") || name.contains("decode")
    }

    static func isFiveHour(_ window: QuotaWindow) -> Bool {
        let label = window.label.lowercased().replacingOccurrences(of: " ", with: "")
        return window.window_seconds == 18000 || label.contains("5小时") || label.contains("5h") || label.contains("5-hour")
    }

    static func step(account: QuotaAccount, window: QuotaWindow) -> Double? {
        let label = window.label.lowercased().replacingOccurrences(of: " ", with: "")
        if isFiveHour(window) { return nil }
        if isDecodo(account) { return 4 }
        guard window.window_seconds == 604800 || label.contains("周") || label.contains("week") || label == "7d" else { return nil }
        let group = (window.group ?? "").lowercased().replacingOccurrences(of: " ", with: "")
        return ["claudeandgptmodels", "gemini4argon"].contains(group) ? 20 : 4
    }

    static func windowIdentity(account: QuotaAccount, window: QuotaWindow) -> String {
        guard isDecodo(account) else { return window.label }
        return "traffic:" + (window.window_seconds.map { String($0) } ?? "default")
    }

    static func identity(source: String, account: QuotaAccount, window: QuotaWindow) -> String? {
        let components = [source, account.label, window.group ?? "", windowIdentity(account: account, window: window)]
        guard let encoded = try? JSONEncoder().encode(components) else { return nil }
        return String(decoding: encoded, as: UTF8.self)
    }

    fileprivate static func windows(in response: QuotaResponse, source: String) -> [IdentifiedQuotaWindow] {
        var occurrences: [String: Int] = [:]
        var result: [IdentifiedQuotaWindow] = []
        for account in response.accounts where account.status == "ok" || account.status == "stale" {
            for window in account.windows ?? [] {
                guard let identity = identity(source: source, account: account, window: window) else { continue }
                let occurrence = occurrences[identity, default: 0]
                occurrences[identity] = occurrence + 1
                result.append(IdentifiedQuotaWindow(key: identity + ":\(occurrence)", account: account, window: window, occurrence: occurrence))
            }
        }
        return result
    }
}

final class QuotaAlertTracker {
    private static let usageSessionKey = "quotaUsageSession"
    let defaults: UserDefaults
    private var states: [String: QuotaAlertState]
    private var usageSession: QuotaUsageSession
    var sessionStartedAt: Date { usageSession.startedAt }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let savedSession = defaults.data(forKey: Self.usageSessionKey).flatMap {
            try? JSONDecoder().decode(QuotaUsageSession.self, from: $0)
        }
        usageSession = savedSession ?? QuotaUsageSession(startedAt: Date())
        states = defaults.data(forKey: "quotaAlertStates").flatMap {
            try? JSONDecoder().decode([String: QuotaAlertState].self, from: $0)
        } ?? [:]
        if savedSession == nil { saveUsageSession() }
    }

    private func saveUsageSession() {
        if let encoded = try? JSONEncoder().encode(usageSession) {
            defaults.set(encoded, forKey: Self.usageSessionKey)
        }
    }

    func startUsageSession(_ sources: [QuotaSource], at date: Date = Date()) {
        usageSession = QuotaUsageSession(startedAt: date)
        for source in sources {
            guard !source.failed, let response = source.response else { continue }
            for entry in QuotaAlertPolicy.windows(in: response, source: source.path) where entry.account.status == "ok" {
                guard let remaining = entry.window.remaining else { continue }
                usageSession.windows[entry.key] = QuotaSessionUsage(lowestRemaining: remaining)
            }
        }
        saveUsageSession()
    }

    func pinnableAlerts(_ sources: [QuotaSource]) -> [QuotaAlert] {
        sources.flatMap { source -> [QuotaAlert] in
            guard let response = source.response else { return [] }
            return QuotaAlertPolicy.windows(in: response, source: source.path).map { entry in
                let remaining = entry.window.remaining
                let stale = source.failed || source.statusMessage != nil || entry.account.status == "stale" || entry.account.stale == true || (QuotaAlertPolicy.isDecodo(entry.account) && entry.account.isDataStale())
                return QuotaAlert(key: entry.key, title: entry.title(source: source.title), detail: "", exhausted: remaining == 0, usedPoints: usageSession.windows[entry.key]?.usedPoints ?? 0, remainingPercent: remaining, resetAt: entry.window.reset_at, pinned: true, stale: stale)
            }
        }
    }

    func consume(_ response: QuotaResponse, source: String, title: String, notify: Bool, visibleAlerts: [String: QuotaAlert] = [:]) -> [QuotaAlert] {
        guard let updatedAt = quotaTimestamp(response.updated_at) else { return [] }
        var alerts: [QuotaAlert] = []
        for entry in QuotaAlertPolicy.windows(in: response, source: source) where entry.account.status == "ok" {
            let window = entry.window
            guard let remaining = window.remaining else { continue }
            let step = QuotaAlertPolicy.step(account: entry.account, window: window)
            let fiveHour = QuotaAlertPolicy.isFiveHour(window)
            let key = entry.key
            let previous = states[key]
            if let previous = previous, updatedAt <= previous.updatedAt {
                let repairLegacyExhaustion = fiveHour && remaining == 0 && previous.exhaustionHandled == nil && updatedAt == previous.updatedAt
                if !repairLegacyExhaustion { continue }
            }
            let recovered = fiveHour && remaining > 0 && previous.map { ($0.remaining ?? $0.lowestRemaining) == 0 } == true
            let resetChanged = previous.map {
                let learnedReset = source == "claude-agent" && $0.resetAt == nil && remaining <= $0.lowestRemaining
                return !learnedReset && !QuotaAlertPolicy.sameResetCycle($0.resetAt, window.reset_at)
            } ?? false
            let recoveredWithoutReset = previous.map {
                $0.resetAt == nil && window.reset_at == nil && remaining > $0.lowestRemaining
            } ?? false
            var completedReset: Date?
            if resetChanged, let oldReset = previous?.resetAt.flatMap(quotaTimestamp),
               let newReset = window.reset_at.flatMap(quotaTimestamp), oldReset <= updatedAt, updatedAt < newReset {
                completedReset = oldReset
            }
            let refilled = recovered || recoveredWithoutReset || (previous.map {
                resetChanged && remaining > ($0.remaining ?? $0.lowestRemaining)
            } ?? false)
            var usage = usageSession.windows[key] ?? QuotaSessionUsage(lowestRemaining: remaining)
            let cycleStart = completedReset.map { $0 >= sessionStartedAt ? 100.0 : remaining } ?? (refilled ? remaining : nil)
            if usageSession.windows[key] != nil { usage.record(remaining, cycleStart: cycleStart) }
            usageSession.windows[key] = usage
            let baseline = previous == nil || resetChanged || recoveredWithoutReset || recovered
            let lowest = baseline ? remaining : min(previous!.lowestRemaining, remaining)
            states[key] = QuotaAlertState(lowestRemaining: lowest, resetAt: window.reset_at, updatedAt: updatedAt, remaining: remaining, exhaustionHandled: fiveHour ? remaining == 0 : nil)
            guard notify, step != nil || fiveHour else { continue }
            let depleted = fiveHour ? remaining == 0 && previous?.exhaustionHandled != true : !baseline && remaining == 0 && (previous?.lowestRemaining ?? 0) > 0
            var crossed = false
            if !baseline, let step = step, let previous = previous {
                crossed = Int(ceil(remaining / step)) < Int(ceil(previous.lowestRemaining / step))
            }
            let visible = visibleAlerts[key]
            let updateExisting = visible.map { usage.usedPoints - $0.usedPoints >= 1 - 0.000001 || completedReset != nil || refilled } ?? false
            let changed = visible == nil ? crossed : updateExisting
            let reset = window.reset_at.map { "重置 " + shortTime($0, date: true) } ?? "下次查询将继续更新额度"
            if let visible = visible, visible.resetAt != window.reset_at, !depleted && !changed && !recovered {
                alerts.append(QuotaAlert(key: key, title: visible.title, detail: reset, exhausted: visible.exhausted, usedPoints: visible.usedPoints, remainingPercent: visible.remainingPercent, recovered: visible.recovered, resetAt: window.reset_at))
                continue
            }
            guard depleted || changed || recovered else { continue }
            let showsRecovery = recovered || (!depleted && visible?.recovered == true)
            alerts.append(QuotaAlert(key: key, title: entry.title(source: title), detail: reset, exhausted: depleted, usedPoints: usage.usedPoints, remainingPercent: remaining, recovered: showsRecovery, resetAt: window.reset_at))
        }
        if let encoded = try? JSONEncoder().encode(states) {
            defaults.set(encoded, forKey: "quotaAlertStates")
        }
        saveUsageSession()
        return alerts
    }
}

final class QuotaAlertPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class QuotaAlertPresenter: NSObject {
    private var window: QuotaAlertPanel?
    private let scroll = NSScrollView()
    private var pending: [QuotaAlert] = []
    private var anchorScreen: NSScreen?
    private var anchorFrame = NSRect.zero
    private var leftCorner = false
    private var bubbleAppearance = ClockAppearance(defaults: .standard)
    var onClosePinned: ((String) -> Void)?

    var isVisible: Bool { window?.isVisible ?? false }
    var canClose: Bool { window?.ignoresMouseEvents == false }
    var alertCount: Int { pending.count }
    var displayedFrame: NSRect? { window?.frame }
    var firstBubble: QuotaSpeechBubbleView? { scroll.documentView?.subviews.first as? QuotaSpeechBubbleView }
    var visibleAlerts: [String: QuotaAlert] {
        guard isVisible else { return [:] }
        return Dictionary(uniqueKeysWithValues: pending.map { ($0.key, $0) })
    }

    func updateAppearance(_ style: ClockAppearance) {
        bubbleAppearance = style
        for case let bubble as QuotaSpeechBubbleView in scroll.documentView?.subviews ?? [] {
            bubble.updateAppearance(style)
        }
    }

    func show(_ alerts: [QuotaAlert], anchor: NSRect, screen: NSScreen?, left: Bool) {
        guard !alerts.isEmpty else { return }
        let previous = pending
        for alert in alerts {
            if let index = pending.firstIndex(where: { $0.key == alert.key }) {
                if pending[index].pinned { pending[index].recovered = alert.recovered }
                else { pending[index] = alert }
            } else {
                pending.append(alert)
            }
        }
        guard pending != previous else { return }
        reposition(anchor: anchor, screen: screen, left: left)
    }

    func setPinned(_ alerts: [QuotaAlert], anchor: NSRect, screen: NSScreen?, left: Bool) {
        let pinnedKeys = Set(alerts.map(\.key))
        let recoveredKeys = Set(pending.filter(\.recovered).map(\.key))
        let pinned = alerts.map { alert -> QuotaAlert in
            var alert = alert
            alert.recovered = !alert.exhausted && alert.remainingPercent != nil && recoveredKeys.contains(alert.key)
            return alert
        }
        let updated = pinned + pending.filter { !$0.pinned && !pinnedKeys.contains($0.key) }
        guard updated != pending else { return }
        pending = updated
        reposition(anchor: anchor, screen: screen, left: left)
    }

    func reposition(anchor: NSRect, screen: NSScreen?, left: Bool) {
        anchorFrame = anchor
        anchorScreen = screen ?? NSScreen.main
        leftCorner = left
        render()
    }

    private func render() {
        guard !pending.isEmpty else { dismiss(); return }
        guard let screen = anchorScreen else { return }
        let layout = QuotaBubbleLayout(anchor: anchorFrame, visible: screen.visibleFrame, left: leftCorner, count: pending.count)
        let panel: QuotaAlertPanel
        if let existing = window {
            panel = existing
        } else {
            panel = QuotaAlertPanel(contentRect: layout.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = "额度提醒"
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.ignoresMouseEvents = false
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.scrollerStyle = .overlay
            panel.contentView = scroll
            window = panel
        }
        let previousOffset = scroll.contentView.bounds.origin.y
        panel.setFrame(layout.frame, display: true)
        scroll.frame = NSRect(origin: .zero, size: layout.frame.size)
        let document = QuotaAlertListView(frame: NSRect(x: 0, y: 0, width: layout.frame.width, height: layout.contentHeight))
        for (index, alert) in pending.enumerated() {
            let offset = layout.stacksUp ? layout.contentHeight - QuotaBubbleLayout.bubbleHeight - CGFloat(index) * QuotaBubbleLayout.stride : CGFloat(index) * QuotaBubbleLayout.stride
            let bubble = QuotaSpeechBubbleView(frame: NSRect(x: 0, y: offset, width: layout.frame.width, height: QuotaBubbleLayout.bubbleHeight), alert: alert, side: index == 0 ? layout.tailSide : .none, tailOffset: layout.tailOffset)
            bubble.updateAppearance(bubbleAppearance)
            bubble.closeButton.tag = index
            bubble.closeButton.target = self
            bubble.closeButton.action = #selector(closeAlert(_:))
            document.addSubview(bubble)
        }
        scroll.documentView = document
        let offset = layout.stacksUp ? max(0, layout.contentHeight - layout.frame.height) : min(previousOffset, max(0, layout.contentHeight - layout.frame.height))
        scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
        scroll.reflectScrolledClipView(scroll.contentView)
        panel.orderFrontRegardless()
    }

    @objc private func closeAlert(_ sender: NSButton) {
        dismiss(at: sender.tag)
    }

    func dismiss(at index: Int) {
        guard pending.indices.contains(index) else { return }
        let closed = pending.remove(at: index)
        render()
        if closed.pinned { onClosePinned?(closed.key) }
    }

    func dismissAutomatic() {
        guard pending.contains(where: { !$0.pinned }) else { return }
        pending.removeAll { !$0.pinned }
        render()
    }

    @objc func dismiss() {
        window?.orderOut(nil)
        window = nil
        scroll.documentView = nil
        pending.removeAll()
    }
}

private final class QuotaAlertListView: NSView {
    override var isFlipped: Bool { true }
}
