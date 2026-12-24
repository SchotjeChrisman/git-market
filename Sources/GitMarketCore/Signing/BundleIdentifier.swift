import Foundation

/// An app's identifier, limited to harmless characters because it ends up in a signing requirement.
public struct BundleIdentifier: Hashable {
    private static let allowedPattern = "^[A-Za-z0-9][A-Za-z0-9._-]*\\z"

    public let text: String

    public init?(_ text: String) {
        guard text.range(of: Self.allowedPattern, options: .regularExpression) != nil else { return nil }
        self.text = text
    }

    /// Reads Info.plist directly: `Bundle` caches by path and would keep answering with the replaced app.
    public static func read(fromBundleAt bundle: URL) -> BundleIdentifier? {
        let infoPlist = bundle.appendingPathComponent("Contents/Info.plist")
        guard let contents = NSDictionary(contentsOf: infoPlist),
              let text = contents["CFBundleIdentifier"] as? String else { return nil }
        return BundleIdentifier(text)
    }
}
