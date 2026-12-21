import Foundation
import Darwin
import IOKit
import DiskArbitration
import SystemConfiguration

enum MonitorMetric: String, CaseIterable {
    case cpu, memory, network, disk

    var title: String {
        switch self {
        case .cpu: return "CPU 占用"
        case .memory: return "内存压力"
        case .network: return "网络上下行"
        case .disk: return "磁盘空间与读写"
        }
    }
}

struct MonitorConfiguration: Equatable {
    static let capacityVolumesKey = "monitorCapacityVolumes"

    var enabled: Set<MonitorMetric> = Set(MonitorMetric.allCases)
    var interval: TimeInterval = 2
    var capacityVolumeIDs: Set<String> = []
    var interface = ""

    init() {}

    init(defaults: UserDefaults) {
        enabled = Set(MonitorMetric.allCases.filter { !defaults.bool(forKey: "monitorDisabled_" + $0.rawValue) })
        let stored = defaults.double(forKey: "monitorInterval")
        interval = [1.0, 2.0, 5.0].contains(stored) ? stored : 2
        capacityVolumeIDs = Set(defaults.stringArray(forKey: Self.capacityVolumesKey) ?? [])
        interface = defaults.string(forKey: "monitorInterface") ?? ""
    }

    func capacityVolumes(from volumes: [MonitorVolume]) -> [MonitorVolume] {
        volumes.filter { $0.id == "system" || ($0.canSelectCapacity && capacityVolumeIDs.contains($0.capacityID)) }
    }
}

struct MonitorVolume: Equatable {
    static let system: MonitorVolume = {
        let dataPath = "/System/Volumes/Data"
        let path = FileManager.default.fileExists(atPath: dataPath) ? dataPath : "/"
        return MonitorVolume(id: "system", title: "系统盘", url: URL(fileURLWithPath: path, isDirectory: true))
    }()

    let id: String
    let title: String
    let url: URL
    var uuid: String? = nil
    var isReadOnly = false

    var capacityID: String { uuid.map { "uuid:" + $0.lowercased() } ?? id }
    var canSelectCapacity: Bool { id != "system" && !isReadOnly }
}

struct MonitorVolumeSpace {
    let volume: MonitorVolume
    let capacity: MonitorCapacity?
}

struct MonitorCapacity {
    let total: Int64
    let free: Int64
    let available: Int64?
    var purgeable: Int64? { available.map { $0 - free } }
    var availablePercent: Double? { available.map { Double($0) / Double(total) * 100 } }
    var freePercent: Double { Double(free) / Double(total) * 100 }

    init?(total: Int64, free: Int64, important: Int64?) {
        guard total > 0, free >= 0, free <= total else { return nil }
        self.total = total
        self.free = free
        available = important.flatMap { $0 >= free && $0 <= total ? $0 : nil }
    }
}

enum MonitorMemoryPressure: Int32 {
    case normal = 1, warning = 2, critical = 4

    var title: String {
        switch self {
        case .normal: return "正常"
        case .warning: return "偏高"
        case .critical: return "严重"
        }
    }
}

struct MonitorRates {
    let read: Double
    let write: Double
}

struct MonitorCounters {
    let identity: String
    let time: TimeInterval
    let read: UInt64
    let write: UInt64

    func rates(since previous: MonitorCounters?) -> MonitorRates? {
        guard let previous = previous, previous.identity == identity,
              time > previous.time, time - previous.time <= 30,
              read >= previous.read, write >= previous.write else { return nil }
        let elapsed = time - previous.time
        return MonitorRates(read: Double(read - previous.read) / elapsed, write: Double(write - previous.write) / elapsed)
    }
}

struct MonitorSnapshot {
    var cpu: Double?
    var memoryUsed: UInt64?
    var memoryTotal: UInt64 = ProcessInfo.processInfo.physicalMemory
    var memoryPressure: MonitorMemoryPressure?
    var memoryAvailablePercent: Int32?
    var memoryPressurePercent: Double? {
        guard let available = memoryAvailablePercent, (0...100).contains(available) else { return nil }
        return Double(100 - available)
    }
    var network: MonitorRates?
    var networkName = "未连接"
    var networkConnected = false
    var diskSpaces = [MonitorVolumeSpace(volume: .system, capacity: nil)]
    var diskRates: [String: MonitorRates] = [:]
    var systemCapacity: MonitorCapacity? { diskSpaces.first { $0.volume.id == "system" }?.capacity }
    var sampled = false

