import AppKit

func runSystemMonitorTests() {
    let capacity = MonitorCapacity(total: 494_380_000_000, free: 40_990_000_000, important: 81_720_000_000)!
    precondition(capacity.available == 81_720_000_000 && capacity.purgeable == 40_730_000_000)
    precondition(capacity.available == capacity.free + capacity.purgeable!)
    precondition(abs(capacity.availablePercent! - 16.53) < 0.001)
    precondition(MonitorCapacity(total: 100, free: 0, important: 0)!.availablePercent == 0)
    precondition(MonitorCapacity(total: 100, free: 100, important: 100)!.availablePercent == 100)
    precondition(MonitorCapacity(total: 100, free: 40, important: nil)!.availablePercent == nil)
    precondition(MonitorMemoryPressure(rawValue: 1) == .normal)
    precondition(MonitorMemoryPressure(rawValue: 2) == .warning)
    precondition(MonitorMemoryPressure(rawValue: 4) == .critical)
    precondition(MonitorMemoryPressure(rawValue: 0) == nil && MonitorMemoryPressure(rawValue: 3) == nil && MonitorMemoryPressure(rawValue: -1) == nil)
    var snapshot = MonitorSnapshot()
    snapshot.cpu = 12
    snapshot.memoryPressure = .normal
    snapshot.memoryTotal = 100
    snapshot.memoryAvailablePercent = 64
    snapshot.memoryUsed = snapshot.memoryTotal
    let external = MonitorVolume(id: "/Volumes/Work", title: "工作盘", url: URL(fileURLWithPath: "/Volumes/Work"), uuid: "AAAA-1001")
    let image = MonitorVolume(id: "/Volumes/Installer", title: "安装镜像", url: URL(fileURLWithPath: "/Volumes/Installer"), isReadOnly: true)
    snapshot.diskSpaces = [MonitorVolumeSpace(volume: .system, capacity: capacity),
                           MonitorVolumeSpace(volume: external, capacity: MonitorCapacity(total: 100, free: 90, important: 95))]
    let entries = snapshot.summaryEntries(enabled: Set(MonitorMetric.allCases))
    precondition(snapshot.memoryPressurePercent == 36)
    precondition(entries.count == 5 && entries[1].text == "压力≈36%" && entries.last?.text == "盘余≈17%")
    snapshot.memoryUsed = 66
    precondition(snapshot.memoryPressurePercent == 36)
    snapshot.memoryPressure = .critical
    precondition(snapshot.memoryPressurePercent == 36)
    snapshot.memoryPressure = nil
    precondition(snapshot.memoryPressurePercent == 36)
    snapshot.memoryPressure = .normal
    snapshot.memoryAvailablePercent = 100
    precondition(snapshot.memoryPressurePercent == 0)
    snapshot.memoryAvailablePercent = 0
    precondition(snapshot.memoryPressurePercent == 100)
    for available in [Int32(-1), 101, Int32.min, Int32.max] {
        snapshot.memoryAvailablePercent = available
        precondition(snapshot.memoryPressurePercent == nil)
    }
    snapshot.memoryAvailablePercent = nil
    precondition(snapshot.memoryPressurePercent == nil)
    precondition(snapshot.summaryEntries(enabled: [.memory]).first?.text == "压力—")
    snapshot.memoryAvailablePercent = 64
    snapshot.memoryTotal = 0
    precondition(snapshot.memoryPressurePercent == 36)
    snapshot.memoryTotal = 100
    snapshot.diskSpaces.removeLast()
    precondition(snapshot.summaryEntries(enabled: [.disk]).first?.text == "盘余≈17%")
    snapshot.diskSpaces = [MonitorVolumeSpace(volume: .system, capacity: nil)]
    snapshot.memoryPressure = nil
    snapshot.memoryAvailablePercent = nil
    precondition(snapshot.summaryEntries(enabled: [.disk]).first?.text == "盘余—")
    precondition(snapshot.summaryEntries(enabled: [.memory]).first?.text == "压力—")
    precondition(!snapshot.summaryEntries(enabled: [.cpu, .memory, .network]).contains { $0.metric == .disk })
    precondition(snapshot.summaryEntries(enabled: []).isEmpty)
    precondition(MonitorCapacity(total: 100, free: 40, important: nil)!.purgeable == nil)
    precondition(MonitorCapacity(total: 100, free: 40, important: nil)!.freePercent == 40)
    precondition(MonitorCapacity(total: 100, free: 40, important: 0)!.available == nil)
    precondition(MonitorCapacity(total: 100, free: 40, important: 101)!.available == nil)
    precondition(MonitorCapacity(total: 100, free: 0, important: 0)!.available == 0)
    precondition(MonitorCapacity(total: 0, free: 0, important: 0) == nil)
    precondition(MonitorCapacity(total: 100, free: -1, important: 40) == nil)
    let first = MonitorCounters(identity: "interface-a", time: 10, read: 100, write: 200)
    let second = MonitorCounters(identity: "interface-a", time: 12, read: 300, write: 800)
    precondition(second.rates(since: first)!.read == 100 && second.rates(since: first)!.write == 300)
    let idle = MonitorCounters(identity: "interface-a", time: 14, read: 300, write: 800).rates(since: second)
    precondition(idle?.read == 0 && idle?.write == 0)
    precondition(second.rates(since: nil) == nil)
    precondition(first.rates(since: second) == nil)
    precondition(MonitorCounters(identity: "interface-b", time: 12, read: 300, write: 800).rates(since: first) == nil)
    precondition(MonitorCounters(identity: "interface-a", time: 12, read: 1, write: 800).rates(since: first) == nil)
    precondition(MonitorCounters(identity: "interface-a", time: 90, read: 300, write: 800).rates(since: first) == nil)
    precondition(monitorSize(0, rate: true) == "0 B/s")
    precondition(monitorSize(1_800_000, compact: true) == "1.80M")
    precondition(monitorCapacitySize(3_000_000_000_000) == "3.00 TB" && monitorCapacitySize(40_990_000_000) == "40.99 GB")
    precondition(monitorSize(.nan) == "—" && monitorSize(-1) == "—")
    let suite = "local.floatingclock.monitor-test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    precondition(MonitorConfiguration(defaults: defaults).enabled.count == 4)
    precondition(MonitorConfiguration(defaults: defaults).interval == 2)
    precondition(MonitorConfiguration(defaults: defaults).capacityVolumes(from: [.system, external, image]) == [.system])
    defaults.set([external.capacityID, image.capacityID], forKey: MonitorConfiguration.capacityVolumesKey)
    let selected = MonitorConfiguration(defaults: defaults)
    precondition(selected.capacityVolumes(from: [.system, external, image]) == [.system, external])
    precondition(selected.capacityVolumes(from: [.system, image]) == [.system])
    let remounted = MonitorVolume(id: "/Volumes/Work 1", title: "工作盘", url: URL(fileURLWithPath: "/Volumes/Work 1"), uuid: "aaaa-1001")
    precondition(selected.capacityVolumes(from: [.system, remounted]) == [.system, remounted])
    defaults.set(5, forKey: "monitorInterval")
    precondition(MonitorConfiguration(defaults: defaults).interval == 5)
    defaults.set(0.1, forKey: "monitorInterval")
    precondition(MonitorConfiguration(defaults: defaults).interval == 2)
    for metric in MonitorMetric.allCases { defaults.set(true, forKey: "monitorDisabled_" + metric.rawValue) }
    precondition(MonitorConfiguration(defaults: defaults).enabled.isEmpty)
    defaults.removePersistentDomain(forName: suite)
    print("PASS: Stats memory pressure, capacity bounds, saved volume selection and reconnect, independent system disk summary, counter baselines and monitor preferences")
}

