import AppKit

/// 启动并管理后台 Rust `pastey-engine` 进程，基于换行分隔 JSON 异步双向通信。
/// JSON 解码在后台读取队列单遍完成，避免阻塞主线程与双重解析开销。
final class EngineClient {
    private struct WireEnvelope: Decodable {
        var event: String?
        var ok: Bool?
        var error: String?
        var state: EngineState?
        var query: String?
        var visible: [Int]?
        var changed: Bool?
        var screenshotSaved: Bool?
        var png: String?
        var id: Int?
        var thumb: Bool?
    }

    private struct UpdateConfigPayload: Encodable {
        let cmd = "update_config"
        let config: Config
    }

    private var process: Process?
    private let outputPipe = Pipe()
    private let inputPipe = Pipe()
    private let decodeQueue = DispatchQueue(label: "dev.pastey.engine.decode", qos: .userInteractive)
    private var buffer = Data()
    private var pending: [(EngineResponse) -> Void] = []

    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        return e
    }()

    var onEvent: ((EngineEvent) -> Void)?
    var onExit: (() -> Void)?
    private(set) var running = false
    private let testPasteboard: NSPasteboard? = ProcessInfo.processInfo.environment["PASTEY_UITEST"] == "1"
        ? NSPasteboard.withUniqueName() : nil

    var pasteboard: NSPasteboard { testPasteboard ?? .general }

    deinit { testPasteboard?.releaseGlobally() }

    func start() {
        let url = engineURL()
        guard FileManager.default.isExecutableFile(atPath: url.path) else {
            NSLog("Pastey: engine binary missing at %@", url.path)
            return
        }
        let p = Process()
        p.executableURL = url
        if let testPasteboard {
            var environment = ProcessInfo.processInfo.environment
            environment["PASTEY_TEST_PASTEBOARD"] = testPasteboard.name.rawValue
            p.environment = environment
        }
        p.standardInput = inputPipe
        p.standardOutput = outputPipe
        p.standardError = FileHandle.standardError
        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { return }
            self?.decodeQueue.async {
                self?.ingest(data)
            }
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.running = false
                let completions = self.pending
                self.pending.removeAll()
                let failure = EngineResponse(ok: false, error: "Engine stopped")
                completions.forEach { $0(failure) }
                self.onExit?()
            }
        }
        do {
            try p.run()
            process = p
            running = true
        } catch {
            NSLog("Pastey: failed to launch engine: %@", String(describing: error))
        }
    }

    private func engineURL() -> URL {
        let env = ProcessInfo.processInfo.environment
        if let override = env["PASTEY_ENGINE"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        if let helper = Bundle.main.url(forAuxiliaryExecutable: "pastey-engine") {
            return helper
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("engine/target/debug/pastey-engine")
    }

    /// 在后台解码队列切分换行并单遍解码消息，再派发至主线程更新状态。
    private func ingest(_ data: Data) {
        buffer.append(data)
        var envelopes: [WireEnvelope] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            if !line.isEmpty, let env = try? decoder.decode(WireEnvelope.self, from: line) {
                envelopes.append(env)
            }
        }
        guard !envelopes.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            for env in envelopes {
                self.deliver(env)
            }
        }
    }

    private func deliver(_ env: WireEnvelope) {
        if let eventName = env.event {
            onEvent?(EngineEvent(event: eventName, state: env.state))
            return
        }
        guard let ok = env.ok else { return }
        let response = EngineResponse(
            ok: ok,
            error: env.error,
            state: env.state,
            query: env.query,
            visible: env.visible,
            changed: env.changed,
            screenshotSaved: env.screenshotSaved,
            png: env.png,
            id: env.id,
            thumb: env.thumb
        )
        if !pending.isEmpty {
            let completion = pending.removeFirst()
            completion(response)
        }
    }

    func send(_ cmd: String, _ args: [String: Any] = [:], completion: ((EngineResponse) -> Void)? = nil) {
        guard process != nil, running else {
            completion?(EngineResponse(ok: false, error: "Engine not running"))
            return
        }
        let encodedData: Data
        if cmd == "update_config", let cfg = args["config"] as? Config {
            do {
                encodedData = try encoder.encode(UpdateConfigPayload(config: cfg))
            } catch {
                completion?(EngineResponse(ok: false, error: "Config encode failed: \(error)"))
                return
            }
        } else {
            var payload = args
            payload["cmd"] = cmd
            guard let data = try? JSONSerialization.data(withJSONObject: payload) else {
                completion?(EngineResponse(ok: false, error: "Invalid engine request"))
                return
            }
            encodedData = data
        }

        var line = encodedData
        line.append(0x0A)
        pending.append(completion ?? { _ in })
        do {
            try inputPipe.fileHandleForWriting.write(contentsOf: line)
        } catch {
            pending.removeLast()
            completion?(EngineResponse(ok: false, error: "Engine write failed"))
            NSLog("Pastey: engine write failed: %@", String(describing: error))
        }
    }

    /// 应用退出时向引擎发送优雅关闭指令。
    func shutdown() {
        guard let p = process, running else { return }
        outputPipe.fileHandleForReading.readabilityHandler = nil
        let line = Data("{\"cmd\":\"shutdown\"}\n".utf8)
        try? inputPipe.fileHandleForWriting.write(contentsOf: line)
        try? inputPipe.fileHandleForWriting.close()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) {
            if p.isRunning { p.terminate() }
        }
    }
}