    func summaryEntries(enabled: Set<MonitorMetric>) -> [(metric: MonitorMetric, text: String)] {
        var entries: [(metric: MonitorMetric, text: String)] = []
        if enabled.contains(.cpu) { entries.append((.cpu, "CPU " + (cpu.map { String(format: "%.0f%%", $0) } ?? "—"))) }
        if enabled.contains(.memory) { entries.append((.memory, "压力" + (memoryPressurePercent.map { String(format: "≈%.0f%%", $0) } ?? "—"))) }
        if enabled.contains(.network) {
            entries.append((.network, "↓" + (network.map { monitorSize($0.read, compact: true) } ?? "—")))
            entries.append((.network, "↑" + (network.map { monitorSize($0.write, compact: true) } ?? "—")))
        }
        if enabled.contains(.disk) {
            entries.append((.disk, "盘余" + (systemCapacity?.availablePercent.map { String(format: "≈%.0f%%", $0) } ?? "—")))
        }
        return entries
    }
}

struct MonitorTrendSample {
    let cpu: Double?
    let memoryPressurePercent: Double?
    let network: MonitorRates?

    init(_ snapshot: MonitorSnapshot) {
        cpu = snapshot.cpu
        memoryPressurePercent = snapshot.memoryPressurePercent
        network = snapshot.network
    }
}

func monitorSize(_ bytes: Double, rate: Bool = false, compact: Bool = false) -> String {
    guard bytes.isFinite, bytes >= 0 else { return "—" }
    let units = compact ? ["B", "K", "M", "G", "T"] : ["B", "KB", "MB", "GB", "TB"]
    var value = bytes
    var unit = 0
    while value >= 1000 && unit < units.count - 1 { value /= 1000; unit += 1 }
    let digits = unit == 0 || value >= 100 ? 0 : value >= 10 ? 1 : 2
    let number = String(format: "%.*f", digits, value)
    return number + (compact ? "" : " ") + units[unit] + (rate && !compact ? "/s" : "")
}

func monitorCapacitySize(_ bytes: Int64) -> String {
    if bytes >= 1_000_000_000_000 { return String(format: "%.2f TB", Double(bytes) / 1_000_000_000_000) }
    return String(format: "%.2f GB", Double(bytes) / 1_000_000_000)
}

final class MonitorDiskReader {
    private var services: [UInt64: io_registry_entry_t] = [:]
    private var volumeServices: [String: UInt64] = [:]
    private var previous: [UInt64: MonitorCounters] = [:]
    private let session = DASessionCreate(kCFAllocatorDefault)

    deinit { reset() }

    func reset() { bind(volumes: []) }

