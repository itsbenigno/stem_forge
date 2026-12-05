import Foundation
import SwiftUI

enum SeparationMode: String, CaseIterable, Identifiable {
    // 6-Stem modes (Vocals, Drums, Bass, Guitar, Piano, Other)
    case htdemucs = "htdemucs"
    case bsRoformerSW = "bs_roformer_sw"
    case studio6s = "studio_6s"
    // 2-Stem modes (Vocals + Instrumental)
    case mdxNet = "mdx_net"
    case bsRoformer = "bs_roformer"
    case studio2s = "studio_2s"

    var id: String { rawValue }

    static var sixStemModes: [SeparationMode] {
        [.htdemucs, .bsRoformerSW, .studio6s]
    }

    static var twoStemModes: [SeparationMode] {
        [.mdxNet, .bsRoformer, .studio2s]
    }

    var title: String {
        switch self {
        case .htdemucs: return "6 Stems — Fast"
        case .bsRoformerSW: return "6 Stems — Best Quality"
        case .studio6s: return "6 Stems — Studio (A/B Compare)"
        case .mdxNet: return "2 Stems — Fast"
        case .bsRoformer: return "2 Stems — Best Quality"
        case .studio2s: return "2 Stems — Studio (A/B Compare)"
        }
    }

    var shortTitle: String {
        switch self {
        case .htdemucs: return "6 Stems · Fast"
        case .bsRoformerSW: return "6 Stems · Best"
        case .studio6s: return "6 Stems · Studio"
        case .mdxNet: return "2 Stems · Fast"
        case .bsRoformer: return "2 Stems · Best"
        case .studio2s: return "2 Stems · Studio"
        }
    }

    var modelName: String {
        switch self {
        case .htdemucs: return "Meta HTDemucs 6s"
        case .bsRoformerSW: return "BS-RoFormer-SW"
        case .studio6s: return "BS-RoFormer-SW · BS-RoFormer 1297 · HTDemucs 6s"
        case .mdxNet: return "UVR-MDX-NET Inst HQ 3"
        case .bsRoformer: return "BS-RoFormer 1297 (SDR 12.98 dB)"
        case .studio2s: return "BS-RoFormer 1297 · UVR-MDX-NET Inst HQ 3"
        }
    }

    static func displayName(for rawMode: String) -> String {
        if let mode = SeparationMode(rawValue: rawMode) {
            return mode.shortTitle
        }
        switch rawMode {
        case "ensemble": return "6 Stems · Ensemble"
        case "fast_ensemble": return "6 Stems · Fast Ensemble"
        case "vocals_pro": return "2 Stems · Vocals Ensemble"
        default: return rawMode
        }
    }

    var subtitle: String {
        switch self {
        case .htdemucs:
            return "Vocals, Drums, Bass, Guitar, Piano, Other — faster processing for quick previews."
        case .bsRoformerSW:
            return "Vocals, Drums, Bass, Guitar, Piano, Other — highest single-model accuracy, especially on Guitar & Piano."
        case .studio6s:
            return "Runs multiple pure SOTA models side-by-side (no artificial blending) so you can A/B switch the best model per stem live."
        case .mdxNet:
            return "Vocals & Instrumental — fastest split for quick Karaoke or previews."
        case .bsRoformer:
            return "Vocals & Instrumental — studio-grade isolation for A Cappella and Karaoke."
        case .studio2s:
            return "Runs two pure models side-by-side (no artificial blending) so you can A/B switch Vocals & Instrumental live."
        }
    }
}

struct SeparationStepProgress: Identifiable, Equatable {
    enum Status: Equatable {
        case pending
        case active
        case completed
    }

    let id: String
    let title: String
    let subtitle: String
    var progress: Double = 0.0
    var detail: String = "Waiting…"
    var status: Status = .pending
}

enum ExportFormat: String, CaseIterable, Identifiable {
    case flac = "flac"
    case wav = "wav"
    case mp3 = "mp3"
    case m4a = "m4a"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .flac: return "FLAC (Lossless)"
        case .wav: return "WAV (24-bit PCM)"
        case .mp3: return "MP3 (320 kbps)"
        case .m4a: return "M4A (AAC 256 kbps)"
        }
    }

    var fileExtension: String { rawValue }
}

enum StemKind: String, CaseIterable, Codable {
    case vocals
    case drums
    case bass
    case guitar
    case piano
    case other
    case instrumental

    var displayName: String {
        switch self {
        case .vocals: return "Vocals"
        case .drums: return "Drums"
        case .bass: return "Bass"
        case .guitar: return "Guitar"
        case .piano: return "Piano"
        case .other: return "Other"
        case .instrumental: return "Instrumental"
        }
    }

