import AppKit
import SwiftUI

extension Notification.Name {
    static let openAudioFileRequested = Notification.Name("openAudioFileRequested")
    static let togglePlayPauseRequested = Notification.Name("togglePlayPauseRequested")
    static let exportMixRequested = Notification.Name("exportMixRequested")
    static let exportAllStemsRequested = Notification.Name("exportAllStemsRequested")
    static let toggleLoopRequested = Notification.Name("toggleLoopRequested")
    static let rewindRequested = Notification.Name("rewindRequested")
    static let showUserGuideRequested = Notification.Name("showUserGuideRequested")
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        configureWindows()
        windowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.configureWindows()
            }
        }
    }

    private func configureWindows() {
        for window in NSApp.windows {
            window.titlebarSeparatorStyle = .none
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct StemForgeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var runner = SeparationRunner()
    @StateObject private var mixer = AudioMixerEngine()
    @StateObject private var uiState = ContentUIState()

    var body: some Scene {
        WindowGroup("StemForge") {
            ContentView(runner: runner, mixer: mixer, uiState: uiState)
                .frame(minWidth: 920, minHeight: 620)
        }
        .defaultSize(width: 1120, height: 740)
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About StemForge") {
                    let credits = NSAttributedString(
                        string: "Open-source Apple Silicon stem separator & mixer.\n\nPowered by BS-RoFormer-SW, BS-RoFormer 1297, Meta HTDemucs 6s (MIT), UVR-MDX-NET (MIT), and audio-separator (MIT).\n\n© 2026 Benigno Ansanelli — MIT License",
                        attributes: [
                            .font: NSFont.systemFont(ofSize: 11),
                            .foregroundColor: NSColor.secondaryLabelColor,
                        ]
                    )
                    NSApplication.shared.orderFrontStandardAboutPanel(options: [
                        .credits: credits,
                        .applicationVersion: "1.0.0",
                    ])
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("Open Audio File…") {
                    NotificationCenter.default.post(name: .openAudioFileRequested, object: nil)
                }
                .keyboardShortcut("o", modifiers: .command)
                .disabled(runner.isRunning || !runner.environmentState.isReady)
            }
            CommandGroup(after: .saveItem) {
                Button("Export Recreated Mix…") {
                    NotificationCenter.default.post(name: .exportMixRequested, object: nil)
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(mixer.stems.isEmpty || mixer.isExporting)

                Button("Export All Stems to Folder…") {
                    NotificationCenter.default.post(name: .exportAllStemsRequested, object: nil)
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(mixer.stems.isEmpty)
            }
            CommandMenu("Playback") {
                Button("Play / Pause") {
                    NotificationCenter.default.post(name: .togglePlayPauseRequested, object: nil)
                }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(mixer.stems.isEmpty)

                Button("Return to Beginning") {
                    NotificationCenter.default.post(name: .rewindRequested, object: nil)
                }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(mixer.stems.isEmpty)

                Button("Toggle Loop") {
                    NotificationCenter.default.post(name: .toggleLoopRequested, object: nil)
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(mixer.stems.isEmpty)
            }
            CommandGroup(replacing: .help) {
                Button("StemForge User Guide") {
                    NotificationCenter.default.post(name: .showUserGuideRequested, object: nil)
                }
                .keyboardShortcut("?", modifiers: .command)
            }
        }
    }
}