    private func statistics(_ entry: io_registry_entry_t) -> (UInt64, UInt64)? {
        guard let values = IORegistryEntryCreateCFProperty(entry, "Statistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
              let read = values["Bytes (Read)"] as? NSNumber,
              let write = values["Bytes (Write)"] as? NSNumber else { return nil }
        return (read.uint64Value, write.uint64Value)
    }

    private func resolveDriver(for volume: MonitorVolume) -> (id: UInt64, service: io_registry_entry_t)? {
        guard let session = session,
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, volume.url as CFURL) else { return nil }
        let media = DADiskCopyIOMedia(disk)
        guard media != 0 else { return nil }
        defer { IOObjectRelease(media) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(media, kIOServicePlane, IOOptionBits(kIORegistryIterateParents | kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var candidate = IOIteratorNext(iterator)
        while candidate != 0 {
            var identifier: UInt64 = 0
            if statistics(candidate) != nil, IORegistryEntryGetRegistryEntryID(candidate, &identifier) == KERN_SUCCESS {
                return (identifier, candidate)
            }
            IOObjectRelease(candidate)
            candidate = IOIteratorNext(iterator)
        }
        return nil
    }

    func bind(volumes: [MonitorVolume]) {
        var nextServices: [UInt64: io_registry_entry_t] = [:]
        var nextBindings: [String: UInt64] = [:]
        for volume in volumes {
            guard let driver = resolveDriver(for: volume) else { continue }
            if nextServices[driver.id] == nil { nextServices[driver.id] = driver.service }
            else { IOObjectRelease(driver.service) }
            nextBindings[volume.id] = driver.id
        }
        for service in services.values { IOObjectRelease(service) }
        services = nextServices
        volumeServices = nextBindings
        previous = previous.filter { nextServices[$0.key] != nil }
    }

    func sample(at time: TimeInterval) -> [String: MonitorRates] {
        var driverRates: [UInt64: MonitorRates] = [:]
        for (identifier, service) in services {
            guard let values = statistics(service) else { previous[identifier] = nil; continue }
            let current = MonitorCounters(identity: String(identifier), time: time, read: values.0, write: values.1)
            driverRates[identifier] = current.rates(since: previous[identifier])
            previous[identifier] = current
        }
        return volumeServices.reduce(into: [:]) { rates, binding in
            rates[binding.key] = driverRates[binding.value]
        }
    }
}

final class SystemSampler {
    private var previousCPU: (ticks: [UInt32], time: TimeInterval)?
    private var previousNetwork: MonitorCounters?
    private let diskReader = MonitorDiskReader()
    private var selectedCapacityVolumes: Set<String> = []
    private var capacityTime: TimeInterval?
    private var cachedSpaces: [MonitorVolumeSpace] = []
    private var cachedInterfaces: [(id: String, title: String)] = []
    private var interfaceTime: TimeInterval?
    private let store = SCDynamicStoreCreate(kCFAllocatorDefault, "FloatingClock" as CFString, nil, nil)

    static func volumes() -> [MonitorVolume] {
        let manager = FileManager.default
        var result: [MonitorVolume] = []
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeIsLocalKey, .volumeIsBrowsableKey, .volumeUUIDStringKey, .volumeIsReadOnlyKey]
        for url in manager.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? [] {
            guard url.path.hasPrefix("/Volumes/"), let values = try? url.resourceValues(forKeys: keys),
                  values.volumeIsLocal == true, values.volumeIsBrowsable != false else { continue }
            result.append(MonitorVolume(id: url.path, title: values.volumeName ?? url.lastPathComponent, url: url,
                                        uuid: values.volumeUUIDString, isReadOnly: values.volumeIsReadOnly == true))
        }
        return [.system] + result.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    static func interfaces() -> [(id: String, title: String)] {
        guard let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return [] }
        return interfaces.compactMap { interface in
            guard let name = SCNetworkInterfaceGetBSDName(interface) as String?,
                  let type = SCNetworkInterfaceGetInterfaceType(interface) as String?,
                  type == (kSCNetworkInterfaceTypeIEEE80211 as String) || type == (kSCNetworkInterfaceTypeEthernet as String) else { return nil }
            let title = type == (kSCNetworkInterfaceTypeIEEE80211 as String) ? "Wi-Fi" : "以太网"
            return (id: name, title: title + " · " + name)
        }.sorted { $0.id < $1.id }
    }

    func reset() {
        previousCPU = nil
        previousNetwork = nil
        capacityTime = nil
        interfaceTime = nil
        diskReader.reset()
    }

    private func cpu(at time: TimeInterval) -> Double? {
        var statistics = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let status = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard status == KERN_SUCCESS else { previousCPU = nil; return nil }
        let ticks = [statistics.cpu_ticks.0, statistics.cpu_ticks.1, statistics.cpu_ticks.2, statistics.cpu_ticks.3]
        defer { previousCPU = (ticks, time) }
        guard let previous = previousCPU, time > previous.time, time - previous.time <= 30 else { return nil }
        let deltas = zip(ticks, previous.ticks).map { UInt64($0 &- $1) }
        let total = deltas.reduce(0, +)
        guard total > 0 else { return nil }
        return min(100, max(0, Double(total - deltas[2]) / Double(total) * 100))
    }

    private func memoryPressure() -> MonitorMemoryPressure? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0,
              size == MemoryLayout<Int32>.size else { return nil }
        return MonitorMemoryPressure(rawValue: level)
    }

    private func memoryAvailablePercent() -> Int32? {
        var available: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_level", &available, &size, nil, 0) == 0,
              size == MemoryLayout<Int32>.size, (0...100).contains(available) else { return nil }
        return available
    }

    private func memory() -> UInt64? {
        var statistics = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let status = withUnsafeMutablePointer(to: &statistics) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard status == KERN_SUCCESS else { return nil }
        var pageSize: vm_size_t = 0
        guard host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS else { return nil }
        let application = UInt64(statistics.internal_page_count) > UInt64(statistics.purgeable_count) ? UInt64(statistics.internal_page_count) - UInt64(statistics.purgeable_count) : 0
        let wired = UInt64(statistics.wire_count) * UInt64(pageSize)
        let compressed = UInt64(statistics.compressor_page_count) * UInt64(pageSize)
        let used = application * UInt64(pageSize) + wired + compressed
        return min(ProcessInfo.processInfo.physicalMemory, used)
    }

    private func networkCounters() -> [String: (read: UInt64, write: UInt64)] {
        var query: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var length = 0
        guard sysctl(&query, u_int(query.count), nil, &length, nil, 0) == 0, length > 0 else { return [:] }
        var data = Data(count: length)
        let status = data.withUnsafeMutableBytes { sysctl(&query, u_int(query.count), $0.baseAddress, &length, nil, 0) }
        guard status == 0 else { return [:] }
        var result: [String: (UInt64, UInt64)] = [:]
        var offset = 0
        while offset + 4 <= length {
            var messageLength: UInt16 = 0
            withUnsafeMutableBytes(of: &messageLength) { _ = data.copyBytes(to: $0, from: offset..<(offset + 2)) }
            let size = Int(messageLength)
            guard size >= 4, offset + size <= length else { break }
            if data[offset + 3] == UInt8(RTM_IFINFO2), size >= MemoryLayout<if_msghdr2>.size {
                var header = if_msghdr2()
                withUnsafeMutableBytes(of: &header) { _ = data.copyBytes(to: $0, from: offset..<(offset + MemoryLayout<if_msghdr2>.size)) }
                if header.ifm_flags & IFF_UP != 0 && header.ifm_flags & IFF_LOOPBACK == 0 {
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(header.ifm_index), &name) != nil {
                        result[String(cString: name)] = (header.ifm_data.ifi_ibytes, header.ifm_data.ifi_obytes)
                    }
                }
            }
            offset += size
        }
        return result
    }

