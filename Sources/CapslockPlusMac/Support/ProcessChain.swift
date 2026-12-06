import Foundation
import Darwin

/// 本机进程启动链：从系统进程表沿 ppid 上溯到 pid 1。
enum ProcessChain {
    /// 从本机进程表向上走到 pid 1；返回 [(pid, name)]，最外层在前。
    /// 读不到进程表或遇到环时返回空数组（或半截链），不抛错。
    static func ancestors(of pid: pid_t, limit: Int = 8) -> [(pid: pid_t, name: String)] {
        guard pid > 0, limit > 0 else { return [] }

        var table: [pid_t: (ppid: pid_t, name: String)] = [:]
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }

        let stride = MemoryLayout<kinfo_proc>.stride
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: max(size / stride + 16, 1))
        var actual = procs.count * stride
        if sysctl(&mib, 4, &procs, &actual, nil, 0) != 0 {
            // 进程数在两次调用之间变大时内核会更新所需大小，按更大值再试一次。
            let needed = max(size, actual)
            procs = [kinfo_proc](repeating: kinfo_proc(), count: max(needed / stride + 64, 1))
            actual = procs.count * stride
            guard sysctl(&mib, 4, &procs, &actual, nil, 0) == 0 else { return [] }
        }

        size = actual
        let count = min(max(size / stride, 0), procs.count)
        for index in 0..<count {
            let info = procs[index]
            let entryPID = info.kp_proc.p_pid
            guard entryPID > 0 else { continue }
            let name = withUnsafeBytes(of: info.kp_proc.p_comm) { raw -> String in
                let bytes = raw.prefix { $0 != 0 }
                return String(bytes: bytes, encoding: .utf8) ?? ""
            }
            table[entryPID] = (info.kp_eproc.e_ppid, name.isEmpty ? "\(entryPID)" : name)
        }

        var chain: [(pid: pid_t, name: String)] = []
        var current = pid
        var seen = Set<pid_t>()
        while current > 0, chain.count < limit {
            guard !seen.contains(current) else { break }
            seen.insert(current)
            guard let entry = table[current] else { break }
            chain.append((current, entry.name))
            if current == 1 { break }
            let parent = entry.ppid
            if parent <= 0 || parent == current { break }
            current = parent
        }
        return Array(chain.reversed())
    }

    /// `launchd(1) → zsh(456) → CapslockPlusMac(1234)`；没有可读链时返回 nil。
    static func summary(of pid: pid_t, limit: Int = 8) -> String? {
        let chain = ancestors(of: pid, limit: limit)
        guard !chain.isEmpty else { return nil }
        return chain.map { "\($0.name)(\($0.pid))" }.joined(separator: " → ")
    }
}
