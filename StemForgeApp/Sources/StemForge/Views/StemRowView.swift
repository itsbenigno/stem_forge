import SwiftUI

struct StemRowView: View {
    @ObservedObject var stem: StemTrack
    let clock: PlaybackClock
    let duration: Double
    let anySoloActive: Bool
    let onSeek: (Double) -> Void
    let onSelectVariant: (String) -> Void

    private var isAudible: Bool {
        if !stem.isEnabled { return false }
        return anySoloActive ? (stem.isSolo && !stem.isMuted) : !stem.isMuted
    }

    private var dbText: String {
        if stem.volume <= 0.001 { return "-∞ dB" }
        let db = 20.0 * log10(Double(stem.volume))
        return String(format: "%+.1f dB", db)
    }

    private var isDefaultMix: Bool {
        abs(stem.volume - 1.0) < 0.005 && abs(stem.pan) < 0.005
    }

    private var statusText: String {
        if !stem.isEnabled { return "Excluded" }
        if stem.isMuted { return "Muted" }
        if stem.isSolo { return "Solo" }
        if anySoloActive { return "Inactive" }
        return "Active"
    }

    var body: some View {
        HStack(spacing: 12) {
            // Left: Enable checkbox + Icon + Name/Model + Mute/Solo
            HStack(spacing: 8) {
                Toggle("", isOn: $stem.isEnabled)
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .help(stem.isEnabled ? "Include this stem in the mix" : "Exclude this stem from the mix")

                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(stem.kind.color.opacity(isAudible ? 0.16 : 0.07))
                        .frame(width: 32, height: 32)
                    Image(systemName: stem.kind.systemImage)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isAudible ? stem.kind.color : .secondary)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(stem.kind.displayName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isAudible ? .primary : .secondary)
                        .lineLimit(1)

                    if stem.variants.count > 1 {
                        Menu {
                            ForEach(stem.variants) { variant in
                                Button {
                                    onSelectVariant(variant.id)
                                } label: {
                                    HStack {
                                        Text(variant.label)
                                        if stem.selectedVariantID == variant.id {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            let currentLabel = stem.variants.first(where: { $0.id == stem.selectedVariantID })?.label ?? "Default"
                            HStack(spacing: 3) {
                                Text(currentLabel)
                                    .font(.system(size: 10, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 8, weight: .semibold))
                            }
                            .foregroundStyle(isAudible ? stem.kind.color : .secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(stem.kind.color.opacity(isAudible ? 0.10 : 0.05))
                            )
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .help("Switch AI model source for \(stem.kind.displayName) seamlessly")
                    } else {
                        Text(statusText)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(width: 112, alignment: .leading)

                // Compact macOS Pro-style Mute / Solo toggles
                HStack(spacing: 4) {
                    ChannelToggleButton(
                        title: "M",
                        isActive: stem.isMuted,
                        activeFill: .red,
                        activeText: .white,
                        helpText: "Mute \(stem.kind.displayName)"
                    ) {
                        stem.isMuted.toggle()
                    }

                    ChannelToggleButton(
                        title: "S",
                        isActive: stem.isSolo,
                        activeFill: Color(red: 0.96, green: 0.74, blue: 0.16),
                        activeText: .black.opacity(0.85),
                        helpText: "Solo \(stem.kind.displayName)"
                    ) {
                        stem.isSolo.toggle()
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            // Center: Crisp, downsampled interactive Waveform Canvas
            WaveformCanvas(
                peaks: stem.peaks,
                color: stem.kind.color,
                isAudible: isAudible,
                clock: clock,
                duration: duration,
                onSeekFraction: { frac in
                    onSeek(frac * duration)
                }
            )
            .frame(minWidth: 140, maxWidth: .infinity, minHeight: 46, maxHeight: 46)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor).opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
            )
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .help("Click or drag anywhere on the waveform to seek")

            // Live VU Meter (isolated ObservableObject so meter ticks don't redraw the row)
            VUMeterBar(meter: stem.meter, isAudible: isAudible, color: stem.kind.color)
                .frame(width: 6, height: 44)
                .help("Live output peak level")

            // Right: Aligned Volume & Pan Controls
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: stem.volume <= 0.001 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, alignment: .center)

                    Slider(value: $stem.volume, in: 0.0...1.5)
                        .controlSize(.mini)
                        .frame(width: 90)
                        .help("Adjust stem volume (0% to 150%)")

                    Text(dbText)
                        .font(.system(size: 10, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 50, alignment: .trailing)
                }

                HStack(spacing: 5) {
                    Text("L")
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .frame(width: 14, alignment: .center)

                    Slider(value: $stem.pan, in: -1.0...1.0)
                        .controlSize(.mini)
                        .frame(width: 90)
                        .help("Adjust stereo pan (Left to Right)")

                    HStack(spacing: 0) {
                        Text("R")
                            .font(.system(size: 9, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)

                        Spacer(minLength: 4)

                        Button {
                            stem.volume = 1.0
                            stem.pan = 0.0
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 10, weight: .medium))
                                .frame(width: 20, height: 16)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(isDefaultMix ? Color.secondary.opacity(0.35) : .secondary)
                        .disabled(isDefaultMix)
                        .help("Reset volume and pan to default")
                    }
                    .frame(width: 50)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.72))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isAudible ? stem.kind.color.opacity(0.24) : Color.primary.opacity(0.07),
                    lineWidth: 1
                )
        )
        .opacity(stem.isEnabled ? 1.0 : 0.62)
    }
}

private struct ChannelToggleButton: View {
    let title: String
    let isActive: Bool
    let activeFill: Color
    let activeText: Color
    let helpText: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(isActive ? activeText : .secondary)
                .frame(width: 24, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isActive ? activeFill : Color.primary.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(
                            isActive ? activeFill.opacity(0.6) : Color.primary.opacity(0.12),
                            lineWidth: 0.75
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(helpText)
    }
}

@MainActor
private final class WaveformDragState: ObservableObject {
    @Published var dragProgress: Double?
}

private struct WaveformCanvas: View {
    let peaks: [Float]
    let color: Color
    let isAudible: Bool
    @ObservedObject var clock: PlaybackClock
    let duration: Double
    let onSeekFraction: (Double) -> Void

    @StateObject private var dragState = WaveformDragState()

    private var displayedProgress: Double {
        if let drag = dragState.dragProgress { return drag }
        return duration > 0 ? clock.currentTime / duration : 0
    }

    var body: some View {
        GeometryReader { geo in
            Canvas { context, size in
                let totalPeaks = peaks.count
                guard totalPeaks > 0, size.width > 4 else { return }

                let barWidth: CGFloat = 2.0
                let gap: CGFloat = 1.5
                let strideWidth = barWidth + gap
                let visibleBars = max(1, min(totalPeaks, Int(floor((size.width + gap) / strideWidth))))
                let actualStep = size.width / CGFloat(visibleBars)
                let midY = size.height / 2.0
                let activeProg = displayedProgress

                for i in 0..<visibleBars {
                    let startIdx = (i * totalPeaks) / visibleBars
                    let endIdx = max(startIdx + 1, ((i + 1) * totalPeaks) / visibleBars)
                    var peak: Float = 0.0
                    for idx in startIdx..<min(endIdx, totalPeaks) {
                        if peaks[idx] > peak { peak = peaks[idx] }
                    }

                    let x = CGFloat(i) * actualStep + (actualStep - barWidth) * 0.5
                    let frac = Double(i) / Double(visibleBars)
                    let h = max(2.0, CGFloat(peak) * (size.height * 0.80))
                    let rect = CGRect(x: x, y: midY - h / 2.0, width: barWidth, height: h)
                    let played = frac <= activeProg

                    let barColor: Color
                    if !isAudible {
                        barColor = Color.secondary.opacity(0.22)
                    } else if played {
                        barColor = color
                    } else {
                        barColor = color.opacity(0.34)
                    }
                    context.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2), with: .color(barColor))
                }

                // Playhead line
                let headX = max(1, min(size.width - 1, CGFloat(activeProg) * size.width))
                var headPath = Path()
                headPath.move(to: CGPoint(x: headX, y: 2))
                headPath.addLine(to: CGPoint(x: headX, y: size.height - 2))
                context.stroke(headPath, with: .color(.primary.opacity(0.85)), lineWidth: 1.5)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let frac = max(0.0, min(1.0, value.location.x / max(1.0, geo.size.width)))
                        dragState.dragProgress = frac
                    }
                    .onEnded { value in
                        let frac = max(0.0, min(1.0, value.location.x / max(1.0, geo.size.width)))
                        dragState.dragProgress = nil
                        onSeekFraction(frac)
                    }
            )
        }
    }
}

private struct VUMeterBar: View {
    @ObservedObject var meter: StemMeterState
    let isAudible: Bool
    let color: Color

    var body: some View {
        let level = isAudible ? meter.level : 0.0
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(level > 0.92 ? Color.red : color)
                    .frame(height: max(2, geo.size.height * CGFloat(min(1.0, level))))
                    .animation(.linear(duration: 0.06), value: level)
            }
        }
    }
}
