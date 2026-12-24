import Security
import XCTest
@testable import GitMarketCore

/// A self-signed certificate in its own keychain file, standing in for an Apple-issued one that CI does not have.
struct ThrowawayCertificate {
    static let team = "TESTTEAM01"

    let identity: SigningIdentity
    private let keychain: URL
    private let trustedByApple = "anchor apple generic and "

    static func make(in directory: URL) async throws -> ThrowawayCertificate {
        let runner = ProcessRunner.live
        let password = "throwaway"
        let config = directory.appendingPathComponent("certificate.cnf")
        let key = directory.appendingPathComponent("key.pem").path
        let certificate = directory.appendingPathComponent("certificate.pem").path
        let archive = directory.appendingPathComponent("identity.p12").path
        let keychain = directory.appendingPathComponent("signing.keychain-db")

        try """
        [req]
        distinguished_name = subject
        x509_extensions = signing
        prompt = no
        [subject]
        CN = Git Market test
        OU = \(team)
        [signing]
        keyUsage = critical, digitalSignature
        extendedKeyUsage = critical, codeSigning
        """.write(to: config, atomically: true, encoding: .utf8)

        let commands = [
            Command("/usr/bin/openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-config", config.path, "-keyout", key, "-out", certificate]),
            Command("/usr/bin/openssl", ["pkcs12", "-export", "-inkey", key, "-in", certificate, "-out", archive, "-passout", "pass:\(password)"]),
            Command("/usr/bin/security", ["create-keychain", "-p", password, keychain.path]),
            Command("/usr/bin/security", ["unlock-keychain", "-p", password, keychain.path]),
            Command("/usr/bin/security", ["import", archive, "-P", password, "-k", keychain.path, "-T", "/usr/bin/codesign"]),
            Command("/usr/bin/security", ["set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", password, keychain.path]),
        ]
        for command in commands { _ = try await runner.runChecked(command) }
        try await addToSearchList(keychain)

        _ = try await runner.runChecked(Command("/usr/bin/openssl", ["x509", "-in", certificate, "-outform", "DER", "-out", certificate + ".der"]))
        let reference = try XCTUnwrap(SecCertificateCreateWithData(nil, Data(contentsOf: URL(fileURLWithPath: certificate + ".der")) as CFData))
        let unit = try XCTUnwrap(CertificateReader.organizationalUnit(of: reference))
        let identity = SigningIdentity(name: "Git Market test", team: unit, certificateHash: CertificateReader.hash(of: reference))
        return ThrowawayCertificate(identity: identity, keychain: keychain)
    }

    /// codesign only finds identities in listed keychains. Deleting the keychain takes it off the list again.
    private static func addToSearchList(_ keychain: URL) async throws {
        let listing = try await ProcessRunner.live.runChecked(Command("/usr/bin/security", ["list-keychains", "-d", "user"])).standardOutput
        let listed = listing.split(separator: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"")) }
        _ = try await ProcessRunner.live.runChecked(
            Command("/usr/bin/security", ["list-keychains", "-d", "user", "-s"] + listed + [keychain.path])
        )
    }

    /// Runs the real tools, but signs from the throwaway keychain and makes the certificate look Apple-issued:
    /// drops that demand from the requirement, and reports the team codesign only shows for Apple's certificates.
    var runner: ProcessRunner {
        ProcessRunner { command in
            guard command.arguments.contains(identity.certificateHash) else {
                let result = try await ProcessRunner.live.run(command)
                guard result.standardError.contains("Authority=\(identity.name)") else { return result }
                let description = result.standardError.replacingOccurrences(of: "TeamIdentifier=not set", with: "TeamIdentifier=\(identity.team)")
                return ProcessResult(status: result.status, standardOutput: result.standardOutput, standardError: description)
            }
            let arguments = command.arguments.map { $0.replacingOccurrences(of: trustedByApple, with: "") }
            return try await ProcessRunner.live.run(Command(command.executable, ["--keychain", keychain.path] + arguments))
        }
    }

    func remove() async throws {
        _ = try await ProcessRunner.live.run(Command("/usr/bin/security", ["delete-keychain", keychain.path]))
    }
}
