import Foundation

/// An Apple-issued code signing certificate on this Mac, with its private key.
public struct SigningIdentity: Equatable {
    public let name: String
    public let team: String
    /// SHA-1 of the certificate in upper-case hex, which is how codesign selects one unambiguously.
    public let certificateHash: String

    public init(name: String, team: String, certificateHash: String) {
        self.name = name
        self.team = team
        self.certificateHash = certificateHash
    }

    /// Names the team instead of the certificate, so a renewed certificate still counts as the same signer.
    func designatedRequirement(for bundleIdentifier: BundleIdentifier) -> String {
        "designated => anchor apple generic and identifier \"\(bundleIdentifier.text)\" and certificate leaf[subject.OU] = \"\(team)\""
    }
}

public enum SigningIdentityError: Error, Equatable {
    case noValidCertificate(team: String)
    case keychainUnreadable(OSStatus)
}
