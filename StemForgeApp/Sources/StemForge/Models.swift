import Foundation
import SwiftUI

enum SeparationMode: String, CaseIterable, Identifiable {
    case ensemble = "ensemble"
    case fastEnsemble = "fast_ensemble"
    case htdemucs = "htdemucs"
    case bsRoformer = "bs_roformer"
    case mdxNet = "mdx_net"
    case vocalsPro = "vocals_pro"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ensemble: return "Best-of-3 Ensemble (6 Stems)"
        case .fastEnsemble: return "Fast Ensemble (HTDemucs + MDX)"
        case .htdemucs: return "HTDemucs 6-Stem Only"
        case .bsRoformer: return "BS-RoFormer Only (2 Stems)"
        case .mdxNet: return "MDX-Net Inst HQ 3 Only"
        case .vocalsPro: return "Vocals + Inst Pro (2 Stems)"
        }
    }

    var shortTitle: String {
        switch self {
        case .ensemble: return "Best-of-3 Ensemble"
        case .fastEnsemble: return "Fast Ensemble"
        case .htdemucs: return "HTDemucs 6s"
        case .bsRoformer: return "BS-RoFormer"
        case .mdxNet: return "MDX-Net HQ"
        case .vocalsPro: return "Vocals Pro"
        }
    }

    static func displayName(for rawMode: String) -> String {
        SeparationMode(rawValue: rawMode)?.shortTitle ?? rawMode
    }

    var subtitle: String {
        switch self {
        case .ensemble: return "BS-RoFormer + MDX-Net + HTDemucs 6s • Highest quality, slowest"
        case .fastEnsemble: return "HTDemucs 6s + MDX-Net bleed cleanup • Fast & clean 6 stems"
        case .htdemucs: return "Meta HTDemucs 6s • Vocals, Drums, Bass, Guitar, Piano, Other"
        case .bsRoformer: return "BS-RoFormer SDR 12.97 • SOTA Vocals & Instrumental"
        case .mdxNet: return "UVR-MDX-NET-Inst_HQ_3 • Fast Vocals & Instrumental"
        case .vocalsPro: return "BS-RoFormer + MDX-Net Ensemble • Best 2-stem separation"
        }
    }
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
