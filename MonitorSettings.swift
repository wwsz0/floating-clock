import AppKit

final class MonitorSettingsView: NSView {
    weak var controller: ClockController?
    private var metricButtons: [MonitorMetric: NSSwitch] = [:]
    let intervalPopup = NSPopUpButton()
    let capacityPopup = NSPopUpButton(frame: .zero, pullsDown: true)
    let interfacePopup = NSPopUpButton()

    init(controller: ClockController) {
        self.controller = controller
        super.init(frame: NSRect(x: 0, y: 10, width: 310, height: 272))
        for (index, metric) in MonitorMetric.allCases.enumerated() {
            let label = NSTextField(labelWithString: metric.title)
            label.font = .systemFont(ofSize: 11)
            label.frame = NSRect(x: 20, y: 241 - CGFloat(index) * 27, width: 210, height: 20)
            addSubview(label)
            let button = NSSwitch(frame: NSRect(x: 248, y: 241 - CGFloat(index) * 27, width: 42, height: 22))
            button.tag = index
            button.controlSize = .small
            button.target = self
            button.action = #selector(changeMetric(_:))
            button.setAccessibilityLabel(metric.title)
            metricButtons[metric] = button
            addSubview(button)
        }
        for (popup, title, origin) in [(intervalPopup, "监控刷新", CGFloat(119)), (capacityPopup, "显示盘容量", CGFloat(84)), (interfacePopup, "网络接口", CGFloat(49))] {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 11)
            label.frame = NSRect(x: 20, y: origin + 3, width: 78, height: 20)
            addSubview(label)
            popup.frame = NSRect(x: 116, y: origin, width: 175, height: 25)
            popup.font = .systemFont(ofSize: 10.5)
            popup.target = self
            popup.setAccessibilityLabel(title)
            addSubview(popup)
        }
        for seconds in [1, 2, 5] {
            intervalPopup.addItem(withTitle: "每 \(seconds) 秒")
            intervalPopup.lastItem?.tag = seconds
        }
        intervalPopup.action = #selector(changeInterval)
        interfacePopup.action = #selector(changeInterface)
        (capacityPopup.cell as? NSPopUpButtonCell)?.altersStateOfSelectedItem = false
        capacityPopup.toolTip = "勾选要显示容量和实时读写的其他磁盘。"
        NotificationCenter.default.addObserver(self, selector: #selector(capacityMenuWillOpen(_:)), name: NSPopUpButton.willPopUpNotification, object: capacityPopup)
        let hint = NSTextField(wrappingLabelWithString: "勾选的磁盘同时显示容量与实时读写；系统盘固定显示。")
        hint.font = .systemFont(ofSize: 10)
        hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: 20, y: 0, width: 270, height: 30)
        addSubview(hint)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func refresh() {
        guard let controller = controller else { return }
        let configuration = controller.monitorConfiguration
        for (metric, button) in metricButtons { button.state = configuration.enabled.contains(metric) ? .on : .off }
        intervalPopup.selectItem(withTag: Int(configuration.interval))
        refreshCapacityMenu(SystemSampler.volumes())
        interfacePopup.removeAllItems()
        interfacePopup.addItem(withTitle: "自动（物理接口）")
        interfacePopup.lastItem?.representedObject = ""
        for interface in SystemSampler.interfaces() {
            interfacePopup.addItem(withTitle: interface.title)
            interfacePopup.lastItem?.representedObject = interface.id
        }
        if !interfacePopup.itemArray.contains(where: { $0.representedObject as? String == configuration.interface }) {
            interfacePopup.addItem(withTitle: "所选接口（未连接）")
            interfacePopup.lastItem?.representedObject = configuration.interface
        }
        if let item = interfacePopup.itemArray.first(where: { $0.representedObject as? String == configuration.interface }) { interfacePopup.select(item) }
    }

    func refreshCapacityMenu(_ volumes: [MonitorVolume]) {
        guard let controller = controller else { return }
        let selected = controller.monitorConfiguration.capacityVolumeIDs
        let choices = volumes.filter(\.canSelectCapacity)
        let count = choices.filter { selected.contains($0.capacityID) }.count
        capacityPopup.removeAllItems()
        capacityPopup.addItem(withTitle: count == 0 ? "仅系统盘" : "另显示 \(count) 个盘")
        guard let menu = capacityPopup.menu else { return }
        menu.autoenablesItems = false
        let system = NSMenuItem(title: "系统盘（固定）", action: nil, keyEquivalent: "")
        system.state = .on
        system.isEnabled = false
        menu.addItem(system)
        for volume in choices {
            let item = NSMenuItem(title: volume.title, action: #selector(toggleCapacityVolume(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = volume.capacityID
            item.state = selected.contains(volume.capacityID) ? .on : .off
            menu.addItem(item)
        }
        if choices.isEmpty {
            let empty = NSMenuItem(title: "没有其他可选磁盘", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
    }

    @objc private func capacityMenuWillOpen(_ notification: Notification) {
        refreshCapacityMenu(SystemSampler.volumes())
    }

    @objc private func toggleCapacityVolume(_ sender: NSMenuItem) {
        guard let controller = controller, let identifier = sender.representedObject as? String else { return }
        var selected = controller.monitorConfiguration.capacityVolumeIDs
        if !selected.insert(identifier).inserted { selected.remove(identifier) }
        controller.defaults.set(selected.sorted(), forKey: MonitorConfiguration.capacityVolumesKey)
        refreshCapacityMenu(SystemSampler.volumes())
        controller.applySettings()
    }

    @objc private func changeMetric(_ sender: NSSwitch) {
        let metric = MonitorMetric.allCases[sender.tag]
        controller?.defaults.set(sender.state != .on, forKey: "monitorDisabled_" + metric.rawValue)
        controller?.applySettings()
    }
    @objc private func changeInterval() {
        controller?.defaults.set(intervalPopup.selectedTag(), forKey: "monitorInterval")
        controller?.applySettings()
    }
    @objc private func changeInterface() {
        controller?.defaults.set(interfacePopup.selectedItem?.representedObject as? String, forKey: "monitorInterface")
        controller?.applySettings()
    }
}