    private func primaryInterface(candidates: [String: (read: UInt64, write: UInt64)], configured: String) -> String? {
        if !configured.isEmpty { return candidates[configured] == nil ? nil : configured }
        let physical = Set(cachedInterfaces.map { $0.id })
        if let store = store {
            for key in ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] {
                if let values = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                   let name = values["PrimaryInterface"] as? String, physical.contains(name), candidates[name] != nil { return name }
            }
            for name in physical.sorted() where candidates[name] != nil {
                if let values = SCDynamicStoreCopyValue(store, "State:/Network/Interface/\(name)/Link" as CFString) as? [String: Any], values["Active"] as? Bool == true { return name }
            }
        }
        return nil
    }

    private func capacity(for url: URL) -> MonitorCapacity? {
        let volumeURL = URL(fileURLWithPath: url.path, isDirectory: true)
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        let values = (try? volumeURL.resourceValues(forKeys: keys)) ?? (try? volumeURL.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]))
        guard let total = values?.volumeTotalCapacity, let free = values?.volumeAvailableCapacity else { return nil }
        return MonitorCapacity(total: Int64(total), free: Int64(free), important: values?.volumeAvailableCapacityForImportantUsage)
    }

    func sample(_ configuration: MonitorConfiguration, forceCapacity: Bool = false) -> MonitorSnapshot {
        let time = ProcessInfo.processInfo.systemUptime
        var snapshot = MonitorSnapshot()
        snapshot.sampled = true
        if configuration.enabled.contains(.cpu) { snapshot.cpu = cpu(at: time) } else { previousCPU = nil }
        if configuration.enabled.contains(.memory) {
            snapshot.memoryPressure = memoryPressure()
            snapshot.memoryAvailablePercent = memoryAvailablePercent()
            snapshot.memoryUsed = memory()
        }
        if configuration.enabled.contains(.network) {
            if forceCapacity || interfaceTime == nil || time - (interfaceTime ?? 0) >= 60 {
                cachedInterfaces = Self.interfaces()
                interfaceTime = time
            }
            let candidates = networkCounters()
            if let interface = primaryInterface(candidates: candidates, configured: configuration.interface), let counts = candidates[interface] {
                let current = MonitorCounters(identity: interface, time: time, read: counts.read, write: counts.write)
                snapshot.network = current.rates(since: previousNetwork)
                snapshot.networkConnected = true
                snapshot.networkName = cachedInterfaces.first { $0.id == interface }?.title.components(separatedBy: " · ").first ?? interface
                previousNetwork = current
            } else { previousNetwork = nil }
        } else { previousNetwork = nil }
        if configuration.enabled.contains(.disk) {
            if forceCapacity || selectedCapacityVolumes != configuration.capacityVolumeIDs || capacityTime == nil || time - (capacityTime ?? 0) >= 60 {
                selectedCapacityVolumes = configuration.capacityVolumeIDs
                let volumes = configuration.capacityVolumes(from: Self.volumes())
                cachedSpaces = volumes.map { MonitorVolumeSpace(volume: $0, capacity: capacity(for: $0.url)) }
                capacityTime = time
                diskReader.bind(volumes: volumes)
            }
            snapshot.diskSpaces = cachedSpaces
            snapshot.diskRates = diskReader.sample(at: ProcessInfo.processInfo.systemUptime)
        } else { diskReader.reset(); capacityTime = nil; snapshot.diskSpaces = [] }
        return snapshot
    }
}

