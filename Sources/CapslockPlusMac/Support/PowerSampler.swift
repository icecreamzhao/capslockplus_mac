import Foundation
import CoreFoundation
import Darwin

/// 一次整机功耗读数，单位瓦特。
struct PowerReading {
    let cpu: Double
    let gpu: Double
    let ane: Double
    let ram: Double
    var chip: Double { cpu + gpu + ane + ram }
}

/// 用 libIOReport 的私有 Energy Model 计数器估算整机功耗。
///
/// 不需要 root：`libIOReport.dylib` 里的函数没有公开头文件，所以用 dlopen + dlsym
/// 逐个取指针。任何一步失败都让 `isAvailable` 保持 false，调用方当作"没有功耗数据"，
/// 不退化成 0W 显示。
final class PowerSampler {
    private typealias CopyAllChannelsFn = @convention(c) (UInt64, UInt64) -> UnsafeMutableRawPointer?
    private typealias CreateSubscriptionFn = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?,
        UInt64, UnsafeMutableRawPointer?
    ) -> UnsafeMutableRawPointer?
    private typealias CreateSamplesFn = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?
    ) -> UnsafeMutableRawPointer?
    private typealias CreateSamplesDeltaFn = @convention(c) (
        UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?
    ) -> UnsafeMutableRawPointer?
    private typealias ChannelGetStringFn = @convention(c) (UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
    private typealias SimpleGetIntegerFn = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Int64

    private static let energyGroup = "Energy Model"

    private var handle: UnsafeMutableRawPointer?
    private var copyAllChannels: CopyAllChannelsFn?
    private var createSubscription: CreateSubscriptionFn?
    private var createSamples: CreateSamplesFn?
    private var createSamplesDelta: CreateSamplesDeltaFn?
    private var channelGetGroup: ChannelGetStringFn?
    private var channelGetName: ChannelGetStringFn?
    private var channelGetUnit: ChannelGetStringFn?
    private var simpleGetInteger: SimpleGetIntegerFn?

    /// 订阅常驻：IOReportCreateSubscription 一次，后续每帧只 CreateSamples。
    private var subscription: UnsafeMutableRawPointer?
    private var subscribedChannels: UnsafeMutableRawPointer?
    private var previousSample: UnsafeMutableRawPointer?
    private var previousAt: Date?

    private(set) var isAvailable = false
    private(set) var unavailableReason: String?
    /// 最近一次有效读数的采样间隔（秒），给 --power-probe 打印 dt 用。
    private(set) var lastInterval: TimeInterval = 0

    init() {
        guard let library = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW) else {
            unavailableReason = "cannot open libIOReport.dylib"
            return
        }
        handle = library

        guard let symbolAll = dlsym(library, "IOReportCopyAllChannels"),
              let symbolCreateSubscription = dlsym(library, "IOReportCreateSubscription"),
              let symbolCreateSamples = dlsym(library, "IOReportCreateSamples"),
              let symbolCreateDelta = dlsym(library, "IOReportCreateSamplesDelta"),
              let symbolGetGroup = dlsym(library, "IOReportChannelGetGroup"),
              let symbolGetName = dlsym(library, "IOReportChannelGetChannelName"),
              let symbolGetUnit = dlsym(library, "IOReportChannelGetUnitLabel"),
              let symbolGetInteger = dlsym(library, "IOReportSimpleGetIntegerValue") else {
            unavailableReason = "missing IOReport symbols"
            return
        }

        copyAllChannels = unsafeBitCast(symbolAll, to: CopyAllChannelsFn.self)
        createSubscription = unsafeBitCast(symbolCreateSubscription, to: CreateSubscriptionFn.self)
        createSamples = unsafeBitCast(symbolCreateSamples, to: CreateSamplesFn.self)
        createSamplesDelta = unsafeBitCast(symbolCreateDelta, to: CreateSamplesDeltaFn.self)
        channelGetGroup = unsafeBitCast(symbolGetGroup, to: ChannelGetStringFn.self)
        channelGetName = unsafeBitCast(symbolGetName, to: ChannelGetStringFn.self)
        channelGetUnit = unsafeBitCast(symbolGetUnit, to: ChannelGetStringFn.self)
        simpleGetInteger = unsafeBitCast(symbolGetInteger, to: SimpleGetIntegerFn.self)

        guard configureSubscription() else { return }
        isAvailable = true
    }

    deinit {
        release(previousSample)
        release(subscription)
        release(subscribedChannels)
        if let handle { dlclose(handle) }
    }

    // MARK: - 订阅

    private func configureSubscription() -> Bool {
        guard let copyAllChannels,
              let createSubscription,
              let createSamples,
              let channelGetGroup else {
            unavailableReason = "missing IOReport functions"
            return false
        }

        guard let allPointer = copyAllChannels(0, 0) else {
            unavailableReason = "IOReportCopyAllChannels returned nil"
            return false
        }
        let all = Unmanaged<NSDictionary>.fromOpaque(allPointer).takeRetainedValue()
        guard let rawChannels = all["IOReportChannels"] as? [Any] else {
            unavailableReason = "IOReportChannels missing"
            return false
        }

        // 只订阅 Energy Model：其它组的 channel 也用不上，留着只会让每帧变大。
        var energyChannels: [NSDictionary] = []
        for item in rawChannels {
            guard let channel = item as? NSDictionary else { continue }
            let pointer = Unmanaged.passUnretained(channel).toOpaque()
            guard string(from: channelGetGroup(pointer)) == Self.energyGroup else { continue }
            energyChannels.append(channel)
        }
        guard !energyChannels.isEmpty else {
            unavailableReason = "Energy Model has no channels"
            return false
        }

        guard let desired = all.mutableCopy() as? NSMutableDictionary else {
            unavailableReason = "cannot copy IOReport channels"
            return false
        }
        desired["IOReportChannels"] = NSArray(array: energyChannels as [Any])
        let desiredPointer = Unmanaged.passRetained(desired).toOpaque()
        defer { Unmanaged<NSMutableDictionary>.fromOpaque(desiredPointer).release() }

        var subscribed: UnsafeMutableRawPointer?
        let created = createSubscription(nil, desiredPointer, &subscribed, 0, nil)
        guard let created, let subscribed else {
            release(created)
            release(subscribed)
            unavailableReason = "IOReportCreateSubscription failed"
            return false
        }
        self.subscription = created
        subscribedChannels = subscribed

        // 立刻取第一帧作为基线；失败也不致命，第一次 read() 会自己补上。
        if let first = createSamples(created, subscribed, nil) {
            previousSample = first
            previousAt = Date()
        }
        return true
    }

    // MARK: - 采样

    func read() -> PowerReading? {
        guard isAvailable,
              let createSamples,
              let createSamplesDelta,
              let channelGetGroup,
              let channelGetName,
              let channelGetUnit,
              let simpleGetInteger,
              let subscription,
              let subscribedChannels,
              let current = createSamples(subscription, subscribedChannels, nil) else {
            return nil
        }

        let now = Date()
        guard let previous = previousSample, let previousAt else {
            release(previousSample)
            previousSample = current
            self.previousAt = now
            return nil
        }

        guard let delta = createSamplesDelta(previous, current, nil) else {
            release(previous)
            previousSample = current
            self.previousAt = now
            return nil
        }
        defer { release(delta) }

        // 睡眠/唤醒会造成超大间隔，夹到 30s；太短的间隔夹到 0.2s，避免除以近零。
        let dt = min(max(now.timeIntervalSince(previousAt), 0.2), 30.0)
        lastInterval = dt

        var cpu = 0.0
        var gpu = 0.0
        var ane = 0.0
        var ram = 0.0

        // delta 的每个 value 本身就是一个 channel 字典。
        let deltaDictionary = Unmanaged<NSDictionary>.fromOpaque(delta).takeUnretainedValue()
        for value in deltaDictionary.allValues {
            guard let channel = value as? NSDictionary else { continue }
            let pointer = Unmanaged.passUnretained(channel).toOpaque()
            guard string(from: channelGetGroup(pointer)) == Self.energyGroup else { continue }

            let name = string(from: channelGetName(pointer)) ?? ""
            let unit = (string(from: channelGetUnit(pointer)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let divisor: Double
            switch unit {
            case "mJ": divisor = 1e3
            case "uJ": divisor = 1e6
            case "nJ": divisor = 1e9
            default: continue                       // 认不出单位就跳过这条
            }

            let watts = max(Double(simpleGetInteger(pointer, 0)) / dt / divisor, 0)
            if name == "GPU Energy" {
                gpu += watts
            } else if name.hasSuffix("CPU Energy") {   // Ultra 上是 DIE_x_CPU Energy
                cpu += watts
            } else if name.hasPrefix("ANE") {
                ane += watts
            } else if name.hasPrefix("DRAM") {
                ram += watts
            } else if name.hasPrefix("DCS") {
                continue                                // 电源子系统，不计入整机
            }
        }

        release(previous)
        previousSample = current
        self.previousAt = now

        // 防假数据：Energy Model 会冻住再一次性补跳。
        let chip = cpu + gpu + ane + ram
        guard chip > 0, chip <= 500 else { return nil }
        return PowerReading(cpu: min(max(cpu, 0), chip),
                            gpu: min(max(gpu, 0), chip),
                            ane: min(max(ane, 0), chip),
                            ram: min(max(ram, 0), chip))
    }

    // MARK: - CF 辅助

    private func string(from pointer: UnsafeMutableRawPointer?) -> String? {
        guard let pointer else { return nil }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }

    private func release(_ pointer: UnsafeMutableRawPointer?) {
        guard let pointer else { return }
        Unmanaged<CFTypeRef>.fromOpaque(pointer).release()
    }
}
