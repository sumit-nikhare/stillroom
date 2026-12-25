import StillroomCore
import SwiftUI

enum AppSection: String, CaseIterable, Identifiable {
    case image, audio, history, models
    var id: String { rawValue }

    var title: String {
        switch self {
        case .image: "Image"
        case .audio: "Audio"
        case .history: "History"
        case .models: "Models"
        }
    }

    var symbol: String {
        switch self {
        case .image: "photo.fill"
        case .audio: "waveform"
        case .history: "square.grid.2x2.fill"
        case .models: "shippingbox.fill"
        }
    }
}

/// The workflows are the modes of the Image section.
extension Workflow {
    var title: String {
        switch self {
        case .generate: "Create"
        case .clothes: "Clothes"
        case .pose: "Pose"
        case .studio: "Edit"
        }
    }

    var symbol: String {
        switch self {
        case .generate: "sparkles"
        case .clothes: "tshirt.fill"
        case .pose: "figure.walk"
        case .studio: "paintbrush.pointed.fill"
        }
    }

    /// Titles of the optional image wells after the subject.
    var referenceTitles: [String] {
        switch self {
        case .generate: []
        case .clothes: ["Outfit"]
        case .pose: ["Pose"]
        case .studio: ["Reference 1", "Reference 2"]
        }
    }

    var placeholder: String {
        switch self {
        case .generate: "Describe the image, for example: a ceramic vase on a sunlit windowsill"
        case .clothes: "Describe the clothes, for example: a navy linen suit with a white shirt"
        case .pose: "Add details, for example: looking over the left shoulder"
        case .studio: "Describe the edit, for example: replace the lamp with a tall plant"
        }
    }
}

/// What the user has entered for one workflow. Kept in memory only.
struct Draft: Equatable {
    var instruction = ""
    var subject: ImportedImage?
    var references: [ImportedImage?]
    var pose: PosePreset?
    var keepsIdentity = true
    /// Set once the user edits the generated prompt. Nil means it is built automatically.
    var customPrompt: String?
    var transparent = false
    var strokes: [MaskStroke] = []

    init(_ workflow: Workflow) { references = Array(repeating: nil, count: workflow.referenceTitles.count) }
}

enum SizeMode: Hashable { case matchSubject, preset(String), custom }

struct GenerationSettings: Equatable {
    var sizeMode: SizeMode = .preset("portrait")
    var customWidth = 768
    var customHeight = 1024
    var randomSeed = true
    var seed: UInt32 = 1
    var advanced = false
    var steps = 8
    var cfgScale = 1.0
    var sampler = "euler"
    var negativePrompt = ""
}