final class SystemMonitor {
    private let queue = DispatchQueue(label: "local.floatingclock.system-monitor", qos: .utility)
    private lazy var sampler = SystemSampler()
    private var timer: DispatchSourceTimer?
    private var generation = 0
    private var inFlight = false
    private var pendingCapacity = false
    private var suspended = false
    private(set) var configuration = MonitorConfiguration()
    private(set) var snapshot = MonitorSnapshot()
    /// 最近若干次采样，仅供界面绘制趋势线；更换配置或休眠后清空。
    static let historyLimit = 60
    private(set) var history: [MonitorTrendSample] = []
    var onChange: (() -> Void)?

    private func record(_ value: MonitorSnapshot) {
        snapshot = value
        history.append(MonitorTrendSample(value))
        if history.count > Self.historyLimit { history.removeFirst(history.count - Self.historyLimit) }
    }

    func configure(_ value: MonitorConfiguration) {
        guard value != configuration || (timer == nil && !value.enabled.isEmpty && !suspended) else { return }
        configuration = value
        history.removeAll()
        pendingCapacity = false
        generation += 1
        timer?.cancel()
        timer = nil
        queue.async { self.sampler.reset() }
        guard !suspended, !value.enabled.isEmpty else { return }
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now() + value.interval, repeating: value.interval, leeway: .milliseconds(150))
        source.setEventHandler { [weak self] in self?.refresh() }
        timer = source
        source.resume()
        refresh(forceCapacity: true)
    }

    func refresh(forceCapacity: Bool = false) {
        guard !suspended, !configuration.enabled.isEmpty else { return }
        if inFlight { pendingCapacity = pendingCapacity || forceCapacity; return }
        inFlight = true
        let current = configuration
        let token = generation
        queue.async {
            let result = self.sampler.sample(current, forceCapacity: forceCapacity)
            DispatchQueue.main.async {
                self.inFlight = false
                guard token == self.generation else { self.refresh(forceCapacity: true); return }
                self.record(result)
                self.onChange?()
                if self.pendingCapacity {
                    self.pendingCapacity = false
                    self.refresh(forceCapacity: true)
                }
            }
        }
    }

    func useTestSnapshot(_ value: MonitorSnapshot) {
        precondition(CommandLine.arguments.contains("--monitor-ui-self-test"))
        record(value)
    }

    func setSuspended(_ value: Bool) {
        suspended = value
        pendingCapacity = false
        history.removeAll()
        generation += 1
        timer?.cancel()
        timer = nil
        queue.async { self.sampler.reset() }
        if !value { configure(configuration) }
    }
}
