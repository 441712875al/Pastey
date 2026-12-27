import AppKit

/// Launches the Rust `pastey-engine` helper and speaks newline-delimited JSON
/// with it over stdin/stdout.
final class EngineClient {
    private var process: Process?
    private let outputPipe = Pipe()
    private let inputPipe = Pipe()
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
            self?.ingest(data)
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.running = false
                let completions = self.pending
                self.pending.removeAll()
                let failure = EngineResponse(ok: false, error: "Engine stopped", state: nil, png: nil, id: nil)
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
        // Development fallback when running the raw executable outside a bundle.
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("engine/target/debug/pastey-engine")
    }

    /// Called on the readability queue; splits stdout into complete lines.
    private func ingest(_ data: Data) {
        buffer.append(data)
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            if !line.isEmpty { lines.append(line) }
        }
        guard !lines.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            lines.forEach { self?.handleLine($0) }
        }
    }

    private func handleLine(_ data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        if object["event"] != nil {
            if let event = try? decoder.decode(EngineEvent.self, from: data) {
                onEvent?(event)
            }
            return
        }
        if let response = try? decoder.decode(EngineResponse.self, from: data) {
            if !pending.isEmpty {
                let completion = pending.removeFirst()
                completion(response)
            }
        }
    }

    func send(_ cmd: String, _ args: [String: Any] = [:], completion: ((EngineResponse) -> Void)? = nil) {
        guard process != nil, running else {
            completion?(EngineResponse(ok: false, error: "engine not running", state: nil, png: nil, id: nil))
            return
        }
        var payload = args
        payload["cmd"] = cmd
        if let cfg = args["config"] as? Config {
            do {
                let data = try encoder.encode(cfg)
                payload["config"] = try JSONSerialization.jsonObject(with: data)
            } catch {
                completion?(EngineResponse(ok: false, error: "config encode failed: \(error)", state: nil, png: nil, id: nil))
                return
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else {
            completion?(EngineResponse(ok: false, error: "Invalid engine request", state: nil, png: nil, id: nil))
            return
        }
        var line = data
        line.append(0x0A)
        pending.append(completion ?? { _ in })
        do {
            try inputPipe.fileHandleForWriting.write(contentsOf: line)
        } catch {
            pending.removeLast()
            completion?(EngineResponse(ok: false, error: "Engine write failed", state: nil, png: nil, id: nil))
            NSLog("Pastey: engine write failed: %@", String(describing: error))
        }
    }

    /// Best-effort synchronous-ish shutdown used while the app is terminating.
    func shutdown() {
        guard let p = process, running else { return }
        let line = Data("{\"cmd\":\"shutdown\"}\n".utf8)
        try? inputPipe.fileHandleForWriting.write(contentsOf: line)
        try? inputPipe.fileHandleForWriting.close()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) {
            if p.isRunning { p.terminate() }
        }
    }
}
