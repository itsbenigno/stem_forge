import SwiftUI

@MainActor
private final class ScrubState: ObservableObject {
    @Published var isScrubbing: Bool = false
    @Published var scrubTime: Double = 0.0
}

struct TransportBarView: View {
    @ObservedObject var mixer: AudioMixerEngine
    @Binding var selectedExportFormat: ExportFormat
    let onExportMix: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            // Isolated 30 Hz timeline scrubber so playback ticks don't re-render
            // transport buttons or cancel their macOS tooltips.
            TimelineScrubberView(
                clock: mixer.clock,
                duration: mixer.duration,
                onSeek: { sec in
                    mixer.seek(to: sec)
                }
            )

            // Transport Controls + Active Summary + Export
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Button {
                        mixer.seek(to: 0)
                    } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.system(size: 12))
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.bordered)
                    .help("Return to beginning (⌘←)")

                    Button {
                        mixer.togglePlayPause()
                    } label: {
                        Image(systemName: mixer.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 13))
                            .frame(width: 26, height: 16)
                    }
                    .buttonStyle(.borderedProminent)
                    .help("Play / Pause (Space)")

                    Button {
                        mixer.isLooping.toggle()
                    } label: {
                        Image(systemName: "repeat")
                            .font(.system(size: 12))
                            .foregroundStyle(mixer.isLooping ? Color.accentColor : .secondary)
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.bordered)
                    .tint(mixer.isLooping ? .accentColor : nil)
                    .help("Toggle Loop (⌘L)")
                }
                .fixedSize()

                Divider()
                    .frame(height: 18)

                // Active Stems Summary (truncates cleanly without wrapping or colliding)
                HStack(spacing: 5) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text(mixer.activeStemsSummary)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(minWidth: 60, maxWidth: .infinity, alignment: .leading)
                .help("Active Mix: \(mixer.activeStemsSummary)")

                // Export Format + Button
                HStack(spacing: 8) {
                    Picker("Format", selection: $selectedExportFormat) {
                        ForEach(ExportFormat.allCases) { fmt in
                            Text(fmt.displayName).tag(fmt)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 146)
                    .help("Choose output audio format for exported mix")

                    Button {
                        onExportMix()
                    } label: {
                        HStack(spacing: 5) {
                            if mixer.isExporting {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "square.and.arrow.up")
                            }
                            Text(mixer.isExporting ? "Exporting…" : "Export Mix…")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(mixer.isExporting || mixer.stems.isEmpty)
                    .help("Render and export active stems with current volume and pan (⌘E)")
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .overlay(alignment: .top) {
            Divider()
        }
    }
}

private struct TimelineScrubberView: View {
    @ObservedObject var clock: PlaybackClock
    let duration: Double
    let onSeek: (Double) -> Void

    @StateObject private var scrub = ScrubState()

    private var displayedTime: Double {
        scrub.isScrubbing ? scrub.scrubTime : clock.currentTime
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(formatTime(displayedTime))
                .font(.system(size: 11, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .trailing)

            Slider(
                value: Binding(
                    get: { displayedTime },
                    set: { newValue in
                        scrub.scrubTime = newValue
                        if !scrub.isScrubbing {
                            onSeek(newValue)
                        }
                    }
                ),
                in: 0...max(0.1, duration),
                onEditingChanged: { editing in
                    if editing {
                        scrub.scrubTime = clock.currentTime
                        scrub.isScrubbing = true
                    } else {
                        scrub.isScrubbing = false
                        onSeek(scrub.scrubTime)
                    }
                }
            )
            .controlSize(.small)
            .help("Scrub master playback timeline")

            Text(formatTime(duration))
                .font(.system(size: 11, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .leading)
        }
    }
}
