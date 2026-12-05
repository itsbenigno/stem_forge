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

enum EnvironmentState: Equatable {
    case checking
    case settingUp(status: String, detail: String)
    case ready
    case failed(String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    var isSettingUp: Bool {
        if case .settingUp = self { return true }
        return false
    }
}

@MainActor
final class SeparationRunner: ObservableObject {
    @Published var environmentState: EnvironmentState = .checking
    @Published var isRunning: Bool = false
    @Published var progress: Double = 0.0
    @Published var stage: String = ""
    @Published var statusMessage: String = ""
    @Published var steps: [SeparationStepProgress] = []
    @Published var deviceName: String = "Apple Silicon (MPS)"
    @Published var errorMessage: String?
    @Published var sessions: [SeparationSession] = []

    private var process: Process?
    private var setupProcess: Process?
    private var setupTask: Task<Void, Never>?
    private var currentOutputDir: URL?

    var appSupportRoot: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("StemForge", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var sessionsRoot: URL {
        let dir = appSupportRoot.appendingPathComponent("Sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    var managedVenvDir: URL {
        appSupportRoot.appendingPathComponent(".venv", isDirectory: true)
    }

    private var setupStampURL: URL {
        managedVenvDir.appendingPathComponent(".stemforge_setup_stamp")
    }

    private var legacySessionsRoot: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport.appendingPathComponent("IsolatedStems/Sessions", isDirectory: true)
    }

    init() {
        reloadSessions()
        ensureEnvironmentReady()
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

    // MARK: - Python Environment Discovery & Auto-Setup

    private func candidateResourceRoots() -> [URL] {
        var roots: [URL] = []
        if let resURL = Bundle.main.resourceURL {
            roots.append(resURL)
            roots.append(resURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        roots.append(cwd)
        roots.append(cwd.deletingLastPathComponent())
        return roots
    }

    private func locateScript() -> String? {
        let fm = FileManager.default
        for root in candidateResourceRoots() {
            let script = root.appendingPathComponent("engine/separate.py").path
            if fm.fileExists(atPath: script) {
                return script
            }
        }
        return nil
    }

    private func locateRequirements() -> URL? {
        let fm = FileManager.default
        for root in candidateResourceRoots() {
            let req = root.appendingPathComponent("requirements.txt")
            if fm.fileExists(atPath: req.path) {
                return req
            }
        }
        return nil
    }

    private func currentRequirementsStamp() -> String? {
        guard let reqURL = locateRequirements(),
              let raw = try? String(contentsOf: reqURL, encoding: .utf8) else {
            return nil
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func locateReadyPython() -> String? {
        let fm = FileManager.default

        // 1. Managed app-support virtual environment (standard for DMG / Applications installs)
        let managedPy = managedVenvDir.appendingPathComponent("bin/python3").path
        if fm.isExecutableFile(atPath: managedPy),
           let stamp = try? String(contentsOf: setupStampURL, encoding: .utf8) {
            let trimmedStamp = stamp.trimmingCharacters(in: .whitespacesAndNewlines)
            if let expected = currentRequirementsStamp() {
                if trimmedStamp == expected {
                    return managedPy
                }
            } else if !trimmedStamp.isEmpty {
                return managedPy
            }
        }

        // 2. Local workspace .venv fallback (for developers running directly from a cloned repo)
        for root in candidateResourceRoots() {
            let py = root.appendingPathComponent(".venv/bin/python3").path
            if fm.isExecutableFile(atPath: py) {
                return py
            }
        }
        return nil
    }

    private func locatePythonAndScript() -> (python: String, script: String)? {
        guard let py = locateReadyPython(), let script = locateScript() else {
            return nil
        }
        return (py, script)
    }

    func ensureEnvironmentReady() {
        guard !environmentState.isSettingUp else { return }
        guard locateScript() != nil else {
            environmentState = .failed("Could not locate engine/separate.py inside the application bundle. Please reinstall StemForge.")
            return
        }
        if locateReadyPython() != nil {
            environmentState = .ready
            return
        }
        startEnvironmentSetup()
    }

    func startEnvironmentSetup() {
        guard !environmentState.isSettingUp else { return }
        guard locateScript() != nil else {
            environmentState = .failed("Could not locate engine/separate.py inside the application bundle. Please reinstall StemForge.")
            return
        }
        guard let reqURL = locateRequirements() else {
            environmentState = .failed("Could not locate requirements.txt inside the application bundle. Please reinstall StemForge.")
            return
        }

        environmentState = .settingUp(
            status: "Checking system Python…",
            detail: "Looking for Python 3.10–3.13 on this Mac"
        )

        let venvDir = managedVenvDir
        let stampURL = setupStampURL
        let expectedStamp = currentRequirementsStamp() ?? "ready"

        setupTask = Task { [weak self] in
            guard let self else { return }

            let systemPython = await Task.detached(priority: .userInitiated) {
                Self.findSystemPython()
            }.value

            if Task.isCancelled { return }

            guard let sysPy = systemPython else {
                self.environmentState = .failed(
                    "Python 3.10–3.13 is required for first-time setup.\n\nInstall it via Homebrew:\n  brew install python@3.13\n\nor download it from python.org, then click Retry Setup."
                )
                return
            }

            let fm = FileManager.default
            let venvPython = venvDir.appendingPathComponent("bin/python3").path

            if !fm.isExecutableFile(atPath: venvPython) {
                if fm.fileExists(atPath: venvDir.path) {
                    try? fm.removeItem(at: venvDir)
                }
                self.environmentState = .settingUp(
                    status: "Creating Python environment…",
                    detail: "Using Python \(sysPy.version) (\(sysPy.path))"
                )
                let venvResult = await self.runSetupCommand(
                    executable: sysPy.path,
                    arguments: ["-m", "venv", venvDir.path]
                ) { _ in }

                if Task.isCancelled { return }
                guard venvResult.exitCode == 0 else {
                    self.environmentState = .failed(
                        "Failed to create Python virtual environment (exit code \(venvResult.exitCode)):\n\(venvResult.tail)"
                    )
                    return
                }
            }

            self.environmentState = .settingUp(
                status: "Preparing package installer…",
                detail: "Upgrading pip inside StemForge environment"
            )
            let pipUpgrade = await self.runSetupCommand(
                executable: venvPython,
                arguments: ["-m", "pip", "install", "--upgrade", "pip"]
            ) { line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    self.environmentState = .settingUp(
                        status: "Preparing package installer…",
                        detail: trimmed
                    )
                }
            }

            if Task.isCancelled { return }
            guard pipUpgrade.exitCode == 0 else {
                self.environmentState = .failed(
                    "Failed to upgrade pip (exit code \(pipUpgrade.exitCode)). Make sure you have an internet connection.\n\n\(pipUpgrade.tail)"
                )
                return
            }

            self.environmentState = .settingUp(
                status: "Installing AI separation dependencies…",
                detail: "Installing PyTorch, Demucs, and audio-separator (first launch only)"
            )
            let installResult = await self.runSetupCommand(
                executable: venvPython,
                arguments: ["-m", "pip", "install", "-r", reqURL.path]
            ) { line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("Collecting ")
                    || trimmed.hasPrefix("Downloading ")
                    || trimmed.hasPrefix("Using cached ")
                    || trimmed.hasPrefix("Building ")
                    || trimmed.hasPrefix("Installing collected packages")
                    || trimmed.hasPrefix("Successfully installed")
                {
                    self.environmentState = .settingUp(
                        status: "Installing AI separation dependencies…",
                        detail: trimmed
                    )
                }
            }

            if Task.isCancelled { return }
            guard installResult.exitCode == 0 else {
                self.environmentState = .failed(
                    "Failed to install Python dependencies (exit code \(installResult.exitCode)).\n\n\(installResult.tail)"
                )
                return
            }

            // Expose bundled imageio-ffmpeg binary as .venv/bin/ffmpeg so ffmpeg works without Homebrew
            let linkFFmpegScript = """
            import os, pathlib, imageio_ffmpeg
            src = imageio_ffmpeg.get_ffmpeg_exe()
            dst = pathlib.Path(r'\(venvDir.appendingPathComponent("bin/ffmpeg").path)')
            if dst.exists() or dst.is_symlink():
                dst.unlink()
            os.symlink(src, dst)
            """
            _ = await self.runSetupCommand(
                executable: venvPython,
                arguments: ["-c", linkFFmpegScript]
            ) { _ in }

            if Task.isCancelled { return }
            try? expectedStamp.write(to: stampURL, atomically: true, encoding: .utf8)
            self.setupTask = nil
            self.environmentState = .ready
        }
    }

    func cancelEnvironmentSetup() {
        setupTask?.cancel()
        setupTask = nil
        setupProcess?.terminate()
        setupProcess = nil
        environmentState = .failed("First-time setup was cancelled. Click Retry Setup to finish installing the Python environment.")
    }

    private nonisolated static func findSystemPython() -> (path: String, version: String)? {
        let fm = FileManager.default
        let candidates = [
            "/Library/Frameworks/Python.framework/Versions/3.13/bin/python3",
            "/Library/Frameworks/Python.framework/Versions/3.12/bin/python3",
            "/Library/Frameworks/Python.framework/Versions/3.11/bin/python3",
            "/Library/Frameworks/Python.framework/Versions/3.10/bin/python3",
            "/opt/homebrew/bin/python3.13",
            "/opt/homebrew/bin/python3.12",
            "/opt/homebrew/bin/python3.11",
            "/opt/homebrew/bin/python3.10",
            "/usr/local/bin/python3.13",
            "/usr/local/bin/python3.12",
            "/usr/local/bin/python3.11",
            "/usr/local/bin/python3.10",
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "/usr/bin/python3",
        ]

        var seen = Set<String>()
        var fallback: (path: String, version: String)?

        for candidate in candidates {
            guard fm.isExecutableFile(atPath: candidate) else { continue }
            let resolved = URL(fileURLWithPath: candidate).resolvingSymlinksInPath().path
            guard seen.insert(resolved).inserted else { continue }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: candidate)
            proc.arguments = ["-c", "import sys; print(f'{sys.version_info.major}.{sys.version_info.minor}')"]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            do {
                try proc.run()
                proc.waitUntilExit()
                guard proc.terminationStatus == 0 else { continue }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                guard let output = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) else {
                    continue
                }
                let parts = output.split(separator: ".").compactMap { Int($0) }
                guard parts.count >= 2, parts[0] == 3 else { continue }
                let minor = parts[1]
                if (10...13).contains(minor) {
                    return (candidate, output)
                }
                if minor >= 10 && fallback == nil {
                    fallback = (candidate, output)
                }
            } catch {
                continue
            }
        }
        return fallback
    }

    private func runSetupCommand(
        executable: String,
        arguments: [String],
        onOutputLine: @MainActor @escaping (String) -> Void
    ) async -> (exitCode: Int32, tail: String) {
        await withCheckedContinuation { continuation in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: executable)
            proc.arguments = arguments

            var env = ProcessInfo.processInfo.environment
            let currentPath = env["PATH"] ?? "/usr/bin:/bin"
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(currentPath)"
            env["PIP_DISABLE_PIP_VERSION_CHECK"] = "1"
            env["PYTHONUNBUFFERED"] = "1"
            proc.environment = env

            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            self.setupProcess = proc

            let buffers = LockedBuffers()
            pipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty else { return }
                if let str = String(data: chunk, encoding: .utf8) {
                    buffers.appendStderr(str)
                }
                let lines = buffers.appendStdoutAndPopLines(chunk)
                for lineData in lines {
                    if let line = String(data: lineData, encoding: .utf8) {
                        Task { @MainActor in
                            onOutputLine(line)
                        }
                    }
                }
            }

            proc.terminationHandler = { [weak self] finishedProc in
                pipe.fileHandleForReading.readabilityHandler = nil
                let status = finishedProc.terminationStatus
                let tail = buffers.getStderrTail()
                Task { @MainActor [weak self] in
                    self?.setupProcess = nil
                    continuation.resume(returning: (status, tail))
                }
            }

            do {
                try proc.run()
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                self.setupProcess = nil
                continuation.resume(returning: (-1, error.localizedDescription))
            }
        }
    }

    func startSeparation(
        inputURL: URL,
        mode: SeparationMode,
        onComplete: @MainActor @Sendable @escaping (SeparationSession) -> Void
    ) {
        guard !isRunning else { return }
        guard !environmentState.isSettingUp else {
            errorMessage = "Please wait for the initial Python environment setup to finish."
            return
        }
        guard let paths = locatePythonAndScript() else {
            ensureEnvironmentReady()
            errorMessage = "Python environment is not ready yet. StemForge is setting it up automatically."
            return
        }

        isRunning = true
        progress = 0.01
        stage = "init"
        statusMessage = "Initializing models on Apple Silicon…"
        steps = []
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
        let pyBinDir = URL(fileURLWithPath: paths.python).deletingLastPathComponent().path
        let currentPath = env["PATH"] ?? "/usr/bin:/bin"
        env["PATH"] = "\(pyBinDir):/opt/homebrew/bin:/usr/local/bin:\(currentPath)"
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
        case "plan":
            if let rawSteps = json["steps"] as? [[String: Any]] {
                steps = rawSteps.compactMap { dict in
                    guard let id = dict["id"] as? String,
                          let title = dict["title"] as? String else { return nil }
                    let subtitle = (dict["subtitle"] as? String) ?? ""
                    return SeparationStepProgress(id: id, title: title, subtitle: subtitle)
                }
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
            if let st = json["stage"] as? String,
               let idx = steps.firstIndex(where: { $0.id == st }) {
                for prev in 0..<idx {
                    if steps[prev].status != .completed {
                        steps[prev].status = .completed
                        steps[prev].progress = 1.0
                        if steps[prev].detail == "Waiting…" {
                            steps[prev].detail = "Completed"
                        }
                    }
                }
                let stagePct = (json["stagePercent"] as? Double) ?? steps[idx].progress
                steps[idx].progress = min(1.0, max(0.0, stagePct))
                if let msg = json["message"] as? String {
                    steps[idx].detail = msg
                }
                steps[idx].status = stagePct >= 1.0 ? .completed : .active
            }
        case "complete":
            progress = 1.0
            for idx in steps.indices {
                steps[idx].progress = 1.0
                steps[idx].status = .completed
            }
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
