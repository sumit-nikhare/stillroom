import Foundation

public enum Workflow: String, CaseIterable, Codable, Sendable, Identifiable {
    case generate, clothes, pose, studio
    public var id: String { rawValue }
    public var needsSubject: Bool { self != .generate }
}

public enum PosePreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case standing, walking, seated, profile, action
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .standing: "Standing relaxed"
        case .walking: "Walking"
        case .seated: "Seated portrait"
        case .profile: "Side profile"
        case .action: "Action stance"
        }
    }

    var description: String {
        switch self {
        case .standing: "standing relaxed, weight on one leg, arms loose at the sides"
        case .walking: "walking naturally mid-stride, arms swinging slightly"
        case .seated: "seated for a portrait, back straight, hands resting in the lap"
        case .profile: "standing in side profile, facing left, head level"
        case .action: "in a dynamic action stance, knees bent, one arm forward"
        }
    }
}

/// Turns the user's words and images into one clear instruction. Images are numbered in
/// the order they are sent: Image 1 is always the subject.
public struct PromptBuilder: Sendable, Equatable {
    public var workflow: Workflow
    public var instruction: String
    public var referenceCount: Int
    public var pose: PosePreset?
    public var keepsIdentity: Bool
    public var hasMask: Bool

    public init(workflow: Workflow, instruction: String, referenceCount: Int = 0, pose: PosePreset? = nil,
                keepsIdentity: Bool = true, hasMask: Bool = false) {
        self.workflow = workflow
        self.instruction = instruction
        self.referenceCount = referenceCount
        self.pose = pose
        self.keepsIdentity = keepsIdentity
        self.hasMask = hasMask
    }

    /// Empty when there is nothing to do yet.
    public var prompt: String {
        let wish = Self.sentence(instruction)
        var parts: [String]
        switch workflow {
        case .generate:
            return instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        case .clothes:
            guard referenceCount > 0 || !wish.isEmpty else { return "" }
            parts = referenceCount > 0
                ? ["Dress the person in Image 1 in the outfit shown in Image 2.", wish, "Use Image 2 only for the clothing, not for the person or the background."]
                : ["Change the clothing of the person in Image 1.", wish]
            if keepsIdentity {
                parts.append("Keep the face, hair, skin tone, body shape and pose of the person in Image 1 exactly the same, and keep the background and lighting.")
            }
        case .pose:
            guard referenceCount > 0 || pose != nil || !wish.isEmpty else { return "" }
            parts = referenceCount > 0
                ? ["Show the person in Image 1 in the pose of the person in Image 2.", "Use Image 2 only for the pose, not for identity, clothing or background."]
                : ["Change the pose of the person in Image 1."]
            if let pose { parts.append("The person is \(pose.description).") }
            parts.append(wish)
            if keepsIdentity {
                parts.append("Keep the face, hair, skin tone, body shape and clothing of the person in Image 1 exactly the same, and keep the lighting.")
            }
        case .studio:
            guard !wish.isEmpty else { return "" }
            parts = [wish]
            if referenceCount > 0 {
                let others = (2...referenceCount + 1).map { "Image \($0)" }.joined(separator: " and ")
                parts.insert("Edit Image 1, using \(others) as reference.", at: 0)
            }
            if hasMask { parts.append("Match the surrounding light, colour and perspective.") }
            if keepsIdentity { parts.append("Keep everything else in Image 1 the same, including faces and lighting.") }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func sentence(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = text.last else { return "" }
        return ".!?".contains(last) ? text : text + "."
    }
}
