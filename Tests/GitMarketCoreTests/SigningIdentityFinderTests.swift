import XCTest
@testable import GitMarketCore

final class SigningIdentityFinderTests: XCTestCase {
    private static let developmentHash = "1111111111111111111111111111111111111111"
    private static let renewedHash = "2222222222222222222222222222222222222222"
    private static let selfSignedHash = "3333333333333333333333333333333333333333"

    private static let listing = """
      1) \(developmentHash) "Apple Development: someone@example.com (AAAAAAAAAA)"
      2) \(selfSignedHash) "Fonoteca code signing"
      3) \(renewedHash) "Developer ID Application: Someone (TEAMBBBBBB)"
         3 valid identities found
    """

    private func makeFinder(listing: String, units: [String: String]) -> SigningIdentityFinder {
        SigningIdentityFinder(
            runner: ProcessRunner { _ in ProcessResult(status: 0, standardOutput: listing, standardError: "") },
            organizationalUnitsByHash: { units }
        )
    }

    func testListsAppleIssuedIdentitiesWithTheTeamFromTheCertificate() async throws {
        let finder = makeFinder(listing: Self.listing, units: [
            Self.developmentHash: "TEAMAAAAAA", Self.renewedHash: "TEAMBBBBBB", Self.selfSignedHash: "TEAMCCCCCC",
        ])
        let identities = try await finder.findAll()
        XCTAssertEqual(identities.map(\.team), ["TEAMAAAAAA", "TEAMBBBBBB"])
        XCTAssertEqual(identities.first?.name, "Apple Development: someone@example.com (AAAAAAAAAA)")
        XCTAssertEqual(identities.first?.certificateHash, Self.developmentHash)
    }

    func testSkipsACertificateWithoutAWellFormedTeam() async throws {
        let finder = makeFinder(listing: Self.listing, units: [Self.developmentHash: "\" or true"])
        let identities = try await finder.findAll()
        XCTAssertEqual(identities, [])
    }

    func testReportsAMissingCertificateForTheChosenTeam() async throws {
        let finder = makeFinder(listing: "     0 valid identities found\n", units: [:])
        do {
            _ = try await finder.find(team: "TEAMAAAAAA")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? SigningIdentityError, .noValidCertificate(team: "TEAMAAAAAA"))
        }
    }

    func testReadsTheRealKeychainWithoutFailing() async throws {
        _ = try await SigningIdentityFinder().findAll()
        XCTAssertNoThrow(try CertificateReader.organizationalUnitsByHash())
    }

    func testBundleIdentifierRejectsTextThatCouldAlterARequirement() {
        XCTAssertEqual(BundleIdentifier("io.github.some-one.App2")?.text, "io.github.some-one.App2")
        for text in ["", "-deep", "a\" or true", "a b", "a\n", "a.b\nc"] {
            XCTAssertNil(BundleIdentifier(text), text)
        }
    }
}
