import XCTest
@testable import GitMarketCore

final class TrackedAppStoreTests: XCTestCase {
    private func makeStore() throws -> TrackedAppStore {
        TrackedAppStore(fileURL: try makeTemporaryDirectory().appendingPathComponent("nested/apps.json"))
    }

    func testMissingFileLoadsAsEmptyList() throws {
        XCTAssertEqual(try makeStore().load(), [])
    }

    func testSavedAppsComeBackUnchanged() throws {
        let store = try makeStore()
        var app = TrackedApp(
            location: try ForgeLocation(parsing: "github.com/rxhanson/Rectangle"),
            displayName: "Rectangle"
        )
        app.installedTag = "v2.0.3"
        app.installedSignature = .team("ABCDE12345")
        try store.save([app])
        XCTAssertEqual(try store.load(), [app])
    }

    func testCorruptFileThrowsInsteadOfLosingTheList() throws {
        let directory = try makeTemporaryDirectory()
        let file = directory.appendingPathComponent("apps.json")
        try Data("not json".utf8).write(to: file)
        XCTAssertThrowsError(try TrackedAppStore(fileURL: file).load())
    }

    func testHasUpdateComparesLatestKnownTagWithInstalledTag() throws {
        var app = TrackedApp(location: try ForgeLocation(parsing: "github.com/a/b"), displayName: "B")
        XCTAssertFalse(app.hasUpdate)
        app.installedTag = "v1.0.0"
        app.latestKnownTag = "v1.1.0"
        XCTAssertTrue(app.hasUpdate)
        app.installedTag = "v1.1.0"
        XCTAssertFalse(app.hasUpdate)
    }

    func testListSavedBeforeLocalSigningStillLoadsAndPicksUpTheIdentifier() throws {
        let directory = try makeTemporaryDirectory()
        let bundle = directory.appendingPathComponent("B.app")
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try (["CFBundleIdentifier": "dev.example.b"] as NSDictionary).write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        let file = directory.appendingPathComponent("apps.json")
        let saved = """
        [{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","displayName":"B","includePrereleases":false,"installedTag":"v1",
          "installedBundlePath":"\(bundle.path)","installedSignature":{"adHoc":{}},
          "location":{"scheme":"https","host":"github.com","pathComponents":["a","b"],"kind":"github"}}]
        """
        try Data(saved.utf8).write(to: file)

        let app = try XCTUnwrap(TrackedAppStore(fileURL: file).load().first)
        XCTAssertNil(app.installedBundleIdentifier)
        XCTAssertNil(app.localSigningTeam)
        XCTAssertEqual(app.withBundleIdentifierFromDisk().installedBundleIdentifier, "dev.example.b")
    }
}
