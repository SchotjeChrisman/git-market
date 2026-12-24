public enum InstallError: Error, Equatable {
    case commandFailed(tool: String, status: Int32, message: String)
    case noAppBundleFound
    case signingTeamChanged(previous: String, new: SignatureInfo)
    case unusableBundleIdentifier
    case bundleIdentifierChanged(previous: String, new: String)
    case bundleIdentifierBelongsToOtherApp(String)
}