    var systemImage: String {
        switch self {
        case .vocals: return "mic.fill"
        case .drums: return "drum.fill"
        case .bass: return "waveform.path.ecg"
        case .guitar: return "guitars.fill"
        case .piano: return "pianokeys"
        case .other: return "sparkles"
        case .instrumental: return "music.note.list"
        }
    }

    var color: Color {
        switch self {
        case .vocals: return Color(red: 0.96, green: 0.35, blue: 0.52)
        case .drums: return Color(red: 0.98, green: 0.62, blue: 0.22)
        case .bass: return Color(red: 0.55, green: 0.42, blue: 0.98)
        case .guitar: return Color(red: 0.22, green: 0.80, blue: 0.55)
        case .piano: return Color(red: 0.24, green: 0.68, blue: 0.98)
        case .other: return Color(red: 0.20, green: 0.80, blue: 0.82)
        case .instrumental: return Color(red: 0.45, green: 0.72, blue: 0.95)
        }
    }
}

struct StemVariant: Identifiable, Hashable {
    let id: String
    let label: String
    let fileURL: URL
    let peaks: [Float]
}

@MainActor
final class PlaybackClock: ObservableObject {
    @Published var currentTime: Double = 0.0
}

@MainActor
final class StemMeterState: ObservableObject {
    @Published var level: Float = 0.0
}

@MainActor
final class StemTrack: ObservableObject, Identifiable {
    let id: String
    let kind: StemKind
    let duration: Double
    let variants: [StemVariant]
    let meter = StemMeterState()

    @Published var selectedVariantID: String
    @Published var fileURL: URL
    @Published var peaks: [Float]
    @Published var isEnabled: Bool = true
    @Published var isMuted: Bool = false
    @Published var isSolo: Bool = false
    @Published var volume: Float = 1.0
    @Published var pan: Float = 0.0

    init(id: String, fileURL: URL, duration: Double, peaks: [Float], variants: [StemVariant] = []) {
        self.id = id
        self.kind = StemKind(rawValue: id) ?? .other
        self.duration = duration
        if variants.isEmpty {
            let fallback = StemVariant(id: "default", label: "Default", fileURL: fileURL, peaks: peaks)
            self.variants = [fallback]
            self.selectedVariantID = fallback.id
            self.fileURL = fileURL
            self.peaks = peaks
        } else {
            self.variants = variants
            self.selectedVariantID = variants[0].id
            self.fileURL = variants[0].fileURL
            self.peaks = variants[0].peaks
        }
    }
}

struct StemVariantDTO: Codable {
    let id: String
    let label: String
    let filename: String
    let peaks: [Float]
}

struct StemMetadataDTO: Codable {
    let id: String
    let filename: String
    let duration: Double
    let sampleRate: Int
    let rms: Double
    let peaks: [Float]
    let variants: [StemVariantDTO]?
}

struct SeparationMetadata: Codable {
    let sourceFile: String
    let mode: String
    let device: String
    let modelsUsed: [String]
    let sampleRate: Int
    let duration: Double
    let stems: [StemMetadataDTO]
}

struct SeparationSession: Identifiable, Hashable {
    let id: URL
    let title: String
    let date: Date
    let metadata: SeparationMetadata

    var formattedDuration: String {
        guard metadata.duration.isFinite && metadata.duration >= 0 else { return "0:00" }
        let total = Int(metadata.duration)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func == (lhs: SeparationSession, rhs: SeparationSession) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct MixPreset: Identifiable {
    let id: String
    let name: String
    let systemImage: String
    let enabledStems: Set<StemKind>

    static let presets: [MixPreset] = [
        MixPreset(id: "all", name: "All Stems", systemImage: "square.stack.3d.up.fill", enabledStems: Set(StemKind.allCases)),
        MixPreset(id: "vocals_piano", name: "Vocals + Piano", systemImage: "mic.and.signal.meter.fill", enabledStems: [.vocals, .piano]),
        MixPreset(id: "piano_guitar", name: "Piano + Guitar", systemImage: "pianokeys", enabledStems: [.piano, .guitar]),
        MixPreset(id: "vocals_only", name: "A Cappella (Vocals Only)", systemImage: "mic.fill", enabledStems: [.vocals]),
        MixPreset(id: "karaoke", name: "Karaoke (Instrumental)", systemImage: "music.mic", enabledStems: [.drums, .bass, .guitar, .piano, .other, .instrumental]),
        MixPreset(id: "rhythm", name: "Rhythm Section (Drums + Bass)", systemImage: "drum.fill", enabledStems: [.drums, .bass]),
    ]
}
