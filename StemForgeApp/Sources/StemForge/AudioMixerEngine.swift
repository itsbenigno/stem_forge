@preconcurrency import AVFoundation
import Foundation
import Combine

@MainActor
final class AudioMixerEngine: ObservableObject {
    @Published var stems: [StemTrack] = []
    @Published var isPlaying: Bool = false
    @Published var isLooping: Bool = false
    @Published var duration: Double = 0.0
    @Published var isExporting: Bool = false
    @Published var exportError: String?
    @Published var anySoloActive: Bool = false
    @Published var activeStemsSummary: String = "No active stems"
    @Published private(set) var loadedSessionID: URL?

    /// Isolated 30 Hz playback clock so time updates only redraw the waveform
    /// playhead and timeline scrubber — preventing SwiftUI re-renders that
    /// cause macOS `.help(...)` tooltips to flicker or dismiss during playback.
    let clock = PlaybackClock()

    private var engine = AVAudioEngine()
    private var playerNodes: [String: AVAudioPlayerNode] = [:]
    private var mixerNodes: [String: AVAudioMixerNode] = [:]
    private var audioFiles: [String: AVAudioFile] = [:]
    private var playerStartFrames: [String: AVAudioFramePosition] = [:]

    private var sampleRate: Double = 44100.0
    private var totalFrames: AVAudioFramePosition = 0
    private var seekFrame: AVAudioFramePosition = 0
    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()

