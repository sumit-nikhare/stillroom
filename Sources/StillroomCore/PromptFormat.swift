import Foundation

public enum PromptFormat {
    /// The wording Qwen Image 2.1 documents for transparent output. The model
    /// decides on transparency from the prompt alone; there is no other switch.
    public static func transparent(_ prompt: String) -> String {
        let prefix = "This is an RGBA image with transparency. "
        guard !prompt.hasPrefix(prefix) else { return prompt }
        var body = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        while body.hasSuffix(".") { body.removeLast() }
        return "\(prefix)\(body). The image has alpha channel and the background is transparent."
    }
}
