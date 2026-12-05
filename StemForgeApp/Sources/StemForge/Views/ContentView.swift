import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ContentUIState: ObservableObject {
    @Published var selectedMode: SeparationMode = .bsRoformerSW
    @Published var selectedSession: SeparationSession?
    @Published var selectedExportFormat: ExportFormat = .flac
    @Published var isDropTargeted: Bool = false
    @Published var alertMessage: String?
    @Published var lastInputURL: URL?
    @Published var showUserGuide: Bool = false
    @Published var isPresetsExpanded: Bool = true
    @Published var isSessionsExpanded: Bool = true

    private var spacebarMonitor: Any?

    func installSpacebarMonitor(mixer: AudioMixerEngine, runner: SeparationRunner) {
        removeSpacebarMonitor()
        spacebarMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak mixer, weak runner] event in
            guard event.keyCode == 49,
                  !event.isARepeat,
                  event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else {
                return event
            }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let mixer, let runner,
                      !mixer.stems.isEmpty,
                      !runner.isRunning,
                      !self.showUserGuide,
                      NSApp.modalWindow == nil,
                      NSApp.keyWindow?.attachedSheet == nil,
                      !(NSApp.keyWindow?.firstResponder is NSTextView) else {
                    return false
                }
                mixer.togglePlayPause()
                return true
            }
            return handled ? nil : event
        }
    }

    func removeSpacebarMonitor() {
        if let monitor = spacebarMonitor {
            NSEvent.removeMonitor(monitor)
            spacebarMonitor = nil
        }
    }
}

struct ContentView: View {
    @ObservedObject var runner: SeparationRunner
    @ObservedObject var mixer: AudioMixerEngine
    @ObservedObject var uiState: ContentUIState