    func load(session: SeparationSession) {
        stop()
        clearGraph()
        loadedSessionID = session.id

        var loadedStems: [StemTrack] = []
        for dto in session.metadata.stems {
            let url = session.id.appendingPathComponent(dto.filename)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let variants: [StemVariant] = (dto.variants ?? []).compactMap { v in
                let vURL = session.id.appendingPathComponent(v.filename)
                guard FileManager.default.fileExists(atPath: vURL.path) else { return nil }
                return StemVariant(id: v.id, label: v.label, fileURL: vURL, peaks: v.peaks)
            }
            let track = StemTrack(id: dto.id, fileURL: url, duration: dto.duration, peaks: dto.peaks, variants: variants)
            loadedStems.append(track)

            do {
                let file = try AVAudioFile(forReading: url)
                audioFiles[track.id] = file
                sampleRate = file.processingFormat.sampleRate
                totalFrames = max(totalFrames, file.length)

                let player = AVAudioPlayerNode()
                let mixer = AVAudioMixerNode()
                engine.attach(player)
                engine.attach(mixer)

                let format = file.processingFormat
                engine.connect(player, to: mixer, format: format)
                engine.connect(mixer, to: engine.mainMixerNode, format: format)

                playerNodes[track.id] = player
                mixerNodes[track.id] = mixer

                mixer.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak track] buffer, _ in
                    guard let channelData = buffer.floatChannelData else { return }
                    let frames = Int(buffer.frameLength)
                    guard frames > 0 else { return }
                    var peak: Float = 0.0
                    let ptr = channelData[0]
                    for i in stride(from: 0, to: frames, by: 8) {
                        let v = abs(ptr[i])
                        if v > peak { peak = v }
                    }
                    let clamped = min(1.0, peak)
                    Task { @MainActor [weak track] in
                        track?.meter.level = clamped
                    }
                }
            } catch {
                print("Failed to load stem \(dto.filename): \(error)")
            }
        }

        self.stems = loadedStems
        self.duration = Double(totalFrames) / sampleRate
        self.clock.currentTime = 0.0
        self.seekFrame = 0

        observeStems()
        applyMixSettings()
    }

    private func observeStems() {
        cancellables.removeAll()
        for stem in stems {
            Publishers.MergeMany([
                stem.$isEnabled.map { _ in () }.eraseToAnyPublisher(),
                stem.$isMuted.map { _ in () }.eraseToAnyPublisher(),
                stem.$isSolo.map { _ in () }.eraseToAnyPublisher(),
                stem.$volume.map { _ in () }.eraseToAnyPublisher(),
                stem.$pan.map { _ in () }.eraseToAnyPublisher(),
            ])
            .dropFirst(5)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.applyMixSettings()
            }
            .store(in: &cancellables)
        }
    }

    func applyMixSettings() {
        let anySolo = stems.contains { $0.isSolo }
        if anySoloActive != anySolo {
            anySoloActive = anySolo
        }

        var activeNames: [String] = []
        for stem in stems {
            let active: Bool
            if !stem.isEnabled {
                active = false
            } else if anySolo {
                active = stem.isSolo && !stem.isMuted
            } else {
                active = !stem.isMuted
            }
            if active {
                activeNames.append(stem.kind.displayName)
            }
            if let mixer = mixerNodes[stem.id] {
                mixer.outputVolume = active ? stem.volume : 0.0
                mixer.pan = stem.pan
            }
        }

        let summary: String
        if activeNames.isEmpty {
            summary = "No active stems"
        } else if activeNames.count == stems.count {
            summary = "All Stems (\(activeNames.count))"
        } else {
            summary = activeNames.joined(separator: " + ")
        }
        if activeStemsSummary != summary {
            activeStemsSummary = summary
        }
    }

    /// Returns unique (id, label) pairs across all stems that have multiple variants, preserving order.
    var availableBatchVariants: [(id: String, label: String)] {
        var seen = Set<String>()
        var result: [(id: String, label: String)] = []
        for stem in stems where stem.variants.count > 1 {
            for v in stem.variants where !seen.contains(v.id) {
                seen.insert(v.id)
                let label: String
                switch v.id {
                case "ensemble": label = "Ensemble (Default)"
                case "bs_roformer_sw": label = "BS-RoFormer-SW (6-Stem)"
                case "bs_roformer": label = "BS-RoFormer 1297 (SDR 12.98)"
                case "mdx_net": label = "UVR-MDX-NET Inst HQ 3"
                case "htdemucs": label = "Meta HTDemucs 6s"
                default: label = v.label
                }
                result.append((id: v.id, label: label))
            }
        }
        return result
    }

    func unload() {
        stop()
        clearGraph()
        loadedSessionID = nil
        anySoloActive = false
        activeStemsSummary = "No active stems"
    }

    func applyPreset(_ preset: MixPreset) {
        for stem in stems {
            stem.isSolo = false
            stem.isMuted = false
            stem.isEnabled = preset.enabledStems.contains(stem.kind)
        }
        applyMixSettings()
    }

    /// Seamlessly hot-swap a stem's model variant during playback without stopping or losing sync.
    func switchVariant(for stem: StemTrack, to variantID: String) {
        guard stem.selectedVariantID != variantID,
              let variant = stem.variants.first(where: { $0.id == variantID }),
              let player = playerNodes[stem.id] else {
            return
        }

        do {
            let newFile = try AVAudioFile(forReading: variant.fileURL)
            audioFiles[stem.id] = newFile
            stem.selectedVariantID = variant.id
            stem.fileURL = variant.fileURL
            stem.peaks = variant.peaks

            if isPlaying {
                let currentFrame = currentFramePosition()
                let clampedFrame = min(currentFrame, max(0, newFile.length - 1))
                let count = AVAudioFrameCount(max(0, newFile.length - clampedFrame))
                player.stop()
                if count > 0 {
                    playerStartFrames[stem.id] = clampedFrame
                    player.scheduleSegment(newFile, startingFrame: clampedFrame, frameCount: count, at: nil)
                    player.play(at: nil)
                }
            }
        } catch {
            print("Failed to switch variant \(variantID) for \(stem.id): \(error)")
        }
    }

    /// Switch all stems that support a given model variant ID at once (for A/B comparison).
    func switchAllStems(toVariantID variantID: String) {
        for stem in stems where stem.variants.contains(where: { $0.id == variantID }) {
            switchVariant(for: stem, to: variantID)
        }
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        guard !stems.isEmpty, totalFrames > 0 else { return }
        if seekFrame >= totalFrames - 100 {
            seekFrame = 0
            clock.currentTime = 0.0
        }

        do {
            if !engine.isRunning {
                try engine.start()
            }
        } catch {
            print("AVAudioEngine start error: \(error)")
            return
        }

        let framesRemaining = AVAudioFrameCount(max(0, totalFrames - seekFrame))
        guard framesRemaining > 0 else { return }

        for stem in stems {
            guard let player = playerNodes[stem.id], let file = audioFiles[stem.id] else { continue }
            player.stop()
            let clampedFrame = min(seekFrame, max(0, file.length - 1))
            let count = AVAudioFrameCount(max(0, file.length - clampedFrame))
            playerStartFrames[stem.id] = clampedFrame
            if count > 0 {
                player.scheduleSegment(file, startingFrame: clampedFrame, frameCount: count, at: nil)
            }
        }

        // Schedule all players at the exact same future host time (+30ms) for sample-accurate sync
        let hostNow = mach_absolute_time()
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let nanosToHost = Double(info.denom) / Double(info.numer)
        let offsetHost = UInt64(30_000_000.0 * nanosToHost)
        let startHost = hostNow + offsetHost
        let startTime = AVAudioTime(hostTime: startHost)

        for stem in stems {
            playerNodes[stem.id]?.play(at: startTime)
        }

        isPlaying = true
        applyMixSettings()
        startTimer()
    }

    func pause() {
        guard isPlaying else { return }
        seekFrame = currentFramePosition()
        clock.currentTime = Double(seekFrame) / sampleRate
        for player in playerNodes.values {
            player.stop()
        }
        isPlaying = false
        stopTimer()
        for stem in stems {
            stem.meter.level = 0.0
        }
    }

    func stop() {
        pause()
        seekFrame = 0
        clock.currentTime = 0.0
    }

    func seek(to seconds: Double) {
        let clamped = max(0.0, min(seconds, duration))
        let wasPlaying = isPlaying
        if wasPlaying {
            for player in playerNodes.values {
                player.stop()
            }
            isPlaying = false
            stopTimer()
        }
        seekFrame = AVAudioFramePosition(clamped * sampleRate)
        clock.currentTime = clamped
        if wasPlaying {
            play()
        }
    }

    private func currentFramePosition() -> AVAudioFramePosition {
        guard isPlaying else { return seekFrame }
        for stem in stems {
            guard let player = playerNodes[stem.id],
                  let nodeTime = player.lastRenderTime,
                  let playerTime = player.playerTime(forNodeTime: nodeTime),
                  playerTime.sampleTime >= 0 else {
                continue
            }
            let baseFrame = playerStartFrames[stem.id] ?? seekFrame
            let pos = baseFrame + playerTime.sampleTime
            return max(0, min(pos, totalFrames))
        }
        return seekFrame
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                let frame = self.currentFramePosition()
                self.clock.currentTime = Double(frame) / self.sampleRate
                if frame >= self.totalFrames - 512 {
                    if self.isLooping {
                        self.seek(to: 0.0)
                    } else {
                        self.stop()
                    }
                }
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func clearGraph() {
        stopTimer()
        for mixer in mixerNodes.values {
            mixer.removeTap(onBus: 0)
        }
        engine.stop()
        engine.reset()
        playerNodes.removeAll()
        mixerNodes.removeAll()
        audioFiles.removeAll()
        playerStartFrames.removeAll()
        stems.removeAll()
        totalFrames = 0
        seekFrame = 0
        clock.currentTime = 0.0
        duration = 0.0
    }

    // MARK: - Offline Mix Export

    func exportMix(to destinationURL: URL, format: ExportFormat) async throws {
        isExporting = true
        exportError = nil
        defer { isExporting = false }

        let anySolo = stems.contains { $0.isSolo }
        let activeStems = stems.filter { stem in
            if !stem.isEnabled { return false }
            return anySolo ? (stem.isSolo && !stem.isMuted) : !stem.isMuted
        }
        guard !activeStems.isEmpty else {
            throw NSError(domain: "StemForge", code: 1, userInfo: [NSLocalizedDescriptionKey: "Select at least one stem to export."])
        }

        let stemConfigs = activeStems.map { (url: $0.fileURL, volume: $0.volume, pan: $0.pan) }
        let exportSampleRate = sampleRate > 0 ? sampleRate : 44100.0

        let tempWav = FileManager.default.temporaryDirectory
            .appendingPathComponent("export_\(UUID().uuidString).wav")

        try await Task.detached(priority: .userInitiated) {
            let offlineEngine = AVAudioEngine()
            let renderFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: exportSampleRate, channels: 2, interleaved: false)!
            let maxFrames: AVAudioFrameCount = 4096
            try offlineEngine.enableManualRenderingMode(.offline, format: renderFormat, maximumFrameCount: maxFrames)

            var maxLength: AVAudioFramePosition = 0
            var scheduledPlayers: [AVAudioPlayerNode] = []

            for cfg in stemConfigs {
                let file = try AVAudioFile(forReading: cfg.url)
                maxLength = max(maxLength, file.length)
                let player = AVAudioPlayerNode()
                let mixer = AVAudioMixerNode()
                offlineEngine.attach(player)
                offlineEngine.attach(mixer)
                offlineEngine.connect(player, to: mixer, format: file.processingFormat)
                offlineEngine.connect(mixer, to: offlineEngine.mainMixerNode, format: file.processingFormat)
                mixer.outputVolume = cfg.volume
                mixer.pan = cfg.pan
                player.scheduleFile(file, at: nil, completionHandler: nil)
                scheduledPlayers.append(player)
            }

            try offlineEngine.start()
            for p in scheduledPlayers {
                p.play()
            }

            let outSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: exportSampleRate,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 24,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
            ]
            let outputFile = try AVAudioFile(forWriting: tempWav, settings: outSettings)
            let buffer = AVAudioPCMBuffer(pcmFormat: offlineEngine.manualRenderingFormat, frameCapacity: maxFrames)!

            while offlineEngine.manualRenderingSampleTime < maxLength {
                let remaining = maxLength - offlineEngine.manualRenderingSampleTime
                let framesToRender = min(maxFrames, AVAudioFrameCount(remaining))
                let status = try offlineEngine.renderOffline(framesToRender, to: buffer)
                switch status {
                case .success:
                    try outputFile.write(from: buffer)
                case .insufficientDataFromInputNode, .cannotDoInCurrentContext:
                    break
                case .error:
                    throw NSError(domain: "StemForge", code: 2, userInfo: [NSLocalizedDescriptionKey: "Offline audio rendering failed."])
                @unknown default:
                    break
                }
            }

            offlineEngine.stop()
        }.value

        defer { try? FileManager.default.removeItem(at: tempWav) }

        if format == .wav {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.copyItem(at: tempWav, to: destinationURL)
            return
        }

        // Convert WAV -> FLAC / MP3 / M4A via ffmpeg (system or StemForge managed .venv)
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        let managedFFmpeg = appSupport?.appendingPathComponent("StemForge/.venv/bin/ffmpeg").path
        let ffmpegCandidates = [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg",
            managedFFmpeg,
        ].compactMap { $0 }

        guard let ffmpegPath = ffmpegCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw NSError(
                domain: "StemForge",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "ffmpeg was not found. Re-run StemForge setup or install ffmpeg (brew install ffmpeg), or export as WAV."]
            )
        }

        var args = ["-y", "-i", tempWav.path]
        switch format {
        case .flac:
            args += ["-c:a", "flac", "-compression_level", "8"]
        case .mp3:
            args += ["-c:a", "libmp3lame", "-b:a", "320k"]
        case .m4a:
            args += ["-c:a", "aac", "-b:a", "256k"]
        case .wav:
            break
        }
        args.append(destinationURL.path)

        try await Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: ffmpegPath)
            proc.arguments = args
            let errPipe = Pipe()
            proc.standardError = errPipe
            try proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus != 0 {
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let errStr = String(data: errData, encoding: .utf8) ?? "ffmpeg error"
                throw NSError(domain: "StemForge", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: errStr])
            }
        }.value
    }
}
