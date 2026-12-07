import Foundation
import Darwin

/// 一个 launchd job 的来源信息：label、所在域、plist 和日志路径。
struct LaunchdSource {
    let label: String
    let domain: String
    var plistPath: String? = nil
    var stdoutPath: String? = nil
    var stderrPath: String? = nil
    var program: String? = nil

    /// 详情面板里的「来源」行。
    var sourceField: ProcessDetail.Field {
        .init(label: "来源", value: "launchd · \(label)")
    }

    /// 详情面板里跟在「启动链」后面的 plist / 日志行。
    var trailingFields: [ProcessDetail.Field] {
        var fields: [ProcessDetail.Field] = []
        if let plistPath {
            fields.append(.init(label: "plist", value: plistPath))
        }
        var logs: [String] = []
        if let stdoutPath { logs.append("\(stdoutPath)（stdout）") }
        if let stderrPath { logs.append("\(stderrPath)（stderr）") }
        if !logs.isEmpty {
            fields.append(.init(label: "日志", value: logs.joined(separator: " / ")))
        }
        return fields
    }
}

/// 按需查询进程的 launchd 来源。查询自带 5 分钟缓存，面板关闭时清空。
///
/// 判定顺序对齐 witr 的 launchd_darwin.go：
/// 1. `launchctl blame <pid>` 直接给出 "gui/501/com.foo" 这类 label 时命中；
/// 2. 否则扫一遍 `launchctl list`，找 PID 列匹配的行。
enum LaunchdSourceLookup {
    private static let launchctl = "/bin/launchctl"
    private static let cacheTTL: TimeInterval = 5 * 60
    private static let domains: Set<String> = ["system", "gui", "user", "login"]

    private struct CacheEntry {
        let source: LaunchdSource?
        let at: Date
    }

    private static let lock = NSLock()
    private static var cache: [pid_t: CacheEntry] = [:]
    private static var queryCount = 0
    private static var launchctlCallCount = 0
    /// 清缓存时递增；在途查询回来时如果 epoch 变了就不再写回缓存。
    private static var epoch: UInt64 = 0

    /// 点开详情时调用；命中缓存不再执行 launchctl。
    static func source(of pid: pid_t) -> LaunchdSource? {
        guard pid > 0 else { return nil }

        lock.lock()
        if let entry = cache[pid], Date().timeIntervalSince(entry.at) < cacheTTL {
            let cached = entry.source
            lock.unlock()
            return cached
        }
        let startEpoch = epoch
        lock.unlock()

        let result = lookup(pid)

        lock.lock()
        if epoch == startEpoch {
            cache[pid] = CacheEntry(source: result, at: Date())
            queryCount += 1
        }
        lock.unlock()
        return result
    }

    /// 详情面板关闭时调用。
    static func clearCache() {
        lock.lock()
        cache.removeAll()
        queryCount = 0
        launchctlCallCount = 0
        epoch &+= 1
        lock.unlock()
    }

    /// 自检用：实际执行过多少次查询（缓存命中不计）。
    static var debugLookupCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return queryCount
    }

    /// 探针用：本次清缓存后真正跑过多少次 launchctl（blame / list 各算一次，缓存命中不计）。
    static var lookupCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return launchctlCallCount
    }

    // MARK: - 查询

    private static func lookup(_ pid: pid_t) -> LaunchdSource? {
        guard let label = label(of: pid) else { return nil }
        let domain = label.split(separator: "/").first.map { String($0) } ?? ""
        var source = LaunchdSource(label: label, domain: domain)

        guard let path = plistPath(for: label) else { return source }
        source.plistPath = path
        guard let data = FileManager.default.contents(atPath: path),
              let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let plist = object as? [String: Any] else {
            return source
        }

        source.stdoutPath = plist["StandardOutPath"] as? String
        source.stderrPath = plist["StandardErrorPath"] as? String
        if let arguments = plist["ProgramArguments"] as? [String], let first = arguments.first {
            source.program = first
        } else {
            source.program = plist["Program"] as? String
        }
        return source
    }

    /// blame 先给 domain 形式的 label；给的是原因（speculative 等）时退回 list 扫描。
    private static func label(of pid: pid_t) -> String? {
        if let output = runLaunchctl(["blame", "\(pid)"]),
           let first = output.split(separator: "\n").first(where: { line in
               line.contains(where: { !$0.isWhitespace })
           }) {
            let candidate = String(first).trimmingCharacters(in: .whitespaces)
            if isDomainLabel(candidate) {
                return candidate
            }
        }

        guard let output = runLaunchctl(["list"]) else { return nil }
        let pidText = "\(pid)"
        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            let tabs = line.components(separatedBy: "\t")
            if tabs.count >= 3, tabs[0] == pidText {
                let label = tabs.dropFirst(2).joined(separator: "\t")
                    .trimmingCharacters(in: .whitespaces)
                if !label.isEmpty { return label }
            }

            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if words.count >= 3, String(words[0]) == pidText {
                let label = words.dropFirst(2).joined(separator: " ")
                if !label.isEmpty { return label }
            }
        }
        return nil
    }

    private static func isDomainLabel(_ text: String) -> Bool {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return false }
        return domains.contains(String(parts[0]))
    }

    // MARK: - plist

    private static func plistPath(for label: String) -> String? {
        // label 可能带 domain，例如 gui/501/com.foo；文件名只取最后一段。
        let name = label.split(separator: "/").last.map { String($0) } ?? label
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/Library/LaunchDaemons/\(name).plist",
            "/Library/LaunchAgents/\(name).plist",
            "\(home)/Library/LaunchAgents/\(name).plist",
            "/System/Library/LaunchDaemons/\(name).plist",
            "/System/Library/LaunchAgents/\(name).plist",
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
    }

    // MARK: - 子进程

    private static func noteLaunchctlCall() {
        lock.lock()
        launchctlCallCount += 1
        lock.unlock()
    }

    /// 用绝对路径执行 /bin/launchctl，2 秒超时；任何失败都返回 nil。
    private static func runLaunchctl(_ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchctl)
        process.arguments = arguments

        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        noteLaunchctlCall()
        do {
            try process.run()
        } catch {
            return nil
        }

        // 边跑边读，避免 launchctl 输出超过管道缓冲时子进程卡住。
        let group = DispatchGroup()
        group.enter()
        var output = Data()
        DispatchQueue.global(qos: .userInitiated).async {
            output = stdout.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        if group.wait(timeout: .now() + 2) == .timedOut {
            if process.isRunning { process.terminate() }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            _ = group.wait(timeout: .now() + 0.5)
            return nil
        }

        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: output, encoding: .utf8)
    }
}
