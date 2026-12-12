import Foundation
import IOKit

/// 每进程 GPU 时间占比。
/// 数据源：IOAccelerator 服务的 IOService 子节点（各进程的 GPU user client），
/// 属性 IOUserClientCreator 给 pid、AppUsage[].accumulatedGPUTime 给累计纳秒。
///
/// 这是一条累加量：进程启动至今的 GPU 时间，必须两次快照相减才能得到本区间用量。
/// 百分比 = 增量 / 采样间隔 × 100，上限 100。
/// 它表示「GPU 在多大比例的时间里在为这个进程干活」，不是「GPU 算力的百分之几」——
/// 多个并发进程各自都占同一段时间，所以百分比加起来会超过 100。
///
/// 按 registry entry ID 记账：client 关闭时时间不会倒退，新 client 也不会把
/// 启动以来的历史时间一次性算进这一秒。
final class GpuUsageSampler {
    private var lastClients: [UInt64: (pid: Int32, ns: UInt64)] = [:]

    struct Snapshot {
        /// pid -> 本区间 GPU 时间占比（0...100）
        var percent: [Int32: Double] = [:]
        /// 全部 client 的本区间 GPU 时间总和，用于功耗分摊
        var totalNs: UInt64 = 0
        /// 是否有任何 client（没有 → UI 显示 —，不是 0%）
        var available: Bool = false
        /// 本条快照读到的 client 数，自检对照用
        var clientCount: Int = 0
    }

    func sample(elapsed: TimeInterval) -> Snapshot {
        var snapshot = Snapshot()
        // 间隔无效时连基线都不动，避免把两次读数挤进一个错误的时间窗
        guard elapsed > 0 else { return snapshot }

        let clients = Self.readClients()
        snapshot.clientCount = clients.count
        snapshot.available = !clients.isEmpty
        guard snapshot.available else {
            // 读失败或真的没有 client：丢掉基线，下一次读到 client 时从 0 开始
            lastClients = [:]
            return snapshot
        }

        var gains: [Int32: UInt64] = [:]
        var next: [UInt64: (pid: Int32, ns: UInt64)] = [:]
        next.reserveCapacity(clients.count)

        for client in clients {
            var gain: UInt64 = 0
            if let previous = lastClients[client.entryID],
               previous.pid == client.pid,
               client.ns >= previous.ns {
                gain = client.ns - previous.ns
            }
            // 先建 0 项：有 client 但没干活 → 0%，没有 client → 压根不在字典里（—）
            gains[client.pid, default: 0] &+= gain
            snapshot.totalNs &+= gain
            next[client.entryID] = (client.pid, client.ns)
        }
        lastClients = next

        for (pid, gain) in gains {
            // gain 是纳秒，elapsed 是秒：先换成秒再算比例，少除 1e9 会把 4% 算成 4e9% 再被 100 截断
            snapshot.percent[pid] = min(100, Double(gain) / 1e9 / elapsed * 100)
        }
        return snapshot
    }

    // MARK: - IORegistry

    private struct Client {
        let entryID: UInt64
        let pid: Int32
        let ns: UInt64
    }

    private static func readClients() -> [Client] {
        guard let matching = IOServiceMatching("IOAccelerator") else { return [] }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return []
        }
        defer { IOObjectRelease(iterator) }

        var clients: [Client] = []
        while true {
            let accelerator = IOIteratorNext(iterator)
            if accelerator == 0 { break }
            readChildren(of: accelerator, into: &clients)
            IOObjectRelease(accelerator)
        }
        return clients
    }

    /// 每个 accelerator 的 IOService 子节点就是某个进程的 GPU user client
    private static func readChildren(of accelerator: io_object_t, into clients: inout [Client]) {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &iterator) == KERN_SUCCESS else {
            return
        }
        defer { IOObjectRelease(iterator) }

        while true {
            let child = IOIteratorNext(iterator)
            if child == 0 { break }
            if let client = clientInfo(child) { clients.append(client) }
            IOObjectRelease(child)
        }
    }

    private static func clientInfo(_ entry: io_object_t) -> Client? {
        guard let creatorRef = IORegistryEntryCreateCFProperty(
            entry, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0
        ) else { return nil }
        let creator = creatorRef.takeRetainedValue()
        guard let text = creator as? String, let pid = parsePID(text) else { return nil }

        var entryID: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(entry, &entryID) == KERN_SUCCESS else { return nil }
        return Client(entryID: entryID, pid: pid, ns: gpuNanoseconds(entry))
    }

    /// `"pid 631, WindowServer"` → 631
    private static func parsePID(_ text: String) -> Int32? {
        guard text.hasPrefix("pid "), let comma = text.firstIndex(of: ",") else { return nil }
        let start = text.index(text.startIndex, offsetBy: 4)
        guard start < comma else { return nil }
        return Int32(text[start..<comma].trimmingCharacters(in: .whitespaces))
    }

    /// AppUsage 里每个命令队列一项，累加它们的 accumulatedGPUTime（纳秒）
    private static func gpuNanoseconds(_ entry: io_object_t) -> UInt64 {
        guard let usageRef = IORegistryEntryCreateCFProperty(
            entry, "AppUsage" as CFString, kCFAllocatorDefault, 0
        ) else { return 0 }
        let usage = usageRef.takeRetainedValue()
        guard let array = usage as? [Any] else { return 0 }

        var total: UInt64 = 0
        for item in array {
            guard let dict = item as? [String: Any],
                  let number = dict["accumulatedGPUTime"] as? NSNumber else { continue }
            let ns = number.uint64Value
            if ns > 0 { total &+= ns }
        }
        return total
    }
}
