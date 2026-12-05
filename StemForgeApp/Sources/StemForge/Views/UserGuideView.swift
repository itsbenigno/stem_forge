import SwiftUI

struct UserGuideView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("StemForge User Guide")
                        .font(.title2.weight(.semibold))
                    Text("Apple Silicon Multi-Model Stem Separator & Mixer")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(20)
            .background(.bar)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    GuideSection(
                        icon: "square.and.arrow.down.fill",
                        color: .blue,
                        title: "1. Load an Audio File",
                        bodyText: "Drag and drop any MP3, FLAC, WAV, M4A, or AIFF file into the window, or press ⌘O to open a file from Finder. Previously separated songs appear in the sidebar under Separated Songs for instant reloading."
                    )

                    GuideSection(
                        icon: "cpu.fill",
                        color: .purple,
                        title: "2. Choose a Separation Mode",
                        bodyText: """
                        Select a mode from the sidebar under Separation Engine before loading a track (or click Re-run in the toolbar to re-process the current song with another mode):
                        • 6 Stems — Fast (Meta HTDemucs 6s): Quickest 6-stem preview on Apple Silicon.
                        • 6 Stems — Best Quality (BS-RoFormer-SW): State-of-the-art single 6-stem Transformer (cleanest Guitar & Piano).
                        • 6 Stems — Studio (A/B Compare): Runs BS-RoFormer-SW, BS-RoFormer 1297, and HTDemucs 6s as pure unblended outputs so you can pick the best model per stem live.
                        • 2 Stems — Fast / Best Quality / Studio (A/B Compare): Vocals & Instrumental powered by UVR-MDX-NET Inst HQ 3 and BS-RoFormer 1297 (SDR 12.98 dB).
                        """
                    )

                    GuideSection(
                        icon: "arrow.triangle.2.circlepath",
                        color: .pink,
                        title: "3. Mix & Match Models Per Stem (Seamless)",
                        bodyText: "When using an ensemble mode, each stem displays a model selector under its name (e.g. pick Vocals from BS-RoFormer and Bass from HTDemucs 6s). Switching happens live during playback without stopping or losing sync. Use Switch All Stems in the header for instant A/B comparison."
                    )

                    GuideSection(
                        icon: "slider.horizontal.3",
                        color: .green,
                        title: "4. Recreate & Export Your Mix",
                        bodyText: "Use the checkboxes to include or exclude stems (e.g. Vocals + Piano only), adjust Volume, Pan, Mute (M), and Solo (S), or pick a Quick Mix Preset from the sidebar. Click Export Mix… (⌘E) to bounce your custom mix to FLAC, WAV, MP3, or M4A, or Export Stems (⇧⌘E) to save every stem individually."
                    )

                    VStack(alignment: .leading, spacing: 8) {
                        Label("Keyboard Shortcuts", systemImage: "keyboard")
                            .font(.headline)
                        Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 6) {
                            ShortcutRow(keys: "Space", action: "Play / Pause")
                            ShortcutRow(keys: "⌘O", action: "Open Audio File")
                            ShortcutRow(keys: "⌘E", action: "Export Recreated Mix")
                            ShortcutRow(keys: "⇧⌘E", action: "Export All Stems to Folder")
                            ShortcutRow(keys: "⌘L", action: "Toggle Loop")
                            ShortcutRow(keys: "⌘←", action: "Return to Beginning")
                            ShortcutRow(keys: "⌘?", action: "Open User Guide")
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.65))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                        )
                    }
                }
                .padding(20)
            }

            Divider()

            HStack {
                Text("MIT License • Copyright © 2026 Benigno Ansanelli")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Close") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .frame(width: 620, height: 560)
    }
}

private struct GuideSection: View {
    let icon: String
    let color: Color
    let title: String
    let bodyText: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundStyle(color)
                .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(bodyText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct ShortcutRow: View {
    let keys: String
    let action: String

    var body: some View {
        GridRow {
            Text(keys)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)))
            Text(action)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}
