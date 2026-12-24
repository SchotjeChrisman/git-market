import Foundation

/// Finds the certificates that give an app a team identifier. macOS trusts an updated app with its
/// keychain items only when Apple issued the certificate; self-signed ones are left out for that reason.
public struct SigningIdentityFinder {
    private static let listValidIdentities = Command("/usr/bin/security", ["find-identity", "-v", "-p", "codesigning"])
    private static let usableNamePrefixes = ["Apple Development: ", "Developer ID Application: "]
    private static let teamPattern = "^[A-Z0-9]{10}\\z"

    private let runner: ProcessRunner
    private let organizationalUnitsByHash: () throws -> [String: String]

    public init(runner: ProcessRunner = .live) {
        self.init(runner: runner, organizationalUnitsByHash: CertificateReader.organizationalUnitsByHash)
    }

    init(runner: ProcessRunner, organizationalUnitsByHash: @escaping () throws -> [String: String]) {
        self.runner = runner
        self.organizationalUnitsByHash = organizationalUnitsByHash
    }

    public func findAll() async throws -> [SigningIdentity] {
        let listing = try await runner.runChecked(Self.listValidIdentities).standardOutput
        let candidates = Self.parse(listing)
        guard !candidates.isEmpty else { return [] }

        let units = try organizationalUnitsByHash()
        return candidates.compactMap { candidate in
            guard let team = units[candidate.hash], Self.isTeamIdentifier(team) else { return nil }
            return SigningIdentity(name: candidate.name, team: team, certificateHash: candidate.hash)
        }
    }

    public func find(team: String) async throws -> SigningIdentity {
        guard let identity = try await findAll().first(where: { $0.team == team }) else {
            throw SigningIdentityError.noValidCertificate(team: team)
        }
        return identity
    }

    private static func isTeamIdentifier(_ text: String) -> Bool {
        text.range(of: teamPattern, options: .regularExpression) != nil
    }

    /// Lines look like: `  1) 0123…CDEF "Apple Development: someone (ABCDE12345)"`.
    private static func parse(_ listing: String) -> [(hash: String, name: String)] {
        listing.split(separator: "\n").compactMap { line in
            let quoted = line.split(separator: "\"", omittingEmptySubsequences: false)
            guard quoted.count == 3, let hash = quoted[0].split(separator: " ").last else { return nil }
            let name = String(quoted[1])
            guard usableNamePrefixes.contains(where: name.hasPrefix) else { return nil }
            return (String(hash), name)
        }
    }
}
