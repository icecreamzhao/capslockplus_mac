import Foundation

// MARK: - capsql-api 数据模型

/// `GET /v1/devices` 的一行
struct RemoteDevice: Decodable {
    let id: String
    let hostname: String
    let hardware: String
    let os: String
    let agentVersion: String
    let lastSeen: Date?
    let instanceCount: Int

    enum CodingKeys: String, CodingKey {
        case id, hostname, hardware, os
        case agentVersion = "agent_version"
        case lastSeen = "last_seen"
        case instanceCount = "instance_count"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = RemoteDecoding.string(container, .id) ?? ""
        hostname = RemoteDecoding.string(container, .hostname) ?? ""
        hardware = RemoteDecoding.string(container, .hardware) ?? ""
        os = RemoteDecoding.string(container, .os) ?? ""
        agentVersion = RemoteDecoding.string(container, .agentVersion) ?? ""
        lastSeen = RemoteDecoding.date(container, .lastSeen)
        instanceCount = RemoteDecoding.int(container, .instanceCount) ?? 0
    }
}

/// `GET /v1/host`：设备级 CPU / 内存快照。
/// `cpu_percent` / `mem_percent` 是 0–100 的百分数；任何字段都可能是 null，
/// 缺失就保持 nil，绝不合成 0。
struct RemoteHost: Decodable {
    var cpuPercent: Double?
    var memPercent: Double?
    var gpuPercent: Double?
    /// Linux 的原始读数（如 `"0@1000000000Hz"`），Windows 为 nil。
    var gpuRaw: String?
    var cores: Int?
    var load1: Double?
    var uptime: Int?

    enum CodingKeys: String, CodingKey {
        case cores, load1, uptime
        case cpuPercent = "cpu_percent"
        case memPercent = "mem_percent"
        case gpuPercent = "gpu_percent"
        case gpuRaw = "gpu_raw"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cpuPercent = RemoteDecoding.double(container, .cpuPercent)
        memPercent = RemoteDecoding.double(container, .memPercent)
        gpuPercent = RemoteDecoding.double(container, .gpuPercent)
        gpuRaw = RemoteDecoding.optionalString(container, .gpuRaw)
        cores = RemoteDecoding.int(container, .cores)
        load1 = RemoteDecoding.double(container, .load1)
        uptime = RemoteDecoding.int(container, .uptime)
    }
}

/// `GET /v1/devices/{hostname}/processes` 的一行
struct RemoteProcess: Decodable {
    let deviceID: String
    let hostname: String
    let instanceID: Int64
    let name: String
    let pid: Int32
    let userName: String?
    let startedAt: Date?
    let exePath: String?
    let ports: [UInt16]
    let lastSeen: Date?
    let cpu: Double
    let rss: UInt64
    let footprint: UInt64?
    let threads: Int
    let openFiles: Int
    let netRX: UInt64
    let netTX: UInt64
    let netRXRate: Double
    let netTXRate: Double
    /// 进程 GPU 占用 0...100；没有 GPU client 的进程没有这个键，保持 nil。
    let gpu: Double?

    enum CodingKeys: String, CodingKey {
        case name, pid, ports, cpu, rss, footprint, threads, gpu
        case deviceID = "device_id"
        case hostname
        case instanceID = "instance_id"
        case userName = "user_name"
        case startedAt = "started_at"
        case exePath = "exe_path"
        case lastSeen = "last_seen"
        case openFiles = "open_files"
        case netRX = "net_rx"
        case netTX = "net_tx"
        case netRXRate = "net_rx_rate"
        case netTXRate = "net_tx_rate"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = RemoteDecoding.string(container, .deviceID) ?? ""
        hostname = RemoteDecoding.string(container, .hostname) ?? ""
        instanceID = RemoteDecoding.int64(container, .instanceID) ?? 0
        name = RemoteDecoding.string(container, .name) ?? ""
        pid = RemoteDecoding.int32(container, .pid) ?? 0
        userName = RemoteDecoding.optionalString(container, .userName)
        startedAt = RemoteDecoding.date(container, .startedAt)
        exePath = RemoteDecoding.optionalString(container, .exePath)
        ports = RemoteDecoding.ports(container, .ports)
        lastSeen = RemoteDecoding.date(container, .lastSeen)
        cpu = RemoteDecoding.double(container, .cpu) ?? 0
        rss = RemoteDecoding.uint64(container, .rss) ?? 0
        footprint = RemoteDecoding.uint64(container, .footprint)
        threads = RemoteDecoding.int(container, .threads) ?? 0
        openFiles = RemoteDecoding.int(container, .openFiles) ?? 0
        netRX = RemoteDecoding.uint64(container, .netRX) ?? 0
        netTX = RemoteDecoding.uint64(container, .netTX) ?? 0
        netRXRate = RemoteDecoding.double(container, .netRXRate) ?? 0
        netTXRate = RemoteDecoding.double(container, .netTXRate) ?? 0
        gpu = RemoteDecoding.double(container, .gpu)
    }
}

