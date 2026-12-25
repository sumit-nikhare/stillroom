public struct ImageSize: Equatable, Sendable {
    public static let multiple = 32
    public static let range = 256...2048

    public let width: Int
    public let height: Int

    /// Snaps each side to the nearest multiple of 32 within the supported range.
    public init(width: Int, height: Int) {
        self.width = Self.snap(width)
        self.height = Self.snap(height)
    }

    /// About as many pixels as `area`, in the shape of a `width` x `height` image.
    public init(shapedLike width: Int, _ height: Int, area: Int = 768 * 1024) {
        // Very long shapes would otherwise snap to something clearly different.
        let ratio = min(max(Double(width) / Double(max(1, height)), 0.4), 2.5)
        self.init(width: Int((Double(area) * ratio).squareRoot().rounded()), height: Int((Double(area) / ratio).squareRoot().rounded()))
    }

    public static func snap(_ value: Int) -> Int {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        return (clamped + multiple / 2) / multiple * multiple
    }

    public func isRisky(limit: Int, lowMemory: Bool) -> Bool {
        lowMemory && max(width, height) > limit
    }
}