func runSystemMonitorUITests(_ controller: ClockController) {
    guard let outputIndex = CommandLine.arguments.firstIndex(of: "--monitor-ui-output"), CommandLine.arguments.count > outputIndex + 1 else { preconditionFailure("Provide --monitor-ui-output directory") }
    let output = URL(fileURLWithPath: CommandLine.arguments[outputIndex + 1], isDirectory: true)
    try! FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    var snapshot = MonitorSnapshot()
    snapshot.cpu = 12
    snapshot.memoryTotal = 32 * 1_073_741_824
    snapshot.memoryUsed = UInt64(18.6 * 1_073_741_824)
    snapshot.memoryPressure = .normal
    snapshot.memoryAvailablePercent = 64
    snapshot.network = MonitorRates(read: 1_800_000, write: 240_000)
    snapshot.networkName = "Wi-Fi"
    snapshot.networkConnected = true
    snapshot.diskRates[MonitorVolume.system.id] = MonitorRates(read: 12_000_000, write: 4_000_000)
    let systemCapacity = MonitorCapacity(total: 494_380_000_000, free: 40_990_000_000, important: 81_720_000_000)
    snapshot.diskSpaces = [MonitorVolumeSpace(volume: .system, capacity: systemCapacity)]
    snapshot.sampled = true
    controller.systemMonitor.useTestSnapshot(snapshot)
    controller.applySettings()
    func capture(_ name: String, view: NSView? = nil) {
        let view = view ?? controller.clockView!
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let representation = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: view.bounds, to: representation)
        }
        let image = NSImage(size: view.bounds.size)
        image.lockFocus()
        NSColor(srgbRed: 0.14, green: 0.22, blue: 0.29, alpha: 1).setFill()
        view.bounds.fill()
        representation.draw(in: view.bounds)
        image.unlockFocus()
        let result = NSBitmapImageRep(data: image.tiffRepresentation!)!
        try! result.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name + ".png"))
    }
    precondition(controller.panel.frame.width == 320)
    let buttons = [controller.disclosureButton, controller.systemButton, controller.queryButton, controller.settingsButton]
    for (index, button) in buttons.enumerated() {
        precondition(controller.clockView.bounds.contains(button.frame))
        for other in buttons.dropFirst(index + 1) { precondition(!button.frame.intersects(other.frame)) }
    }
    let timerSource = controller.quota.sources[0]
    let timerLabel = controller.quotaElapsedLabel
    let sessionStart = controller.alertTracker.sessionStartedAt
    for loading in [false, true] {
        timerSource.loading = loading
        controller.applySettings()
        controller.updateQuotaElapsed(now: sessionStart.addingTimeInterval(12 * 86400 + 23 * 3600 + 59 * 60))
        precondition(timerLabel.stringValue == "12天 23:59")
        let timerWidth = timerLabel.attributedStringValue.size().width + 4
        precondition(timerWidth <= timerLabel.frame.width, "Timer needs \(timerWidth)pt, has \(timerLabel.frame.width)pt (loading: \(loading))")
        precondition(buttons.allSatisfy { !$0.frame.intersects(timerLabel.frame) })
        if loading { capture("native-quota-timer-loading") }
    }
    timerSource.loading = false
    controller.applySettings()
    controller.updateQuotaElapsed(now: sessionStart.addingTimeInterval(3723))
    let expandedHeight = controller.panel.frame.height
    capture("native-expanded")
    controller.toggleSystem()
    precondition(controller.monitorHeight == 34 && controller.panel.frame.height < expandedHeight)
    capture("native-summary")
    let attributes = controller.appearance.palette.text(10, .medium, color: controller.appearance.palette.secondary, digits: true)
    var maximum = snapshot
    maximum.cpu = 100
    maximum.memoryPressure = .critical
    maximum.memoryAvailablePercent = 0
    maximum.network = MonitorRates(read: 999_000_000_000_000, write: 999_000_000_000_000)
    maximum.diskSpaces = [MonitorVolumeSpace(volume: .system, capacity: MonitorCapacity(total: 100, free: 100, important: 100))]
    let maximumEntries = maximum.summaryEntries(enabled: Set(MonitorMetric.allCases))
    let width = maximumEntries.reduce(CGFloat(0)) { $0 + ceil(($1.text as NSString).size(withAttributes: attributes).width) + 1 }
    precondition(width + CGFloat(maximumEntries.count - 1) * 4 <= controller.systemView.bounds.width - 30)
    controller.systemMonitor.useTestSnapshot(maximum)
    controller.applySettings()
    capture("native-summary-maximum")
    controller.systemMonitor.useTestSnapshot(snapshot)
    let quotaVisibility = controller.showQuota
    controller.toggleSystem()
    precondition(controller.showQuota == quotaVisibility)
    controller.systemView.showsCapacityExplanation = true
    controller.applySettings()
    capture("native-capacity-detail")
    controller.systemView.showsCapacityExplanation = false
    snapshot.memoryPressure = .warning
    controller.systemMonitor.useTestSnapshot(snapshot)
    controller.applySettings()
    capture("native-pressure-warning")
    snapshot.memoryPressure = .critical
    controller.systemMonitor.useTestSnapshot(snapshot)
    controller.applySettings()
    capture("native-pressure-critical")
    snapshot.memoryPressure = .normal
    controller.systemMonitor.useTestSnapshot(snapshot)
    let source = controller.quota.sources[0]
    source.response = QuotaResponse(updated_at: "2030-01-01T00:00:00Z", accounts: [QuotaAccount(label: "演示账户", status: "ok", message: nil, windows: [QuotaWindow(group: nil, label: "周额度", remaining_percent: 76, reset_at: "2030-01-08T00:00:00Z")])])
    controller.defaults.set(false, forKey: "hideQuota")
    controller.applySettings()
    capture("native-with-quota")
    precondition(controller.systemView.frame.minY >= 0)
    let claudeAgent = controller.quota.claudeAgent.source
    let connectHint = claudeAgent.statusMessage
    claudeAgent.statusMessage = nil
    claudeAgent.response = QuotaResponse(updated_at: "2030-04-01T00:00:00Z", accounts: [
        QuotaAccount(label: "独享账号", status: "ok", message: nil, windows: [
            QuotaWindow(group: nil, label: "5H", remaining_percent: 82, reset_at: "2030-04-01T02:45:00Z", window_seconds: 18000),
            QuotaWindow(group: nil, label: "7D", remaining_percent: 61, reset_at: "2030-04-05T11:00:00Z", window_seconds: 604800),
            QuotaWindow(group: nil, label: "Fable", remaining_percent: 100, reset_at: nil, window_seconds: 604800)
        ])
    ])
    controller.toggleSystem()
    capture("native-with-claude-agent-quota")
    precondition(claudeAgent.lines.filter { $0.remaining != nil }.count == 3)
    claudeAgent.response = nil
    claudeAgent.statusMessage = connectHint
    controller.toggleSystem()
    controller.defaults.set(true, forKey: "hideQuota")
    controller.appearanceSettings.show(tab: 1)
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    let work = MonitorVolume(id: "/Volumes/Workspace", title: "外接工作盘", url: URL(fileURLWithPath: "/Volumes/Workspace"), uuid: "demo-work")
    let media = MonitorVolume(id: "/Volumes/Media", title: "媒体资料盘", url: URL(fileURLWithPath: "/Volumes/Media"))
    let menuChoices: [MonitorVolume] = [.system, work, media]
    let settings = controller.appearanceSettings.monitorPage
    func toggleCapacityChoice(_ volume: MonitorVolume) {
        settings.refreshCapacityMenu(menuChoices)
        let item = settings.capacityPopup.itemArray.first { $0.representedObject as? String == volume.capacityID }!
        precondition(NSApp.sendAction(item.action!, to: item.target, from: item))
    }
    toggleCapacityChoice(work)
    toggleCapacityChoice(media)
    precondition(controller.monitorConfiguration.capacityVolumeIDs == [work.capacityID, media.capacityID])
    settings.refreshCapacityMenu(menuChoices)
    precondition(settings.capacityPopup.itemArray.filter { $0.state == .on && $0.representedObject != nil }.count == 2)
    capture("native-monitor-settings", view: controller.appearanceSettings.window.contentView)
    toggleCapacityChoice(work)
    precondition(controller.monitorConfiguration.capacityVolumeIDs == [media.capacityID])
    if CommandLine.arguments.contains("--monitor-ui-inspect") {
        print("READY: isolated native monitor settings inspection")
        fflush(stdout)
        RunLoop.main.run(until: Date().addingTimeInterval(60))
    }
    controller.appearanceSettings.window.orderOut(nil)
    let singleDiskHeight = controller.monitorHeight
    snapshot.diskSpaces += [
        MonitorVolumeSpace(volume: work, capacity: MonitorCapacity(total: 2_000_000_000_000, free: 980_000_000_000, important: 1_210_000_000_000)),
        MonitorVolumeSpace(volume: media, capacity: MonitorCapacity(total: 1_024_000_000_000, free: 113_450_000_000, important: nil))
    ]
    snapshot.diskRates[work.id] = MonitorRates(read: 859_000, write: 120_000)
    snapshot.diskRates[media.id] = MonitorRates(read: 0, write: 0)
    controller.systemMonitor.useTestSnapshot(snapshot)
    controller.applySettings()
    precondition(controller.monitorHeight == singleDiskHeight + 106)
    capture("native-multi-disk-spaces")
    let rendered = controller.systemView.accessibilityValue() as? String ?? ""
    precondition(rendered.contains("系统盘 可用约 81.72 GB") && rendered.contains("外接工作盘 可用约 1.21 TB"))
    precondition(rendered.contains("媒体资料盘 空闲 113.45 GB，共 1.02 TB，可清除未知"))
    precondition(rendered.contains("读 12.0 MB/s，写 4.00 MB/s") && rendered.contains("读 859 KB/s，写 120 KB/s"))
    precondition(rendered.contains("读 0 B/s，写 0 B/s"))
    precondition(snapshot.summaryEntries(enabled: [.disk]).first?.text == "盘余≈17%")
    snapshot.diskSpaces.remove(at: 1)
    snapshot.diskRates.removeValue(forKey: work.id)
    snapshot.diskRates.removeValue(forKey: media.id)
    controller.systemMonitor.useTestSnapshot(snapshot)
    controller.applySettings()
    capture("native-disk-disconnected")
    let disconnected = controller.systemView.accessibilityValue() as? String ?? ""
    precondition(!disconnected.contains(work.title) && disconnected.contains(media.title) && disconnected.contains("系统盘"))
    precondition(!disconnected.contains("859 KB/s") && disconnected.contains("读 —，写 —"))
    snapshot.diskSpaces = [MonitorVolumeSpace(volume: .system, capacity: MonitorCapacity(total: 494_380_000_000, free: 40_990_000_000, important: nil))]
    controller.systemMonitor.useTestSnapshot(snapshot)
    controller.applySettings()
    capture("native-capacity-unknown")
    snapshot.memoryPressure = nil
    snapshot.memoryAvailablePercent = nil
    controller.systemMonitor.useTestSnapshot(snapshot)
    controller.toggleSystem()
    capture("native-summary-unknown")
    controller.toggleSystem()
    for metric in MonitorMetric.allCases { controller.defaults.set(true, forKey: "monitorDisabled_" + metric.rawValue) }
    controller.applySettings()
    precondition(controller.monitorHeight == 0 && controller.quotaScroll.isHidden)
    print("PASS: footer timer fits during query, native monitor layout, volume picker, inline per-disk rates, capacity details and collapsed summary")
}