/// `GET /v1/instances/{instance_id}`：进程行 + 父进程、结束时间、启动参数
struct RemoteInstanceDetail: Decodable {
    let process: RemoteProcess
    let ppid: Int32?
    let endedAt: Date?
    let argv: [String]

    enum CodingKeys: String, CodingKey {
        case ppid, argv
        case endedAt = "ended_at"
    }

    init(from decoder: Decoder) throws {
        process = try RemoteProcess(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ppid = RemoteDecoding.int32(container, .ppid)
        endedAt = RemoteDecoding.date(container, .endedAt)
        argv = RemoteDecoding.strings(container, .argv)
    }

    /// 拼成详情面板的字段，顺序对齐本机 `ProcessInspector.inspect` 的观感
    func makeProcessDetail() -> ProcessDetail {
        var fields: [ProcessDetail.Field] = []
        func add(_ label: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            fields.append(.init(label: label, value: value))
        }

        add("名称", process.name)
        add("PID", "\(process.pid)")
        add("父进程 PID", ppid.map { "\($0)" } ?? "—")
        add("用户", process.userName ?? "—")
        add("可执行文件", process.exePath ?? "—")
        if let started = process.startedAt {
            let uptime = Date().timeIntervalSince(started)
            add("启动时间", "\(Self.timestamp(started))（已运行 \(ProcessInspector.duration(uptime))）")
        } else {
            add("启动时间", "—")
        }
        if !argv.isEmpty { add("启动参数", argv.joined(separator: " ")) }
        add("CPU", String(format: "%.1f%%", process.cpu))
        add("内存(RSS)", SystemFormat.bytes(process.rss))
        add("物理内存", process.footprint.flatMap { $0 > 0 ? SystemFormat.bytes($0) : nil } ?? "—")
        add("线程", "\(process.threads)")
        add("打开文件", "\(process.openFiles)")
        add("监听端口", process.ports.isEmpty ? "—" : process.ports.map { "\($0)" }.joined(separator: ", "))
        add("累计下载", SystemFormat.bytes(process.netRX))
        add("累计上传", SystemFormat.bytes(process.netTX))
        add("下载速率", SystemFormat.rate(process.netRXRate))
        add("上传速率", SystemFormat.rate(process.netTXRate))
        if let last = process.lastSeen { add("最后上报时间", Self.timestamp(last)) }
        return ProcessDetail(pid: process.pid, fields: fields, executablePath: nil)
    }

    private static func timestamp(_ date: Date) -> String {
        RemoteTime.displayFormatter.string(from: date)
    }
}

/// `GET /v1/instances/{id}/chain?depth=8` 的启动链条目
struct RemoteChainEntry: Decodable {
    let pid: Int
    let name: String
    let user: String?
}

/// 启动来源：systemd unit / launchd 等
struct RemoteChainSource: Decodable {
    let type: String?
    let name: String?
    let unitFile: String?
    let logs: String?

    enum CodingKeys: String, CodingKey {
        case type, name, logs
        case unitFile = "unit_file"
    }
}

/// `GET /v1/instances/{id}/chain`：进程启动链 + 启动来源
struct RemoteChain: Decodable {
    let pid: Int
    let name: String
    let engine: String
    let elapsedMS: Int?
    let source: RemoteChainSource?
    let chain: [RemoteChainEntry]
    let warnings: [String]?

