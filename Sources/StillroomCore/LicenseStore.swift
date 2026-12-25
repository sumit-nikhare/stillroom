import Foundation

/// Remembers which model licenses the user has accepted, and when.
public final class LicenseStore: @unchecked Sendable {
    static let key = "acceptedLicenses"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func isSatisfied(_ license: ModelCatalog.License) -> Bool {
        !license.requiresAcceptance || acceptedDate(license) != nil
    }

    public func acceptedDate(_ license: ModelCatalog.License) -> Date? {
        (defaults.dictionary(forKey: Self.key) as? [String: Date])?[license.id]
    }

    /// Call only when the user ticks the checkbox next to the license text.
    public func accept(_ license: ModelCatalog.License) {
        var accepted = defaults.dictionary(forKey: Self.key) as? [String: Date] ?? [:]
        accepted[license.id] = Date()
        defaults.set(accepted, forKey: Self.key)
    }
}
