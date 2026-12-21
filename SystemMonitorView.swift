import AppKit

/// 系统监控面板。每项指标一行：左列名称与状态，中列近期趋势，右列数值右对齐；
/// 与额度面板共用分区标题、卡片与配色，保持时钟为视觉主体。
final class SystemMonitorView: NSView {
    weak var controller: ClockController?
    var showsCapacityExplanation = false
    let infoButton = NSButton()
    override var mouseDownCanMoveWindow: Bool { true }

    private static let headingHeight: CGFloat = 28
    private static let rowHeight: CGFloat = 38
    private static let capacityHeadingHeight: CGFloat = 24
    private static let capacityRowHeight: CGFloat = 53
    private static let explanationHeight: CGFloat = 32
    private static let summaryHeight: CGFloat = 34

    override init(frame: NSRect) {
        super.init(frame: frame)
        infoButton.isBordered = false
        infoButton.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: "可清除空间说明")
        infoButton.imageScaling = .scaleProportionallyDown
        infoButton.target = self
        infoButton.action = #selector(toggleExplanation)
        infoButton.toolTip = "可用容量包含系统估算的可清除空间，不能重复相加；估算可能与 Finder 不同。本模块不执行清理。"
        infoButton.setAccessibilityLabel("显示或隐藏可清除空间说明")
        addSubview(infoButton)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("系统监控")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var contentHeight: CGFloat {
        guard let controller = controller else { return 0 }
        let enabled = controller.monitorConfiguration.enabled
        guard !enabled.isEmpty else { return 0 }
        guard controller.showSystemDetails else { return Self.summaryHeight }
        let rows = [MonitorMetric.cpu, .memory, .network].filter { enabled.contains($0) }.count
        var extra: CGFloat = 0
        if enabled.contains(.disk) {
            extra = Self.capacityHeadingHeight + CGFloat(controller.systemMonitor.snapshot.diskSpaces.count) * Self.capacityRowHeight
                + (showsCapacityExplanation ? Self.explanationHeight : 0)
        }
        return Self.headingHeight + 4 + CGFloat(rows) * Self.rowHeight + extra + 6 + 8
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let controller = controller else { return }
        let palette = controller.appearance.palette
        let snapshot = controller.systemMonitor.snapshot
        let history = controller.systemMonitor.history
        let enabled = controller.monitorConfiguration.enabled
        infoButton.isHidden = true
        guard !enabled.isEmpty else { return }
        if !controller.showSystemDetails { drawSummary(snapshot, enabled: enabled, palette: palette); return }

        // 分区标题：与额度面板的“本机／远端”同一样式。
        let top = bounds.height
        text("系统监控", x: 14, y: top - 18, width: 120, size: 11.5, weight: .semibold, color: palette.secondary, palette: palette)
        text(snapshot.sampled ? "每 \(Int(controller.monitorConfiguration.interval)) 秒" : "采样中…", x: bounds.width - 114, y: top - 18, width: 100, size: 10, color: palette.tertiary, palette: palette, right: true, digits: true)

        let cardTop = top - Self.headingHeight
        let card = NSBezierPath(roundedRect: NSRect(x: 10, y: 8, width: bounds.width - 20, height: cardTop - 8).insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        palette.plate.setFill()
        card.fill()
        palette.tint(0.06).setFill()
        card.fill()
        palette.tint(0.1).setStroke()
        card.lineWidth = 1
        card.stroke()

        let left: CGFloat = 22
        let right = bounds.width - 22
        let labelWidth: CGFloat = 60
        let valueWidth: CGFloat = 86
        let graphX = left + labelWidth + 4
        let graphWidth = right - valueWidth - 12 - graphX
        var cursor = cardTop - 4
        var firstRow = true
        func beginRow() {
            if !firstRow {
                palette.tint(0.07).setFill()
                NSRect(x: left, y: cursor, width: right - left, height: 1).fill()
            }
            firstRow = false
        }
        func graphRect(_ top: CGFloat) -> NSRect { NSRect(x: graphX, y: top - 32, width: graphWidth, height: 24) }

        if enabled.contains(.cpu) {
            beginRow()
            let samples = history.compactMap { $0.cpu }
            let average = samples.count >= 3 ? String(format: "均值 %.0f%%", samples.reduce(0, +) / Double(samples.count)) : nil
            rowLabel("CPU", sub: average, subColor: palette.tertiary, top: cursor, width: labelWidth, palette: palette)
            sparkline([history.map { $0.cpu }], colors: [palette.good], rect: graphRect(cursor), scale: 100, palette: palette)
            rowValue(styled([(snapshot.cpu.map { String(format: "%.0f%%", $0) } ?? "—", 14, .semibold, palette.primary)], palette: palette), nil, top: cursor, right: right)
            cursor -= Self.rowHeight
        }
        if enabled.contains(.memory) {
            beginRow()
            let color = pressureColor(snapshot.memoryPressure, palette: palette)
            rowLabel("内存压力", sub: snapshot.memoryPressure?.title ?? "等级未知", subColor: snapshot.memoryPressure == nil ? palette.tertiary : color, top: cursor, width: labelWidth, palette: palette)
            sparkline([history.map { $0.memoryPressurePercent }], colors: [color], rect: graphRect(cursor), scale: 100, palette: palette)
            let used = snapshot.memoryUsed.map { String(format: "%.1f / %.0f GB", Double($0) / 1_073_741_824, Double(snapshot.memoryTotal) / 1_073_741_824) }
            rowValue(styled([(snapshot.memoryPressurePercent.map { String(format: "≈%.0f%%", $0) } ?? "—", 14, .semibold, snapshot.memoryPressurePercent == nil ? palette.tertiary : color)], palette: palette),
                     used.map { styled([($0, 9.5, .regular, palette.tertiary)], palette: palette) }, top: cursor, right: right)
            cursor -= Self.rowHeight
        }
        if enabled.contains(.network) {
            beginRow()
            rowLabel("网络", sub: snapshot.networkName, subColor: palette.tertiary, top: cursor, width: labelWidth, palette: palette)
            let reads = history.map { $0.network?.read }
            let writes = history.map { $0.network?.write }
            sparkline([reads, writes], colors: [palette.good, palette.accent2], rect: graphRect(cursor), scale: rateScale(reads + writes), palette: palette)
            rowValue(rate("↓", snapshot.network?.read, palette.good, palette: palette), rate("↑", snapshot.network?.write, palette.accent2, palette: palette), top: cursor, right: right, pair: true)
            cursor -= Self.rowHeight
        }
        if enabled.contains(.disk) {
            beginRow()
            text("磁盘空间", x: left, y: cursor - 17, width: 120, size: 10.5, weight: .semibold, color: palette.tertiary, palette: palette)
            infoButton.isHidden = false
            infoButton.frame = NSRect(x: right - 13, y: cursor - 19, width: 13, height: 13)
            infoButton.contentTintColor = showsCapacityExplanation ? palette.secondary : palette.tertiary
            cursor -= Self.capacityHeadingHeight
            if showsCapacityExplanation {
                text("可清除为系统估算，已包含在可用中。", x: left, y: cursor - 10, width: right - left, size: 9.5, color: palette.tertiary, palette: palette)
                text("数值可能与 Finder 不同；本模块不执行清理。", x: left, y: cursor - 24, width: right - left, size: 9.5, color: palette.tertiary, palette: palette)
                cursor -= Self.explanationHeight
            }
            for (index, space) in snapshot.diskSpaces.enumerated() {
                if index > 0 { beginRow() }
                drawDiskSpace(space, rates: snapshot.diskRates[space.volume.id], top: cursor, palette: palette)
                cursor -= Self.capacityRowHeight
            }
        }
        var description = snapshot.summaryEntries(enabled: enabled.subtracting([.disk])).map(\.text)
        if enabled.contains(.disk) {
            description += snapshot.diskSpaces.map { capacityDescription($0, rates: snapshot.diskRates[$0.volume.id]) }
        }
        setAccessibilityValue(description.joined(separator: "，"))
        toolTip = "压力参考值＝100－系统内存余量百分比（kern.memorystatus_level），采用 Stats 相同口径。颜色与下方状态仍来自 macOS 真实压力等级，不按百分比分档，也不是内存占用率。接口不可用时显示—，不使用简化估算替代。趋势线为最近 \(SystemMonitor.historyLimit) 次采样。"
    }

    private func drawDiskSpace(_ space: MonitorVolumeSpace, rates: MonitorRates?, top: CGFloat, palette: ClockPalette) {
        let left: CGFloat = 22
        let right = bounds.width - 22
        let barWidth = right - left - 175
        let available = space.capacity?.available
        let value = space.capacity.map { capacity in
            styled([(available == nil ? "" : "≈ ", 10, .regular, palette.tertiary),
                    (monitorCapacitySize(available ?? capacity.free), 14, .semibold, palette.primary)], palette: palette)
        } ?? styled([("—", 12, .medium, palette.tertiary)], palette: palette)
        let total = space.capacity.map { styled([("共 " + monitorCapacitySize($0.total), 9.5, .regular, palette.tertiary)], palette: palette) }
        let titleWidth = right - left - ceil(value.size().width) - 12
        let read = diskRateText(rates?.read).replacingOccurrences(of: " ", with: "")
        let write = diskRateText(rates?.write).replacingOccurrences(of: " ", with: "")
        let speeds = styled([("读 ", 9.5, .medium, palette.good), (read, 9.5, .medium, palette.secondary),
                             ("   写 ", 9.5, .medium, palette.accent2), (write, 9.5, .medium, palette.secondary)], palette: palette)
        let speedWidth = ceil(speeds.size().width)
        let nameWidth = drawTextLine(space.volume.title, palette.text(11, .medium, color: palette.secondary), x: left, baseline: top - 16, width: titleWidth - speedWidth - 8)
        speeds.draw(with: NSRect(x: left + nameWidth + 8, y: top - 16, width: speedWidth + 2, height: 0), options: [], context: nil)
        let bar = NSRect(x: left, y: top - 29, width: barWidth, height: 6)
        capacityBar(space.capacity, rect: bar, palette: palette)
        rowValue(value, total, top: top, right: right)
        guard let capacity = space.capacity else {
            text("容量未知", x: left, y: top - 44, width: titleWidth, size: 9.5, color: palette.tertiary, palette: palette)
            return
        }
        let ratio = (available == nil ? "空闲 " : "可用≈") + String(format: "%.0f%%", capacity.availablePercent ?? capacity.freePercent)
        text(ratio, x: bar.maxX + 8, y: top - 30, width: 62, size: 9.5, color: palette.tertiary, palette: palette, digits: true)
        let legendBaseline = top - 44
        let purgeable = capacity.purgeable.map { "可清除 ≈ " + monitorCapacitySize($0) } ?? "可清除未知"
        hatch(NSRect(x: left, y: legendBaseline, width: 8, height: 8), color: available == nil ? palette.tertiary : palette.good, rounded: true)
        let purgeableWidth = drawTextLine(purgeable, palette.text(9.5, color: palette.secondary, digits: true), x: left + 12, baseline: legendBaseline, width: 135)
        let freeX = left + 24 + purgeableWidth
        palette.good.setFill()
        NSBezierPath(roundedRect: NSRect(x: freeX, y: legendBaseline, width: 8, height: 8), xRadius: 2, yRadius: 2).fill()
        text("空闲 " + monitorCapacitySize(capacity.free), x: freeX + 12, y: legendBaseline, width: right - freeX - 12, size: 9.5, color: palette.secondary, palette: palette, digits: true)
    }

    private func diskRateText(_ speed: Double?) -> String {
        speed.map { monitorSize($0, rate: true) } ?? "—"
    }

    private func capacityDescription(_ space: MonitorVolumeSpace, rates: MonitorRates?) -> String {
        let io = "，读 \(diskRateText(rates?.read))，写 \(diskRateText(rates?.write))"
        guard let capacity = space.capacity else { return space.volume.title + " 容量未知" + io }
        let free = "空闲 " + monitorCapacitySize(capacity.free)
        let available = capacity.available.map { "可用约 " + monitorCapacitySize($0) + "，" + free } ?? free
        let purgeable = capacity.purgeable.map { "可清除约 " + monitorCapacitySize($0) } ?? "可清除未知"
        return "\(space.volume.title) \(available)，共 \(monitorCapacitySize(capacity.total))，\(purgeable)" + io
    }

    /// 收起时的一行摘要：名称用浅色、数值用正文色；字体与自检中的宽度测量一致。
    private func drawSummary(_ snapshot: MonitorSnapshot, enabled: Set<MonitorMetric>, palette: ClockPalette) {
        let entries = snapshot.summaryEntries(enabled: enabled)
        let measure = palette.text(10, .medium, color: palette.secondary, digits: true)
        let widths = entries.map { ceil(($0.text as NSString).size(withAttributes: measure).width) + 1 }
        let gap = entries.count > 1 ? max(4, (bounds.width - 30 - widths.reduce(0, +)) / CGFloat(entries.count - 1)) : 0
        let baseline = round(bounds.height / 2 - 4)
        var origin: CGFloat = 15
        for (index, entry) in entries.enumerated() {
            let split = entry.text.firstIndex { "0123456789≈—".contains($0) } ?? entry.text.endIndex
            let name = String(entry.text[..<split])
            let value = String(entry.text[split...])
            let nameColor: NSColor = name.hasPrefix("↓") ? palette.good : name.hasPrefix("↑") ? palette.accent2 : palette.tertiary
            let valueColor = entry.metric == .memory ? pressureColor(snapshot.memoryPressure, palette: palette) : palette.primary
            let line = NSMutableAttributedString(string: name, attributes: palette.text(10, .medium, color: nameColor, digits: true))
            line.append(NSAttributedString(string: value, attributes: palette.text(10, .medium, color: valueColor, digits: true)))
            line.draw(with: NSRect(x: origin, y: baseline, width: widths[index] + 2, height: 0), options: [], context: nil)
            origin += widths[index] + gap
        }
        setAccessibilityValue(entries.map { entry in
            switch entry.metric {
            case .memory: return "内存压力参考值 " + entry.text.replacingOccurrences(of: "压力", with: "") + "，系统等级 " + (snapshot.memoryPressure?.title ?? "未知")
            case .disk: return "系统盘剩余比例 " + entry.text.replacingOccurrences(of: "盘余", with: "")
            default: return entry.text
            }
        }.joined(separator: "，"))
        toolTip = "压力≈：100－系统内存余量百分比（Stats 口径），不是内存占用率；颜色来自系统真实压力等级。接口不可用时显示—，不回退到简化估算。盘余≈：系统盘可用比例（含可清除估算），不随所选磁盘变化。"
    }

    // MARK: - 行内元素

    private func rowLabel(_ name: String, sub: String?, subColor: NSColor, top: CGFloat, width: CGFloat, palette: ClockPalette) {
        let left: CGFloat = 22
        if let sub = sub {
            text(name, x: left, y: top - 16, width: width, size: 11, weight: .medium, color: palette.secondary, palette: palette)
            text(sub, x: left, y: top - 29, width: width, size: 9.5, color: subColor, palette: palette, digits: true)
        } else {
            text(name, x: left, y: top - 23, width: width, size: 11, weight: .medium, color: palette.secondary, palette: palette)
        }
    }

    /// 右列：单个主值垂直居中；两行时主值在上、补充信息在下；成对数值（上下行）等大。
    private func rowValue(_ main: NSAttributedString, _ second: NSAttributedString?, top: CGFloat, right: CGFloat, pair: Bool = false) {
        func draw(_ string: NSAttributedString, baseline: CGFloat) {
            let width = ceil(string.size().width)
            string.draw(with: NSRect(x: right - width, y: baseline, width: width + 2, height: 0), options: [], context: nil)
        }
        if let second = second {
            draw(main, baseline: top - (pair ? 16 : 17))
            draw(second, baseline: top - 30)
        } else {
            draw(main, baseline: top - 24)
        }
    }

    private func styled(_ parts: [(String, CGFloat, NSFont.Weight, NSColor)], palette: ClockPalette) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (string, size, weight, color) in parts {
            result.append(NSAttributedString(string: string, attributes: palette.text(size, weight, color: color, digits: true)))
        }
        return result
    }