    private let supportedExtensions = Set(["mp3", "flac", "wav", "m4a", "aiff", "aac", "ogg"])

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 240, ideal: 265, max: 310)
        } detail: {
            detailArea
        }
        .navigationTitle(uiState.selectedSession?.title ?? "StemForge")
        .navigationSubtitle(subtitleText)
        .toolbarBackground(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if let lastURL = uiState.lastInputURL, !runner.isRunning, runner.environmentState.isReady, !mixer.stems.isEmpty {
                    Button {
                        startSeparation(url: lastURL)
                    } label: {
                        Label("Re-run", systemImage: "arrow.clockwise")
                    }
                    .help("Re-separate current file using \(uiState.selectedMode.title)")
                }

                Button {
                    openAudioFilePanel()
                } label: {
                    Label("Open Audio…", systemImage: "plus")
                }
                .disabled(runner.isRunning || !runner.environmentState.isReady)
                .help("Open an audio file (⌘O)")

                if !mixer.stems.isEmpty {
                    Button {
                        exportAllStemsFolder()
                    } label: {
                        Label("Export Stems", systemImage: "folder.badge.plus")
                    }
                    .help("Save all isolated stems as 24-bit WAV files to a folder (⇧⌘E)")
                }

                Button {
                    uiState.showUserGuide = true
                } label: {
                    Label("User Guide", systemImage: "questionmark.circle")
                }
                .help("Open StemForge User Guide (⌘?)")
            }
        }
        .sheet(isPresented: $uiState.showUserGuide) {
            UserGuideView()
        }
        .onDrop(of: [.fileURL], isTargeted: $uiState.isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .alert("Notice", isPresented: Binding(
            get: { uiState.alertMessage != nil || runner.errorMessage != nil || mixer.exportError != nil },
            set: { newVal in
                if !newVal {
                    uiState.alertMessage = nil
                    runner.errorMessage = nil
                    mixer.exportError = nil
                }
            }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(uiState.alertMessage ?? runner.errorMessage ?? mixer.exportError ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .openAudioFileRequested)) { _ in
            guard !runner.isRunning, runner.environmentState.isReady else { return }
            openAudioFilePanel()
        }
        .onReceive(NotificationCenter.default.publisher(for: .togglePlayPauseRequested)) { _ in
            guard !mixer.stems.isEmpty else { return }
            mixer.togglePlayPause()
        }
        .onReceive(NotificationCenter.default.publisher(for: .exportMixRequested)) { _ in
            if !mixer.stems.isEmpty && !mixer.isExporting {
                exportMixPanel()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .exportAllStemsRequested)) { _ in
            if !mixer.stems.isEmpty {
                exportAllStemsFolder()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .toggleLoopRequested)) { _ in
            guard !mixer.stems.isEmpty else { return }
            mixer.isLooping.toggle()
        }
        .onReceive(NotificationCenter.default.publisher(for: .rewindRequested)) { _ in
            guard !mixer.stems.isEmpty else { return }
            mixer.seek(to: 0)
        }
        .onReceive(NotificationCenter.default.publisher(for: .showUserGuideRequested)) { _ in
            uiState.showUserGuide = true
        }
        .onAppear {
            uiState.installSpacebarMonitor(mixer: mixer, runner: runner)
        }
        .onDisappear {
            uiState.removeSpacebarMonitor()
        }
    }

    private var subtitleText: String {
        if let session = uiState.selectedSession, !mixer.stems.isEmpty {
            let modeName = SeparationMode.displayName(for: session.metadata.mode)
            return "\(session.metadata.stems.count) stems · \(modeName) · \(session.formattedDuration)"
        }
        return runner.deviceName
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: $uiState.selectedSession) {
            Section("Separation Engine") {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Model", selection: $uiState.selectedMode) {
                        Section("6 Stems (Full Band)") {
                            ForEach(SeparationMode.sixStemModes) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        Section("2 Stems (Vocals & Instrumental)") {
                            ForEach(SeparationMode.twoStemModes) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .disabled(runner.isRunning)
                    .help("Select AI separation model or ensemble")

                    Text(uiState.selectedMode.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Engine: \(uiState.selectedMode.modelName)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        Circle()
                            .fill(environmentStatusColor)
                            .frame(width: 7, height: 7)
                        Text(environmentStatusLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.top, 2)
                }
                .padding(.vertical, 2)
            }
            .collapsible(false)

            if !mixer.stems.isEmpty {
                Section {
                    if uiState.isPresetsExpanded {
                        ForEach(MixPreset.presets) { preset in
                            PresetSidebarRow(preset: preset) {
                                mixer.applyPreset(preset)
                            }
                        }
                    }
                } header: {
                    SidebarDisclosureHeader(
                        title: "Quick Mix Presets",
                        isExpanded: $uiState.isPresetsExpanded
                    )
                }
                .collapsible(false)
            }

            Section {
                if uiState.isSessionsExpanded {
                    if runner.sessions.isEmpty {
                        Text("No tracks separated yet")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(runner.sessions) { session in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(session.title)
                                    .font(.system(size: 13, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                HStack(spacing: 4) {
                                    Text("\(session.metadata.stems.count) stems")
                                    Text("·")
                                    Text(SeparationMode.displayName(for: session.metadata.mode))
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Text(session.formattedDuration)
                                        .monospacedDigit()
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            .tag(session)
                            .padding(.vertical, 2)
                            .contextMenu {
                                Button("Reveal in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([session.id])
                                }
                                Divider()
                                Button("Delete Session", role: .destructive) {
                                    deleteSession(session)
                                }
                            }
                        }
                    }
                }
            } header: {
                SidebarDisclosureHeader(
                    title: "Separated Songs",
                    isExpanded: $uiState.isSessionsExpanded
                )
            }
            .collapsible(false)
        }
        .listStyle(.sidebar)
        .onChange(of: uiState.selectedSession) { _, newSession in
            if let session = newSession {
                if mixer.loadedSessionID != session.id {
                    mixer.load(session: session)
                }
            } else {
                mixer.unload()
            }
        }
    }

    // MARK: - Detail Area

    @ViewBuilder
    private var detailArea: some View {
        VStack(spacing: 0) {
            Divider()

            ZStack {
                switch runner.environmentState {
                case .checking:
                    environmentSetupView(
                        status: "Checking Python environment…",
                        detail: "Preparing StemForge separation engine"
                    )
                case .settingUp(let status, let detail):
                    environmentSetupView(status: status, detail: detail)
                case .failed(let message) where mixer.stems.isEmpty:
                    environmentFailedView(message: message)
                default:
                    if runner.isRunning {
                        progressView
                    } else if mixer.stems.isEmpty {
                        emptyDropZone
                    } else {
                        mixerWorkspace
                    }
                }

                if uiState.isDropTargeted && !runner.isRunning && runner.environmentState.isReady {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(Color.accentColor.opacity(0.08))
                        )
                        .padding(14)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var environmentStatusColor: Color {
        switch runner.environmentState {
        case .ready: return .green
        case .checking, .settingUp: return .orange
        case .failed: return .red
        }
    }

    private var environmentStatusLabel: String {
        switch runner.environmentState {
        case .ready: return runner.deviceName
        case .checking, .settingUp: return "Setting up Python engine…"
        case .failed: return "Python setup required"
        }
    }

    private func environmentSetupView(status: String, detail: String) -> some View {
        VStack(spacing: 20) {
            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.12))
                        .frame(width: 64, height: 64)
                    Image(systemName: "gearshape.2.fill")
                        .font(.system(size: 28, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Color.accentColor)
                }

                VStack(spacing: 6) {
                    Text("First-Time Engine Setup")
                        .font(.title3.weight(.semibold))
                    Text(status)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                }

                ProgressView()
                    .progressViewStyle(.linear)
                    .frame(width: 440)

                Text(detail)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .frame(width: 440, height: 48, alignment: .center)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )

                Text("StemForge is creating its isolated Python environment in Application Support. This only happens once and takes 1–2 minutes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(width: 440)

                Button("Cancel", role: .cancel) {
                    runner.cancelEnvironmentSetup()
                }
                .buttonStyle(.bordered)
                .padding(.top, 2)
            }
            .padding(32)
            .frame(width: 520)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func environmentFailedView(message: String) -> some View {
        VStack(spacing: 20) {
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Color.orange.opacity(0.14))
                        .frame(width: 64, height: 64)
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 28, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.orange)
                }

                Text("Python Environment Setup Required")
                    .font(.title3.weight(.semibold))

                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: 460)

                Button("Retry Setup") {
                    runner.startEnvironmentSetup()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 4)
            }
            .padding(28)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyDropZone: some View {
        VStack(spacing: 22) {
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.12))
                        .frame(width: 76, height: 76)
                    Image(systemName: "waveform.and.magnifyingglass")
                        .font(.system(size: 32, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Color.accentColor)
                }

                VStack(spacing: 5) {
                    Text("Drop an audio file here")
                        .font(.title2.weight(.semibold))
                    Text("Supports MP3, FLAC, WAV, M4A, AIFF, AAC, and OGG — or press ⌘O")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                Button {
                    openAudioFilePanel()
                } label: {
                    Text("Choose Audio File…")
                        .frame(minWidth: 150)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding(.top, 4)
            }
            .padding(.horizontal, 32)
            .padding(.vertical, 30)
            .frame(maxWidth: 520)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.5))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
            )

            HStack(spacing: 10) {
                ModelBadge(title: "BS-RoFormer-SW", subtitle: "SOTA 6 Stems (Piano & Guitar)", color: .blue)
                ModelBadge(title: "BS-RoFormer 1297", subtitle: "SOTA Vocals (SDR 12.98 dB)", color: .pink)
                ModelBadge(title: "HTDemucs / MDX-Net", subtitle: "Fast 6-Stem & 2-Stem Splits", color: .purple)
            }
            .frame(maxWidth: 520)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var progressView: some View {
        VStack(spacing: 20) {
            VStack(spacing: 16) {
                VStack(spacing: 6) {
                    HStack {
                        Text(uiState.selectedMode.title)
                            .font(.headline)
                        Spacer()
                        Text("\(Int(runner.progress * 100))%")
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }

                    ProgressView(value: runner.progress)
                        .progressViewStyle(.linear)

                    HStack {
                        Text(runner.statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer()
                        Text(runner.deviceName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if !runner.steps.isEmpty {
                    Divider()

                    VStack(spacing: 10) {
                        ForEach(runner.steps) { step in
                            ModelStepProgressRow(step: step)
                        }
                    }
                }

                Text("Model weights are downloaded once on first run and cached locally for future sessions.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                Button("Cancel", role: .cancel) {
                    runner.cancel()
                }
                .buttonStyle(.bordered)
                .padding(.top, 2)
            }
            .padding(24)
            .frame(width: 520)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor).opacity(0.6))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var mixerWorkspace: some View {
        VStack(spacing: 0) {
            if let session = uiState.selectedSession {
                HStack(spacing: 12) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(session.metadata.modelsUsed, id: \.self) { model in
                                Text(model)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .lineLimit(1)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(Color.accentColor.opacity(0.12))
                                    )
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }

                    let batchVariants = mixer.availableBatchVariants
                    if !batchVariants.isEmpty {
                        Menu {
                            ForEach(batchVariants, id: \.id) { variant in
                                Button(variant.label) {
                                    mixer.switchAllStems(toVariantID: variant.id)
                                }
                            }
                        } label: {
                            Label("Switch All Stems", systemImage: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .menuStyle(.borderedButton)
                        .controlSize(.small)
                        .fixedSize()
                        .help("Switch all compatible stems to a specific model for instant A/B comparison")
                    } else {
                        Text("Toggle checkboxes to recreate the song")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                Divider()
            }

            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(mixer.stems) { stem in
                        StemRowView(
                            stem: stem,
                            clock: mixer.clock,
                            duration: mixer.duration,
                            anySoloActive: mixer.anySoloActive,
                            onSeek: { sec in
                                mixer.seek(to: sec)
                            },
                            onSelectVariant: { variantID in
                                mixer.switchVariant(for: stem, to: variantID)
                            }
                        )
                    }
                }
                .padding(14)
            }

            TransportBarView(
                mixer: mixer,
                selectedExportFormat: $uiState.selectedExportFormat,
                onExportMix: exportMixPanel
            )
        }
    }

    // MARK: - Actions

    private func deleteSession(_ session: SeparationSession) {
        if uiState.selectedSession == session {
            uiState.selectedSession = nil
            mixer.unload()
        }
        runner.deleteSession(session)
    }

    private func openAudioFilePanel() {
        let panel = NSOpenPanel()
        panel.title = "Choose an Audio File"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        var types: [UTType] = [.mp3, .wav, .aiff, .mpeg4Audio]
        for ext in ["flac", "aac", "ogg"] {
            if let ut = UTType(filenameExtension: ext) {
                types.append(ut)
            }
        }
        panel.allowedContentTypes = types
        if panel.runModal() == .OK, let url = panel.url {
            startSeparation(url: url)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !runner.isRunning, runner.environmentState.isReady else { return false }
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    let ext = url.pathExtension.lowercased()
                    Task { @MainActor in
                        if supportedExtensions.contains(ext) {
                            startSeparation(url: url)
                        } else {
                            uiState.alertMessage = "Unsupported file format “.\(ext)”. Please drop an MP3, FLAC, WAV, M4A, AIFF, AAC, or OGG file."
                        }
                    }
                }
                return true
            }
        }
        return false
    }

    private func startSeparation(url: URL) {
        uiState.lastInputURL = url
        mixer.stop()
        runner.startSeparation(inputURL: url, mode: uiState.selectedMode) { session in
            uiState.selectedSession = session
        }
    }

    private func exportMixPanel() {
        let panel = NSSavePanel()
        panel.title = "Export Recreated Song"
        let baseName = (uiState.selectedSession?.title as NSString?)?.deletingPathExtension ?? "mix"
        panel.nameFieldStringValue = "\(baseName)_custom.\(uiState.selectedExportFormat.fileExtension)"
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                do {
                    try await mixer.exportMix(to: url, format: uiState.selectedExportFormat)
                    uiState.alertMessage = "Mix exported successfully to:\n\(url.path)"
                } catch {
                    uiState.alertMessage = "Export failed: \(error.localizedDescription)"
                }
            }
        }
    }

    private func exportAllStemsFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Destination Folder for All Stems"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let folder = panel.url {
            do {
                for stem in mixer.stems {
                    let dest = folder.appendingPathComponent("\(stem.id).wav")
                    if FileManager.default.fileExists(atPath: dest.path) {
                        try FileManager.default.removeItem(at: dest)
                    }
                    try FileManager.default.copyItem(at: stem.fileURL, to: dest)
                }
                uiState.alertMessage = "Saved all \(mixer.stems.count) stems (24-bit WAV) to:\n\(folder.path)"
            } catch {
                uiState.alertMessage = "Failed to save stems: \(error.localizedDescription)"
            }
        }
    }
}