    enum CodingKeys: String, CodingKey {
        case pid, name, engine, source, chain, warnings
        case elapsedMS = "elapsed_ms"
    }

    /// `systemd(1) → tmux: server(1048) → hermes(1156)`。
    /// 超过 8 项时保留开头两项 + 省略号 + 最后两项。
    var pathText: String {
        let items = chain.map { "\($0.name)(\($0.pid))" }
        let visible: [String]
        if items.count > 8 {
            visible = Array(items.prefix(2)) + ["…"] + Array(items.suffix(2))
        } else {
            visible = items
        }
        var text = visible.joined(separator: " → ")
        if engine != "witr" {
            text += "（\(engine) 回落）"
        }
        return text
    }

    /// `systemd · hermes-gateway.service`
    var sourceText: String? {
        guard let source else { return nil }
        let parts = [source.type, source.name].compactMap { value -> String? in
            guard let value, !value.isEmpty else { return nil }
            return value
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 插进详情面板的字段；source 为空时整块跳过。
    var detailFields: [ProcessDetail.Field] {
        guard let source else { return [] }
        var fields: [ProcessDetail.Field] = []
        if let sourceText {
            fields.append(.init(label: "来源", value: sourceText))
        }
        if !chain.isEmpty {
            fields.append(.init(label: "启动链", value: pathText))
        }
        if let unitFile = source.unitFile, !unitFile.isEmpty {
            fields.append(.init(label: "单元文件", value: unitFile))
        }
        if let logs = source.logs, !logs.isEmpty {
            fields.append(.init(label: "日志", value: logs))
        }
        return fields
    }
}

/// `GET /healthz` 的宽松解码：不同 agent 版本字段名不完全一致。
struct RemoteHealth: Decodable {
    let hostname: String
    let processes: Int

    enum CodingKeys: String, CodingKey {
        case hostname, processes, count
        case processCount = "process_count"
    }

    init(hostname: String, processes: Int) {
        self.hostname = hostname
        self.processes = processes
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hostname = RemoteDecoding.string(container, .hostname) ?? ""
        processes = RemoteDecoding.int(container, .processes)
            ?? RemoteDecoding.int(container, .processCount)
            ?? RemoteDecoding.int(container, .count) ?? 0
    }
}

// MARK: - 客户端

final class RemoteClient {
    static let shared = RemoteClient()

    static let defaultBase = "http://192.168.8.101:8787"
    static let defaultPeers = ["http://192.168.8.231:8788", "http://192.168.8.117:8788"]

    /// 成功端点上的 hostname → base，`fetchProcesses` 用它只问那一台
    static var hostToBase: [String: String] = [:]
    /// 失败端点：base → 中文错误摘要
    static var lastFailures: [String: String] = [:]
    /// 进程 instance_id → base，详情优先问记住的那一台
    static var instanceToBase: [Int64: String] = [:]

    /// base URL：优先 `UserDefaults["telemetry.serverURL"]`，没有就用家里/公司都通的默认地址
    static var base: String {
        normalizedBase(UserDefaults.standard.string(forKey: "telemetry.serverURL") ?? defaultBase)
    }

    /// 各个对等端点。只有用户显式配置过 `UserDefaults["telemetry.serverURL"]` 时，
    /// 才把该地址（base）排在最前面；默认板子地址不再自动参与。
    /// `UserDefaults["telemetry.peerURLs"]`（逗号分隔）覆盖默认对等端点。
    static var peers: [String] {
        var candidates: [String] = []
        if let raw = UserDefaults.standard.string(forKey: "telemetry.serverURL"),
           let server = normalizedPeer(raw) {
            candidates.append(server)
        }
        if let raw = UserDefaults.standard.string(forKey: "telemetry.peerURLs") {
            candidates.append(contentsOf: raw.split(separator: ",", omittingEmptySubsequences: false).map(String.init))
        } else {
            candidates.append(contentsOf: defaultPeers)
        }

        var result: [String] = []
        var seen = Set<String>()
        for candidate in candidates {
            guard let peer = normalizedPeer(candidate), !seen.contains(peer) else { continue }
            seen.insert(peer)
            result.append(peer)
        }
        return result.isEmpty ? defaultPeers : result
    }

    static func normalizedBase(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { value = defaultBase }
        while value.hasSuffix("/") { value.removeLast() }
        if value.isEmpty { value = defaultBase }
        return value
    }

    private static func normalizedPeer(_ raw: String) -> String? {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// 下拉框里的「上次上报距今」，例如 `8m`
    static func compactAge(_ seconds: TimeInterval) -> String {
        let value = max(Int(seconds), 0)
        if value < 60 { return "\(value)s" }
        if value < 3600 { return "\(value / 60)m" }
        if value < 86_400 { return "\(value / 3600)h" }
        return "\(value / 86_400)d"
    }

    static func summary(of error: Error) -> String {
        if let error = error as? RemoteClientError {
            return error.errorDescription ?? "请求失败"
        }
        if error is DecodingError { return "返回数据格式不符" }
        if let error = error as? URLError {
            switch error.code {
            case .timedOut: return "请求超时"
            case .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed: return "无法连接主机"
            case .notConnectedToInternet: return "网络不可用"
            case .networkConnectionLost: return "连接中断"
            case .secureConnectionFailed, .serverCertificateUntrusted: return "TLS 校验失败"
            default: return error.localizedDescription
            }
        }
        return error.localizedDescription
    }

    private let session: URLSession

    private init() {
        let configuration = URLSessionConfiguration.ephemeral
        // macOS 默认走系统代理；本机 HTTP_PROXY 指向 192.168.8.1:7890，
        // 内网请求会被代理接走变成 502/超时，所以显式清空代理设置。
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 5
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = ["Accept": "application/json"] as [AnyHashable: Any]
        session = URLSession(configuration: configuration)
    }

    func fetchDevices(completion: @escaping (Result<[RemoteDevice], Error>) -> Void) {
        let peers = Self.peers
        Self.lastFailures = [:]
        queryAll(peers, path: "/v1/devices") { (results: [String: Result<[RemoteDevice], Error>]) in
            var winners: [String: (base: String, device: RemoteDevice)] = [:]
            var failures: [String: Error] = [:]
            var anySuccess = false

            for base in peers {
                guard let result = results[base] else { continue }
                switch result {
                case .success(let devices):
                    anySuccess = true
                    for device in devices where !device.hostname.isEmpty {
                        if let current = winners[device.hostname] {
                            if Self.isNewer(device, than: current.device) {
                                winners[device.hostname] = (base, device)
                            }
                        } else {
                            winners[device.hostname] = (base, device)
                        }
                    }
                case .failure(let error):
                    failures[base] = error
                }
            }

            var failureText: [String: String] = [:]
            for (base, error) in failures {
                failureText[base] = Self.summary(of: error)
            }
            Self.lastFailures = failureText
            for (hostname, entry) in winners {
                Self.hostToBase[hostname] = entry.base
            }

            if !anySuccess, let firstError = Self.firstFailure(in: peers, results: results) {
                completion(.failure(firstError))
                return
            }
            let devices = winners.values.map { $0.device }.sorted { $0.hostname < $1.hostname }
            completion(.success(devices))
        }
    }

    func fetchProcesses(hostname: String, limit: Int = 500,
                        maxAgeMinutes: Int = 40,
                        completion: @escaping (Result<[RemoteProcess], Error>) -> Void) {
        let encoded = Self.encodePathComponent(hostname)
        let path = "/v1/devices/\(encoded)/processes?limit=\(limit)&max_age_minutes=\(maxAgeMinutes)"
        // 已经知道这台设备在哪个端点，就只问那一台；否则并行问所有端点。
        let candidates = Self.hostToBase[hostname].map { [$0] } ?? Self.peers

        queryAll(candidates, path: path) { (results: [String: Result<[RemoteProcess], Error>]) in
            var picked: (base: String, processes: [RemoteProcess])?
            var firstSuccess: (base: String, processes: [RemoteProcess])?
            var firstError: Error?
            for base in candidates {
                guard let result = results[base] else { continue }
                switch result {
                case .success(let processes):
                    if firstSuccess == nil { firstSuccess = (base, processes) }
                    if picked == nil, !processes.isEmpty { picked = (base, processes) }
                case .failure(let error):
                    if firstError == nil { firstError = error }
                }
            }

            if let chosen = picked {
                Self.hostToBase[hostname] = chosen.base
                for process in chosen.processes where process.instanceID != 0 {
                    Self.instanceToBase[process.instanceID] = chosen.base
                }
                completion(.success(chosen.processes))
            } else if let empty = firstSuccess {
                // 端点通了但还没有样本：不回填映射，让 max_age_minutes=0 的回退能继续问其它端点
                completion(.success(empty.processes))
            } else {
                completion(.failure(firstError ?? RemoteClientError.emptyResponse))
            }
        }
    }

    /// `/v1/host` 是 agent 自身的主机快照；和 `fetchProcesses` 一样，
    /// 已知 hostname 对应哪个端点就只问那一台，否则并行问所有端点。
    /// `base` 仅供探针直接指定端点，正常界面调用传 nil。
    func fetchHost(hostname: String, base: String? = nil,
                   completion: @escaping (Result<RemoteHost, Error>) -> Void) {
        let path = "/v1/host"
        let candidates = base.map { [$0] } ?? Self.hostToBase[hostname].map { [$0] } ?? Self.peers

        queryAll(candidates, path: path) { (results: [String: Result<RemoteHost, Error>]) in
            var picked: RemoteHost?
            var firstError: Error?
            for peer in candidates {
                guard let result = results[peer] else { continue }
                switch result {
                case .success(let host):
                    if picked == nil { picked = host }
                case .failure(let error):
                    if firstError == nil { firstError = error }
                }
            }

            if let host = picked {
                // hostname→端点的映射由进程列表建立，这里只读不写，避免把
                // “先回答的端点”误当成这台设备所在的端点。
                completion(.success(host))
            } else {
                completion(.failure(firstError ?? RemoteClientError.emptyResponse))
            }
        }
    }

    func fetchInstance(id: Int64, completion: @escaping (Result<RemoteInstanceDetail, Error>) -> Void) {
        let path = "/v1/instances/\(id)"
        guard let remembered = Self.instanceToBase[id] else {
            fetchInstanceAcross(Self.peers, path: path, id: id, fallbackError: nil, completion: completion)
            return
        }

        get(path, base: remembered) { (result: Result<RemoteInstanceDetail, Error>) in
            switch result {
            case .success(let detail):
                completion(.success(detail))
            case .failure(let error):
                // 记忆的端点 404 / 失联时，再并行问其它端点
                let others = Self.peers.filter { $0 != remembered }
                self.fetchInstanceAcross(others, path: path, id: id,
                                         fallbackError: error, completion: completion)
            }
        }
    }

    /// 启动链查询：服务端可能要 exec 一次 witr，超时给 5 秒。
    /// 路由和详情一致：优先问记住的端点，失败再并行问其它端点。
    static func fetchChain(instanceID: Int64,
                           completion: @escaping (Result<RemoteChain, Error>) -> Void) {
        let path = "/v1/instances/\(instanceID)/chain?depth=8"
        guard let remembered = instanceToBase[instanceID] else {
            fetchChainAcross(peers, path: path, id: instanceID, fallbackError: nil, completion: completion)
            return
        }

        shared.get(path, base: remembered, timeout: 5) { (result: Result<RemoteChain, Error>) in
            switch result {
            case .success(let chain):
                completion(.success(chain))
            case .failure(let error):
                let others = peers.filter { $0 != remembered }
                fetchChainAcross(others, path: path, id: instanceID,
                                 fallbackError: error, completion: completion)
            }
        }
    }

    func fetchHealth(base: String? = nil, timeout: TimeInterval = 3,
                     completion: @escaping (Result<RemoteHealth, Error>) -> Void) {
        let target = base ?? Self.base
        guard let url = URL(string: target + "/healthz") else {
            DispatchQueue.main.async { completion(.failure(RemoteClientError.invalidBase)) }
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData

        session.dataTask(with: request) { data, response, error in
            let result: Result<RemoteHealth, Error>
            if let error {
                result = .failure(error)
            } else if let http = response as? HTTPURLResponse,
                      !(200..<300).contains(http.statusCode) {
                result = .failure(RemoteClientError.http(http.statusCode))
            } else if let data {
                // 有的 agent 返回 JSON，有的只回纯文本 "ok"
                if let health = try? JSONDecoder().decode(RemoteHealth.self, from: data) {
                    result = .success(health)
                } else {
                    result = .success(RemoteHealth(hostname: "", processes: 0))
                }
            } else {
                result = .failure(RemoteClientError.emptyResponse)
            }
            DispatchQueue.main.async { completion(result) }
        }.resume()
    }

    // MARK: - 内部

    private func get<T: Decodable>(_ path: String,
                                   base: String? = nil,
                                   timeout: TimeInterval = 5,
                                   completion: @escaping (Result<T, Error>) -> Void) {
        guard let url = URL(string: (base ?? Self.base) + path) else {
            DispatchQueue.main.async { completion(.failure(RemoteClientError.invalidBase)) }
            return
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData

        session.dataTask(with: request) { data, response, error in
            let result: Result<T, Error>
            if let error {
                result = .failure(error)
            } else if let http = response as? HTTPURLResponse,
                      !(200..<300).contains(http.statusCode) {
                result = .failure(RemoteClientError.http(http.statusCode))
            } else if let data {
                do {
                    result = .success(try JSONDecoder().decode(T.self, from: data))
                } catch {
                    result = .failure(error)
                }
            } else {
                result = .failure(RemoteClientError.emptyResponse)
            }
            // 所有回调统一回主线程，界面代码不用再切队列
            DispatchQueue.main.async { completion(result) }
        }.resume()
    }

    /// 并行问一批端点，结果统一在主线程交回（base → Result）
    private func queryAll<T: Decodable>(_ bases: [String], path: String, timeout: TimeInterval = 3,
                             completion: @escaping ([String: Result<T, Error>]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var results: [String: Result<T, Error>] = [:]
        for base in bases {
            group.enter()
            get(path, base: base, timeout: timeout) { result in
                lock.lock()
                results[base] = result
                lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) { completion(results) }
    }

    private func fetchInstanceAcross(_ bases: [String], path: String, id: Int64,
                                     fallbackError: Error?,
                                     completion: @escaping (Result<RemoteInstanceDetail, Error>) -> Void) {
        guard !bases.isEmpty else {
            completion(.failure(fallbackError ?? RemoteClientError.emptyResponse))
            return
        }
        queryAll(bases, path: path) { (results: [String: Result<RemoteInstanceDetail, Error>]) in
            var firstSuccess: (base: String, detail: RemoteInstanceDetail)?
            var firstError: Error?
            for base in bases {
                guard let result = results[base] else { continue }
                switch result {
                case .success(let detail):
                    if firstSuccess == nil { firstSuccess = (base, detail) }
                case .failure(let error):
                    if firstError == nil { firstError = error }
                }
            }
            if let chosen = firstSuccess {
                Self.instanceToBase[id] = chosen.base
                completion(.success(chosen.detail))
            } else {
                completion(.failure(firstError ?? fallbackError ?? RemoteClientError.emptyResponse))
            }
        }
    }

    private static func fetchChainAcross(_ bases: [String], path: String, id: Int64,
                                         fallbackError: Error?,
                                         completion: @escaping (Result<RemoteChain, Error>) -> Void) {
        guard !bases.isEmpty else {
            completion(.failure(fallbackError ?? RemoteClientError.emptyResponse))
            return
        }
        shared.queryAll(bases, path: path, timeout: 5) { (results: [String: Result<RemoteChain, Error>]) in
            var firstSuccess: (base: String, chain: RemoteChain)?
            var firstError: Error?
            for base in bases {
                guard let result = results[base] else { continue }
                switch result {
                case .success(let chain):
                    if firstSuccess == nil { firstSuccess = (base, chain) }
                case .failure(let error):
                    if firstError == nil { firstError = error }
                }
            }
            if let chosen = firstSuccess {
                instanceToBase[id] = chosen.base
                completion(.success(chosen.chain))
            } else {
                completion(.failure(firstError ?? fallbackError ?? RemoteClientError.emptyResponse))
            }
        }
    }

    private static func isNewer(_ candidate: RemoteDevice, than current: RemoteDevice) -> Bool {
        switch (candidate.lastSeen, current.lastSeen) {
        case let (new?, old?): return new > old
        case (_?, nil): return true
        default: return false
        }
    }

    private static func firstFailure<T>(in order: [String],
                                        results: [String: Result<T, Error>]) -> Error? {
        for base in order {
            guard let result = results[base] else { continue }
            if case .failure(let error) = result { return error }
        }
        return nil
    }

    private static func encodePathComponent(_ value: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

enum RemoteClientError: LocalizedError {
    case invalidBase
    case emptyResponse
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .invalidBase: return "服务器地址无效"
        case .emptyResponse: return "响应为空"
        case .http(let code): return "HTTP \(code)"
        }
    }
}

// MARK: - 宽松解码

/// 服务端的数值有时是数字有时是字符串，时间有 ISO 也有 SQLite 格式；这里统一兜住，
/// 免得一个字段类型变化就让整台设备的进程列表变成空白。
private enum RemoteDecoding {
    static func string<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> String? {
        if let value = try? container.decode(String.self, forKey: key) { return value }
        if let value = try? container.decode(Int64.self, forKey: key) { return "\(value)" }
        if let value = try? container.decode(Double.self, forKey: key) { return "\(value)" }
        return nil
    }

    static func optionalString<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> String? {
        guard let value = string(container, key), !value.isEmpty else { return nil }
        return value
    }

    static func double<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Double? {
        if let value = try? container.decode(Double.self, forKey: key) { return value }
        if let value = try? container.decode(String.self, forKey: key) { return Double(value) }
        return nil
    }

    static func int<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Int? {
        int64(container, key).map { Int($0) }
    }

    static func int32<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Int32? {
        int64(container, key).map { Int32(truncatingIfNeeded: $0) }
    }

    static func int64<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Int64? {
        if let value = try? container.decode(Int64.self, forKey: key) { return value }
        if let value = try? container.decode(Double.self, forKey: key) { return Int64(value) }
        if let value = try? container.decode(String.self, forKey: key) { return Int64(value) }
        return nil
    }

    static func uint64<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> UInt64? {
        guard let value = int64(container, key), value >= 0 else { return nil }
        return UInt64(value)
    }

    static func date<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Date? {
        if let text = try? container.decode(String.self, forKey: key) {
            return RemoteTime.parse(text)
        }
        if let number = try? container.decode(Double.self, forKey: key) {
            return RemoteTime.date(epoch: number)
        }
        return nil
    }

    static func ports<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> [UInt16] {
        var values: [UInt16] = []
        if let list = try? container.decode([Int].self, forKey: key) {
            values = list.compactMap { UInt16(exactly: $0) }
        } else if let list = try? container.decode([String].self, forKey: key) {
            values = list.compactMap { UInt16($0) }
        } else if let text = try? container.decode(String.self, forKey: key) {
            values = text.split { !$0.isNumber }.compactMap { UInt16(String($0)) }
        }
        return Array(Set(values)).sorted()
    }

    static func strings<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> [String] {
        if let list = try? container.decode([String].self, forKey: key) { return list }
        if let text = try? container.decode(String.self, forKey: key), !text.isEmpty { return [text] }
        return []
    }
}

private enum RemoteTime {
    static let displayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    private static let isoFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let isoPlain: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static let localFormats = [
        "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm:ss.SSS", "yyyy-MM-dd HH:mm:ss.SSSSSS",
        "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss.SSS",
        "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX", "yyyy-MM-dd'T'HH:mm:ss.SSSSSSXXXXX",
        "yyyy-MM-dd'T'HH:mm:ssXXXXX",
    ]

    static func parse(_ text: String) -> Date? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if let date = isoFractional.date(from: value) { return date }
        if let date = isoPlain.date(from: value) { return date }
        for format in localFormats {
            let formatter = DateFormatter()
            formatter.dateFormat = format
            if let date = formatter.date(from: value) { return date }
        }
        if let epoch = Double(value) { return date(epoch: epoch) }
        return nil
    }

    static func date(epoch: Double) -> Date {
        // 毫秒时间戳（13 位）和秒时间戳都接受
        let seconds = epoch > 100_000_000_000 ? epoch / 1000 : epoch
        return Date(timeIntervalSince1970: seconds)
    }
}
