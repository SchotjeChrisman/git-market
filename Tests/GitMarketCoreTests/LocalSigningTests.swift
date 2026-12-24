import XCTest
@testable import GitMarketCore

/// Signs small compiled apps with the real codesign, using a throwaway certificate.
final class LocalSigningTests: XCTestCase {
    private static let identifier = "dev.gitmarket.test.Signed"

    private var work: URL!
    private var certificate: ThrowawayCertificate!

    override func setUp() async throws {
        work = try makeTemporaryDirectory()
        certificate = try await ThrowawayCertificate.make(in: work)
    }

    override func tearDown() async throws {
        try await certificate?.remove()
    }

    private func run(_ executable: String, _ arguments: [String]) async throws -> ProcessResult {
        try await ProcessRunner.live.runChecked(Command(executable, arguments))
    }

    /// An ad-hoc signed app with a nested helper and an entitlement, zipped as a release would be.
    private func makeRelease(_ version: String, identifier: String = LocalSigningTests.identifier) async throws -> URL {
        let directory = work.appendingPathComponent("release-\(version)")
        let app = directory.appendingPathComponent("Signed.app")
        let executables = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: executables, withIntermediateDirectories: true)

        let source = directory.appendingPathComponent("main.c")
        try "#include <stdio.h>\nint main(void) { puts(\"\(version)\"); return 0; }\n".write(to: source, atomically: true, encoding: .utf8)
        for name in ["Signed", "Helper"] {
            _ = try await run("/usr/bin/clang", [source.path, "-o", executables.appendingPathComponent(name).path])
        }
        let plist: NSDictionary = ["CFBundleExecutable": "Signed", "CFBundleIdentifier": identifier, "CFBundlePackageType": "APPL"]
        try plist.write(to: app.appendingPathComponent("Contents/Info.plist"))

        let entitlements = directory.appendingPathComponent("app.entitlements")
        try (["com.apple.security.network.client": true] as NSDictionary).write(to: entitlements)
        _ = try await run("/usr/bin/codesign", ["--force", "--sign", "-", executables.appendingPathComponent("Helper").path])
        _ = try await run("/usr/bin/codesign", ["--force", "--sign", "-", "--options", "runtime", "--entitlements", entitlements.path, app.path])

        let zip = directory.appendingPathComponent("Signed.zip")
        _ = try await run("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, zip.path])
        return zip
    }

    private func makeInstaller(signingIdentity: @escaping () async throws -> SigningIdentity?) -> Installer {
        Installer(
            installDirectory: work.appendingPathComponent("Applications"),
            runner: certificate.runner,
            terminateRunningApp: { _ in },
            signingIdentity: signingIdentity
        )
    }

    private func signatureDetails(_ bundle: URL, _ arguments: [String]) async throws -> String {
        let result = try await run("/usr/bin/codesign", arguments + [bundle.path])
        return result.standardOutput + result.standardError
    }

    private func requirement(of bundle: URL) async throws -> String {
        let details = try await signatureDetails(bundle, ["-d", "-r-"])
        return try XCTUnwrap(details.split(separator: "\n").first { $0.contains("designated =>") }.map(String.init))
    }

    func testTwoBuildsGetTheSameRequirementAndKeepEntitlementsAndRuntime() async throws {
        let identity = certificate.identity
        let installer = makeInstaller { identity }

        let first = try await installer.install(InstallRequest(packageURL: makeRelease("one"), kind: .archive))
        let bundle = try XCTUnwrap(first.bundleURL)
        let firstRequirement = try await requirement(of: bundle)
        XCTAssertEqual(first.signature, .adHoc)
        XCTAssertEqual(first.localSigningTeam, ThrowawayCertificate.team)
        XCTAssertEqual(first.bundleIdentifier?.text, Self.identifier)

        _ = try await installer.install(InstallRequest(packageURL: makeRelease("two"), kind: .archive, recordedInstall: recorded()))
        let secondRequirement = try await requirement(of: bundle)

        XCTAssertEqual(firstRequirement, secondRequirement)
        XCTAssertTrue(secondRequirement.contains(ThrowawayCertificate.team), secondRequirement)
        XCTAssertFalse(secondRequirement.contains("cdhash"), secondRequirement)
        let entitlements = try await signatureDetails(bundle, ["-d", "--entitlements", "-", "--xml"])
        XCTAssertTrue(entitlements.contains("com.apple.security.network.client"), entitlements)
        let description = try await signatureDetails(bundle, ["-dv", "--verbose=4"])
        XCTAssertTrue(description.contains("(runtime)"), description)
        XCTAssertFalse(description.contains("Signature=adhoc"), description)
        let output = try await run(bundle.appendingPathComponent("Contents/MacOS/Signed").path, [])
        XCTAssertEqual(output.standardOutput, "two\n")
    }

    func testCertificateInTheKeychainIsFoundByItsHash() throws {
        let units = try CertificateReader.organizationalUnitsByHash()
        XCTAssertEqual(units[certificate.identity.certificateHash], ThrowawayCertificate.team)
    }

