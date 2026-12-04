import Foundation

private final class LockedBuffers: @unchecked Sendable {
    private let lock = NSLock()
    var lineBuffer = Data()
    var stderrText = ""

    func appendStderr(_ str: String) {
        lock.lock()
        stderrText += str
        lock.unlock()
    }

    func getStderrTail() -> String {
        lock.lock()
        let tail = String(stderrText.suffix(600))
        lock.unlock()
        return tail
    }

    func appendStdoutAndPopLines(_ chunk: Data) -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        lineBuffer.append(chunk)
        var lines: [Data] = []
        while let newlineIdx = lineBuffer.firstIndex(of: 0x0A) {
            let lineData = lineBuffer.subdata(in: 0..<newlineIdx)
            lineBuffer.removeSubrange(0...newlineIdx)
            lines.append(lineData)
        }
        return lines
    }
}

@MainActor
final class SeparationRunner: ObservableObject {
    @Published var isRunning: Bool = false
    @Published var progress: Double = 0.0
    @Published var stage: String = ""
    @Published var statusMessage: String = ""
    @Published var deviceName: String = "Apple Silicon (MPS)"
    @Published var errorMessage: String?
    @Published var sessions: [SeparationSession] = []

    private var process: Process?
    private var currentOutputDir: URL?

    var sessionsRoot: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("StemForge/Sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var legacySessionsRoot: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("IsolatedStems/Sessions", isDirectory: true)
    }

    init() {
        reloadSessions()
    }

    func reloadSessions() {
        let fm = FileManager.default
        let roots = [sessionsRoot, legacySessionsRoot]
        var loaded: [SeparationSession] = []
        var seen = Set<URL>()

        for root in roots {
            guard let entries = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.creationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            for dir in entries where !seen.contains(dir) {
                let metaURL = dir.appendingPathComponent("metadata.json")
                guard let data = try? Data(contentsOf: metaURL),
                      let meta = try? JSONDecoder().decode(SeparationMetadata.self, from: data) else {
                    continue
                }
                seen.insert(dir)
                let attrs = try? fm.attributesOfItem(atPath: dir.path)
                let date = (attrs?[.creationDate] as? Date) ?? Date()
                loaded.append(SeparationSession(id: dir, title: meta.sourceFile, date: date, metadata: meta))
            }
        }
        sessions = loaded.sorted { $0.date > $1.date }
    }

    private func locatePythonAndScript() -> (python: String, script: String)? {
        let fm = FileManager.default
        var candidateRoots: [URL] = []

        if let resURL = Bundle.main.resourceURL {
            candidateRoots.append(resURL)
            candidateRoots.append(resURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        candidateRoots.append(cwd)
        candidateRoots.append(cwd.deletingLastPathComponent())

        // Known workspace path fallback
        candidateRoots.append(URL(fileURLWithPath: "/Users/benigno/Documents/Lavoro/Progetti/isolated_stems"))

        for root in candidateRoots {
            let py = root.appendingPathComponent(".venv/bin/python3").path
            let script = root.appendingPathComponent("engine/separate.py").path
            if fm.isExecutableFile(atPath: py) && fm.fileExists(atPath: script) {
                return (py, script)
            }
        }
        return nil
    }

    func startSeparation(
        inputURL: URL,
        mode: SeparationMode,
        onComplete: @MainActor @Sendable @escaping (SeparationSession) -> Void
    ) {
        guard !isRunning else { return }
        guard let paths = locatePythonAndScript() else {
            errorMessage = "Could not locate Python (.venv) or engine/separate.py."
            return
        }

        isRunning = true
        progress = 0.01
        stage = "init"
        statusMessage = "Initializing models on Apple Silicon…"
        errorMessage = nil

        let baseName = inputURL.deletingPathExtension().lastPathComponent
        let timestamp = Int(Date().timeIntervalSince1970)
        let outDir = sessionsRoot.appendingPathComponent("\(baseName)_\(timestamp)", isDirectory: true)
        currentOutputDir = outDir

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: paths.python)
        proc.arguments = [
            paths.script,
            "--input", inputURL.path,
            "--output-dir", outDir.path,
            "--mode", mode.rawValue,
        ]

        var env = ProcessInfo.processInfo.environment
        env["PYTORCH_ENABLE_MPS_FALLBACK"] = "1"
        let currentPath = env["PATH"] ?? "/usr/bin:/bin"
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(currentPath)"
        proc.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe
        self.process = proc

        let buffers = LockedBuffers()
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if !data.isEmpty, let str = String(data: data, encoding: .utf8) {
                buffers.appendStderr(str)
            }
        }

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            let lines = buffers.appendStdoutAndPopLines(chunk)
            for lineData in lines {
                Task { @MainActor [weak self] in
                    if let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] {
                        self?.handleEvent(json, outDir: outDir, onComplete: onComplete)
                    }
                }
            }
        }

        proc.terminationHandler = { [weak self] finishedProc in
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            let status = finishedProc.terminationStatus
            let tail = buffers.getStderrTail()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.process = nil
                if status != 0 && self.isRunning {
                    self.isRunning = false
                    if self.errorMessage == nil {
                        self.errorMessage = "Separation failed (exit code \(status)): \(tail)"
                    }
                }
            }
        }

        do {
            try proc.run()
        } catch {
            isRunning = false
            errorMessage = "Failed to launch separation process: \(error.localizedDescription)"
        }
    }

    func cancel() {
        process?.terminate()
        process = nil
        isRunning = false
        statusMessage = "Operation cancelled."
        if let dir = currentOutputDir {
            let metaURL = dir.appendingPathComponent("metadata.json")
            if !FileManager.default.fileExists(atPath: metaURL.path) {
                try? FileManager.default.removeItem(at: dir)
            }
            currentOutputDir = nil
        }
    }

    func deleteSession(_ session: SeparationSession) {
        try? FileManager.default.removeItem(at: session.id)
        reloadSessions()
    }

    private func handleEvent(
        _ json: [String: Any],
        outDir: URL,
        onComplete: @MainActor @Sendable @escaping (SeparationSession) -> Void
    ) {
        guard let type = json["type"] as? String else { return }
        switch type {
        case "info":
            if let dev = json["device"] as? String {
                deviceName = dev == "mps" ? "Apple Silicon GPU (MPS)" : "CPU"
            }
        case "progress":
            if let pct = json["percent"] as? Double {
                progress = pct
            }
            if let st = json["stage"] as? String {
                stage = st
            }
            if let msg = json["message"] as? String {
                statusMessage = msg
            }
        case "complete":
            progress = 1.0
            isRunning = false
            currentOutputDir = nil
            statusMessage = "Completed!"
            reloadSessions()
            if let session = sessions.first(where: { $0.id == outDir }) {
                onComplete(session)
            }
        case "error":
            isRunning = false
            currentOutputDir = nil
            errorMessage = (json["message"] as? String) ?? "Unknown error"
        default:
            break
        }
    }
}