    private func rate(_ prefix: String, _ value: Double?, _ color: NSColor, palette: ClockPalette) -> NSAttributedString {
        styled([(prefix + " ", 10.5, .semibold, color), (value.map { monitorSize($0, rate: true) } ?? "—", 11.5, .semibold, palette.primary)], palette: palette)
    }

    private func rateScale(_ values: [Double?]) -> Double {
        max(64_000, (values.compactMap { $0 }.filter { $0.isFinite }.max() ?? 0) * 1.15)
    }

    private func text(_ string: String, x: CGFloat, y: CGFloat, width: CGFloat, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor, palette: ClockPalette, right: Bool = false, digits: Bool = false) {
        drawTextLine(string, palette.text(size, weight, color: color, digits: digits), x: x, baseline: y, width: width, alignRight: right)
    }

    /// 趋势线：最新采样贴右侧，历史向左延伸；百分比固定 0–100，速率按可见范围自动缩放。
    private func sparkline(_ series: [[Double?]], colors: [NSColor], rect: NSRect, scale: Double, palette: ClockPalette) {
        palette.tint(0.1).setFill()
        NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: 1).fill()
        let step = rect.width / CGFloat(max(1, SystemMonitor.historyLimit - 1))
        for (index, values) in series.enumerated() {
            let color = colors[index]
            let points: [NSPoint?] = values.enumerated().map { offset, value in
                guard let value = value, value.isFinite else { return nil }
                let x = rect.maxX - CGFloat(values.count - 1 - offset) * step
                return NSPoint(x: x, y: rect.minY + 1 + (rect.height - 3) * CGFloat(min(1, max(0, value / scale))))
            }
            var runs: [[NSPoint]] = []
            var current: [NSPoint] = []
            for point in points {
                if let point = point { current.append(point) } else if !current.isEmpty { runs.append(current); current = [] }
            }
            if !current.isEmpty { runs.append(current) }
            for run in runs where run.count > 1 {
                if index == 0 {
                    let area = NSBezierPath()
                    area.move(to: NSPoint(x: run[0].x, y: rect.minY + 1))
                    run.forEach { area.line(to: $0) }
                    area.line(to: NSPoint(x: run[run.count - 1].x, y: rect.minY + 1))
                    area.close()
                    NSGradient(starting: color.withAlphaComponent(0.32), ending: color.withAlphaComponent(0.02))?.draw(in: area, angle: -90)
                }
                let line = NSBezierPath()
                line.move(to: run[0])
                run.dropFirst().forEach { line.line(to: $0) }
                line.lineWidth = 1.25
                line.lineJoinStyle = .round
                line.lineCapStyle = .round
                color.setStroke()
                line.stroke()
            }
            if let last = points.last, let point = last {
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4)).fill()
            }
        }
    }

    private func pressureColor(_ pressure: MonitorMemoryPressure?, palette: ClockPalette) -> NSColor {
        switch pressure {
        case .normal: return palette.ok
        case .warning: return palette.warn
        case .critical: return palette.critical
        case nil: return palette.tertiary
        }
    }

    /// 容量条：底色为已用；右端为可用＝条纹（可清除估算）＋实色（空闲）。
    private func capacityBar(_ capacity: MonitorCapacity?, rect: NSRect, palette: ClockPalette) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2).addClip()
        palette.tint(capacity == nil ? 0.1 : 0.22).setFill()
        rect.fill()
        if let capacity = capacity {
            let total = Double(capacity.total)
            let freeWidth = rect.width * CGFloat(Double(capacity.free) / total)
            let purgeWidth = rect.width * CGFloat(Double(capacity.purgeable ?? 0) / total)
            let freeRect = NSRect(x: rect.maxX - freeWidth, y: rect.minY, width: freeWidth, height: rect.height)
            hatch(NSRect(x: freeRect.minX - purgeWidth, y: rect.minY, width: purgeWidth, height: rect.height), color: palette.good, rounded: false)
            palette.good.setFill()
            freeRect.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func hatch(_ rect: NSRect, color: NSColor, rounded: Bool) {
        guard rect.width > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        (rounded ? NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2) : NSBezierPath(rect: rect)).addClip()
        color.withAlphaComponent(0.22).setFill()
        rect.fill()
        color.withAlphaComponent(0.9).setStroke()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            let stripe = NSBezierPath()
            stripe.move(to: NSPoint(x: x, y: rect.minY))
            stripe.line(to: NSPoint(x: x + rect.height, y: rect.maxY))
            stripe.lineWidth = 1
            stripe.stroke()
            x += 3
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    @objc private func toggleExplanation() { showsCapacityExplanation.toggle(); controller?.applySettings() }
    override func rightMouseDown(with event: NSEvent) {
        guard let menu = controller?.makeMenu() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}