    func testNestedHelperKeepsItsOwnSignature() async throws {
        let identity = certificate.identity
        let outcome = try await makeInstaller { identity }.install(InstallRequest(packageURL: makeRelease("one"), kind: .archive))
        let helper = try XCTUnwrap(outcome.bundleURL).appendingPathComponent("Contents/MacOS/Helper")
        let description = try await signatureDetails(helper, ["-dv", "--verbose=4"])
        XCTAssertTrue(description.contains("Signature=adhoc"), description)
    }

    func testWithoutAnIdentityTheAppKeepsItsPublishedSignature() async throws {
        let outcome = try await makeInstaller { nil }.install(InstallRequest(packageURL: makeRelease("one"), kind: .archive))
        XCTAssertNil(outcome.localSigningTeam)
        let description = try await signatureDetails(try XCTUnwrap(outcome.bundleURL), ["-dv", "--verbose=4"])
        XCTAssertTrue(description.contains("Signature=adhoc"), description)
    }

    func testRefusedInstallsLeaveTheInstalledVersionInPlace() async throws {
        let identity = certificate.identity
        let installer = makeInstaller { identity }
        let outcome = try await installer.install(InstallRequest(packageURL: makeRelease("one"), kind: .archive))
        let executable = try XCTUnwrap(outcome.bundleURL).appendingPathComponent("Contents/MacOS/Signed").path
        let update = try await makeRelease("two")

        await assertInstall(
            with: installer,
            InstallRequest(packageURL: update, kind: .archive, recordedInstall: recorded(), identifiersOfOtherApps: [Self.identifier]),
            failsWith: InstallError.bundleIdentifierBelongsToOtherApp(Self.identifier)
        )
        await assertInstall(
            with: installer,
            InstallRequest(packageURL: update, kind: .archive, recordedInstall: recorded(identifier: "dev.other")),
            failsWith: InstallError.bundleIdentifierChanged(previous: "dev.other", new: Self.identifier)
        )
        await assertInstall(
            with: makeInstaller { throw SigningIdentityError.noValidCertificate(team: ThrowawayCertificate.team) },
            InstallRequest(packageURL: update, kind: .archive, recordedInstall: recorded()),
            failsWith: SigningIdentityError.noValidCertificate(team: ThrowawayCertificate.team)
        )
        let output = try await run(executable, [])
        XCTAssertEqual(output.standardOutput, "one\n")
    }

    func testTeamCheckSeesThroughTheLocalSignature() async throws {
        let identity = certificate.identity
        let installer = makeInstaller { identity }
        _ = try await installer.install(InstallRequest(packageURL: makeRelease("one"), kind: .archive))
        let update = try await makeRelease("two")

        await assertInstall(
            with: installer,
            InstallRequest(packageURL: update, kind: .archive, recordedInstall: recorded(publisher: .team("PUBLISHER1"))),
            failsWith: InstallError.signingTeamChanged(previous: "PUBLISHER1", new: .adHoc)
        )
        await assertInstall(
            with: installer,
            InstallRequest(packageURL: update, kind: .archive),
            failsWith: InstallError.signingTeamChanged(previous: ThrowawayCertificate.team, new: .adHoc)
        )
        _ = try await installer.install(InstallRequest(packageURL: update, kind: .archive, recordedInstall: recorded()))
    }

    func testServiceRemembersTheLocalSignatureAndPassesOnOtherAppsIdentifiers() async throws {
        let identity = certificate.identity
        let zip = try await makeRelease("one")
        let releases = """
        [{"tag_name":"v1","name":null,"prerelease":false,"draft":false,"published_at":"2026-11-01T00:00:00Z","html_url":null,
          "assets":[{"name":"Signed.zip","size":1,"browser_download_url":"https://example.com/Signed.zip"}]}]
        """
        let downloads = work.appendingPathComponent("downloads")
        let service = MarketService(
            fetcher: ReleaseFetcher(httpClient: HTTPClient { request in
                (Data(releases.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }),
            downloader: AssetDownloader { _ in
                let folder = downloads.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let copy = folder.appendingPathComponent("Signed.zip")
                try FileManager.default.copyItem(at: zip, to: copy)
                return copy
            },
            installer: makeInstaller { identity },
            tokenForHost: { _ in nil },
            architecture: .arm64
        )
        let app = TrackedApp(location: try ForgeLocation(parsing: "github.com/owner/signed"), displayName: "Signed")

        let installed = try await service.install(app)
        XCTAssertEqual(installed.localSigningTeam, ThrowawayCertificate.team)
        XCTAssertEqual(installed.installedSignature, .adHoc)
        let updated = try await service.install(installed)
        XCTAssertEqual(updated.localSigningTeam, ThrowawayCertificate.team)

        do {
            _ = try await service.install(updated, identifiersOfOtherApps: [Self.identifier])
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? InstallError, .bundleIdentifierBelongsToOtherApp(Self.identifier))
        }
    }

    private func recorded(identifier: String = LocalSigningTests.identifier, publisher: SignatureInfo = .adHoc) -> RecordedInstall {
        RecordedInstall(bundleIdentifier: identifier, publisherSignature: publisher, localSigningTeam: ThrowawayCertificate.team)
    }

    private func assertInstall<Failure: Error & Equatable>(
        with installer: Installer, _ request: InstallRequest, failsWith expected: Failure,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            _ = try await installer.install(request)
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? Failure, expected, "\(error)", file: file, line: line)
        }
    }
}
