import GitMarketCore

/// Plain-language text for the errors a person can act on.
enum ErrorDescription {
    private static let notFoundStatus = 404
    private static let accessDeniedStatuses: Set<Int> = [401, 403, 429]

    static func text(for error: Error) -> String {
        switch error {
        case ForgeError.http(let status) where status == notFoundStatus:
            return "Repository or releases not found (HTTP 404)."
        case ForgeError.http(let status) where accessDeniedStatuses.contains(status):
            return "Access denied or rate limited (HTTP \(status)). Add an access token in Settings."
        case ForgeError.http(let status):
            return "The server answered HTTP \(status)."
        case ForgeError.invalidRepositoryURL:
            return "That does not look like a repository URL."
        case ForgeError.unknownForge(let host):
            return "Cannot tell which forge runs on \(host). Pick one below."
        case ForgeError.malformedResponse:
            return "The server's answer was not a release list."
        case MarketError.noReleases:
            return "No release found. If it only has pre-releases, turn on Include pre-releases; otherwise you can track it and install once one appears."
        case MarketError.noInstallableAsset(let tag):
            return "Release \(tag) has no .dmg, .zip or .pkg for this Mac."
        case MarketError.unsupportedPackage(let fileName):
            return "\(fileName) is not a .dmg, .zip or .pkg."
        case InstallError.noAppBundleFound:
            return "No .app was found inside the download."
        case InstallError.commandFailed(let tool, let status, let message):
            return "\(tool) failed (\(status)): \(message)"
        case InstallError.unusableBundleIdentifier:
            return "The app has no usable bundle identifier, so it cannot be signed with your certificate. To install it as published, turn off signing in Settings."
        case InstallError.bundleIdentifierChanged(let previous, let new):
            return "This update identifies itself as \(new) instead of \(previous). "
                + "That can mean the repository was taken over. If you expect the change, remove the app from the list and add it again."
        case InstallError.bundleIdentifierBelongsToOtherApp(let identifier):
            return "This app identifies itself as \(identifier), which another app in your list already uses. "
                + "Signed with your certificate it could read that app's keychain items, so it was not installed."
        case SigningIdentityError.noValidCertificate(let team):
            return "No valid certificate for team \(team). Renew it in Xcode, or choose another one in Settings."
        case SigningIdentityError.keychainUnreadable(let status):
            return "Could not read the certificates in the keychain (\(status))."
        case AssetSelectorError.invalidNamePattern(let pattern):
            return "Invalid asset pattern: \(pattern)"
        default:
            return error.localizedDescription
        }
    }
}