@MainActor
private final class HoverState: ObservableObject {
    @Published var isHovering = false
}

private struct SidebarDisclosureHeader: View {
    let title: String
    @Binding var isExpanded: Bool

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.primary.opacity(0.70))
                    .frame(width: 12, alignment: .center)
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct PresetSidebarRow: View {
    let preset: MixPreset
    let action: () -> Void

    @StateObject private var hover = HoverState()

    var body: some View {
        Button(action: action) {
            Label(preset.name, systemImage: preset.systemImage)
                .font(.system(size: 12.5))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 3)
                .padding(.horizontal, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(hover.isHovering ? Color.primary.opacity(0.07) : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hover.isHovering = hovering
        }
        .help("Apply quick preset: \(preset.name)")
    }
}

private struct ModelStepProgressRow: View {
    let step: SeparationStepProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Group {
                    switch step.status {
                    case .pending:
                        Image(systemName: "circle")
                            .foregroundStyle(.tertiary)
                    case .active:
                        ProgressView()
                            .controlSize(.mini)
                    case .completed:
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
                .frame(width: 14, height: 14)

                Text(step.title)
                    .font(.system(size: 12.5, weight: step.status == .active ? .semibold : .medium))
                    .foregroundStyle(step.status == .pending ? .secondary : .primary)

                Spacer()

                Text(step.status == .pending ? "Queued" : "\(Int(step.progress * 100))%")
                    .font(.system(size: 11, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(step.status == .completed ? .green : .secondary)
            }

            ProgressView(value: step.progress)
                .progressViewStyle(.linear)
                .tint(step.status == .completed ? .green : .accentColor)

            Text(step.status == .pending ? step.subtitle : step.detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(step.status == .active ? Color.accentColor.opacity(0.06) : Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    step.status == .active ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.05),
                    lineWidth: 0.75
                )
        )
    }
}

private struct ModelBadge: View {
    let title: String
    let subtitle: String
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(color)
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(color.opacity(0.22), lineWidth: 1)
        )
    }
}
